package main

import (
	"sync"

	"freebuff-agent-supervisor/go/internal/wire"
)

// The daemon's pane feed (#622). #621 watches a pane through tmux's pipe and
// returns activity and silence events (#629); #620 streams the journal on one
// connection. This file makes the daemon the one watcher, because pipe-pane
// opens one pipe per pane: two processes piping one pane would fight over it,
// and the first stop would close the reader that is still there. So a reader
// asks the daemon for `watch`, and the daemon shares one watch per pane,
// fanning each event out to every reader of that pane.
//
// The stream carries both kinds of event a reader needs: the journal's
// lifecycle frames (`O`, exactly #620's schema) and pane frames (`P`, one
// wire.PaneEvent). `watch --session NAME` carries that pane's events; `watch`
// carries every live pane and every lifecycle event, which is what the
// dashboard renders. Nothing polls: a feed starts when a reader arrives, a
// lifecycle event is what starts or drops a feed, and a feed stops when its
// pane dies or its last reader leaves.

// paneReaderQueue bounds one reader's events. A pane event is a hint, never a
// record: a reader that stopped draining is not dropped (that rule belongs to
// the journal), its events are skipped, and the next event asks it to read the
// pane again.
const paneReaderQueue = 64

// paneReader is one `watch` connection's share of the feed.
type paneReader struct {
	// only is the store name of the one session this reader asked for, or ""
	// for every live session.
	only string
	ch   chan wire.PaneEvent
	// dead is closed when the one pane this reader asked for is gone. A
	// reader of every pane has no dead channel to wait on: sessions come and
	// go, and the stream itself is not over.
	dead chan struct{}
	once sync.Once
}

func (r *paneReader) kill() {
	r.once.Do(func() { close(r.dead) })
}

// paneFeed is one running watch and the readers that share it.
type paneFeed struct {
	tmuxName string
	stop     func()
	readers  map[*paneReader]struct{}
}

// paneFeedStop is one feed that has left feeds and whose stop is still to
// run. It is kept in stopping until then, so closeAll can reach the same
// stopper.
type paneFeedStop struct {
	feed *paneFeed
	stop func()
}

// paneStream owns the daemon's feeds. It holds no state on disk: a restarted
// daemon starts from no watch and a reader reconnects. closed is set by the
// daemon's own stop, so an in-flight handler cannot open a pipe after the
// daemon has closed the ones it had.
type paneStream struct {
	d     *daemon
	mu    sync.Mutex
	feeds map[string]*paneFeed // store session name -> the watch
	// recorders are the sessions being recorded (#647). A recorder keeps its
	// pane's feed alive exactly as a reader does, because the recording needs
	// the pipe whether or not a browser is looking at the page.
	recorders map[string]recorderFunc
	readers   map[*paneReader]struct{}
	// stopping holds a feed detach has removed from feeds but whose stop is
	// still running, so closeAll can wait for that same stop.
	stopping map[*paneFeed]func()
	closed   bool
}

func newPaneStream(d *daemon) *paneStream {
	return &paneStream{
		d:         d,
		feeds:     make(map[string]*paneFeed),
		recorders: make(map[string]recorderFunc),
		readers:   make(map[*paneReader]struct{}),
		stopping:  make(map[*paneFeed]func()),
	}
}

