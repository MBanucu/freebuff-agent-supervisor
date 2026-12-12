package wire

import (
	"bufio"
	"bytes"
	"strconv"
	"strings"
	"testing"
)

// TestKindFrames pins every Kind's frame: the K payload names the kind, the
// fields round-trip as data, and the sentence lines are not involved.
func TestKindFrames(t *testing.T) {
	kinds := []Kind{
		KindSlotLimit,
		KindLaunchGap,
		KindUnknownSession,
		KindNotLive,
		KindBadRequest,
		KindVendorRefusal,
		KindTimeout,
		KindFailed,
	}
	for _, kind := range kinds {
		t.Run(string(kind), func(t *testing.T) {
			var buf bytes.Buffer
			result := Result{
				Code:   1,
				Err:    []string{"the sentence stays as it was"},
				Kind:   kind,
				Fields: map[string]string{"session": "chosen"},
			}
			if err := WriteKind(&buf, result); err != nil {
				t.Fatal(err)
			}
			line := strings.TrimSuffix(buf.String(), "\n")
			if !strings.HasPrefix(line, "K ") {
				t.Fatalf("the kind frame reads %q, want the K prefix", line)
			}
			gotKind, fields, err := ParseKind(strings.TrimPrefix(line, "K "))
			if err != nil {
				t.Fatal(err)
			}
			if gotKind != kind {
				t.Fatalf("the frame names %q, want %q", gotKind, kind)
			}
			if fields["session"] != "chosen" {
				t.Fatalf("the frame's fields read %v", fields)
			}
		})
	}
}

// TestSuccessfulKindFrameIsEmpty: a successful answer still carries a K frame,
// so the frame order never changes; its payload is an empty object.
func TestSuccessfulKindFrameIsEmpty(t *testing.T) {
	var buf bytes.Buffer
	if err := WriteKind(&buf, Result{Out: []string{"done"}}); err != nil {
		t.Fatal(err)
	}
	if got, want := buf.String(), "K {}\n"; got != want {
		t.Fatalf("the successful frame reads %q, want %q", got, want)
	}
}

// TestOldScannerIgnoresKindFrame is the compatibility rule: the scanner that
// knows only O, X and R reads the sentence and the exit code out of an answer
// whose K frame it has never heard of.
func TestOldScannerIgnoresKindFrame(t *testing.T) {
	var buf bytes.Buffer
	WriteLine(&buf, O, "kept")
	WriteLine(&buf, X, "refused")
	WriteKind(&buf, Result{Kind: KindSlotLimit, Fields: map[string]string{"session": "name"}})
	WriteEnd(&buf, 1)

	var out, errs []string
	code := -1
	scanner := bufio.NewScanner(&buf)
	for scanner.Scan() {
		line := scanner.Text()
		if len(line) < 2 || line[1] != ' ' {
			continue
		}
		switch line[0] {
		case O:
			out = append(out, line[2:])
		case X:
			errs = append(errs, line[2:])
		case R:
			if value, err := strconv.Atoi(line[2:]); err == nil {
				code = value
			}
		}
	}
	if err := scanner.Err(); err != nil {
		t.Fatal(err)
	}
	if len(out) != 1 || out[0] != "kept" || len(errs) != 1 || errs[0] != "refused" || code != 1 {
		t.Fatalf("the old scanner read out=%q errs=%q code=%d", out, errs, code)
	}
}

// TestParseKindToleratesAnUnknownName keeps a newer daemon from breaking an
// older client: the name is data, not a parsing error.
func TestParseKindToleratesAnUnknownName(t *testing.T) {
	kind, fields, err := ParseKind(`{"kind":"from-a-newer-daemon","fields":{"session":"s"}}`)
	if err != nil {
		t.Fatal(err)
	}
	if kind != Kind("from-a-newer-daemon") || fields["session"] != "s" {
		t.Fatalf("the payload read kind=%q fields=%v", kind, fields)
	}
}
