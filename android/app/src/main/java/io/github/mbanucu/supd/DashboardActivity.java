package io.github.mbanucu.supd;

import android.app.Activity;
import android.net.Uri;
import android.net.http.SslError;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.WindowInsets;
import android.webkit.HttpAuthHandler;
import android.webkit.JavascriptInterface;
import android.webkit.SslErrorHandler;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.TextView;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.cert.X509Certificate;

import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManager;
import javax.net.ssl.X509TrustManager;

import io.github.mbanucu.terminal.TerminalView;
import io.github.mbanucu.terminal.TerminalWithExtraKeys;
import okhttp3.Credentials;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import okio.ByteString;

/**
 * Shows the dashboard inside the app, and gives its terminal a native,
 * accessible view.
 *
 * <p>The page is the one {@code supd dashboard} serves; this activity adds no
 * route and no state. It always loads the listener on 127.0.0.1, because the
 * app starts that listener on this phone. A WebView has no certificate prompt,
 * so the self-signed certificate is accepted only for loopback: that traffic
 * never leaves the device, and the certificate supd signs names 127.0.0.1.
 * Any other host or TLS error is refused.
 *
 * <p>The page's terminal is xterm.js, which publishes nothing to an
 * accessibility service. Tapping a row's terminal button is caught before the
 * page opens its own panel, and the same {@code /term} WebSocket is opened here
 * instead, into a {@link TerminalView} from {@code android-accessible-terminal}.
 * A WebView's certificate exception does not reach a WebSocket, so the socket
 * is this app's: it trusts the certificate only on 127.0.0.1 and sends the
 * configured Basic credentials, as the page would.
 */
public final class DashboardActivity extends Activity {

    static final String EXTRA_ADDR = "io.github.mbanucu.supd.DASHBOARD_ADDR";
    static final String EXTRA_AUTH = "io.github.mbanucu.supd.DASHBOARD_AUTH";

    /**
     * Catches the page's own terminal buttons in the capture phase. The page's
     * listener runs in the bubble phase, so stopping the event here is what
     * keeps xterm.js from opening and keeps this the one attach.
     */
    private static final String NATIVE_TERMINAL_JS = """
            (function () {
              var bridge = window.SupdTerminal;
              if (!bridge || window.__supdNativeTerminal) return;
              window.__supdNativeTerminal = true;
              document.addEventListener("click", function (ev) {
                var target = ev.target;
                if (!target || !target.closest) return;
                var button = target.closest("button.termbtn");
                if (!button) return;
                ev.preventDefault();
                ev.stopPropagation();
                ev.stopImmediatePropagation();
                bridge.open(button.getAttribute("data-session"));
              }, true);
            })();
            """;

