package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"html/template"
	"net"
	"net/http"
	"os"
	"os/signal"
	"sort"
	"strings"
	"syscall"
	"time"
)

// The dashboard is a client, not a route (#616). It asks the daemon the same
// `status` and `tail` requests every other reader asks and serves them to a
// browser on this machine: no daemon route, no daemon state, no writes. The
// page refreshes itself every two seconds, and what it shows is what those two
// reads answered.

const (
	dashboardListen = "127.0.0.1:8766"
	// dashboardRefresh is the page's own meta refresh: the browser asks again
	// at this pace, so the daemon sees one status read per viewer per tick.
	dashboardRefresh = 2
)

// dashboardView is one render: the machine's slots and one row per session,
// each with the badge its pane just earned.
type dashboardView struct {
	Count     int
	SlotsLine string
	Now       string
	Err       string
	Rows      []dashboardRow
}

// dashboardRow is a session row plus what the page adds: the badge, the age as
// a reader says it, and the pane's lines.
type dashboardRow struct {
	sessionJSON
	Badge   string
	AgeText string
	Pane    string
	Anchor  string
}

// dashboardStatus is exactly the daemon's answer to `status --json`, read
// through the same request the CLI makes.
func dashboardStatus(opts options) (statusDoc, error) {
	out, errs, code := request(opts, "status", []string{"--json"})
	if code != 0 {
		if len(errs) > 0 {
			return statusDoc{}, fmt.Errorf("%s", errs[len(errs)-1])
		}
		return statusDoc{}, fmt.Errorf("status answered %d", code)
	}
	var doc statusDoc
	if err := json.Unmarshal([]byte(strings.Join(out, "\n")), &doc); err != nil {
		return statusDoc{}, fmt.Errorf("cannot read status: %v", err)
	}
	return doc, nil
}

// buildDashboard reads the machine twice: one status for every row and one tail
// per live pane. A pane that went away between the two reads is reported as
// unknown rather than as idle or working: the second read is what failed.
func buildDashboard(opts options) dashboardView {
	view := dashboardView{Now: time.Now().UTC().Format("15:04:05") + " UTC"}
	doc, err := dashboardStatus(opts)
	if err != nil {
		view.Err = err.Error()
		return view
	}
	view.Count = doc.Count
	view.SlotsLine = dashboardSlots(doc.Slots)
	sort.Slice(doc.Sessions, func(i, j int) bool {
		return doc.Sessions[i].Name < doc.Sessions[j].Name
	})
	for _, sess := range doc.Sessions {
		row := dashboardRow{
			sessionJSON: sess,
			Badge:       "not-live",
			AgeText:     dashboardAge(sess.Age),
			Anchor:      "pane-" + sess.Name,
		}
		if sess.Live {
			lines, errs, code := request(opts, "tail", []string{sess.Name})
			if code != 0 {
				reason := "the pane could not be read"
				if len(errs) > 0 {
					reason = errs[len(errs)-1]
				}
				row.Badge = "unknown"
				row.Pane = reason
			} else {
				row.Badge = paneBadge(sess, lines)
				row.Pane = strings.Join(lines, "\n")
			}
		} else {
			row.Pane = "no pane: the session is not live"
		}
		if row.Pane == "" {
			row.Pane = "(the pane is empty)"
		}
		view.Rows = append(view.Rows, row)
	}
	return view
}

// paneBadge is the whole badge rule and nothing else: a session whose pane is
// gone is not live, and a live pane reuses the markers `wait` already knows,
// in the same order — busy first, so a turn in flight is never read as idle.
func paneBadge(sess sessionJSON, lines []string) string {
	if !sess.Live {
		return "not-live"
	}
	if paneBusy(lines) {
		return "working"
	}
	if paneIdle(lines) {
		return "idle"
	}
	return "unknown"
}

func dashboardSlots(slots slotsJSON) string {
	line := fmt.Sprintf("%d used", slots.Used)
	if slots.Max > 0 {
		line += fmt.Sprintf(" · %d max", slots.Max)
		if slots.Free != nil {
			line += fmt.Sprintf(" · %d free", *slots.Free)
		}
	} else {
		line += " · no limit stated"
	}
	return line
}

func dashboardAge(age *int64) string {
	if age == nil {
		return "-"
	}
	sec := *age
	switch {
	case sec < 60:
		return fmt.Sprintf("%ds", sec)
	case sec < 3600:
		return fmt.Sprintf("%dm%02ds", sec/60, sec%60)
	default:
		return fmt.Sprintf("%dh%02dm", sec/3600, (sec%3600)/60)
	}
}

