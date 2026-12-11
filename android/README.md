# supd dashboard for Android

A small launcher for the dashboard on the phone. It is not a second
supervisor: it asks Termux to run `supd dashboard` in the background through
Termux's `RUN_COMMAND` service, then opens the page in the phone's browser.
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
- **Open** opens `https://<addr>/` in the default browser. The certificate is
  the one `supd` signs itself, so the browser asks once; installing the root's
  `.supd-tls.crt` as a user certificate removes that prompt. With `Auth` set,
  the browser asks for those credentials, and the dashboard's terminal and
  new-session form are on; without it the page is read-only.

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
