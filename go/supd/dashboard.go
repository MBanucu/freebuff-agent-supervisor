package main

import (
	"bufio"
	"bytes"
	"crypto/subtle"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"freebuff-agent-supervisor/go/internal/wire"
	"html/template"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
)

// The dashboard is a client, not a route (#616, #622). It asks the daemon the
// same `status` and `tail` requests every other reader asks, and it asks once
// for one `watch` stream: the page is served immediately, then it is updated
// over Server-Sent Events, so no view costs a `status` request per tick and
// the page has no refresh tag at all.
//
// A lifecycle event updates the rows — the store's state, liveness and age —
// without reading a pane. A pane event is what captures that one pane, because
// a badge is a fact about a screen and only tmux can say the screen changed. A
// browser that disconnects closes the stream, the daemon drops that reader's
// share of the watch, and the daemon keeps serving everyone else.

// The dashboard listens on loopback by default: the page is reached from the
// machine that serves it. A listener beyond loopback — the laptop over adb, the
// USB tether, the LAN — is a decision a caller makes with --addr and
// --allow-remote, because it exposes the terminal and POST /session to every
// host that can reach the address (#674).
//
// It is HTTPS only (#715): the certificate is signed in this process, so there
// is no plaintext mode and no option that turns the encryption off.
const dashboardListen = "127.0.0.1:8766"

// dashboardAuthEnv is the environment variable a caller may put the
// dashboard's USER:PASS in instead of argv, where ps and the shell history
// would show it (#674).
const dashboardAuthEnv = "SUPD_DASHBOARD_AUTH"

// dashboardView is one render: the machine's slots and one row per session,
// each with the badge its pane last earned.
type dashboardView struct {
	Root string
	// DefaultDir is what the new-session form's dir box opens with: the
	// directory of the most recently started session, so a second start
	// lands where the last one ran (#592). It is the root until this daemon
	// has started a session.
	DefaultDir    string
	Count         int
	ArchivedCount int
	SlotsLine     string
	Now           string
	Err           string
	Rows          []dashboardRow
	// Archived is what the machine has finished with (#647): stopped
	// sessions, kept for their directory and their recording. It is its own
	// section because it is not a session anyone can attach to; the recorded
	// ones carry a cast a reader can play back.
	Archived []dashboardRow
	// Suggested is the codename the new-session form opens with (#653): a
	// start that names nothing takes exactly this one.
	Suggested string
	// Models is the account catalog the new-session form offers, with its
	// prices, as this dashboard last read it. Empty before the first read and
	// when no read has ever succeeded, in which case the form falls back to
	// the freeform box and ModelsErr says why (#671).
	Models       []dashboardModel
	ModelsErr    string
	DefaultModel string
}

// dashboardModel is one option in the new-session form. The option's value is
// the catalog key, the identity `models` lists (#673); Name is the display name
// the picker draws and Label is what the reader sees.
type dashboardModel struct {
	Key         string
	Name        string
	Label       string
	Recommended bool
}

// dashboardRow is a session row plus what the page adds: the badge, the age as
// a reader says it, and the pane's lines.
type dashboardRow struct {
	wire.Session
	Badge   string
	AgeText string
	Pane    string
	Anchor  string
}

// dashboardPane is what the last capture of one pane said. It is kept between
// events: a lifecycle event updates the row and leaves the badge and text the
// last pane event captured, so a status change never captures a pane.
type dashboardPane struct {
	Text  string
	Badge string
}

// dashboardUpdate is one Server-Sent Events frame: the summary line and the
// two fragments the page replaces. The fragments are HTML this process
// rendered and escaped, never markup a pane built, so the page can assign them
// to innerHTML.
type dashboardUpdate struct {
	// Archived is the archive section's markup, replaced with the rows: a
	// session that stops moves there without a reload (#647).
	Summary  string `json:"summary"`
	Rows     string `json:"rows"`
	Archived string `json:"archived"`
	Panes    string `json:"panes"`
	Now      string `json:"now"`
	// Models is the new-session form's model field, sent only by the frame
	// the catalog read ends (#671): every other frame leaves the field the
	// reader is typing in alone.
	Models string `json:"models,omitempty"`
}

func dashboardNow() string {
	return time.Now().UTC().Format("15:04:05") + " UTC"
}

// dashboardStatus is exactly the daemon's answer to `status --json`, read
// through the same request the CLI makes.
func dashboardStatus(opts options) (wire.Status, error) {
	result := request(opts, "status", []string{"--json"})
	if result.Code != 0 {
		if len(result.Err) > 0 {
			return wire.Status{}, fmt.Errorf("%s", result.Err[len(result.Err)-1])
		}
		return wire.Status{}, fmt.Errorf("status answered %d", result.Code)
	}
	var doc wire.Status
	if err := json.Unmarshal([]byte(strings.Join(result.Out, "\n")), &doc); err != nil {
		return wire.Status{}, fmt.Errorf("cannot read status: %v", err)
	}
	return doc, nil
}

// dashboardRows is the table without a capture: one status read, the same row
// fields the page prints, liveness and age. A live row's badge is filled in by
// the capture a pane event brings.
func dashboardRows(opts options) (dashboardView, error) {
	view := dashboardView{Root: opts.root, Now: dashboardNow()}
	doc, err := dashboardStatus(opts)
	if err != nil {
		return view, err
	}
	view.Count = doc.Count
	view.ArchivedCount = doc.ArchivedCount
	view.Suggested = doc.Suggested
	view.SlotsLine = dashboardSlots(doc.Slots)
	view.DefaultDir = defaultSessionDir(doc.Sessions, opts.root)
	sort.Slice(doc.Sessions, func(i, j int) bool {
		return doc.Sessions[i].Name < doc.Sessions[j].Name
	})
	for _, sess := range doc.Sessions {
		row := dashboardRow{
			Session: sess,
			AgeText: dashboardAge(sess.Age),
			Anchor:  "pane-" + sess.Name,
		}
		row.fillUncaptured()
		view.Rows = append(view.Rows, row)
	}
	sort.Slice(doc.Archived, func(i, j int) bool {
		return doc.Archived[i].Name < doc.Archived[j].Name
	})
	for _, sess := range doc.Archived {
		view.Archived = append(view.Archived, dashboardRow{
			Session: sess,
			AgeText: dashboardAge(sess.Age),
			Anchor:  "pane-" + sess.Name,
		})
	}
	return view, nil
}

// defaultSessionDir is the directory the new-session form opens with (#592).
// A status row carries an age, not a start time: a live row's age counts from
// the start or resume that created its pane, so the smallest age is the most
// recent start. Archived rows are not in this list because their age counts
// from the stop, which says when the session ended rather than when it began.
// The root is the answer for a machine that has not started a session.
func defaultSessionDir(rows []wire.Session, root string) string {
	dir, newest := root, int64(0)
	found := false
	for _, row := range rows {
		if row.Age == nil || row.Dir == "" {
			continue
		}
		if age := *row.Age; !found || age < newest {
			dir, newest, found = row.Dir, age, true
		}
	}
	return dir
}

// fillUncaptured is what a row says before its pane has been read: a session
// that is not live has no pane, and a live one's badge is unknown until a
// capture says otherwise. A failed capture stays unknown rather than blocking
// the render (#671).
func (row *dashboardRow) fillUncaptured() {
	if !row.Live {
		row.Badge = "not-live"
		row.Pane = "no pane: the session is not live"
		return
	}
	row.Badge = "unknown"
	row.Pane = "(the pane has not been captured yet)"
}

// dashboardFirstPaint is the page's own read (#671): one status snapshot and
// the catalog this dashboard already holds. It captures no pane and calls no
// account endpoint, so the table is written as soon as the daemon answers;
// the panes and the catalog arrive over the page's event stream afterwards.
func dashboardFirstPaint(opts options) dashboardView {
	view, err := dashboardRows(opts)
	models, modelsErr, fresh := dashboardCatalog.snapshot()
	view.Models, view.ModelsErr = models, modelsErr
	view.DefaultModel = dashboardDefault(models)
	if !fresh {
		// The account read runs beside the render, not inside it.
		dashboardCatalog.start()
	}
	if err != nil {
		view.Err = err.Error()
	}
	return view
}

// dashboardModels offers the account's picker rows in the new-session form,
// so a launch names a model instead of guessing at one. A catalog that cannot
// be read leaves the form's freeform box in place and says why.
func dashboardModels() ([]dashboardModel, string) {
	reports, err := collectModels()
	if err != nil {
		return nil, err.Error()
	}
	models := make([]dashboardModel, 0, len(reports))
	for _, report := range reports {
		label := report.Name
		switch {
		case report.Price != nil && *report.Price == 0:
			label += " — free"
		case report.Price != nil:
			label += fmt.Sprintf(" — %d Freebucks", *report.Price)
		case report.Free != nil && *report.Free:
			label += " — free (daily)"
		default:
			label += " — price unknown"
		}
		if report.Recommended {
			label += " · recommended"
		}
		models = append(models, dashboardModel{
			Key: report.Key, Name: report.Name, Label: label, Recommended: report.Recommended})
	}
	return models, ""
}

// dashboardDefault is the model a start without a choice would run, read from
// the catalog this page last saw: the row the account recommends, then the row
// the client's settings hold, then the constant. The form's empty option says
// what the daemon will pick.
func dashboardDefault(models []dashboardModel) string {
	for _, model := range models {
		if model.Recommended && model.Name != "" {
			return model.Name
		}
	}
	if key, ok := heldModelKey(); ok {
		for _, model := range models {
			if model.Key == key && model.Name != "" {
				return model.Name
			}
		}
	}
	return defaultModel
}

// dashboardCatalogTTL is how long a catalog read is served before the account
// is asked again. A stale catalog is served while a fresh one is read, and a
// failed read leaves the last known catalog in place (#671).
const dashboardCatalogTTL = 5 * time.Minute

// dashboardCatalog is the account catalog as this dashboard last read it,
// shared by every page and stream. It is what keeps the first paint free of
// account calls: a render only reads what this already holds.
var dashboardCatalog = &catalogCache{}

