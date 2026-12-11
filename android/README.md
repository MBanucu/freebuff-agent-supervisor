# supd dashboard for Android

A small launcher for the dashboard on the phone. It is not a second
supervisor: it asks Termux to run `supd dashboard` in the background through
Termux's `RUN_COMMAND` service, then shows the page inside the app.
The daemon still owns every session and every rule.

## Requirements

- Termux with `tmux`, the Freebuff client and a built `supd` binary
  (`cd go && CGO_ENABLED=0 go build -o bin/supd ./supd`).
- `allow-external-apps=true` in `~/.termux/termux.properties`, then
  `termux-reload-settings`.
- The `com.termux.permission.RUN_COMMAND` permission granted to this app. The
  app asks for it the first time Start is tapped; the Android app settings
  screen can also grant it by hand.
- `pkill`, for the Stop and Restart buttons (`pkg install procps`).

## Build and install

```bash
cd android
gradle assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

`android/local.properties` is not committed; point `sdk.dir` at the Android
SDK (`ANDROID_HOME` also works).

The app is GPL-3.0-or-later, the same licence as its terminal view
(`io.github.mbanucu:android-accessible-terminal`); its WebSocket is
`com.squareup.okhttp3:okhttp` (Apache-2.0). Both come from Maven Central;
Gradle fetches them and the app carries no other dependency.

## Use

The first run carries this checkout's path, `0.0.0.0:8766` and
`<root>/go/bin/supd` as defaults. All four fields are editable and remembered.

- **Start** first asks Termux to run `supd --root <root>` and then
  `supd --root <root> dashboard --addr <addr> [--allow-remote] [--auth USER:PASS]`
  in the background. A live daemon answers `already running` and exits, so the
  extra call never starts a second one, and the dashboard is asked again while
  a daemon taking over the root is still binding its port (#728).
  `--allow-remote` is added for an address beyond loopback,
  which `supd` refuses otherwise (#674). If the address already answers, it says so and starts nothing.
- **Restart** is Start for a dashboard that is already serving (#731): rebuild
  `go/bin/supd`, tap Restart, and the page is served by that binary instead of
  the process the old one left running. It stops the dashboard at this app's
  address with the Stop button's `pkill`, waits until the port stops answering,
  and then runs the Start sequence; if the address keeps answering, it says so
  rather than reporting a restart that did not happen.
- **Stop** runs `pkill -f 'supd .*dashboard --addr <addr>( |$)'` through the
  same service, so it kills only the dashboard at this app's address and leaves
  one started by hand on another port alone.
- **View** opens the page inside the app at `https://127.0.0.1:<port>/`, where
  `<port>` is the Address field's port. A WebView has no certificate prompt, so
  the app accepts the certificate `supd` signs itself only on loopback: that
  traffic never leaves the phone, and the certificate covers `127.0.0.1`. A
  dashboard bound only to a LAN interface is not reachable this way. With
  `Auth` set, the app answers the page's Basic-auth prompt, and the terminal
  and new-session form are on; without it the page is read-only.
- **terminal** on a session row opens a native terminal view from
  `android-accessible-terminal` instead of the page's xterm.js, so a screen
  reader can read the grid and type into it. The app opens the daemon's own
  `/term` WebSocket over loopback, with the same Basic credentials the page
  uses: the WebView's certificate exception does not cover a WebSocket, so
  the socket trusts the certificate only for `127.0.0.1`. **Close** releases
  the attach and returns to the sessions.

The credentials are stored in the app's private `SharedPreferences` and are
passed to the Termux command as argv, which is the same exposure the `dashboard`
verb already has (#674). The listener is the one `supd` binds; this app adds no route
and no state.

## After a reboot

Android kills both the daemon and its tmux server, and leaves the previous
boot's `.supd.pid` and `.supd.sock` behind. **Start** brings the daemon back
(the new daemon takes those files over itself), but nothing answers before an
app opens. To have the daemon up without tapping Start, add a Termux:Boot
script beside the one that starts sshd:

```sh
# ~/.termux/boot/start-supd
#!/data/data/com.termux/files/usr/bin/sh
exec /data/data/com.termux/files/home/projects/freebuff-agent-supervisor/go/bin/supd \
  --root /data/data/com.termux/files/home/projects/freebuff-agent-supervisor
```

`chmod +x ~/.termux/boot/start-supd` once. The daemon is the thing that must
survive; the HTTPS listener belongs to the `dashboard` verb and stays with
**Start**, so its port is bound when a viewer is ready for it.