// attach registers a reader and hands it every feed it is already entitled to.
// Starting the missing feeds is sync's job, so the caller controls when tmux
// is asked.
func (s *paneStream) attach(only string) *paneReader {
	r := &paneReader{
		only: only,
		ch:   make(chan wire.PaneEvent, paneReaderQueue),
		dead: make(chan struct{}),
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.readers[r] = struct{}{}
	for name, feed := range s.feeds {
		if only == "" || only == name {
			feed.readers[r] = struct{}{}
		}
	}
	return r
}

// detach forgets a reader and stops every feed nobody is reading any more.
// A feed leaves feeds before its stop runs, so it is kept in stopping for
// closeAll: both callers reach the same stopper, whose once makes the second
// call wait for the first, and the FIFO is removed before shutdown returns.
func (s *paneStream) detach(r *paneReader) {
	var stops []paneFeedStop
	s.mu.Lock()
	delete(s.readers, r)
	for name, feed := range s.feeds {
		delete(feed.readers, r)
		if len(feed.readers) == 0 && !s.recordingLocked(name) {
			delete(s.feeds, name)
			s.stopping[feed] = feed.stop
			stops = append(stops, paneFeedStop{feed: feed, stop: feed.stop})
		}
	}
	s.mu.Unlock()
	s.stopFeeds(stops)
}

// stopFeeds stops the feeds that have already left feeds and forgets the
// entries closeAll uses to wait for them.
func (s *paneStream) stopFeeds(stops []paneFeedStop) {
	for _, stop := range stops {
		stop.stop()
	}
	s.mu.Lock()
	for _, stop := range stops {
		delete(s.stopping, stop.feed)
	}
	s.mu.Unlock()
}

// sync makes the running watches match both what the readers want and what
// tmux has, from a live list the caller has just read. A feed starts for a
// live session a reader asked for and stops for one that died, lost its
// readers or changed its pane.
func (s *paneStream) sync(live map[string]string) {
	type startFeed struct{ name, tmux string }
	var starts []startFeed
	var stops []paneFeedStop

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	for name, feed := range s.feeds {
		tmuxName, alive := live[name]
		if !alive || tmuxName != feed.tmuxName || (len(feed.readers) == 0 && !s.recordingLocked(name)) {
			delete(s.feeds, name)
			s.stopping[feed] = feed.stop
			stops = append(stops, paneFeedStop{feed: feed, stop: feed.stop})
		}
	}
	for name, tmuxName := range live {
		if _, ok := s.feeds[name]; ok {
			continue
		}
		if s.wantsLocked(name) {
			starts = append(starts, startFeed{name: name, tmux: tmuxName})
		}
	}
	s.mu.Unlock()

	s.stopFeeds(stops)
	for _, start := range starts {
		s.start(start.name, start.tmux)
	}
}

// ensure starts the feed for one named session without a live list: the
// `watch --session` path has already proved that pane exists.
func (s *paneStream) ensure(name, tmuxName string) {
	s.mu.Lock()
	_, have := s.feeds[name]
	closed := s.closed
	s.mu.Unlock()
	if !have && !closed {
		s.start(name, tmuxName)
	}
}

// wantsLocked reports, with the lock held, whether any reader asked for this
// session.
func (s *paneStream) wantsLocked(name string) bool {
	if s.recordingLocked(name) {
		return true
	}
	for r := range s.readers {
		if r.only == "" || r.only == name {
			return true
		}
	}
	return false
}

// recordingLocked reports, with the lock held, whether this session is being
// recorded.
func (s *paneStream) recordingLocked(name string) bool {
	_, ok := s.recorders[name]
	return ok
}

// record starts recording a session's pane (#647). A feed that is already
// running was opened without a recorder — the pipe carries one command, so the
// watch is restarted with the recorder attached rather than a second one
// opened beside it.
func (s *paneStream) record(name, tmuxName string, rec recorderFunc) {
	s.mu.Lock()
	s.recorders[name] = rec
	_, running := s.feeds[name]
	closed := s.closed
	s.mu.Unlock()
	if closed {
		return
	}
	if running && setPaneRecorder(s.d.opts.root, tmuxName, rec) {
		// A reader already opened the pipe; the recorder joins it rather
		// than restarting a watch someone is mid-way through.
		return
	}
	if running {
		// The feed's watch is gone under it; opening a fresh one is what
		// puts a pipe back on the pane.
		s.stopFeed(name)
	}
	s.start(name, tmuxName)
}

// unrecord stops recording a session and leaves its pane watched while a
// reader still has it.
func (s *paneStream) unrecord(name string) {
	s.mu.Lock()
	delete(s.recorders, name)
	feed, running := s.feeds[name]
	wanted := s.wantsLocked(name)
	s.mu.Unlock()
	if running {
		// The reader, if one is left, keeps the pipe; it just stops
		// writing the cast.
		setPaneRecorder(s.d.opts.root, feed.tmuxName, nil)
		if !wanted {
			s.stopFeed(name)
		}
	}
}

// stopFeed stops and forgets one session's feed.
func (s *paneStream) stopFeed(name string) {
	s.mu.Lock()
	feed, ok := s.feeds[name]
	if !ok {
		s.mu.Unlock()
		return
	}
	delete(s.feeds, name)
	s.stopping[feed] = feed.stop
	s.mu.Unlock()
	s.stopFeeds([]paneFeedStop{{feed: feed, stop: feed.stop}})
}

func (s *paneStream) start(name, tmuxName string) {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	rec := s.recorders[name]
	s.mu.Unlock()
	events, stop, err := startPaneWatchWith(s.d.opts.root, tmuxName, rec)
	if err != nil {
		s.d.log("supd: pane watch name=%s: %v", name, err)
		// A reader waiting for exactly this pane has nothing left to wait
		// for: its stream ends now rather than hanging on a watch that never
		// started.
		s.killOnly(name)
		return
	}
	feed := &paneFeed{tmuxName: tmuxName, stop: stop, readers: make(map[*paneReader]struct{})}
	s.mu.Lock()
	if _, exists := s.feeds[name]; exists || s.closed {
		s.mu.Unlock()
		stop()
		return
	}
	s.feeds[name] = feed
	for r := range s.readers {
		if r.only == "" || r.only == name {
			feed.readers[r] = struct{}{}
		}
	}
	s.mu.Unlock()
	go func() {
		for ev := range events {
			// A settled screen is where a `cd` or a `/model` has finished
			// drawing, so that is when the row's directory and model are
			// reread (#645). Nothing reads a pane here between events.
			if ev.Kind == paneKindSilence {
				s.d.syncPane(tmuxName)
			}
			s.broadcast(name, feed, ev)
		}
		// The channel ends when the pipe does: the pane is gone, so the
		// recording ends with it and the row becomes an archive (#647).
		s.d.sessionEnded(name)
		s.forget(name, feed)
	}()
}

// broadcast hands one event to every reader of the feed without waiting. A
// full queue loses that event and nothing else: the reader captures the pane
// on the next event, so the screen it is behind is refreshed anyway.
func (s *paneStream) broadcast(name string, feed *paneFeed, ev wire.PaneEvent) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.feeds[name] != feed {
		return
	}
	for r := range feed.readers {
		select {
		case r.ch <- ev:
		default:
		}
	}
}