    private WebView page;
    private TextView banner;
    private TextView title;
    private View reload;
    private TerminalWithExtraKeys pane;
    private TerminalView terminal;
    private OkHttpClient terminalClient;
    private WebSocket socket;
    private String auth = "";
    private String url = "";
    private String termName = "";
    private int gridCols = 80;
    private int gridRows = 24;
    private boolean closingTerminal;
    // The pty's bytes arrive in frames that can end mid-character; a String
    // built from each frame alone would put a replacement glyph in the grid.
    private final ByteArrayOutputStream pending = new ByteArrayOutputStream();

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_dashboard);

        // Android 15 draws every app edge to edge: without these insets the
        // status bar covers the title and its buttons, and the keyboard covers
        // the terminal's last rows.
        View root = findViewById(R.id.root);
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            int top;
            int bottom;
            if (Build.VERSION.SDK_INT >= 30) {
                android.graphics.Insets bars = insets.getInsets(
                        WindowInsets.Type.systemBars() | WindowInsets.Type.ime());
                top = bars.top;
                bottom = bars.bottom;
            } else {
                top = insets.getSystemWindowInsetTop();
                bottom = insets.getSystemWindowInsetBottom();
            }
            view.setPadding(0, top, 0, bottom);
            return insets;
        });

        page = findViewById(R.id.page);
        banner = findViewById(R.id.banner);
        title = findViewById(R.id.title);
        reload = findViewById(R.id.reload);
        auth = getIntent().getStringExtra(EXTRA_AUTH);
        if (auth == null) {
            auth = "";
        }
        url = loopbackUrl(getIntent().getStringExtra(EXTRA_ADDR));

        pane = new TerminalWithExtraKeys(this);
        pane.setVisibility(View.GONE);
        terminal = pane.getTerminal();
        terminal.setDirectInput(true);
        terminal.setRawInput(this::sendTerminalInput);
        terminal.setListener(line -> sendTerminalInput(line + "\n"));
        terminal.setSizeListener((cols, rows) -> {
            gridCols = cols;
            gridRows = rows;
            sendTerminalResize();
        });
        FrameLayout content = findViewById(R.id.content);
        content.addView(pane, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));

        WebSettings settings = page.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        page.addJavascriptInterface(new TerminalBridge(), "SupdTerminal");
        page.setWebViewClient(new DashboardClient());
        page.loadUrl(url);

        reload.setOnClickListener(view -> {
            banner.setVisibility(View.GONE);
            page.reload();
        });
        findViewById(R.id.close).setOnClickListener(view -> closeOrFinish());
    }

    @Override
    public void onBackPressed() {
        if (pane.getVisibility() == View.VISIBLE) {
            closeTerminal();
            return;
        }
        super.onBackPressed();
    }

    @Override
    protected void onDestroy() {
        closeSocket();
        if (page != null) {
            page.destroy();
        }
        super.onDestroy();
    }

    private void closeOrFinish() {
        if (pane.getVisibility() == View.VISIBLE) {
            closeTerminal();
            return;
        }
        finish();
    }

    /**
     * openTerminal attaches to one session over the dashboard's own /term
     * route. The URL is always loopback: the page was loaded from there, and
     * the listener is this phone's.
     */
    private void openTerminal(String name) {
        if (name == null || !name.matches("[A-Za-z0-9_-]+")) {
            return;
        }
        closeSocket();
        pending.reset();
        closingTerminal = false;
        termName = name;
        banner.setVisibility(View.GONE);
        title.setText(name);
        reload.setEnabled(false);
        terminal.clear();
        terminal.scrollToBottom();
        page.setVisibility(View.GONE);
        pane.setVisibility(View.VISIBLE);
        terminal.requestFocus();

        String query = "term?session=" + Uri.encode(name);
        Request.Builder request = new Request.Builder()
                .url(url.replaceFirst("^https://", "wss://") + query);
        int colon = auth.indexOf(':');
        if (colon > 0) {
            request.header("Authorization",
                    Credentials.basic(auth.substring(0, colon), auth.substring(colon + 1)));
        }
        socket = terminalClient().newWebSocket(request.build(), new TerminalSocket());
    }

    /**
     * closeTerminal releases the pty instead of leaving an attach behind a view
     * nobody can see, and returns to the table.
     */
    private void closeTerminal() {
        closingTerminal = true;
        termName = "";
        closeSocket();
        pane.setVisibility(View.GONE);
        page.setVisibility(View.VISIBLE);
        title.setText(R.string.dashboard_title);
        reload.setEnabled(true);
        terminal.clear();
    }

    private void closeSocket() {
        WebSocket open = socket;
        socket = null;
        if (open != null) {
            open.close(1000, "closed");
        }
    }

    private void sendTerminalInput(String text) {
        WebSocket open = socket;
        if (open == null) {
            return;
        }
        try {
            open.send(new JSONObject().put("type", "data").put("data", text).toString());
        } catch (JSONException e) {
            // A string is always encodable; nothing to report beyond dropping
            // this keystroke.
        }
    }

    private void sendTerminalResize() {
        WebSocket open = socket;
        if (open == null) {
            return;
        }
        try {
            open.send(new JSONObject()
                    .put("type", "resize")
                    .put("cols", gridCols)
                    .put("rows", gridRows)
                    .toString());
        } catch (JSONException e) {
            // Numbers are always encodable.
        }
    }

    /**
     * terminalClient trusts any certificate, which is safe only because every
     * request it makes is a WebSocket to 127.0.0.1: loopback traffic cannot be
     * intercepted by the network, and the hostname verifier admits nothing
     * else. The same reasoning is what lets the page accept the certificate on
     * loopback above.
     */
    private OkHttpClient terminalClient() {
        if (terminalClient != null) {
            return terminalClient;
        }
        try {
            TrustManager[] trust = {new X509TrustManager() {
                @Override
                public void checkClientTrusted(X509Certificate[] chain, String authType) {
                }

                @Override
                public void checkServerTrusted(X509Certificate[] chain, String authType) {
                }

                @Override
                public X509Certificate[] getAcceptedIssuers() {
                    return new X509Certificate[0];
                }
            }};
            SSLContext context = SSLContext.getInstance("TLS");
            context.init(null, trust, null);
            terminalClient = new OkHttpClient.Builder()
                    .sslSocketFactory(context.getSocketFactory(), (X509TrustManager) trust[0])
                    .hostnameVerifier((host, session) -> "127.0.0.1".equals(host))
                    .build();
            return terminalClient;
        } catch (Exception e) {
            throw new IllegalStateException("cannot build the terminal's TLS client", e);
        }
    }

    private final class TerminalSocket extends WebSocketListener {

        @Override
        public void onOpen(WebSocket webSocket, Response response) {
            if (webSocket != socket) {
                webSocket.close(1000, "stale");
                return;
            }
            runOnUiThread(() -> banner.setVisibility(View.GONE));
            sendTerminalResize();
        }

        @Override
        public void onMessage(WebSocket webSocket, String text) {
            if (webSocket != socket) {
                return;
            }
            if (text.contains("\"type\":\"size\"")) {
                return;
            }
            runOnUiThread(() -> terminal.feed(text));
        }

        @Override
        public void onMessage(WebSocket webSocket, ByteString bytes) {
            if (webSocket != socket) {
                return;
            }
            pending.write(bytes.toByteArray(), 0, bytes.size());
            byte[] buffered = pending.toByteArray();
            int complete = completeUtf8Prefix(buffered);
            if (complete == 0) {
                return;
            }
            String text = new String(buffered, 0, complete, StandardCharsets.UTF_8);
            pending.reset();
            pending.write(buffered, complete, buffered.length - complete);
            runOnUiThread(() -> terminal.feed(text));
        }

        @Override
        public void onClosing(WebSocket webSocket, int code, String reason) {
            webSocket.close(1000, null);
        }

        @Override
        public void onClosed(WebSocket webSocket, int code, String reason) {
            closed(webSocket, "The terminal closed. Tap Close to return to the sessions.");
        }

        @Override
        public void onFailure(WebSocket webSocket, Throwable failure, Response response) {
            closed(webSocket, "The terminal connection failed: " + failure.getMessage());
        }
    }

    /**
     * completeUtf8Prefix is the length of buffered's longest prefix that holds
     * only whole UTF-8 sequences. A malformed lead byte is passed through one
     * byte at a time rather than stalling the stream.
     */
    private static int completeUtf8Prefix(byte[] buffered) {
        int index = 0;
        while (index < buffered.length) {
            int lead = buffered[index] & 0xFF;
            int length;
            if (lead < 0x80) {
                length = 1;
            } else if ((lead & 0xE0) == 0xC0) {
                length = 2;
            } else if ((lead & 0xF0) == 0xE0) {
                length = 3;
            } else if ((lead & 0xF8) == 0xF0) {
                length = 4;
            } else {
                index++;
                continue;
            }
            if (index + length > buffered.length) {
                break;
            }
            boolean whole = true;
            for (int offset = 1; offset < length; offset++) {
                if ((buffered[index + offset] & 0xC0) != 0x80) {
                    whole = false;
                    break;
                }
            }
            index += whole ? length : 1;
        }
        return index;
    }

    private void closed(WebSocket webSocket, String message) {
        if (webSocket != socket) {
            return;
        }
        socket = null;
        if (closingTerminal) {
            closingTerminal = false;
            return;
        }
        showBanner(message);
    }

    private void showBanner(String message) {
        runOnUiThread(() -> {
            banner.setText(message);
            banner.setVisibility(View.VISIBLE);
        });
    }

    /**
     * The page's terminal button, named; the socket itself is this activity's.
     * It arrives on the WebView's JavaBridge thread.
     */
    private final class TerminalBridge {

        @JavascriptInterface
        public void open(String name) {
            runOnUiThread(() -> openTerminal(name));
        }
    }

    /**
     * loopbackUrl keeps the port from the Address field and drops its host.
     * The field names the interface supd binds, not a remote machine: this app
     * starts that dashboard here. 0.0.0.0 and :: are wildcards a client cannot
     * connect to, so the page is fetched from loopback.
     */
    private static String loopbackUrl(String addr) {
        String port = "8766";
        if (addr != null && !addr.isEmpty()) {
            int colon = addr.lastIndexOf(':');
            if (colon >= 0 && colon + 1 < addr.length()) {
                String candidate = addr.substring(colon + 1);
                if (candidate.matches("[0-9]{1,5}")) {
                    port = candidate;
                }
            }
        }
        return "https://127.0.0.1:" + port + "/";
    }

    private final class DashboardClient extends WebViewClient {

        @Override
        public void onReceivedSslError(WebView view, SslErrorHandler handler, SslError error) {
            if (isLoopback(error.getUrl()) && error.getPrimaryError() == SslError.SSL_UNTRUSTED) {
                handler.proceed();
                return;
            }
            handler.cancel();
            showBanner("The dashboard's certificate was refused, so the page was not loaded.");
        }

        @Override
        public void onReceivedHttpAuthRequest(WebView view, HttpAuthHandler handler, String host, String realm) {
            int colon = auth.indexOf(':');
            if (colon > 0) {
                handler.proceed(auth.substring(0, colon), auth.substring(colon + 1));
                return;
            }
            handler.cancel();
            showBanner("The dashboard asks for Auth, but none is set.");
        }

        @Override
        public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
            return !isLoopback(request.getUrl().toString());
        }

        @Override
        public void onReceivedError(WebView view, WebResourceRequest request, WebResourceError error) {
            if (request.isForMainFrame()) {
                showBanner("The dashboard did not answer at " + url + ". Tap Start, then Reload.");
            }
        }

        @Override
        public void onPageCommitVisible(WebView view, String committedUrl) {
            runOnUiThread(() -> banner.setVisibility(View.GONE));
        }

        @Override
        public void onPageFinished(WebView view, String finishedUrl) {
            view.evaluateJavascript(NATIVE_TERMINAL_JS, null);
        }
    }

    private static boolean isLoopback(String raw) {
        if (raw == null) {
            return false;
        }
        String host = Uri.parse(raw).getHost();
        return "127.0.0.1".equals(host) || "localhost".equals(host) || "::1".equals(host);
    }
}