type catalogCache struct {
	mu      sync.Mutex
	models  []dashboardModel
	errText string
	readAt  time.Time
	// inflight is the account read a render started, if any. A second reader
	// joins it instead of asking the account twice.
	inflight chan struct{}
}

// snapshot is what a render may use: the last known catalog, why the account
// could not be read, and whether a read has finished recently enough to serve.
func (c *catalogCache) snapshot() (models []dashboardModel, errText string, fresh bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	fresh = !c.readAt.IsZero() && time.Since(c.readAt) < dashboardCatalogTTL
	return c.models, c.errText, fresh
}

// start reads the account in the background and reports the read's end on the
// returned channel. A read already in flight is joined, and a fresh catalog
// starts nothing.
func (c *catalogCache) start() (<-chan struct{}, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.inflight != nil {
		return c.inflight, true
	}
	if !c.readAt.IsZero() && time.Since(c.readAt) < dashboardCatalogTTL {
		return nil, false
	}
	done := make(chan struct{})
	c.inflight = done
	go func() {
		models, errText := dashboardModels()
		c.mu.Lock()
		if errText == "" {
			c.models, c.errText = models, ""
		} else {
			// A failed read keeps the catalog the account gave last; the
			// form still offers it and the note says it is stale.
			c.errText = errText
		}
		c.readAt = time.Now()
		c.inflight = nil
		c.mu.Unlock()
		close(done)
	}()
	return done, true
}

// dashboardCapture reads one pane and answers its badge and text.
func dashboardCapture(opts options, name string) (badge, text string) {
	result := request(opts, "tail", []string{name})
	if result.Code != 0 {
		text = "the pane could not be read"
		if len(result.Err) > 0 {
			text = result.Err[len(result.Err)-1]
		}
		return "unknown", text
	}
	text = strings.Join(result.Out, "\n")
	if text == "" {
		text = "(the pane is empty)"
	}
	return paneBadge(true, result.Out), text
}

