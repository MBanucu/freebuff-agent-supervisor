package main

import (
	"regexp"
	"testing"
)

// TestSuggestionsAreReadableCodenames pins the shape a suggested session name
// has (#653): the codename database's words in the adjective-animal order, one
// the database says out loud, and never one that already exists.
func TestSuggestionsAreReadableCodenames(t *testing.T) {
	if len(codenameAdjectives) < 20 || len(codenameAnimals) < 20 {
		t.Fatalf("the codename database is too thin to suggest from: %d adjectives, %d animals",
			len(codenameAdjectives), len(codenameAnimals))
	}
	shape := regexp.MustCompile(`^[a-z]+-[a-z]+$`)
	taken := map[string]bool{}
	for i := 0; i < 300; i++ {
		name := suggestName(func(candidate string) bool { return taken[candidate] })
		if !shape.MatchString(name) {
			t.Fatalf("suggestion %q is not an adjective-animal codename", name)
		}
		if taken[name] {
			t.Fatalf("suggestion %q was already taken", name)
		}
		taken[name] = true
	}
}

// TestSuggestionsNumberAPairWhenTheDatabaseIsBusy pins the fallback: a busy
// pool still answers with a numbered codename, and a phone that has taken every
// name answers with nothing instead of looping.
func TestSuggestionsNumberAPairWhenTheDatabaseIsBusy(t *testing.T) {
	numbered := regexp.MustCompile(`^[a-z]+-[a-z]+-\d+$`)
	taken := map[string]bool{}
	// Everything the plain pairs could be is taken; the suffix is not.
	for _, adjective := range codenameAdjectives {
		for _, animal := range codenameAnimals {
			taken[adjective+"-"+animal] = true
		}
	}
	name := suggestName(func(candidate string) bool { return taken[candidate] })
	if !numbered.MatchString(name) {
		t.Fatalf("a full pool suggested %q, want a numbered codename", name)
	}
	if got := suggestName(func(string) bool { return true }); got != "" {
		t.Fatalf("a phone with every name taken suggested %q, want no name", got)
	}
}
