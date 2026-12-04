package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// session is one row of the store: what the daemon needs to answer for a name
// without shelling out for it. The state is the last transition it recorded,
// not a pane read: the daemon classifies nothing (#552).
type session struct {
	Name string
	// Kind is empty for the issue agent the daemon has always started, and
	// `plain` for a worktree-free interactive session (#590). An agent row
	// keeps its old shape: no kind line is written for it.
	Kind string
	// Dir is a plain session's working directory. It is empty for an agent,
	// whose Worktree is the directory it runs in.
	Dir      string
	Worktree string
	Tmux     string
	Brief    string
	Model    string
	State    string
	At       int64
	Reason   string
}

// store is the one list every caller reads. It is written atomically after
// the worktree and the tmux session exist, so a reader never sees a session
// with no worktree behind it.
type store struct {
	path     string
	sessions map[string]*session
}

func loadStore(path string) *store {
	s := &store{path: path, sessions: map[string]*session{}}
	raw, err := os.ReadFile(path)
	if err != nil {
		return s
	}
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
		if key == "session" {
			flush()
			cur = &session{Name: value}
			continue
		}
		if cur == nil {
			continue
		}
		switch key {
		case "kind":
			cur.Kind = value
		case "dir":
			cur.Dir = value
		case "worktree":
			cur.Worktree = value
		case "tmux":
			cur.Tmux = value
		case "brief":
			cur.Brief = value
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
		}
	}
	flush()
	return s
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
		// A plain session's two fields are written only when set, so an agent
		// row keeps the file shape it had before the second kind existed.
		if sess.Kind != "" {
			fmt.Fprintf(&b, "kind=%s\n", oneLine(sess.Kind))
		}
		if sess.Dir != "" {
			fmt.Fprintf(&b, "dir=%s\n", oneLine(sess.Dir))
		}
		fmt.Fprintf(&b, "worktree=%s\ntmux=%s\nbrief=%s\nmodel=%s\nstate=%s\nat=%d\nreason=%s\n",
			oneLine(sess.Worktree), oneLine(sess.Tmux), oneLine(sess.Brief),
			oneLine(sess.Model), oneLine(sess.State), sess.At, oneLine(sess.Reason))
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