// paneBadge is the whole badge rule and nothing else: a session whose pane is
// gone is not live, and a live pane reuses the markers `wait` already knows,
// in the same order — busy first, so a turn in flight is never read as idle.
func paneBadge(live bool, lines []string) string {
	if !live {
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

func dashboardSlots(slots wire.Slots) string {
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

// dashboardState is one SSE reader's memory: the rows it last read and the
// last capture of each pane. Nothing here is written down; closing the tab
// forgets it.
type dashboardState struct {
	opts  options
	view  dashboardView
	panes map[string]dashboardPane
}

func newDashboardState(opts options) *dashboardState {
	return &dashboardState{opts: opts, panes: make(map[string]dashboardPane)}
}

// seed is the state at connect time: the same one status read the page was
// served from, and no capture. The panes are filled in after the first frame,
// so a slow pane never delays the table (#671).
func (s *dashboardState) seed() {
	s.view = dashboardFirstPaint(s.opts)
	s.panes = make(map[string]dashboardPane)
}

// livePaneNames is the panes the first paint left uncaptured: one read each is
// what fills their badges in after the page is usable.
func livePaneNames(view dashboardView) []string {
	names := make([]string, 0, len(view.Rows))
	for _, row := range view.Rows {
		if row.Live {
			names = append(names, row.Name)
		}
	}
	return names
}

// observe rereads the rows. It is what a lifecycle event buys: the store's
// state, liveness and age, and no pane capture, because no pane said anything
// changed on screen.
func (s *dashboardState) observe() {
	view, err := dashboardRows(s.opts)
	if err != nil {
		view = s.view
		view.Err = err.Error()
	}
	s.view = view
	s.foldPanes()
}

// foldPanes puts the last capture back into the rows observe just read, and
// drops the captures of sessions the table no longer holds.
func (s *dashboardState) foldPanes() {
	kept := make(map[string]dashboardPane, len(s.panes))
	for i := range s.view.Rows {
		row := &s.view.Rows[i]
		if !row.Live {
			row.fillUncaptured()
			continue
		}
		pane, ok := s.panes[row.Name]
		if !ok {
			row.fillUncaptured()
			continue
		}
		kept[row.Name] = pane
		row.Badge = pane.Badge
		row.Pane = pane.Text
	}
	s.panes = kept
}

// observePane captures exactly the pane an alert named and folds the capture
// into its row. This is the only place the stream reads a pane.
func (s *dashboardState) observePane(tmuxName string) {
	name := strings.TrimPrefix(tmuxName, "fb-")
	if len(s.view.Rows) == 0 {
		s.observe()
	}
	badge, text := dashboardCapture(s.opts, name)
	s.panes[name] = dashboardPane{Text: text, Badge: badge}
	for i := range s.view.Rows {
		row := &s.view.Rows[i]
		if row.Name != name || !row.Live {
			continue
		}
		row.Badge = badge
		row.Pane = text
	}
}

// render is the frame this state would send now.
func (s *dashboardState) render() (dashboardUpdate, error) {
	return renderDashboardUpdate(s.view)
}

func renderDashboardUpdate(view dashboardView) (dashboardUpdate, error) {
	upd := dashboardUpdate{Now: view.Now}
	for _, part := range []struct {
		name   string
		target *string
	}{
		{"summary", &upd.Summary},
		{"rows", &upd.Rows},
		{"archived", &upd.Archived},
		{"panes", &upd.Panes},
	} {
		var body bytes.Buffer
		if err := dashboardTemplates.ExecuteTemplate(&body, part.name, view); err != nil {
			return dashboardUpdate{}, err
		}
		*part.target = body.String()
	}
	return upd, nil
}

// renderCatalogUpdate is the one frame that also carries the new-session
// form's model field, so a catalog that arrives after the first paint reaches
// the open page (#671).
func renderCatalogUpdate(view dashboardView) (dashboardUpdate, error) {
	upd, err := renderDashboardUpdate(view)
	if err != nil {
		return dashboardUpdate{}, err
	}
	var body bytes.Buffer
	if err := dashboardTemplates.ExecuteTemplate(&body, "modelfield", view); err != nil {
		return dashboardUpdate{}, err
	}
	upd.Models = body.String()
	return upd, nil
}

// dashboardFeed is what one SSE connection reads: the daemon's watch stream,
// the browser's own disconnect, and the two reads an update needs.
type dashboardFeed struct {
	Life <-chan wire.JournalEvent
	Pane <-chan wire.PaneEvent
	// Fill names the panes the first paint left uncaptured; one is read per
	// frame, so the badges appear without a pane event (#671).
	Fill <-chan string
	// Catalog is closed when the account read the page started is over. Its
	// one frame carries the new-session form's model field.
	Catalog <-chan struct{}
	Done    <-chan struct{}
	End     func() (string, int)
	Stop    <-chan struct{}
	Refresh func()
	Capture func(tmuxName string)
	Emit    func(dashboardUpdate) error
}

// pumpDashboard turns events into frames. A lifecycle event refreshes the
// rows, a pane event captures that one pane and folds it in, and nothing is
// emitted between events; each event is its own frame, so a reader sees them
// in the order the daemon had them. The panes and the catalog the first paint
// could not wait for arrive first, each as its own frame.
func pumpDashboard(state *dashboardState, feed dashboardFeed) error {
	emit := func(upd dashboardUpdate, err error) error {
		if err != nil {
			return err
		}
		return feed.Emit(upd)
	}
	for {
		select {
		case name, ok := <-feed.Fill:
			if !ok {
				feed.Fill = nil
				continue
			}
			feed.Capture(name)
			if err := emit(state.render()); err != nil {
				return err
			}
		case <-feed.Catalog:
			feed.Catalog = nil
			state.view.Models, state.view.ModelsErr, _ = dashboardCatalog.snapshot()
			if err := emit(renderCatalogUpdate(state.view)); err != nil {
				return err
			}
		case <-feed.Life:
			feed.Refresh()
			if err := emit(state.render()); err != nil {
				return err
			}
		case ev := <-feed.Pane:
			feed.Capture(ev.Session)
			if err := emit(state.render()); err != nil {
				return err
			}
		case <-feed.Done:
			sentence, _ := feed.End()
			if sentence == "" {
				return nil
			}
			return fmt.Errorf("%s", sentence)
		case <-feed.Stop:
			return nil
		}
	}
}

// dashboardTemplates is the page and the three fragments the SSE frames carry.
// html/template's contextual escaping is what keeps a pane's own output — the
// client's text, not this tool's — from becoming the page.
var dashboardTemplates = template.Must(template.New("dashboard").Parse(`{{define "summary"}}<p>{{.Count}} session(s) · {{.ArchivedCount}} archived · slots {{.SlotsLine}} · updated {{.Now}}</p>
{{if .Err}}<p class="error">{{.Err}}</p>{{end}}{{end}}
{{define "rows"}}{{range .Rows}}<tr>
<td data-label="name">{{.Name}}</td>
<td class="dir" data-label="dir">{{.Dir}}</td>
<td class="model" data-label="model">{{.Model}}</td>
<td data-label="live">{{if .Live}}yes{{else}}no{{end}}</td>
<td data-label="state">{{.State}}</td>
<td data-label="age">{{.AgeText}}</td>
<td data-label="badge"><span class="badge {{.Badge}}">{{.Badge}}</span></td>
<td data-label="term"><button type="button" class="termbtn" data-session="{{.Name}}">terminal</button></td>
<td data-label="replay">{{if .Cast}}<button type="button" class="castbtn" data-session="{{.Name}}" title="play the recording this session has made so far">replay</button>{{else}}no recording{{end}}</td>
</tr>
{{else}}<tr><td colspan="9">no sessions</td></tr>
{{end}}{{end}}
{{define "archived"}}{{range .Archived}}<tr>
<td data-label="name">{{.Name}}</td>
<td class="dir" data-label="dir">{{.Dir}}</td>
<td class="model" data-label="model">{{.Model}}</td>
<td data-label="stopped">{{.AgeText}} ago</td>
<td data-label="state">{{.State}}</td>
<td data-label="replay">{{if .Cast}}<button type="button" class="castbtn" data-session="{{.Name}}" title="play the recording this session left behind">replay</button>{{else}}no recording{{end}}</td>
</tr>
{{else}}<tr><td colspan="6">nothing archived yet</td></tr>
{{end}}{{end}}
{{define "panes"}}{{range .Rows}}<details id="{{.Anchor}}">
<summary>{{.Name}} — <span class="badge {{.Badge}}">{{.Badge}}</span></summary>
<pre>{{.Pane}}</pre>
</details>
{{end}}{{end}}
{{define "modelfield"}}<label>model {{if .Models}}<select name="modelKey">
<option value="">client default ({{.DefaultModel}})</option>
{{range .Models}}<option value="{{.Key}}">{{.Label}}</option>
{{end}}</select>{{else}}<input name="model" size="26" placeholder="{{.DefaultModel}}">{{end}}</label>
{{if .ModelsErr}}<p class="note">models unavailable ({{.ModelsErr}}){{if .Models}}; showing the catalog this dashboard read last{{else}}; type a name instead{{end}}.</p>{{else if not .Models}}<p class="note">the model catalog is still loading; type a name instead.</p>{{end}}{{end}}
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>supd sessions</title>
<link rel="stylesheet" href="/xterm.css">
<link rel="stylesheet" href="/asciinema-player.css">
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
#panes pre{margin:.5rem 0 0;padding:.5rem;background:#1d1d1b;color:#e8e8e2;overflow:auto;max-height:28rem;white-space:pre-wrap}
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
  #spawn label{width:100%}
  #spawn input,#spawn select{flex:1;min-width:0;max-width:100%}
}
#spawn{display:flex;align-items:center;gap:.75rem;flex-wrap:wrap;background:#fff;border:1px solid #e2e2de;border-radius:.35rem;padding:.5rem .6rem;margin:.5rem 0}
#spawn label{display:inline-flex;align-items:center;gap:.35rem;color:#444}
#modelfield{display:contents}
#spawn input{font:inherit;padding:.15rem .35rem;border:1px solid #c8c8c2;border-radius:.25rem}
#spawn button{font:inherit;padding:.15rem .6rem;border:1px solid #c8c8c2;border-radius:.25rem;background:#efefeb;cursor:pointer}
#spawnmsg.error{color:#7a1e14}
.prefs{display:flex;align-items:center;gap:.5rem;flex-wrap:wrap}
.prefs label{display:inline-flex;align-items:center;gap:.35rem;cursor:pointer;user-select:none}
.prefs .note{color:#666}
.prefs input{accent-color:#3b6ea5;margin:0}
.termbtn{font:inherit;font-size:.8rem;padding:.1rem .45rem;border:1px solid #c8c8c2;border-radius:.25rem;background:#fff;cursor:pointer}
.termbtn:hover{background:#efefeb}
#term{position:fixed;top:0;right:0;bottom:0;left:0;display:none;flex-direction:column;background:#101012;z-index:10}
#term.open{display:flex}
#termbar{display:flex;align-items:center;gap:.5rem;padding:.4rem .6rem;background:#1d1d1b;color:#e8e8e2;font:13px/1.4 system-ui,sans-serif;flex-wrap:wrap}
#termbar strong{white-space:nowrap}
#termbar .grow{flex:1}
#termbar button:disabled{opacity:.45;cursor:default}
#termbar button{font:inherit;background:#2e2e2b;color:#e8e8e2;border:1px solid #55554f;border-radius:.25rem;padding:.15rem .55rem;cursor:pointer}
#termstate{color:#a8a8a0;font-variant-numeric:tabular-nums}
#termbar label.opt{display:flex;align-items:center;gap:.3rem;color:#c8c8c0;cursor:pointer;user-select:none;white-space:nowrap}
#termbar input{accent-color:#8ab4f8;margin:0}
#screen{flex:1;min-height:0;padding:.2rem;overflow:auto}
#ap{display:none;flex:1;min-height:0;padding:.3rem;overflow:auto;box-sizing:border-box}
#ap>.ap-wrapper{height:100%}
#snapwrap{display:none;flex:1;min-height:0;flex-direction:column;background:#101012;color:#e8e8e2}
#snapwrap.open{display:flex}
#term.snapshot #screen,#term.snapshot #ap{display:none}
#snapbar{display:flex;align-items:center;gap:.5rem;padding:.4rem .6rem;background:#1d1d1b;color:#e8e8e2;font:13px/1.4 system-ui,sans-serif}
#snapbar .grow{flex:1}
#snapbar button{font:inherit;background:#2e2e2b;color:#e8e8e2;border:1px solid #55554f;border-radius:.25rem;padding:.15rem .55rem;cursor:pointer}
#snapout{flex:1;min-height:0;margin:0;padding:.6rem;overflow:auto;font:13px/1.35 ui-monospace,monospace;white-space:pre;tab-size:8;background:#1d1d1b;color:#e8e8e2}
#term[data-mode="asciinema"] #screen{display:none}
#term[data-mode="asciinema"] #ap{display:block}
#term[data-mode="asciinema"] #termprogress,#term[data-mode="asciinema"] #termpause{display:none}
#termbar select{font:inherit;background:#2e2e2b;color:#e8e8e2;border:1px solid #55554f;border-radius:.25rem;padding:.15rem .3rem}
#termprogress{width:12rem;height:.6rem;display:none;accent-color:#8ab4f8}
#termprogress.on{display:inline-block}
.castbtn{font:inherit;font-size:.8rem;padding:.1rem .45rem;border:1px solid #c8c8c2;border-radius:.25rem;background:#fff;cursor:pointer}
.castbtn:hover{background:#efefeb}
</style>
</head>
<body>
<h1>supd sessions</h1>
<div id="summary">{{template "summary" .}}</div>
<p>This page reads the daemon's <code>status</code> once, then the panes and the account catalog over its event stream, and it writes nothing without credentials (<code>--auth-file FILE</code> or <code>SUPD_DASHBOARD_AUTH</code>): starting a session and the terminal both need it. A row's directory and model follow the session itself — the pane's own working directory, and the model its status line shows — so a <code>cd</code> or a <code>/model</code> reaches this table without a reload. Every session is recorded while it runs, so a live row offers <code>replay</code> for what it has drawn so far — click it again to catch up — and a stopped one moves to the archive with its recording, where replay plays all of it in the terminal panel.</p>
<p class="prefs"><label><input type="checkbox" id="termignoretop"> <span>terminal: ignore size</span></label> <span class="note">leave a session at the size it already has, instead of re-wrapping it for everyone when the terminal opens.</span></p>
<h2>New session</h2>
<form id="spawn">
<label>name <input name="name" pattern="[A-Za-z0-9_-]+" size="14" value="{{.Suggested}}" placeholder="leave empty for a codename"></label>
<label>dir <input name="dir" required size="30" value="{{.DefaultDir}}"></label>
<span id="modelfield">{{template "modelfield" .}}</span>
<button type="submit">start</button>
</form>
<p id="spawnmsg" class="note"></p>
<table>
<thead><tr><th>name</th><th>dir</th><th>model</th><th>live</th><th>state</th><th>age</th><th>badge</th><th>term</th><th>replay</th></tr></thead>
<tbody id="rows">{{template "rows" .}}</tbody>
</table>
<h2>Archive</h2>
<p class="note">A session that stops moves here: its directory, its model and, when the recording has it, the terminal output it drew. It is not a session any more, so the table above holds only the ones that exist; replay plays the recording back in the terminal panel.</p>
<table>
<thead><tr><th>name</th><th>dir</th><th>model</th><th>stopped</th><th>state</th><th>replay</th></tr></thead>
<tbody id="archived">{{template "archived" .}}</tbody>
</table>
<h2>Panes</h2>
<div id="panes">{{template "panes" .}}</div>
<div id="term" data-mode="supd">
<div id="termbar"><strong id="termname">terminal</strong> <span id="termstate">closed</span><span class="grow"></span><label class="opt" title="leave the session at the size it already has; the browser then draws it at that size instead of re-wrapping it for everyone"><input type="checkbox" id="termignore"> ignore size</label><select id="termstrategy" title="which player replays a recording: this page's own, or the asciinema player, whose jump does not fast-forward"><option value="supd">supd player</option><option value="asciinema">asciinema</option></select><label class="opt" title="the second of the recording to snapshot; leave it empty for the end of the recording"><input type="number" id="termsnapat" min="0" step="0.1" placeholder="end" inputmode="decimal" style="width:5rem"> s</label><button type="button" id="termsnap" disabled title="show the screen the recording had at that second, as text">snapshot</button><progress id="termprogress" max="1" value="0" title="drag to seek within the recording"></progress><button type="button" id="termpause" disabled>pause</button><button type="button" id="termfull" title="the terminal alone on the display, as a video player does (Escape leaves it)">fullscreen</button><button type="button" id="termclose">close</button></div>
<div id="screen"></div>
<div id="ap"></div>
<div id="snapwrap">
<div id="snapbar"><strong>snapshot</strong> <span id="snapname"></span><span class="grow"></span><button type="button" id="snapsave">save .txt</button><button type="button" id="snapclose">back</button></div>
<pre id="snapout"></pre>
</div>
</div>
<script>
(function () {
  var summary = document.getElementById("summary");
  var rows = document.getElementById("rows");
  var panes = document.getElementById("panes");
  var archivedList = document.getElementById("archived");
  var modelField = document.getElementById("modelfield");
  var source = new EventSource("/events");
  // Events arrive at ~11 Hz while a turn runs (#630). Applying every one
  // replaces the panes under the reader's finger, so taps are lost. Apply the
  // first immediately, coalesce the rest to one per 400 ms, and pause while a
  // pointer is down so a tap is never applied to a replaced node.
  var pending = null;
  var timer = null;
  var last = 0;
  var pausedUntil = 0;
  panes.addEventListener("pointerdown", function () {
    pausedUntil = Date.now() + 1500;
  }, true);
  function apply(next) {
    summary.innerHTML = next.summary;
    rows.innerHTML = next.rows;
    // The catalog frame is the only one that carries the form's model field,
    // so a frame never wipes a name the reader is typing (#671).
    if (next.models && modelField) modelField.innerHTML = next.models;
    // Replacing the panes region makes the browser forget which details were
    // open (#627). The ids are stable, so remember them across the replace and
    // put them back: a pane the reader opened stays open, and one they closed
    // has no id to restore.
    var open = [];
    var shown = panes.querySelectorAll("details[open]");
    for (var i = 0; i < shown.length; i++) {
      open.push(shown[i].id);
    }
    if (archivedList) archivedList.innerHTML = next.archived;
    panes.innerHTML = next.panes;
    for (var j = 0; j < open.length; j++) {
      var pane = document.getElementById(open[j]);
      if (pane) pane.open = true;
    }
  }
  function flush() {
    timer = null;
    if (!pending) return;
    if (Date.now() < pausedUntil) {
      timer = setTimeout(flush, pausedUntil - Date.now());
      return;
    }
    var next = pending;
    pending = null;
    last = Date.now();
    apply(next);
  }
  source.addEventListener("update", function (message) {
    pending = JSON.parse(message.data);
    var now = Date.now();
    if (!timer && now - last >= 400) {
      flush();
      return;
    }
    if (!timer) timer = setTimeout(flush, Math.max(0, 400 - (now - last)));
  });
})();
(function () {
  // Starting a session from the page (#645). The dashboard has no rules of its
  // own: it sends the same start the CLI sends and shows what came back, so
  // the slot limit and the refusal sentence read exactly as they do in a shell.
  var form = document.getElementById("spawn");
  var msg = document.getElementById("spawnmsg");
  if (!form || !form.addEventListener) return;
  form.addEventListener("submit", function (ev) {
    ev.preventDefault();
    var fields = form.elements;
    // The catalog select posts a key; the freeform box, which stands in
    // when the account cannot be read, posts a name (#673).
    var body = {
      name: fields.name.value.trim(),
      dir: fields.dir.value.trim(),
      model: fields.model ? fields.model.value.trim() : "",
      modelKey: fields.modelKey ? fields.modelKey.value.trim() : ""
    };
    msg.className = "note";
    msg.textContent = "starting " + (body.name || "a codename") + "\u2026";
    fetch("/session", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body)
    }).then(function (response) {
      return response.json().then(function (answer) {
        return { status: response.status, answer: answer || {} };
      }).catch(function () {
        return { status: response.status, answer: {} };
      });
    }).then(function (result) {
      if (result.answer.ok) {
        msg.textContent = "started " + body.name;
        // The daemon hands back the next codename it is offering, so the
        // box is ready for a second session (#653).
        fields.name.value = result.answer.suggested || "";
        return;
      }
      msg.className = "note error";
      msg.textContent = result.answer.error ||
        (result.answer.err && result.answer.err.join(" ")) ||
        ("the daemon answered " + result.status);
    }).catch(function (err) {
      msg.className = "note error";
      msg.textContent = "the dashboard could not reach its daemon: " + err;
    });
  });
})();
(function () {
  // The terminal (#593): one WebSocket, one pty, one tmux attach. The panel
  // lives outside the regions an update replaces, so a live frame never tears
  // down a session the reader is typing into.
  var panel = document.getElementById("term");
  var screen = document.getElementById("screen");
  var label = document.getElementById("termname");
  var state = document.getElementById("termstate");
  var closeBtn = document.getElementById("termclose");
  var ignore = document.getElementById("termignore");
  var ignoreTop = document.getElementById("termignoretop");
  var fullBtn = document.getElementById("termfull");
  var term = null;
  var fit = null;
  // The live terminal's text size; a replay draws the recording's own grid and
  // scales the font to fit it, so the two modes are restored on the way in.
  var baseFontSize = 13;
  var sock = null;
  var current = null;
  var apHost = document.getElementById("ap");
  var strategySel = document.getElementById("termstrategy");
  var asmPlayer = null;
  var asmLoading = null;
  var replayName = null;
  // Snapshotting a recording (#695): the rows come from the daemon's own
  // /snapshot route, so the page shows the same screen the CLI and an MCP
  // tool read instead of keeping a second terminal of its own.
  var snapBtn = document.getElementById("termsnap");
  var snapAt = document.getElementById("termsnapat");
  var snapWrap = document.getElementById("snapwrap");
  var snapOut = document.getElementById("snapout");
  var snapName = document.getElementById("snapname");
  var snapSave = document.getElementById("snapsave");
  var snapClose = document.getElementById("snapclose");
  var snapText = "";
  var snapFile = "snapshot.txt";

  // The preference is remembered between visits. It is read through window
  // because the page script also runs under the test harness, which has no
  // storage and no window.
  function preference(key, value) {
    try {
      if (typeof window === "undefined" || !window.localStorage) return null;
      if (value === null) return window.localStorage.getItem(key);
      window.localStorage.setItem(key, value);
      return value;
    } catch (e) {
      return null;
    }
  }
  var keepSize = preference("supd.termIgnoreSize", null) === "1";
  if (ignore) ignore.checked = keepSize;
  if (ignoreTop) ignoreTop.checked = keepSize;

  // Replay has two players (#693): this page's own, which reads the cast and
  // feeds xterm.js, and the asciinema bundle, whose WASM virtual terminal
  // rebuilds the screen without painting the skipped part. The page's own is
  // the default, and the bundle's script is fetched only when a reader asks
  // for it.
  var replayStrategy = preference("supd.replayStrategy", null) === "asciinema" ? "asciinema" : "supd";
  if (strategySel) strategySel.value = replayStrategy;
  function setStrategy(value) {
    replayStrategy = value === "asciinema" ? "asciinema" : "supd";
    preference("supd.replayStrategy", replayStrategy);
    if (strategySel) strategySel.value = replayStrategy;
  }
  function setMode(mode) {
    if (!panel) return;
    if (panel.setAttribute) panel.setAttribute("data-mode", mode);
  }
  function disposeAsciinema() {
    if (asmPlayer) {
      try { asmPlayer.dispose(); } catch (e) {}
      asmPlayer = null;
    }
    if (apHost) apHost.textContent = "";
  }
  function loadAsciinema(done) {
    if (typeof AsciinemaPlayer !== "undefined") { done(null); return; }
    if (asmLoading) { asmLoading.push(done); return; }
    asmLoading = [done];
    var script = document.createElement("script");
    script.src = "/asciinema-player.js";
    script.onload = function () {
      var queue = asmLoading;
      asmLoading = null;
      for (var i = 0; queue && i < queue.length; i++) queue[i](null);
    };
    script.onerror = function () {
      var queue = asmLoading;
      asmLoading = null;
      for (var i = 0; queue && i < queue.length; i++) queue[i](new Error("the asciinema player did not load"));
    };
    document.head.appendChild(script);
  }

  function send(payload) {
    if (!sock || sock.readyState !== 1) return;
    sock.send(JSON.stringify(payload));
  }
  function size() {
    if (!term) return;
    // A replay draws at the recording's grid (#703): the panel's size changes
    // how large that grid is drawn, not how many cells it has.
    if (!sock) { if (player) sizeReplay(); return; }
    // With the window's own size kept (#636) the browser has nothing to say
    // about it, and the server ignores a resize anyway.
    if (sock.readyState !== 1 || ignore.checked) return;
    try { fit.fit(); } catch (e) { return; }
    send({ type: "resize", cols: term.cols, rows: term.rows });
  }
  function close() {
    if (typeof document !== "undefined" && document && fullscreenElement && fullscreenElement() === panel) {
      leaveFullscreen();
    }
    var old = sock;
    sock = null;
    if (old) { try { old.close(); } catch (e) {} }
    stopPlayback();
    if (term) term.options.fontSize = baseFontSize;
    disposeAsciinema();
    replayName = null;
    hideSnapshot();
    if (snapBtn) snapBtn.disabled = true;
    setMode("supd");
    panel.classList.remove("open");
    state.textContent = "closed";
  }
  // ensureTerm creates the one terminal both modes draw on: an attach writes
  // into it from a pty, a replay writes into it from a recording.
  function ensureTerm() {
    if (term) return;
    term = new Terminal({ fontSize: baseFontSize, cursorBlink: true, scrollback: 3000,
      fontFamily: "ui-monospace,monospace" });
    fit = new FitAddon.FitAddon();
    term.loadAddon(fit);
    term.open(screen);
    term.onData(function (data) { send({ type: "data", data: data }); });
  }
  function openPanel(name) {
    ensureTerm();
    label.textContent = name;
    panel.classList.add("open");
    try { fit.fit(); } catch (e) {}
    term.focus();
  }
  function open(name) {
    close();
    setMode("supd");
    openPanel(name);
    current = name;
    state.textContent = "connecting\u2026";
    var proto = "wss://";
    var query = "/term?session=" + encodeURIComponent(name);
    if (ignore.checked) query += "&size=keep";
    var ws = new WebSocket(proto + location.host + query);
    ws.binaryType = "arraybuffer";
    sock = ws;
    ws.onopen = function () { state.textContent = "connected"; size(); term.focus(); };
    ws.onmessage = function (ev) {
      if (typeof ev.data === "string") {
        var control = null;
        try { control = JSON.parse(ev.data); } catch (e) { control = null; }
        if (control && control.type === "size") {
          // A fixed size is the window's own (#636): draw at it rather than
          // at the browser's, so the session is not re-wrapped.
          if (control.fixed) { term.resize(control.cols, control.rows); }
          state.textContent = control.cols + "x" + control.rows + " connected";
          return;
        }
        term.write(ev.data);
        return;
      }
      term.write(new Uint8Array(ev.data));
    };
    ws.onclose = function () {
      if (sock !== ws) return;
      sock = null;
      state.textContent = "closed";
    };
  }
  // Replay (#647). A session's cast is asciinema's v3 format: one JSON line
  // per chunk with the interval since the previous one, so the page schedules
  // the chunks itself instead of streaming them from a pty. A cast recorded
  // before the upgrade is v2, whose times are absolute, and reads the same way
  // once its intervals are accumulated. Pause and seek are this object's
  // bookkeeping and nothing on the daemon's side.
  //
  // A live session replays the same way (#691): the cast is read as it stands
  // and the player stops at its last complete event, so the end of a live
  // replay is "recorded so far". Each click reads the file again — no-store,
  // and a fresh URL — so a reader catches up without attaching to the pane.
  // Replay stays read-only: it opens no socket, so no resize and no keys are
  // sent, and the store row is not written.
  var pauseBtn = document.getElementById("termpause");
  var progress = document.getElementById("termprogress");
  var player = null;

  function elapsed() {
    if (!player) return 0;
    if (player.playing) return (Date.now() - player.startedAt) / 1000;
    return player.at;
  }
  function drawProgress() {
    if (!player || !progress) return;
    var at = Math.min(elapsed(), player.total);
    if (progress.value !== undefined) {
      progress.value = player.total > 0 ? at / player.total : 0;
    }
    state.textContent = "replay " + at.toFixed(1) + "s / " + player.total.toFixed(1) + "s";
  }
  function step() {
    if (!player || !player.playing) return;
    if (player.index >= player.events.length) {
      player.playing = false;
      player.at = player.total;
      if (player.tick) { clearInterval(player.tick); player.tick = null; }
      if (pauseBtn) pauseBtn.textContent = "play";
      drawProgress();
      return;
    }
    var ev = player.events[player.index];
    var wait = ev.at * 1000 - (Date.now() - player.startedAt);
    if (wait > 0) { player.timer = setTimeout(step, wait); return; }
    applyReplayEvent(ev);
    player.index++;
    drawProgress();
    player.timer = setTimeout(step, 0);
  }
  // applyReplayEvent draws one parsed event: output goes to the terminal, and
  // a resize event moves it to the grid the recording had from then on (#699).
  function applyReplayEvent(ev) {
    if (!ev) return;
    if (ev.cols) {
      player.cols = ev.cols;
      player.rows = ev.rows;
      sizeReplay();
      return;
    }
    term.write(ev.data);
  }
  // sizeReplay draws the recording at its own grid (#703). The xterm is set to
  // the cast's columns and rows, and the font is scaled so that grid fills the
  // panel the way the asciinema player's fit:"both" does, instead of
  // re-wrapping the recording at the panel's width: a cast addresses cells, and
  // a wider or taller grid moves every line it placed with a cursor.
  function sizeReplay() {
    if (!term || !player || !player.cols || !player.rows) return;
    var cols = player.cols, rows = player.rows;
    if (term.cols !== cols || term.rows !== rows) term.resize(cols, rows);
    var grid = screen.querySelector ? screen.querySelector(".xterm-screen") : null;
    var css = window.getComputedStyle ? window.getComputedStyle(screen) : null;
    if (!grid || !grid.offsetWidth || !grid.offsetHeight || !css) return;
    var availW = screen.clientWidth - parseFloat(css.paddingLeft) - parseFloat(css.paddingRight);
    var availH = screen.clientHeight - parseFloat(css.paddingTop) - parseFloat(css.paddingBottom);
    if (!(availW > 0) || !(availH > 0)) return;
    var scale = Math.min(availW / grid.offsetWidth, availH / grid.offsetHeight);
    var size = Math.floor(term.options.fontSize * scale);
    if (!isFinite(size) || size < 4) size = 4;
    if (size !== term.options.fontSize) term.options.fontSize = size;
    // A font size alone does not lay the rows out again; this does.
    term.resize(cols, rows);
  }
  function seek(at) {
    if (!player) return;
    if (!isFinite(at) || at < 0) at = 0;
    if (at > player.total) at = player.total;
    player.at = at;
    term.reset();
    // Seeking draws the part before the second again, so it starts from the
    // grid the recording opened at, not the one a later resize left behind.
    player.cols = player.startCols;
    player.rows = player.startRows;
    sizeReplay();
    player.index = 0;
    while (player.index < player.events.length && player.events[player.index].at <= at) {
      applyReplayEvent(player.events[player.index]);
      player.index++;
    }
    if (player.playing) {
      player.startedAt = Date.now() - at * 1000;
      step();
    }
    drawProgress();
  }
  function play() {
    if (!player || !player.events.length) return;
    if (player.at >= player.total) seek(0);
    player.playing = true;
    if (pauseBtn) pauseBtn.textContent = "pause";
    player.startedAt = Date.now() - player.at * 1000;
    if (player.tick) clearInterval(player.tick);
    player.tick = setInterval(drawProgress, 200);
    step();
  }
  function pausePlayback() {
    if (!player || !player.playing) return;
    player.at = elapsed();
    player.playing = false;
    if (player.timer) { clearTimeout(player.timer); player.timer = null; }
    if (player.tick) { clearInterval(player.tick); player.tick = null; }
    if (pauseBtn) pauseBtn.textContent = "play";
    drawProgress();
  }
  function stopPlayback() {
    if (player) {
      if (player.timer) clearTimeout(player.timer);
      if (player.tick) clearInterval(player.tick);
    }
    player = null;
    if (pauseBtn) { pauseBtn.disabled = true; pauseBtn.textContent = "pause"; }
    if (progress) {
      progress.classList.remove("on");
      if (progress.value !== undefined) progress.value = 0;
    }
  }
  function parseCast(text) {
    var lines = String(text).split("\n");
    var events = [];
    var total = 0;
    var version = 3;
    var seen = false;
    var cols = 0, rows = 0;
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      if (!line || line.charAt(0) === "#") continue;
      var ev = null;
      try { ev = JSON.parse(line); } catch (e) { continue; }
      if (!seen && ev && typeof ev === "object" && typeof ev.version === "number") {
        version = ev.version;
        seen = true;
        // The header names the size the recording was made at: v3 keeps it
        // under "term", v2 at the top level (#699).
        if (ev.term && typeof ev.term === "object") {
          cols = Number(ev.term.cols) || 0;
          rows = Number(ev.term.rows) || 0;
        }
        cols = cols || Number(ev.width) || 0;
        rows = rows || Number(ev.height) || 0;
        continue;
      }
      seen = true;
      if (!ev || typeof ev !== "object" || ev.length < 3) continue;
      var t = Number(ev[0]);
      if (!isFinite(t) || t < 0) continue;
      // v3 counts from the previous event, v2 from the start, and an event
      // this page does not draw still takes its time.
      total = version >= 3 ? total + t : t;
      if (ev[1] === "o") {
        events.push({ at: total, data: String(ev[2]) });
      } else if (ev[1] === "r") {
        var size = String(ev[2]).split("x");
        var rc = Number(size[0]), rr = Number(size[1]);
        if (rc > 0 && rr > 0) events.push({ at: total, cols: rc, rows: rr });
      }
    }
    return { events: events, total: total, version: version, cols: cols, rows: rows };
  }
  function replayAsciinema(name) {
    disposeAsciinema();
    state.textContent = "loading\u2026";
    loadAsciinema(function (err) {
      if (err) { state.textContent = err.message; return; }
      if (replayName !== name) return;
      var url = "/cast?session=" + encodeURIComponent(name) + "&at=" + Date.now();
      try {
        asmPlayer = AsciinemaPlayer.create(url, apHost, { autoPlay: true, fit: "both" });
      } catch (e) {
        state.textContent = "asciinema could not play it: " + e;
        return;
      }
      state.textContent = "asciinema replay";
    });
  }
  function hideSnapshot() {
    if (snapWrap) snapWrap.classList.remove("open");
    if (panel) panel.classList.remove("snapshot");
  }
  function snapshot() {
    if (!replayName) return;
    var who = replayName;
    var raw = snapAt ? String(snapAt.value).trim() : "";
    var query = "/snapshot?session=" + encodeURIComponent(who) + "&at=" + Date.now();
    if (raw !== "") query += "&seconds=" + encodeURIComponent(raw);
    state.textContent = "snapshot\u2026";
    fetch(query, { cache: "no-store" }).then(function (res) {
      return res.text().then(function (text) {
        if (!res.ok) throw new Error(text || ("HTTP " + res.status));
        return text;
      });
    }).then(function (text) {
      if (replayName !== who) return;
      snapText = text;
      snapFile = who + "-snapshot" +
        (raw === "" ? "" : "-" + raw.replace(/[^0-9.]/g, "") + "s") + ".txt";
      if (snapName) snapName.textContent = who + (raw === "" ? " \u2014 end" : " \u2014 " + raw + "s");
      if (snapOut) snapOut.textContent = text;
      if (snapWrap) snapWrap.classList.add("open");
      if (panel) panel.classList.add("snapshot");
      state.textContent = "snapshot" + (raw === "" ? "" : " at " + raw + "s");
    }).catch(function (err) {
      state.textContent = String(err && err.message ? err.message : err);
    });
  }
  function saveSnapshot() {
    if (!snapText) return;
    var blob = new Blob([snapText], { type: "text/plain;charset=utf-8" });
    var url = URL.createObjectURL(blob);
    var link = document.createElement("a");
    link.href = url;
    link.download = snapFile;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    setTimeout(function () { URL.revokeObjectURL(url); }, 2000);
  }
  if (snapBtn && snapBtn.addEventListener) {
    snapBtn.addEventListener("click", snapshot);
  }
  if (snapSave && snapSave.addEventListener) {
    snapSave.addEventListener("click", saveSnapshot);
  }
  if (snapClose && snapClose.addEventListener) {
    snapClose.addEventListener("click", hideSnapshot);
  }
  function replay(name) {
    close();
    stopPlayback();
    replayName = name;
    if (snapBtn) snapBtn.disabled = false;
    openPanel(name + " \u2014 replay");
    if (replayStrategy === "asciinema") {
      setMode("asciinema");
      replayAsciinema(name);
      return;
    }
    setMode("supd");
    state.textContent = "loading\u2026";
    fetch("/cast?session=" + encodeURIComponent(name) + "&at=" + Date.now(),
      { cache: "no-store" }).then(function (res) {
      if (!res.ok) throw new Error("HTTP " + res.status);
      return res.text();
    }).then(function (text) {
      var cast = parseCast(text);
      player = { events: cast.events, total: cast.total, index: 0, at: 0,
        playing: false, startedAt: 0, timer: null, tick: null,
        cols: cast.cols, rows: cast.rows, startCols: cast.cols, startRows: cast.rows };
      sizeReplay();
      term.reset();
      if (progress) { progress.classList.add("on"); progress.value = 0; }
      if (pauseBtn) { pauseBtn.disabled = false; pauseBtn.textContent = "pause"; }
      if (!cast.events.length) {
        state.textContent = "the recording is empty";
        return;
      }
      play();
    }).catch(function (err) {
      state.textContent = "no recording (" + err + ")";
    });
  }
  if (pauseBtn && pauseBtn.addEventListener) {
    pauseBtn.addEventListener("click", function () {
      if (!player) return;
      if (player.playing) pausePlayback(); else play();
    });
  }
  if (progress && progress.addEventListener) {
    progress.addEventListener("click", function (ev) {
      if (!player) return;
      var rect = progress.getBoundingClientRect();
      if (!rect || !rect.width) return;
      seek(player.total * (ev.clientX - rect.left) / rect.width);
    });
  }
  if (strategySel && strategySel.addEventListener) {
    strategySel.addEventListener("change", function () {
      setStrategy(strategySel.value);
      var again = replayName;
      if (again && panel.classList.contains("open")) replay(again);
    });
  }
  // The page script is also run by the test harness without a browser, so the
  // listeners are only registered where there is something to register them on.
  if (document && document.addEventListener) {
    document.addEventListener("click", function (ev) {
      var target = ev.target;
      if (!target || !target.closest) return;
      var button = target.closest("button.termbtn");
      if (button) { open(button.getAttribute("data-session")); return; }
      var replayBtn = target.closest("button.castbtn");
      if (replayBtn) { replay(replayBtn.getAttribute("data-session")); return; }
      if (target === closeBtn) close();
    });
  }
  if (typeof window !== "undefined" && window.addEventListener) {
    window.addEventListener("resize", size);
    window.addEventListener("orientationchange", function () { setTimeout(size, 200); });
  }
  // The choice is offered before the terminal opens as well as inside it
  // (#638): attaching is what resizes the window, so a reader has to be able
  // to say no first. Both boxes are the same preference, and toggling either
  // while a terminal is open reconnects so the change takes effect at once.
  function setIgnore(on) {
    if (ignore) ignore.checked = on;
    if (ignoreTop) ignoreTop.checked = on;
    preference("supd.termIgnoreSize", on ? "1" : "0");
    if (current) open(current);
  }
  // Fullscreen puts the terminal alone on the display (#640). A phone's
  // address and navigation bars are a large share of a small screen, and the
  // panel can only cover the page, not the browser around it.
  function fullscreenElement() {
    return document.fullscreenElement || document.webkitFullscreenElement || null;
  }
  function enterFullscreen() {
    if (panel.requestFullscreen) {
      var done = panel.requestFullscreen();
      if (done && done.catch) done.catch(function () {});
      return;
    }
    if (panel.webkitRequestFullscreen) panel.webkitRequestFullscreen();
  }
  function leaveFullscreen() {
    if (document.exitFullscreen) {
      var done = document.exitFullscreen();
      if (done && done.catch) done.catch(function () {});
      return;
    }
    if (document.webkitExitFullscreen) document.webkitExitFullscreen();
  }
  function fullscreenChanged() {
    var on = fullscreenElement() === panel;
    if (fullBtn) fullBtn.textContent = on ? "exit full screen" : "fullscreen";
    // The viewport changed, so the terminal's geometry did too.
    setTimeout(size, 150);
  }
  if (fullBtn && fullBtn.addEventListener) {
    fullBtn.addEventListener("click", function () {
      if (fullscreenElement() === panel) leaveFullscreen();
      else enterFullscreen();
    });
  }
  if (document.addEventListener) {
    document.addEventListener("fullscreenchange", fullscreenChanged);
    document.addEventListener("webkitfullscreenchange", fullscreenChanged);
  }
  if (ignore && ignore.addEventListener) {
    ignore.addEventListener("change", function () { setIgnore(ignore.checked); });
  }
  if (ignoreTop && ignoreTop.addEventListener) {
    ignoreTop.addEventListener("change", function () { setIgnore(ignoreTop.checked); });
  }
})();
</script>
<!-- The terminal's library is only needed once a button is clicked, and it is
     loaded after the page's own script so the page reads top to bottom. -->
<script src="/xterm.js"></script>
<script src="/xterm-fit.js"></script>
</body>
</html>
`))

// dashboardHandler serves the page and its event stream: every other path is
// 404 and every other method is 405, the same shape the daemon's read-only
// listener keeps.
func dashboardHandler(opts options) http.Handler {
	inner := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/":
			if !allowGet(w, r) {
				return
			}
			serveDashboardPage(w, opts)
		case "/events":
			if !allowGet(w, r) {
				return
			}
			serveDashboardEvents(w, r, opts)
		case "/session":
			serveDashboardSpawn(w, r, opts)
		case "/term":
			serveDashboardTerminal(w, r, opts)
		case "/cast":
			serveDashboardCast(w, r, opts)
		case "/snapshot":
			serveDashboardSnapshot(w, r, opts)
		case "/xterm.js", "/xterm.css", "/xterm-fit.js", "/asciinema-player.js", "/asciinema-player.css":
			serveDashboardAsset(w, r, path.Base(r.URL.Path))
		default:
			http.NotFound(w, r)
		}
	})
	// The Host guard covers every route (#674): the page and its event stream
	// carry every pane's text, so a rebound name must not read them either.
	handler := dashboardHosted(opts.allowRemote, inner)
	if opts.auth == "" {
		return handler
	}
	return basicAuth(opts.auth, handler)
}

