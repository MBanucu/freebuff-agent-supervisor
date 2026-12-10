package main

// Suggesting a session name (#653). A session needs a name, but a caller
// starting one usually has nothing to say about it: `work`, `test`, `agent-2`.
// Those names are neither memorable nor scarce, and two sessions called `work`
// in two directories are two rows a reader has to disambiguate by path.
//
// A codename reads better and is easier to say out loud. The shape is the one
// every Ubuntu release has: an adjective and an animal, `noble-numbat`,
// `mantic-minotaur`. The words come from the codenames.txt database beside this
// file — Ubuntu's own released codenames, downloaded once and embedded — and
// the generator pairs them freshly, so a phone with fifty archived sessions
// still suggests names nobody has used.
//
// Every suggestion is checked against the names that already exist — the store's
// rows and the live panes — and the pool is a few thousand pairs, so a taken
// suggestion is a retry rather than a suffix. A database that runs out still
// answers: the pair is numbered instead.

import (
	_ "embed"
	"fmt"
	"math/rand/v2"
	"strings"
)

// codenameSource is the local codename database: one released codename per
// line, adjective and animal joined by a hyphen, with `#` for the comments that
// name where it came from.
//
//go:embed codenames.txt
var codenameSource string

// codenameAdjectives and codenameAnimals are the two halves of the database's
// codenames. Pairing halves rather than replaying whole lines is what keeps the
// suggestions going long after every released codename has been used once.
var codenameAdjectives, codenameAnimals = parseCodenames(codenameSource)

func parseCodenames(source string) (adjectives, animals []string) {
	seen := map[string]bool{}
	for _, line := range strings.Split(source, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		// A codename this database cannot say is skipped rather than coming
		// out as half a name in a session list.
		adjective, animal, ok := strings.Cut(line, "-")
		if !ok || !isCodenameWord(adjective) || !isCodenameWord(animal) {
			continue
		}
		if !seen["a:"+adjective] {
			seen["a:"+adjective] = true
			adjectives = append(adjectives, adjective)
		}
		if !seen["n:"+animal] {
			seen["n:"+animal] = true
			animals = append(animals, animal)
		}
	}
	return adjectives, animals
}

// isCodenameWord is what a name may be made of: lowercase ASCII letters, which
// is all a codename's halves are and all a session name has to escape from the
// shell.
func isCodenameWord(word string) bool {
	if word == "" {
		return false
	}
	for _, c := range word {
		if c < 'a' || c > 'z' {
			return false
		}
	}
	return true
}

// suggestName answers a free codename. `taken` is asked about a pair before it
// is offered, so the answer is a name nothing in the store and no live pane
// already uses; when the whole database is taken the pair is numbered, because
// a suggestion that collides is worse than a suggestion with a suffix. A phone
// that has taken every name gets "" rather than a loop that cannot end: a
// caller can then pass a name of its own.
func suggestName(taken func(string) bool) string {
	if len(codenameAdjectives) == 0 || len(codenameAnimals) == 0 {
		return ""
	}
	const tries = 64
	for i := 0; i < tries; i++ {
		name := codenameAdjectives[rand.IntN(len(codenameAdjectives))] + "-" +
			codenameAnimals[rand.IntN(len(codenameAnimals))]
		if !taken(name) {
			return name
		}
	}
	// A pool this full is not the usual case: number the last pairing instead
	// of looping until a free pair happens to come up.
	base := codenameAdjectives[rand.IntN(len(codenameAdjectives))] + "-" +
		codenameAnimals[rand.IntN(len(codenameAnimals))]
	const numbers = 1000
	for n := 2; n < numbers; n++ {
		name := fmt.Sprintf("%s-%d", base, n)
		if !taken(name) {
			return name
		}
	}
	return ""
}

// takenNamesLocked is every name a suggestion may not use: the store's rows,
// live or archived, and the panes tmux has. The live panes are the caller's one
// snapshot: a read takes it before the lock so one read costs one
// `tmux list-sessions` and never a second while holding the lock, and a launch
// takes it under the lock for its own slot check (#670).
func (d *daemon) takenNamesLocked(live map[string]bool) map[string]bool {
	taken := map[string]bool{}
	for name := range d.store.sessions {
		taken[name] = true
	}
	for name := range live {
		taken[name] = true
	}
	return taken
}

// suggestLocked is the name the daemon is offering. Holding one suggestion
// rather than generating per read keeps the page's prefilled box and the CLI's
// answer the same name, and keeps `status` from answering a different codename
// on every poll.
func (d *daemon) suggestLocked(live map[string]bool) string {
	taken := d.takenNamesLocked(live)
	if d.suggested != "" && !taken[d.suggested] {
		return d.suggested
	}
	d.suggested = suggestName(func(name string) bool { return taken[name] })
	return d.suggested
}

// takeSuggestionLocked is what a start with no name uses: the suggestion it was
// offering, if it can still have it, and a new one next time.
func (d *daemon) takeSuggestionLocked(live map[string]bool) string {
	name := d.suggestLocked(live)
	d.suggested = ""
	return name
}
