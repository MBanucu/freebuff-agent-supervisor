package main

import "sync"

// The daemon's pane feed (#622). #621 watches a pane from tmux's alerts and
// returns activity and silence events; #620 streams the journal on one
// connection. This file makes the daemon the one watcher, because tmux's alert
// hooks are session options: two processes arming them for one pane would
// overwrite each other, and the first stop would unhook the reader that is
// still there. So a reader asks the daemon for `watch`, and the daemon shares
// one watch per pane, fanning each alert out to every reader of that pane.
//
// The stream carries both kinds of event a reader needs: the journal's
// lifecycle frames (`O`, exactly #620's schema) and pane frames (`P`, one
// PaneEvent). `watch --session NAME` carries that pane's alerts; `watch`
// carries every live pane and every lifecycle event, which is what the
// dashboard renders. Nothing polls: a feed starts when a reader arrives, a
// lifecycle event is what starts or drops a feed, and a feed stops when its
// pane dies or its last reader leaves.

// paneReaderQueue bounds one reader's alerts. A pane event is a hint, never a
// record: a reader that stopped draining is not dropped (that rule belongs to
// the journal), its alerts are skipped, and the next alert asks it to read the
// pane again.
const paneReaderQueue = 64

// paneReader is one `watch` connection's share of the feed.
type paneReader struct {
	// only is the store name of the one session this reader asked for, or ""
	// for every live session.
	only string
	ch   chan PaneEvent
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

// paneStream owns the daemon's feeds. It holds no state on disk: a restarted
// daemon starts from no watch and a reader reconnects.
type paneStream struct {
	d       *daemon
	mu      sync.Mutex
	feeds   map[string]*paneFeed // store session name -> the watch
	readers map[*paneReader]struct{}
}

func newPaneStream(d *daemon) *paneStream {
	return &paneStream{
		d:       d,
		feeds:   make(map[string]*paneFeed),
		readers: make(map[*paneReader]struct{}),
	}
}

// attach registers a reader and hands it every feed it is already entitled to.
// Starting the missing feeds is sync's job, so the caller controls when tmux
// is asked.
func (s *paneStream) attach(only string) *paneReader {
	r := &paneReader{
		only: only,
		ch:   make(chan PaneEvent, paneReaderQueue),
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
func (s *paneStream) detach(r *paneReader) {
	var stops []func()
	s.mu.Lock()
	delete(s.readers, r)
	for name, feed := range s.feeds {
		delete(feed.readers, r)
		if len(feed.readers) == 0 {
			delete(s.feeds, name)
			stops = append(stops, feed.stop)
		}
	}
	s.mu.Unlock()
	for _, stop := range stops {
		stop()
	}
}

// sync makes the running watches match both what the readers want and what
// tmux has, from a live list the caller has just read. A feed starts for a
// live session a reader asked for and stops for one that died, lost its
// readers or changed its pane.
func (s *paneStream) sync(live map[string]string) {
	type startFeed struct{ name, tmux string }
	var starts []startFeed
	var stops []func()

	s.mu.Lock()
	for name, feed := range s.feeds {
		tmuxName, alive := live[name]
		if !alive || tmuxName != feed.tmuxName || len(feed.readers) == 0 {
			delete(s.feeds, name)
			stops = append(stops, feed.stop)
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

	for _, stop := range stops {
		stop()
	}
	for _, start := range starts {
		s.start(start.name, start.tmux)
	}
}

// ensure starts the feed for one named session without a live list: the
// `watch --session` path has already proved that pane exists.
func (s *paneStream) ensure(name, tmuxName string) {
	s.mu.Lock()
	_, have := s.feeds[name]
	s.mu.Unlock()
	if !have {
		s.start(name, tmuxName)
	}
}

// wantsLocked reports, with the lock held, whether any reader asked for this
// session.
func (s *paneStream) wantsLocked(name string) bool {
	for r := range s.readers {
		if r.only == "" || r.only == name {
			return true
		}
	}
	return false
}

func (s *paneStream) start(name, tmuxName string) {
	events, stop, err := startPaneWatch(s.d.opts.root, tmuxName)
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
	if _, exists := s.feeds[name]; exists {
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
			s.broadcast(name, feed, ev)
		}
		s.forget(name, feed)
	}()
}

// broadcast hands one alert to every reader of the feed without waiting. A
// full queue loses that alert and nothing else: the reader captures the pane
// on the next event, so the screen it is behind is refreshed anyway.
func (s *paneStream) broadcast(name string, feed *paneFeed, ev PaneEvent) {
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
