package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// storeVersion is the one format this daemon reads and writes. A store with no
// version line predates the field and is read as version 1; anything else is
// refused rather than guessed at (#672).
const storeVersion = 1

// session is one row of the store: what the daemon needs to answer for a name
// without shelling out for it. A session is a name, a working directory and a
// model (#600). The state is the last transition it recorded, not a pane read:
// the daemon classifies nothing (#552).
type session struct {
	Name   string
	Dir    string
	Tmux   string
	Model  string
	State  string
	At     int64
	Reason string
	// Adopted marks a session this daemon did not start: a tmux session that
	// was already running and was adopted (#643). The tool cannot resume one,
	// because it does not know how it was launched, so an adopted row whose
	// pane is gone is dropped instead of lingering as `stopped`.
	Adopted bool
	// Archived marks a row whose session is over (#647). The row is kept —
	// its directory, its model and its recording are what a replay and a
	// resume need — but it is not a session the machine is running, so the
	// lists leave it out unless they are asked for everything.
	Archived bool
	// Cast is the recording of the session's output, relative to the root.
	// The pane watcher is the only writer: it is already handed every byte
	// the pane draws, so the recording costs one file and no second pipe.
	Cast string
	// cancelled marks a `starting` row a `stop` reached before its launch
	// committed. It is in-memory only because a reservation is never saved:
	// a daemon that dies mid-launch rebuilds the session from tmux instead
	// (#670).
	cancelled bool
}

// store is the one list every caller reads. It is written atomically after
// the pane exists, so a reader never sees a session with no process behind it.
type store struct {
	path     string
	sessions map[string]*session
}

func loadStore(path string) (*store, error) {
	s := &store{path: path, sessions: map[string]*session{}}
	raw, err := os.ReadFile(path)
	if err != nil {
		// A missing store has recorded nothing yet; the journal and tmux are
		// what the next start reconciles and rebuilds from.
		return s, nil
	}
	version := 0
	var cur *session
	flush := func() {
		if cur != nil && cur.Name != "" {
			s.sessions[cur.Name] = cur
		}
		cur = nil
	}
	for _, line := range strings.Split(string(raw), "\n") {
		key, value, ok := strings.Cut(strings.TrimSuffix(line, "\r"), "=")
		if !ok {
			continue
		}
		if key == "version" {
			if !isNum(value) {
				return nil, fmt.Errorf("%s: unreadable store version %q; move the file aside to start fresh", path, value)
			}
			version = atoi(value)
			continue
		}
		if key == "session" {
			flush()
			cur = &session{Name: value}
			continue
		}
		if cur == nil {
			continue
		}
		switch key {
		case "dir":
			cur.Dir = value
		case "tmux":
			cur.Tmux = value
		case "model":
			cur.Model = value
		case "state":
			cur.State = value
		case "at":
			if isNum(value) {
				cur.At = atoi64(value)
			}
		case "reason":
			cur.Reason = value
		case "adopted":
			cur.Adopted = value == "yes"
		case "archived":
			cur.Archived = value == "yes"
		case "cast":
			cur.Cast = value
		}
	}
	flush()
	if version != 0 && version != storeVersion {
		return nil, fmt.Errorf("%s: unknown store version %d; this %s reads version %d, so move the file aside to start fresh",
			path, version, prog, storeVersion)
	}
	return s, nil
}

func (s *store) names() []string {
	names := make([]string, 0, len(s.sessions))
	for name := range s.sessions {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

func (s *store) get(name string) (*session, bool) {
	sess, ok := s.sessions[name]
	return sess, ok
}

func (s *store) put(sess *session) {
	s.sessions[sess.Name] = sess
}

func (s *store) drop(name string) bool {
	if _, ok := s.sessions[name]; !ok {
		return false
	}
	delete(s.sessions, name)
	return true
}

// save writes the whole store: a temp file beside it, renamed into place, so
// a reader sees the old list or the new one and never half of either.
func (s *store) save() error {
	var b strings.Builder
	b.WriteString("version=1\n")
	for _, name := range s.names() {
		sess := s.sessions[name]
		fmt.Fprintf(&b, "session=%s\n", sess.Name)
		if sess.Dir != "" {
			fmt.Fprintf(&b, "dir=%s\n", oneLine(sess.Dir))
		}
		fmt.Fprintf(&b, "tmux=%s\nmodel=%s\nstate=%s\nat=%d\nreason=%s\n",
			oneLine(sess.Tmux), oneLine(sess.Model), oneLine(sess.State),
			sess.At, oneLine(sess.Reason))
		if sess.Adopted {
			b.WriteString("adopted=yes\n")
		}
		if sess.Archived {
			b.WriteString("archived=yes\n")
		}
		if sess.Cast != "" {
			fmt.Fprintf(&b, "cast=%s\n", oneLine(sess.Cast))
		}
	}
	return writeAtomic(s.path, []byte(b.String()), 0o600)
}

// oneLine keeps a value from becoming a line of its own: a reason is a
// sentence and may carry the newline that would read as a key.
func oneLine(v string) string {
	return strings.ReplaceAll(strings.ReplaceAll(v, "\r", " "), "\n", " ")
}

// writeAtomic is write_atomically from the artifact: a temp file beside the
// target, mode 0600, renamed into place.
func writeAtomic(path string, data []byte, mode os.FileMode) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+".tmp.")
	if err != nil {
		return err
	}
	name := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		os.Remove(name)
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(name)
		return err
	}
	if err := os.Chmod(name, mode); err != nil {
		os.Remove(name)
		return err
	}
	return os.Rename(name, path)
}