// dashboardForeignOrigin is the Origin half of the same-origin rule on the two
// routes that write (#674). A browser attaches cached Basic credentials to a
// cross-origin request on its own, so the Origin header is what says who
// asked, and a page cannot forge another page's Origin. An empty Origin is not
// a browser — curl and the CLI are not a page a reader was tricked into
// opening — and is allowed. The Host half is dashboardHosted's guard, which
// every route passes through. The answer is the reason to print, or empty when
// allowed.
func dashboardForeignOrigin(r *http.Request) string {
	origin := strings.TrimSpace(r.Header.Get("Origin"))
	if origin == "" {
		return ""
	}
	parsed, err := url.Parse(origin)
	if err != nil || parsed.Host == "" || !strings.EqualFold(parsed.Host, r.Host) {
		return "the request came from " + origin + ", not from this page at https://" + r.Host
	}
	return ""
}

// dashboardHosted is the Host half of the rule, on every route (#674): a
// request is served when its Host is a name this machine answers to, or when
// --allow-remote was given. In the second case the operator chose the tunnel
// or proxy's own name, and the Origin check on a write still has to agree with
// that Host; credentials gate every write either way. Without the flag, a
// rebound DNS name cannot read the page or the pane stream of a loopback
// dashboard.
func dashboardHosted(allowRemote bool, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if dashboardHostAllowed(r.Host, allowRemote) {
			next.ServeHTTP(w, r)
			return
		}
		refuseDashboardRequest(w, r, "this dashboard answers to "+
			strings.Join(dashboardNames(), ", ")+", not "+r.Host)
	})
}

