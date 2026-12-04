package main

import (
	"os"
	"strings"
	"testing"
)

// TestReadersKeepNoPollingTimers is the issue's build-failing check: the three
// readers that used to tick name no period, no sleep and no refresh tag. A
// regression that reintroduces one fails here before it reaches a phone.
func TestReadersKeepNoPollingTimers(t *testing.T) {
	banned := []string{
		"tailPoll",
		"waitPoll",
		"dashboardRefresh",
		"http-equiv",
		"time.Sleep",
		"time.Tick",
		"time.NewTicker",
	}
	for _, file := range []string{"client.go", "wait.go", "dashboard.go"} {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		for _, word := range banned {
			if strings.Contains(string(raw), word) {
				t.Errorf("%s carries %q; these readers are woken by events, not timers", file, word)
			}
		}
	}
}
