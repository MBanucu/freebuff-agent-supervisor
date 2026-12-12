package main

import (
	"sync"
	"testing"
)

// TestConcurrentSendsPasteTwoIntactMessages is the per-pane serialisation
// (#746). Two forced deliveries to one pane start together, and each has to
// reach the fake tmux as one whole paste. Every paste shares the buffer name
// `supd-fb-phone`, so without the pane lock one load-buffer lands between the
// other's load and paste and the pane receives the same text twice.
func TestConcurrentSendsPasteTwoIntactMessages(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	openSession(t, sb, "phone")

	messages := []string{"first concurrent message", "second concurrent message"}
	var wg sync.WaitGroup
	failures := make(chan string, len(messages))
	for _, text := range messages {
		wg.Add(1)
		go func(text string) {
			defer wg.Done()
			if _, errOut, code := sb.run("send", "--force", "phone", text); code != 0 {
				failures <- text + ": " + errOut
			}
		}(text)
	}
	wg.Wait()
	close(failures)
	for failure := range failures {
		t.Fatalf("a concurrent send failed: %s", failure)
	}

	typed := typedTexts(t, sb)
	if len(typed) != 2 {
		t.Fatalf("%d paste(s), want one per message: %#v", len(typed), typed)
	}
	pasted := make(map[string]bool)
	for _, rec := range typed {
		if rec.Session != "fb-phone" {
			t.Fatalf("a paste went to %q, want fb-phone", rec.Session)
		}
		pasted[rec.Text] = true
	}
	for _, text := range messages {
		if !pasted[text] {
			t.Fatalf("the pane did not receive %q intact: %#v", text, typed)
		}
	}
}
