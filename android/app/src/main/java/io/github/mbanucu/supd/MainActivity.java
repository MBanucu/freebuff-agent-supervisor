package io.github.mbanucu.supd;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.TextView;

import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.ArrayList;
import java.util.Optional;

/**
 * Starts, stops and restarts the browser dashboard on the phone.
 *
 * <p>The supervisor is a Termux program: its daemon owns the Unix socket and
 * the tmux panes, and another app cannot reach either. This activity therefore
 * does exactly one thing — it asks Termux's exported RunCommandService to run
 * {@code supd dashboard} in the background, then opens the page that process
 * serves. It keeps no supervisor state of its own.
 */
public final class MainActivity extends Activity {

    private static final String TERMUX = "com.termux";
    private static final String TERMUX_PREFIX = "/data/data/com.termux/files/usr";
    private static final String RUN_COMMAND_SERVICE = "com.termux.app.RunCommandService";
    private static final String RUN_COMMAND_ACTION = "com.termux.RUN_COMMAND";
    private static final String RUN_COMMAND_PERMISSION = "com.termux.permission.RUN_COMMAND";

    private static final String EXTRA_PATH = "com.termux.RUN_COMMAND_PATH";
    private static final String EXTRA_ARGUMENTS = "com.termux.RUN_COMMAND_ARGUMENTS";
    private static final String EXTRA_WORKDIR = "com.termux.RUN_COMMAND_WORKDIR";
    private static final String EXTRA_BACKGROUND = "com.termux.RUN_COMMAND_BACKGROUND";

    private static final String PREFS = "dashboard";
    private static final String DEFAULT_ROOT =
            "/data/data/com.termux/files/home/projects/freebuff-agent-supervisor";
    private static final String DEFAULT_ADDR = "0.0.0.0:8766";
    private static final int PERMISSION_REQUEST = 1;
    private static final int DASHBOARD_ATTEMPTS = 3;
    private static final int DASHBOARD_WAIT_TICKS = 12;
    // A killed dashboard releases its listener within a tick or two; a restart
    // waits this long for the port before it calls the old one still alive.
    private static final int STOP_WAIT_TICKS = 20;