// forget drops a feed whose pane is gone and ends the one-pane readers waiting
// on it.
func (s *paneStream) forget(name string, feed *paneFeed) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.feeds[name] == feed {
		delete(s.feeds, name)
	}
	for r := range feed.readers {
		if r.only == name {
			r.kill()
		}
	}
}

func (s *paneStream) killOnly(name string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for r := range s.readers {
		if r.only == name {
			r.kill()
		}
	}
}

// closeAll is the daemon's own stop: no reader arrives any more, so every
// open pipe is closed and its FIFO removed. The handler that was serving the
// reader ends when its socket closes.
func (s *paneStream) closeAll() {
	var stops []func()
	s.mu.Lock()
	s.closed = true
	for name, feed := range s.feeds {
		delete(s.feeds, name)
		stops = append(stops, feed.stop)
	}
	// The daemon is exiting, not the session: the recordings are closed so
	// their last lines are on disk, but nothing is archived (#647) because
	// the panes are still there for the next daemon to find.
	for name := range s.recorders {
		s.d.closeCast(name)
		delete(s.recorders, name)
	}
	for _, stop := range s.stopping {
		stops = append(stops, stop)
	}
	s.mu.Unlock()
	for _, stop := range stops {
		stop()
	}
}

// liveSessions is the store's name for each live pane: one `tmux list-sessions`
// and the names the daemon records for them.
func (d *daemon) liveSessions() map[string]string {
	live := d.liveNames()
	out := make(map[string]string, len(live))
	d.mu.Lock()
	defer d.mu.Unlock()
	for name := range live {
		tmuxName := "fb-" + name
		if sess, ok := d.store.get(name); ok && sess.Tmux != "" {
			tmuxName = sess.Tmux
		}
		out[name] = tmuxName
	}
	return out
}