// dashboardPage escapes every value it is given: html/template's contextual
// escaping is what keeps a pane's own output — which is the client's text, not
// this tool's — from becoming the page.
var dashboardPage = template.Must(template.New("dashboard").Parse(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="` + fmt.Sprint(dashboardRefresh) + `">
<title>supd sessions</title>
<style>
body{font:14px/1.4 system-ui,sans-serif;margin:0;padding:1.5rem;background:#f6f6f4;color:#1d1d1b}
h1{font-size:1.25rem;margin:0 0 .25rem}
p{margin:.25rem 0}
table{border-collapse:collapse;width:100%;margin:1rem 0;background:#fff}
th,td{text-align:left;padding:.4rem .6rem;border-bottom:1px solid #e2e2de;vertical-align:top}
th{font-weight:600;background:#efefeb;position:sticky;top:0}
td.dir,td.model{max-width:22rem;overflow-wrap:anywhere}
.badge{display:inline-block;padding:.1rem .5rem;border-radius:999px;font-size:.8rem;font-weight:600}
.badge.working{background:#fff0c2;color:#6b4b00}
.badge.idle{background:#d8f0d8;color:#215b21}
.badge.not-live{background:#e6e6e2;color:#555}
.badge.unknown{background:#ffe0dc;color:#7a1e14}
.error{background:#ffe0dc;color:#7a1e14;padding:.5rem .75rem;border-radius:.35rem}
details{background:#fff;border:1px solid #e2e2de;border-radius:.35rem;margin:.5rem 0;padding:.4rem .6rem}
summary{cursor:pointer;font-weight:600}
pre{margin:.5rem 0 0;padding:.5rem;background:#1d1d1b;color:#e8e8e2;overflow:auto;max-height:28rem;white-space:pre-wrap}
@media (max-width:700px){
  table,thead,tbody,tr,td,th{display:block}
  thead{display:none}
  table{background:transparent}
  tr{background:#fff;border:1px solid #e2e2de;border-radius:.35rem;margin:.75rem 0;padding:.5rem .6rem}
  td{border:0;padding:.2rem 0;display:grid;grid-template-columns:6rem 1fr;gap:.5rem;overflow-wrap:anywhere}
  td:empty{display:none}
  td::before{content:attr(data-label);font-weight:600;color:#555}
  td.dir,td.model{max-width:none}
  td[colspan]{display:block}
  td[colspan]::before{content:""}
  td .badge{justify-self:start}
}
</style>
</head>
<body>
<h1>supd sessions</h1>
<p>{{.Count}} session(s) · slots {{.SlotsLine}} · refreshed {{.Now}} · <a href="/">refresh now</a></p>
<p>Read-only: this page asks the daemon for <code>status</code> and <code>tail</code> and writes nothing.</p>
{{if .Err}}<p class="error">{{.Err}}</p>{{end}}
<table>
<thead><tr><th>name</th><th>dir</th><th>model</th><th>live</th><th>state</th><th>age</th><th>badge</th></tr></thead>
<tbody>
{{range .Rows}}<tr>
<td data-label="name">{{.Name}}</td>
<td class="dir" data-label="dir">{{.Dir}}</td>
<td class="model" data-label="model">{{.Model}}</td>
<td data-label="live">{{if .Live}}yes{{else}}no{{end}}</td>
<td data-label="state">{{.State}}</td>
<td data-label="age">{{.AgeText}}</td>
<td data-label="badge"><span class="badge {{.Badge}}">{{.Badge}}</span></td>
</tr>
{{else}}<tr><td colspan="7">no sessions</td></tr>
{{end}}
</tbody>
</table>
<h2>Panes</h2>
{{range .Rows}}<details id="{{.Anchor}}">
<summary>{{.Name}} — <span class="badge {{.Badge}}">{{.Badge}}</span></summary>
<pre>{{.Pane}}</pre>
</details>
{{end}}
</body>
</html>
`))

// dashboardHandler serves exactly one route and one method: every other path is
// 404 and every other method is 405, the same shape the daemon's read-only
// listener keeps.
func dashboardHandler(opts options) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		if r.Method != http.MethodGet {
			w.Header().Set("Allow", http.MethodGet)
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var body bytes.Buffer
		if err := dashboardPage.Execute(&body, buildDashboard(opts)); err != nil {
			http.Error(w, "cannot render the page: "+err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Write(body.Bytes())
	})
}

// runDashboard serves the page on a loopback address until it is interrupted.
// It probes the daemon once before it binds, so a caller without a daemon is
// told once instead of getting a page that could never answer.
func runDashboard(opts options, args []string) int {
	addr := dashboardListen
	for i := 0; i < len(args); i++ {
		switch {
		case args[i] == "--addr":
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "dashboard: --addr needs an address (127.0.0.1:8766)")
			}
			addr = args[i+1]
			i++
		case args[i] == "-h" || args[i] == "--help":
			fmt.Fprint(os.Stdout, dashboardUsage)
			return 0
		case strings.HasPrefix(args[i], "-"):
			return fail(2, "dashboard: unknown option: "+args[i])
		default:
			return fail(2, "dashboard: no NAME or TEXT argument (try --addr 127.0.0.1:8766)")
		}
	}
	if _, err := dashboardStatus(opts); err != nil {
		return fail(1, "dashboard: "+err.Error())
	}
	listener, err := net.Listen("tcp", addr)
	if err != nil {
		return fail(1, "dashboard: cannot listen on "+addr+": "+err.Error())
	}
	defer listener.Close()

	srv := &http.Server{
		Handler:           dashboardHandler(opts),
		ReadHeaderTimeout: 5 * time.Second,
	}
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-signals
		srv.Close()
	}()
	fmt.Fprintf(os.Stdout, "%s: dashboard http://%s/ (read-only, refresh %ds, Ctrl-C stops it)\n",
		prog, listener.Addr(), dashboardRefresh)
	if err := srv.Serve(listener); err != nil && err != http.ErrServerClosed {
		return fail(1, "dashboard: "+err.Error())
	}
	return 0
}

const dashboardUsage = `dashboard: a read-only browser view of this machine's sessions

usage:
  supd dashboard [--addr 127.0.0.1:8766]

The page lists every session with its directory, model, liveness, state, age
and a working / idle / not-live badge, and shows each live pane's text
collapsed. It reads the daemon's status and tail requests, refreshes every
2 seconds and writes nothing. It binds loopback unless --addr says otherwise.
`