    private EditText rootField;
    private EditText binaryField;
    private EditText addrField;
    private EditText authField;
    private TextView statusView;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);

        rootField = findViewById(R.id.root);
        binaryField = findViewById(R.id.binary);
        addrField = findViewById(R.id.addr);
        authField = findViewById(R.id.auth);
        statusView = findViewById(R.id.status);

        loadPrefs();

        findViewById(R.id.start).setOnClickListener(view -> startDashboard());
        findViewById(R.id.restart).setOnClickListener(view -> restartDashboard());
        findViewById(R.id.stop).setOnClickListener(view -> stopDashboard());
        findViewById(R.id.view).setOnClickListener(view -> openDashboard());
    }

    private void loadPrefs() {
        SharedPreferences prefs = getSharedPreferences(PREFS, MODE_PRIVATE);
        rootField.setText(prefs.getString("root", DEFAULT_ROOT));
        binaryField.setText(prefs.getString("binary", ""));
        addrField.setText(prefs.getString("addr", DEFAULT_ADDR));
        authField.setText(prefs.getString("auth", ""));
    }

    private void savePrefs(String root, String binary, String addr, String auth) {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                .putString("root", root)
                .putString("binary", binary)
                .putString("addr", addr)
                .putString("auth", auth)
                .apply();
    }

    private void startDashboard() {
        Optional<Dashboard> dashboard = readDashboard();
        if (!dashboard.isPresent() || !termuxReady("Start")) {
            return;
        }
        Dashboard target = dashboard.get();
        status("Asking Termux to serve " + target.url + "\u2026");
        new Thread(() -> {
            if (reachable(target.addr, 700)) {
                status("Already serving at " + target.url + " (not started again).");
                return;
            }
            launch(target);
        }).start();
    }

    /**
     * Restart is the second half of a rebuild: the binary on disk changed, the
     * running process did not. It stops the dashboard at this app's address
     * only, waits for that port to close, then runs the Start sequence, so the
     * page is served by the binary the Binary field names (#731).
     */
    private void restartDashboard() {
        Optional<Dashboard> dashboard = readDashboard();
        if (!dashboard.isPresent() || !termuxReady("Restart")) {
            return;
        }
        Dashboard target = dashboard.get();
        status("Restarting the dashboard at " + target.url + "\u2026");
        new Thread(() -> {
            if (!stopAt(target)) {
                return;
            }
            if (!waitForStop(target.addr)) {
                status("The dashboard at " + target.url + " still answers, so it was not restarted.");
                return;
            }
            launch(target);
        }).start();
    }

    private void stopDashboard() {
        Optional<Dashboard> dashboard = readDashboard();
        if (!dashboard.isPresent() || !termuxReady("Stop")) {
            return;
        }
        Dashboard target = dashboard.get();
        if (!stopAt(target)) {
            return;
        }
        status("Asked Termux to stop the dashboard.");
        new Thread(() -> {
            try {
                Thread.sleep(600);
            } catch (InterruptedException e) {
                return;
            }
            status(reachable(target.addr, 700)
                    ? "Still answering at " + target.url + "."
                    : "Stopped: " + target.url + " no longer answers.");
        }).start();
    }

    /**
     * openDashboard shows the served page inside the app. The address's port
     * travels with it, but the in-app page always connects over loopback: a
     * dashboard bound only to a LAN interface does not answer there, and the
     * activity says so.
     */
    private void openDashboard() {
        String addr = normalizeAddr(text(addrField));
        addrField.setText(addr);
        Intent intent = new Intent(this, DashboardActivity.class);
        intent.putExtra(DashboardActivity.EXTRA_ADDR, addr);
        intent.putExtra(DashboardActivity.EXTRA_AUTH, text(authField));
        startActivity(intent);
    }

    /**
     * readDashboard is the four fields as the buttons use them. The binary
     * field is saved as typed, empty included, so a later edit of the root
     * still moves the default binary with it.
     */
    private Optional<Dashboard> readDashboard() {
        String root = text(rootField);
        if (root.isEmpty()) {
            status("Enter the daemon root: the directory that holds .supd.sock.");
            return Optional.empty();
        }
        String binary = text(binaryField);
        if (binary.isEmpty()) {
            binary = root.endsWith("/") ? root + "go/bin/supd" : root + "/go/bin/supd";
        }
        String addr = normalizeAddr(text(addrField));
        String auth = text(authField);
        addrField.setText(addr);
        savePrefs(root, text(binaryField), addr, auth);
        return Optional.of(new Dashboard(root, binary, addr, auth));
    }

    private boolean termuxReady(String verb) {
        if (!termuxInstalled()) {
            status("Termux is not installed. This launcher needs Termux, its tmux and the supd binary.");
            return false;
        }
        if (!hasRunCommandPermission()) {
            requestPermissions(new String[]{RUN_COMMAND_PERMISSION}, PERMISSION_REQUEST);
            status("Grant the Termux RUN_COMMAND permission, then tap " + verb + " again.");
            return false;
        }
        return true;
    }

    /**
     * launch asks Termux for the daemon first: the dashboard only reads a
     * socket that is already there, and a reboot kills the daemon without
     * starting it again (#728). A live daemon answers `already running` and
     * exits, so this asks for one and never starts a second. A daemon taking
     * over the root may still be binding, so the dashboard is asked again
     * rather than once; a failed attempt exits at once, before the port is
     * touched.
     */
    private void launch(Dashboard dashboard) {
        try {
            startService(runCommand(dashboard.binary,
                    new String[]{"--root", dashboard.root}, dashboard.root));
        } catch (RuntimeException e) {
            status("Termux did not accept the command: " + e.getMessage());
            return;
        }
        for (int attempt = 0; attempt < DASHBOARD_ATTEMPTS; attempt++) {
            try {
                startService(runCommand(dashboard.binary, dashboard.serveArgs(), dashboard.root));
            } catch (RuntimeException e) {
                status("Termux did not accept the command: " + e.getMessage());
                return;
            }
            if (reachableWithin(dashboard.addr, DASHBOARD_WAIT_TICKS)) {
                status("Serving at " + dashboard.url + "\n\nStarted from " + dashboard.binary + ".");
                return;
            }
        }
        status("Termux accepted the command, but " + dashboard.url + " did not answer.\n\n"
                + "The page needs the daemon: start it with " + dashboard.binary + " --root " + dashboard.root
                + " (it prints `already running` when one is up). Check that this is the"
                + " daemon's root and that Termux has allow-external-apps=true.");
    }

    /**
     * stopAt matches the address, not every dashboard on the phone: a second
     * one started from a shell must not die with these buttons. It answers
     * whether Termux accepted the command.
     */
    private boolean stopAt(Dashboard dashboard) {
        Intent intent = runCommand(TERMUX_PREFIX + "/bin/pkill",
                new String[]{"-f", "supd .*dashboard --addr " + dashboard.addr + "( |$)"},
                dashboard.root);
        try {
            startService(intent);
            return true;
        } catch (RuntimeException e) {
            status("Termux did not accept the command: " + e.getMessage());
            return false;
        }
    }

    /** waitForStop gives the killed process time to release its listener. */
    private boolean waitForStop(String addr) {
        for (int tick = 0; tick < STOP_WAIT_TICKS; tick++) {
            if (!reachable(addr, 250)) {
                return true;
            }
            try {
                Thread.sleep(150);
            } catch (InterruptedException e) {
                return false;
            }
        }
        return !reachable(addr, 250);
    }

    /**
     * Dashboard is the four fields resolved for one tap: the binary the
     * default filled in, the address without its scheme, and the URL the
     * status text names.
     */
    private static final class Dashboard {
        final String root;
        final String binary;
        final String addr;
        final String auth;
        final String url;

        Dashboard(String root, String binary, String addr, String auth) {
            this.root = root;
            this.binary = binary;
            this.addr = addr;
            this.auth = auth;
            this.url = "https://" + addr + "/";
        }

        // --allow-remote is only for an address beyond loopback, which supd
        // refuses to expose otherwise (#674).
        String[] serveArgs() {
            ArrayList<String> args = new ArrayList<>();
            args.add("--root");
            args.add(root);
            args.add("dashboard");
            args.add("--addr");
            args.add(addr);
            if (!loopbackAddr(addr)) {
                args.add("--allow-remote");
            }
            if (!auth.isEmpty()) {
                args.add("--auth");
                args.add(auth);
            }
            return args.toArray(new String[0]);
        }
    }

    // The form's default is 0.0.0.0:8766, which supd refuses without
    // --allow-remote because it exposes the page, the terminal and POST
    // /session to the network (#674).
    private static boolean loopbackAddr(String addr) {
        String host = addr;
        int colon = addr.lastIndexOf(':');
        if (colon > 0) host = addr.substring(0, colon);
        host = host.replace("[", "").replace("]", "");
        return host.equals("localhost") || host.equals("127.0.0.1") || host.equals("::1");
    }

    private Intent runCommand(String path, String[] args, String workdir) {
        Intent intent = new Intent(RUN_COMMAND_ACTION);
        intent.setComponent(new ComponentName(TERMUX, RUN_COMMAND_SERVICE));
        intent.putExtra(EXTRA_PATH, path);
        intent.putExtra(EXTRA_ARGUMENTS, args);
        if (!workdir.isEmpty()) {
            intent.putExtra(EXTRA_WORKDIR, workdir);
        }
        intent.putExtra(EXTRA_BACKGROUND, true);
        return intent;
    }

    private boolean termuxInstalled() {
        try {
            getPackageManager().getPackageInfo(TERMUX, 0);
            return true;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    private boolean hasRunCommandPermission() {
        return checkSelfPermission(RUN_COMMAND_PERMISSION) == PackageManager.PERMISSION_GRANTED;
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(requestCode, permissions, results);
        if (requestCode == PERMISSION_REQUEST) {
            status(results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED
                    ? "Permission granted. Tap Start."
                    : "The RUN_COMMAND permission was not granted; Termux will refuse the command.");
        }
    }

    private boolean reachableWithin(String addr, int ticks) {
        for (int i = 0; i < ticks; i++) {
            if (reachable(addr, 700)) {
                return true;
            }
            try {
                Thread.sleep(250);
            } catch (InterruptedException e) {
                return false;
            }
        }
        return false;
    }

    private boolean reachable(String addr, int timeoutMillis) {
        // A connection is the whole question: the listener is up. It is a
        // plain TCP connect rather than an HTTPS request because the page uses
        // a self-signed certificate, whose handshake only a browser can turn
        // into a warning the reader accepts.
        String host = addr;
        int port = 443;
        int colon = addr.lastIndexOf(':');
        if (colon > 0) {
            host = addr.substring(0, colon);
            try {
                port = Integer.parseInt(addr.substring(colon + 1));
            } catch (NumberFormatException e) {
                return false;
            }
        }
        if (host.startsWith("[") && host.endsWith("]")) {
            host = host.substring(1, host.length() - 1);
        }
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress(host, port), timeoutMillis);
            return true;
        } catch (IOException | IllegalArgumentException e) {
            return false;
        }
    }

    private static String normalizeAddr(String raw) {
        String addr = raw.trim();
        if (addr.startsWith("http://")) {
            addr = addr.substring("http://".length());
        } else if (addr.startsWith("https://")) {
            addr = addr.substring("https://".length());
        }
        while (addr.endsWith("/")) {
            addr = addr.substring(0, addr.length() - 1);
        }
        return addr.isEmpty() ? DEFAULT_ADDR : addr;
    }

    private static String text(EditText field) {
        return field.getText().toString().trim();
    }

    private void status(String message) {
        runOnUiThread(() -> statusView.setText(message));
    }
}