func dashboardHostAllowed(host string, allowRemote bool) bool {
	return allowRemote || dashboardHostServed(host)
}

// dashboardHostServed reports whether a Host header names this machine: the
// port is dropped, then the name is matched against the same names the
// certificate covers.
func dashboardHostServed(host string) bool {
	name := host
	if h, _, err := net.SplitHostPort(host); err == nil {
		name = h
	}
	name = strings.Trim(name, "[]")
	if name == "" {
		return false
	}
	for _, served := range dashboardNames() {
		if strings.EqualFold(served, name) {
			return true
		}
	}
	return false
}

// refuseDashboardRequest answers 403 in the shape the route already uses:
// /session's refusals are JSON like its other answers (#674).
func refuseDashboardRequest(w http.ResponseWriter, r *http.Request, reason string) {
	if r.URL.Path == "/session" {
		writeDashboardJSON(w, http.StatusForbidden, map[string]any{
			"ok":    false,
			"error": "dashboard: " + reason,
		})
		return
	}
	http.Error(w, "dashboard: "+reason, http.StatusForbidden)
}

// basicAuth is what makes the terminal safe to offer (#591, #593). The page is
// read-only, but a terminal types into a live session, so the whole dashboard
// asks for a name and a password once credentials name them. A browser reuses
// the credentials for the WebSocket upgrade on the same origin, so the terminal
// is covered by the same check as the page.
func basicAuth(credentials string, next http.Handler) http.Handler {
	user, pass, _ := strings.Cut(credentials, ":")
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotUser, gotPass, ok := r.BasicAuth()
		if !ok ||
			subtle.ConstantTimeCompare([]byte(gotUser), []byte(user)) != 1 ||
			subtle.ConstantTimeCompare([]byte(gotPass), []byte(pass)) != 1 {
			w.Header().Set("WWW-Authenticate", `Basic realm="supd sessions", charset="UTF-8"`)
			http.Error(w, "authentication required", http.StatusUnauthorized)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// serveDashboardSpawn starts a session from the page (#645). It is the same
// `start` request the CLI makes, over the same socket, so the page inherits
// every rule the verb has — the slot limit, the launch gap, the refusal
// sentence — instead of keeping a second copy of them. Starting a session
// writes to the machine, so it is offered only with credentials, exactly like
// the terminal.
func serveDashboardSpawn(w http.ResponseWriter, r *http.Request, opts options) {
	if opts.auth == "" {
		writeDashboardJSON(w, http.StatusForbidden, map[string]any{
			"ok":    false,
			"error": "starting a session needs --auth-file FILE or " + dashboardAuthEnv,
		})
		return
	}
	if reason := dashboardForeignOrigin(r); reason != "" {
		refuseDashboardRequest(w, r, reason)
		return
	}
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", http.MethodPost)
		writeDashboardJSON(w, http.StatusMethodNotAllowed, map[string]any{
			"ok":    false,
			"error": "starting a session is a POST",
		})
		return
	}
	var body struct {
		Name     string `json:"name"`
		Dir      string `json:"dir"`
		Model    string `json:"model"`
		ModelKey string `json:"modelKey"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<10)).Decode(&body); err != nil {
		writeDashboardJSON(w, http.StatusBadRequest, map[string]any{
			"ok":    false,
			"error": "cannot read the request: " + err.Error(),
		})
		return
	}
	body.Name = strings.TrimSpace(body.Name)
	body.Dir = strings.TrimSpace(body.Dir)
	body.Model = strings.TrimSpace(body.Model)
	body.ModelKey = strings.TrimSpace(body.ModelKey)
	if !validName(body.Name) {
		writeDashboardJSON(w, http.StatusBadRequest, map[string]any{
			"ok":    false,
			"error": "a session name uses letters, digits, _ and -",
		})
		return
	}
	if body.Dir == "" || !isDir(body.Dir) {
		writeDashboardJSON(w, http.StatusBadRequest, map[string]any{
			"ok":    false,
			"error": "the directory does not exist: " + body.Dir,
		})
		return
	}
	// An empty box is not a name: the daemon suggests one (#653).
	args := []string{}
	if body.Name != "" {
		args = append(args, body.Name)
	}
	args = append(args, "--dir", body.Dir)
	if body.ModelKey != "" {
		args = append(args, "--model-key", body.ModelKey)
	}
	if body.Model != "" {
		args = append(args, "--model", body.Model)
	}
	result := request(opts, "start", args)
	answer := map[string]any{"ok": result.Code == 0, "code": result.Code, "out": result.Out, "err": result.Err}
	if result.Code == 0 {
		// A start that named nothing took the daemon's suggestion; the answer
		// carries the next one, so the form refills itself (#653).
		if doc, err := dashboardStatus(opts); err == nil {
			answer["suggested"] = doc.Suggested
		}
		writeDashboardJSON(w, http.StatusOK, answer)
		return
	}
	status := http.StatusConflict
	if result.Kind == wire.KindSlotLimit {
		status = http.StatusTooManyRequests
	}
	writeDashboardJSON(w, status, answer)
}

// serveDashboardCast serves an archived session's recording (#647), which the
// page plays in the terminal panel. The path comes from the store rather than
// from the request, and it is checked to be inside the recordings directory, so
// a name cannot read a file this daemon did not write.
func serveDashboardCast(w http.ResponseWriter, r *http.Request, opts options) {
	if !allowGet(w, r) {
		return
	}
	name := strings.TrimSpace(r.URL.Query().Get("session"))
	if name == "" {
		http.Error(w, "cast: ?session=NAME is required", http.StatusBadRequest)
		return
	}
	doc, err := dashboardStatus(opts)
	if err != nil {
		http.Error(w, "cast: "+err.Error(), http.StatusServiceUnavailable)
		return
	}
	cast := ""
	for _, list := range [][]wire.Session{doc.Sessions, doc.Archived} {
		for _, row := range list {
			if row.Name == name {
				cast = row.Cast
			}
		}
	}
	path, ok := castFile(opts.root, cast)
	if !ok {
		http.Error(w, "cast: "+name+" has no recording", http.StatusNotFound)
		return
	}
	data, err := os.ReadFile(path)
	if err != nil {
		http.Error(w, "cast: "+err.Error(), http.StatusNotFound)
		return
	}
	w.Header().Set("Content-Type", "application/x-asciicast; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Write(data)
}

// serveDashboardSnapshot renders one recording's screen at one second (#695).
// The page is a client here too: the rows come from the daemon's own
// `snapshot` verb, so the browser shows exactly what the CLI and an MCP tool
// read, and there is no second terminal implementation in JavaScript.
func serveDashboardSnapshot(w http.ResponseWriter, r *http.Request, opts options) {
	if !allowGet(w, r) {
		return
	}
	name := strings.TrimSpace(r.URL.Query().Get("session"))
	if name == "" {
		http.Error(w, "snapshot: ?session=NAME is required", http.StatusBadRequest)
		return
	}
	args := []string{}
	if seconds := strings.TrimSpace(r.URL.Query().Get("seconds")); seconds != "" {
		args = append(args, "--at", seconds)
	}
	args = append(args, name)
	result := request(opts, "snapshot", args)
	if result.Code != 0 {
		sentence := "snapshot: the daemon gave no answer"
		if len(result.Err) > 0 {
			sentence = result.Err[len(result.Err)-1]
		}
		status := http.StatusNotFound
		if result.Code == 2 {
			status = http.StatusBadRequest
		}
		http.Error(w, sentence, status)
		return
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	for _, line := range result.Out {
		fmt.Fprintln(w, line)
	}
}

// writeDashboardJSON answers the page's own requests. The body is this
// process's own map, so the page reads JSON, never markup.
func writeDashboardJSON(w http.ResponseWriter, status int, body map[string]any) {
	data, err := json.Marshal(body)
	if err != nil {
		http.Error(w, "cannot render the answer", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	w.Write(data)
}

// serveDashboardAsset serves one embedded browser asset. They are vendored with
// their checksums (assets/vendor.json) so the page works on a phone with no
// network and the build carries exactly the bytes that were reviewed.
func serveDashboardAsset(w http.ResponseWriter, r *http.Request, name string) {
	if !allowGet(w, r) {
		return
	}
	body, err := dashboardAssets.ReadFile("assets/" + name)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	switch path.Ext(name) {
	case ".css":
		w.Header().Set("Content-Type", "text/css; charset=utf-8")
	case ".js":
		w.Header().Set("Content-Type", "text/javascript; charset=utf-8")
	default:
		w.Header().Set("Content-Type", "application/octet-stream")
	}
	w.Header().Set("Cache-Control", "max-age=3600")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Write(body)
}

func allowGet(w http.ResponseWriter, r *http.Request) bool {
	if r.Method == http.MethodGet {
		return true
	}
	w.Header().Set("Allow", http.MethodGet)
	http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	return false
}

// serveDashboardPage renders the complete page from one status snapshot (#671).
// No pane is captured and no account endpoint is called before the HTML is
// written: a browser sees the sessions immediately, and the panes and the
// catalog arrive over the page's event stream.
func serveDashboardPage(w http.ResponseWriter, opts options) {
	var body bytes.Buffer
	if err := dashboardTemplates.ExecuteTemplate(&body, "dashboard", dashboardFirstPaint(opts)); err != nil {
		http.Error(w, "cannot render the page: "+err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	// The page is the whole product (#674): it is never framed by another
	// origin, and its own scripts, styles and same-origin requests are all it
	// may load. 'unsafe-inline' is for the one <style> and the one <script>
	// block the page carries, which html/template renders.
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Content-Security-Policy", dashboardCSP)
	w.Write(body.Bytes())
}

// serveDashboardEvents is the page's one subscription. The initial frame is
// the state at connect time — so a reload that arrives between the page read
// and this stream cannot miss a session — and after that a frame per event.
func serveDashboardEvents(w http.ResponseWriter, r *http.Request, opts options) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "this server cannot stream events", http.StatusInternalServerError)
		return
	}
	stream, err := openWatchStream(opts, "")
	if err != nil {
		http.Error(w, err.Error(), http.StatusServiceUnavailable)
		return
	}
	defer stream.Close()

	state := newDashboardState(opts)
	state.seed()
	// The first frame is the same one status read the page was served from,
	// with the catalog field so a page that painted before the account
	// answered gets the catalog even if it arrived in between (#671).
	first, err := renderCatalogUpdate(state.view)
	if err != nil {
		http.Error(w, "cannot render the page: "+err.Error(), http.StatusInternalServerError)
		return
	}
	// A read in flight, or one this stream starts, ends with a frame that
	// carries the form's field: a stale catalog is replaced and its note is
	// cleared, not left on screen (#671).
	catalogDone, catalogRead := dashboardCatalog.start()
	if !catalogRead {
		catalogDone = nil
	}

	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(http.StatusOK)
	emit := func(upd dashboardUpdate) error {
		body, err := json.Marshal(upd)
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintf(w, "event: update\ndata: %s\n\n", body); err != nil {
			return err
		}
		flusher.Flush()
		return nil
	}
	if err := emit(first); err != nil {
		return
	}

	// The first paint left every live pane uncaptured; one read each fills
	// them in, in the order the table lists them, without a pane event and
	// without holding the table back.
	panes := livePaneNames(state.view)
	fill := make(chan string, len(panes))
	for _, name := range panes {
		fill <- name
	}
	close(fill)

	feed := dashboardFeed{
		Life:    stream.Events(),
		Pane:    stream.Panes(),
		Fill:    fill,
		Catalog: catalogDone,
		Done:    stream.Done(),
		End:     stream.End,
		Stop:    r.Context().Done(),
		Refresh: state.observe,
		Capture: state.observePane,
		Emit:    emit,
	}
	if err := pumpDashboard(state, feed); err != nil && r.Context().Err() == nil {
		body, _ := json.Marshal(err.Error())
		fmt.Fprintf(w, "event: error\ndata: %s\n\n", body)
		flusher.Flush()
	}
}

// dashboardCSP is the page's whole allowance. It names no host: everything the
// page loads is served by this process, and the WebSocket and event stream are
// the same origin. frame-ancestors repeats X-Frame-Options for a browser that
// reads only one of them. 'wasm-unsafe-eval' is there for the vendored
// asciinema player alone: its terminal is a WebAssembly module, and without the
// keyword the browser refuses to compile it, so that replay stays blank. The
// keyword permits wasm compilation and nothing else, so eval and new Function
// remain blocked.
const dashboardCSP = "default-src 'none'; script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; " +
	"style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'; " +
	"connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"

// dashboardFlags is the dashboard verb's own arguments, before they are
// resolved into a listener and credentials (#674).
type dashboardFlags struct {
	addr        string
	authFile    string
	auth        string
	allowRemote bool
}

// dashboardLoopbackAddr reports whether an --addr keeps the listener on this
// machine. An empty host (:8766) and the unspecified addresses listen on every
// interface; a name that is not localhost is not known to be loopback either.
func dashboardLoopbackAddr(addr string) bool {
	host, _, err := net.SplitHostPort(addr)
	if err != nil || host == "" {
		return false
	}
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	return ip != nil && ip.IsLoopback()
}

// dashboardCredentials resolves the dashboard's USER:PASS in the order the
// usage documents: --auth-file first, then SUPD_DASHBOARD_AUTH, then the --auth
// that is kept only so an existing launcher keeps working. It returns the
// warning to print when the password came from argv (#674).
func dashboardCredentials(flags dashboardFlags) (credentials, warning string, err error) {
	switch {
	case flags.authFile != "":
		contents, err := os.ReadFile(flags.authFile)
		if err != nil {
			return "", "", fmt.Errorf("cannot read --auth-file: %v", err)
		}
		credentials, err := parseDashboardCredentials(strings.TrimSpace(string(contents)))
		if err != nil {
			return "", "", fmt.Errorf("--auth-file %s: %v", flags.authFile, err)
		}
		return credentials, "", nil
	case strings.TrimSpace(os.Getenv(dashboardAuthEnv)) != "":
		credentials, err := parseDashboardCredentials(strings.TrimSpace(os.Getenv(dashboardAuthEnv)))
		if err != nil {
			return "", "", fmt.Errorf("%s: %v", dashboardAuthEnv, err)
		}
		return credentials, "", nil
	case flags.auth != "":
		credentials, err := parseDashboardCredentials(flags.auth)
		if err != nil {
			return "", "", fmt.Errorf("--auth %v", err)
		}
		return credentials, "--auth puts the password in argv, where ps and the shell history show it; use --auth-file FILE or " + dashboardAuthEnv, nil
	}
	return "", "", nil
}

func parseDashboardCredentials(value string) (string, error) {
	user, pass, ok := strings.Cut(value, ":")
	if !ok || user == "" || pass == "" {
		return "", fmt.Errorf("wants USER:PASS, both parts non-empty")
	}
	return value, nil
}

// runDashboard serves the page on the address it is given until it is interrupted.
// It probes the daemon once before it binds, so a caller without a daemon is
// told once instead of getting a page that could never answer.
func runDashboard(opts options, args []string) int {
	flags := dashboardFlags{addr: dashboardListen}
	for i := 0; i < len(args); i++ {
		switch {
		case args[i] == "--addr":
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "dashboard: --addr needs an address (127.0.0.1:8766)")
			}
			flags.addr = args[i+1]
			i++
		case args[i] == "--auth-file":
			if i+1 >= len(args) || args[i+1] == "" {
				return fail(2, "dashboard: --auth-file needs a FILE holding USER:PASS")
			}
			flags.authFile = args[i+1]
			i++
		case args[i] == "--allow-remote":
			flags.allowRemote = true
		case args[i] == "--auth":
			if i+1 >= len(args) {
				return fail(2, "dashboard: --auth needs USER:PASS; without it the terminal is off")
			}
			flags.auth = args[i+1]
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
	if !flags.allowRemote && !dashboardLoopbackAddr(flags.addr) {
		return fail(2, "dashboard: --addr "+flags.addr+" listens beyond this machine: the page, every pane's text, the terminal and POST /session are then reachable by anyone who can reach that address, over the self-signed certificate this process signs. Pass --allow-remote to accept that exposure, and put the dashboard behind a TLS-terminating tunnel or reverse proxy; 127.0.0.1:8766 keeps it on this machine")
	}
	credentials, warning, err := dashboardCredentials(flags)
	if err != nil {
		return fail(2, "dashboard: "+err.Error())
	}
	if warning != "" {
		fmt.Fprintf(os.Stderr, "%s: warning: %s\n", prog, warning)
	}
	opts.auth = credentials
	opts.allowRemote = flags.allowRemote
	if _, err := dashboardStatus(opts); err != nil {
		return fail(1, "dashboard: "+err.Error())
	}
	cert, created, err := dashboardCertificate(opts.root)
	if err != nil {
		return fail(1, "dashboard: "+err.Error())
	}
	if created {
		fmt.Fprintf(os.Stdout, "%s: signed a self-signed certificate %s (%s, for localhost and this machine's addresses)\n",
			prog, filepath.Join(opts.root, dashboardCertFile), dashboardKeyFile)
	}

	listener, err := net.Listen("tcp", flags.addr)
	if err != nil {
		return fail(1, "dashboard: cannot listen on "+flags.addr+": "+err.Error())
	}
	defer listener.Close()

	srv := &http.Server{
		Handler:           dashboardHandler(opts),
		TLSConfig:         &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadHeaderTimeout: 5 * time.Second,
	}
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-signals
		srv.Close()
	}()
	terminal := "terminal off (no credentials)"
	if opts.auth != "" {
		terminal = "terminal on, behind USER:PASS"
	}
	fmt.Fprintf(os.Stdout, "%s: dashboard https://%s/ (live over Server-Sent Events, %s, Ctrl-C stops it)\n",
		prog, listener.Addr(), terminal)
	if flags.allowRemote && !dashboardLoopbackAddr(flags.addr) {
		fmt.Fprintf(os.Stdout, "%s: --allow-remote: this page answers beyond loopback; a TLS-terminating tunnel or reverse proxy is expected in front of it\n", prog)
	}
	// ServeTLS takes the pair from TLSConfig when both file names are empty.
	// The listener answers a plaintext request with a redirect instead of
	// handing it here (#717), so nothing is ever served without TLS.
	err = srv.ServeTLS(dashboardTLSListener{Listener: listener}, "", "")
	if err != nil && err != http.ErrServerClosed {
		return fail(1, "dashboard: "+err.Error())
	}
	return 0
}

// dashboardTLSRecord is the first byte of a TLS handshake record: a client that
// means to encrypt its request sends it, and nothing else does.
const dashboardTLSRecord = 0x16

// dashboardReadWait bounds how long a connection may stay silent, or a
// plaintext request may take, so a scanner that opens the port and says
// nothing neither holds the accept loop nor keeps a descriptor.
const dashboardReadWait = 5 * time.Second

// dashboardTLSListener is one port with two answers (#717). A TLS handshake
// goes to the page as it always did. Anything else is plain HTTP, and the
// listener answers it itself with a redirect to the same URL over https, so an
// old http:// link lands on the encrypted page instead of Go's "client sent an
// HTTP request to an HTTPS server".
type dashboardTLSListener struct {
	net.Listener
}

func (l dashboardTLSListener) Accept() (net.Conn, error) {
	for {
		conn, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		reader := bufio.NewReader(conn)
		conn.SetReadDeadline(time.Now().Add(dashboardReadWait))
		first, err := reader.Peek(1)
		if err != nil || first[0] != dashboardTLSRecord {
			// The redirect answers a request, so it runs beside the accept
			// loop: one slow plaintext client must not hold the page.
			go redirectPlainDashboardRequest(conn, reader)
			continue
		}
		conn.SetReadDeadline(time.Time{})
		return &bufferedConn{Conn: conn, reader: reader}, nil
	}
}

// bufferedConn is a connection whose first byte Accept read to tell a handshake
// from a plaintext request.
type bufferedConn struct {
	net.Conn
	reader *bufio.Reader
}

func (c *bufferedConn) Read(p []byte) (int, error) {
	return c.reader.Read(p)
}

// redirectPlainDashboardRequest answers the one plaintext request on the port
// with a 308 to the same URL over https and closes the connection. It reads the
// request only to learn the host and the path: nothing is served, and no body
// is read.
func redirectPlainDashboardRequest(conn net.Conn, reader *bufio.Reader) {
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(dashboardReadWait))
	req, err := http.ReadRequest(reader)
	if err != nil {
		return
	}
	if !plainDashboardHost(req.Host) {
		return
	}
	target := "https://" + req.Host + req.URL.RequestURI()
	body := "redirecting to " + target + "\n"
	conn.SetWriteDeadline(time.Now().Add(dashboardReadWait))
	fmt.Fprintf(conn, "HTTP/1.1 308 Permanent Redirect\r\n"+
		"Location: %s\r\n"+
		"Content-Type: text/plain; charset=utf-8\r\n"+
		"Content-Length: %d\r\n"+
		"Connection: close\r\n\r\n%s", target, len(body), body)
}

// plainDashboardHost reports whether the Host header can be echoed in a
// Location. A redirect is a header write, so an arbitrary value would let a
// caller put their own bytes there.
func plainDashboardHost(host string) bool {
	if host == "" || len(host) > 255 {
		return false
	}
	for _, r := range host {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == '.', r == '-', r == ':', r == '[', r == ']':
		default:
			return false
		}
	}
	return true
}

const dashboardUsage = `dashboard: a browser view of this machine's sessions

usage:
  supd dashboard [--addr 127.0.0.1:8766] [--auth-file FILE] [--allow-remote]

The page lists every session with its directory, model, liveness, state, age
and a working / idle / not-live badge, and shows each live pane's text
collapsed. It renders from one status read, then subscribes once: the live
panes are read after the table appears, lifecycle events update the rows and a
pane event captures that one pane, and the page is updated over Server-Sent
Events, so there is no refresh timer on the page or in the daemon. The account
catalog for the new-session form is read in the background and cached, so a
slow or offline account never delays the page (#671).

Below the table is the archive: sessions that stopped, with the time they
stopped and a replay button for the recording each one left. A session is
recorded while it runs (see .supd-casts), so replay is the only way to see
what a stopped pane showed; it plays in the same panel, with pause and a
seekable progress bar.

The page is served over HTTPS with a certificate signed in this process:
.supd-tls.crt and .supd-tls.key are written to the root the first time and
reused afterwards, renewed when they expire or stop naming an address this
machine has. Nothing is served in plaintext: a request that arrives without
TLS is answered with a redirect to the same URL over https (#717). The
certificate is self-signed, so a browser asks once, and installing the .crt as
a user certificate is what removes the prompt. A name from a real chain still
belongs to a proxy in front.

The listener is on 127.0.0.1:8766 unless --addr says otherwise. An --addr
beyond loopback is refused unless --allow-remote is given, because it puts the
page, every pane's text, the terminal and POST /session within reach of every
host on that network. Without the flag every route refuses a Host that is not
a name this machine answers to, so a rebound name cannot read the page or the
pane stream. With the flag, a tunnel or reverse proxy may pass its own Host;
the terminal and POST /session then require the request's Origin to name that
same Host, so another page still cannot drive them with cached credentials.

Credentials come from --auth-file FILE (one USER:PASS line, read before the
listener binds) or from SUPD_DASHBOARD_AUTH in the environment, so the
password is never in argv. --auth USER:PASS is kept for an existing launcher
and warns on stderr. Any of the three puts the whole page behind the
credentials and turns on the terminal: each row gets a button that attaches
to that session's tmux window through a pty this process owns, rendered in
the browser by the xterm.js build in the binary. Without credentials the page
is read-only and the terminal answers 403.
`
