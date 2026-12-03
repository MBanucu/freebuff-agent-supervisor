package main

import (
	"compress/gzip"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// The ported path of `recordings --json`: the cast index in src/95-replay.sh
// without bash, awk and sed. `recordings` without --json and `--prune` are
// delegated; they are the same rows with a different renderer, and a deletion
// pass is not what this spike measures.

const (
	recordFile      = "session.cast"
	recordMaxParts  = 64
	recordStateFile = ".supervisor-record"
	ghStateFile     = ".supervisor-gh"
	resultFile      = ".agent-result"
)

type castRow struct {
	mtime    int64
	name     string
	file     string
	live     bool
	startKey int64
	startISO string
	duration string
	bytes    string
	events   int64
	parts    int64
	result   string
	branch   string
	issue    string
	castName string
}

// isJSONRecordings decides whether this argv is the ported path: --json
// without --prune and without -h.
func isJSONRecordings(args []string) bool {
	json := false
	for _, arg := range args {
		switch arg {
		case "-h", "--help", "--prune":
			return false
		case "--json":
			json = true
		}
	}
	return json
}

func cmdRecordings(args []string) int {
	var (
		stale      bool
		prune      bool
		older      string
		max        string
		nameFilter string
		policy     int
	)
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--json":
			// The ported path is this flag: isJSONRecordings sent anything
			// else to the artifact.
		case "--stale":
			stale = true
		case "--prune":
			prune = true
		case "--older-than":
			if i+1 < len(args) {
				older = args[i+1]
				i++
			}
		case "--max-bytes":
			if i+1 < len(args) {
				max = args[i+1]
				i++
			}
		default:
			arg := args[i]
			if strings.HasPrefix(arg, "-") {
				die("recordings: unsupported argument: " + arg)
			}
			if nameFilter != "" {
				die("recordings: unexpected argument: " + arg)
			}
			nameFilter = arg
		}
	}
	if nameFilter != "" && !validName(nameFilter) {
		die("recordings: invalid name")
	}
	if older != "" {
		if !isNum(older) || atoi(older) <= 0 {
			die("recordings: --older-than must be a positive number of days")
		}
		policy++
	}
	if max != "" {
		if !isNum(max) {
			die("recordings: --max-bytes must be a number")
		}
		policy++
	}
	if prune {
		if policy != 1 {
			die("recordings: --prune needs --older-than N or --max-bytes N")
		}
	} else {
		if max != "" {
			die("recordings: --max-bytes needs --prune")
		}
		if older != "" && !stale {
			die("recordings: --older-than needs --stale or --prune")
		}
	}

	// The clock is `date +%s`, not time.Now: the suite's fixture clock is a
	// stub `date` on PATH, so a port that read the wall clock would disagree
	// with the bash rows under test. This is finding #1 of the spike.
	now := dateSeconds()
	cutoff := int64(0)
	if stale {
		days := int64(14)
		if older != "" {
			days = int64(atoi(older))
		}
		cutoff = now - days*86400
	}

	rows := recordingsRows(nameFilter)
	if stale {
		kept := rows[:0]
		for _, row := range rows {
			// An undated cast cannot be proven old.
			if row.startKey <= 0 || row.startKey >= cutoff {
				continue
			}
			kept = append(kept, row)
		}
		rows = kept
	}
	count := len(rows)
	total := recordDiskBytes()

	if prune {
		die("recordings: --prune is delegated as a whole")
	}

	sort.SliceStable(rows, func(i, j int) bool {
		if rows[i].startKey != rows[j].startKey {
			return rows[i].startKey > rows[j].startKey
		}
		return rows[i].name < rows[j].name
	})

	var b strings.Builder
	b.WriteString("{\n  \"recordings\": [\n")
	first := true
	for _, row := range rows {
		excerpt := redactText(castExcerpt(row.file, 12))
		if !first {
			b.WriteString(",\n")
		}
		first = false
		b.WriteString("  {\n")
		fmt.Fprintf(&b, "    \"name\": %s,\n", jsonStr(row.name))
		fmt.Fprintf(&b, "    \"branch\": %s,\n", jsonStr(row.branch))
		fmt.Fprintf(&b, "    \"issue\": %s,\n", jsonNullableNum(row.issue))
		fmt.Fprintf(&b, "    \"start\": %s,\n", jsonNullableStr(row.startISO))
		fmt.Fprintf(&b, "    \"duration\": %s,\n", jsonNullableNum(row.duration))
		fmt.Fprintf(&b, "    \"bytes\": %s,\n", jsonNullableNum(row.bytes))
		fmt.Fprintf(&b, "    \"events\": %d,\n", row.events)
		fmt.Fprintf(&b, "    \"parts\": %d,\n", row.parts)
		result := row.result
		if result == "-" {
			result = ""
		}
		fmt.Fprintf(&b, "    \"result\": %s,\n", jsonNullableStr(result))
		fmt.Fprintf(&b, "    \"cast\": %s,\n", jsonStr(row.castName))
		fmt.Fprintf(&b, "    \"record\": %s,\n", jsonStr(row.castName))
		fmt.Fprintf(&b, "    \"age_seconds\": %s,\n", jsonNullableNum(strconv.FormatInt(now-row.mtime, 10)))
		fmt.Fprintf(&b, "    \"live\": %t,\n", row.live)
		fmt.Fprintf(&b, "    \"excerpt\": %s\n", jsonStr(excerpt))
		b.WriteString("  }")
	}
	fmt.Fprintf(&b, "\n  ],\n  \"count\": %d,\n  \"total_bytes\": %d\n}\n", count, total)
	os.Stdout.WriteString(b.String())
	return 0
}

// recordingsRows is recordings_rows: one row per worktree with a cast.
func recordingsRows(filter string) []castRow {
	var rows []castRow
	wts := worktreeDirs()
	for _, wt := range wts {
		name := filepath.Base(wt)
		if !validName(name) {
			continue
		}
		if filter != "" && filter != name {
			continue
		}
		file, ok := castFileOf(wt)
		if !ok {
			continue
		}
		meta, ok := castMeta(file)
		if !ok {
			continue
		}
		duration, bytes, _ := recordSidecar(wt)
		if !isNum(duration) {
			duration = strconv.FormatInt(meta.endSec, 10)
		}
		if !isNum(bytes) {
			bytes = strconv.FormatInt(meta.bytes, 10)
		}
		parts := int64(len(castPartPaths(file)))
		if parts < 1 {
			parts = 1
		}
		start := meta.start
		if !isNum(start) {
			start = sidecarValue(wt, "started_at")
		}
		startKey := int64(0)
		if isNum(start) {
			startKey = int64(atoi(start))
		}
		startISO := ""
		if isNum(start) {
			startISO = hourISO(startKey)
		}
		mtime := int64(0)
		if st, err := os.Stat(file); err == nil {
			mtime = st.ModTime().Unix()
		}
		result := resultState(wt)
		if result == "" {
			result = "-"
		}
		rows = append(rows, castRow{
			mtime:    mtime,
			name:     name,
			file:     file,
			live:     sessionLive(name),
			startKey: startKey,
			startISO: startISO,
			duration: duration,
			bytes:    bytes,
			events:   meta.events,
			parts:    parts,
			result:   result,
			branch:   worktreeBranch(wt),
			issue:    worktreeIssue(wt),
			castName: filepath.Base(file),
		})
	}
	return rows
}

// worktreeDirs is ROOT/.worktrees/* as a sorted list: the bash loop reads the
// glob, which a reading path should not have to shell out for.
func worktreeDirs() []string {
	base := filepath.Join(root, ".worktrees")
	entries, err := os.ReadDir(base)
	if err != nil {
		return nil
	}
	var dirs []string
	for _, e := range entries {
		if e.IsDir() {
			dirs = append(dirs, filepath.Join(base, e.Name()))
		}
	}
	return dirs
}

// castFileOf is record_cast_file: the gzip stop leaves first, then the file
// the sidecar names, then the bare cast.
func castFileOf(wt string) (string, bool) {
	if isFile(filepath.Join(wt, recordFile+".gz")) {
		return filepath.Join(wt, recordFile+".gz"), true
	}
	if !isFile(filepath.Join(wt, recordStateFile)) && !isFile(filepath.Join(wt, recordFile)) {
		return "", false
	}
	if name := sidecarValue(wt, "file"); name != "" && name != "-" {
		if isFile(filepath.Join(wt, name)) {
			return filepath.Join(wt, name), true
		}
	}
	if isFile(filepath.Join(wt, recordFile)) {
		return filepath.Join(wt, recordFile), true
	}
	return "", false
}

type castMetaInfo struct {
	start  string
	end    string
	endSec int64
	events int64
	bytes  int64
}

// castPartPaths is record_cast_parts: session.cast and the .2, .3 ...
// continuations a turn long enough to reach the cap rotates into (#538),
// gzipped or not, in order.
func castPartPaths(file string) []string {
	var out []string
	base := filepath.Join(filepath.Dir(file), recordFile)
	for i := 1; i <= recordMaxParts; i++ {
		part := base
		if i > 1 {
			part = base + "." + strconv.Itoa(i)
		}
		if isFile(part + ".gz") {
			out = append(out, part+".gz")
		} else if isFile(part) {
			out = append(out, part)
		} else {
			break
		}
	}
	return out
}

// castPartsBytes is record_cast_bytes: the disk the whole cast occupies.
func castPartsBytes(parts []string) int64 {
	var total int64
	for _, part := range parts {
		if st, err := os.Stat(part); err == nil {
			total += st.Size()
		}
	}
	return total
}

// castMeta is record_cast_meta: the header's epoch, the last event's time, the
// event count and the size of every part.
func castMeta(file string) (castMetaInfo, bool) {
	parts := castPartPaths(file)
	if len(parts) == 0 {
		return castMetaInfo{}, false
	}
	data, err := readCast(parts[0])
	if err != nil {
		return castMetaInfo{}, false
	}
	info := castMetaInfo{end: "0.000"}
	info.bytes = castPartsBytes(parts)
	lines := strings.Split(data, "\n")
	if len(lines) > 0 {
		info.start = scrapeNumber(lines[0], `"timestamp"`)
		if !isNum(info.start) {
			info.start = ""
		}
	}
	var max float64
	for _, part := range parts {
		data, err := readCast(part)
		if err != nil {
			continue
		}
		for _, line := range strings.Split(data, "\n") {
			if !strings.HasPrefix(line, "[") {
				continue
			}
			t := strings.TrimPrefix(line, "[")
			if i := strings.Index(t, ","); i >= 0 {
				t = t[:i]
			}
			v, err := strconv.ParseFloat(t, 64)
			if err != nil || t == "" {
				continue
			}
			info.events++
			if info.events == 1 || v > max {
				max = v
			}
		}
	}
	if info.events == 0 {
		info.end = "0.000"
		info.endSec = 0
		return info, true
	}
	info.end = strconv.FormatFloat(max, 'f', 3, 64)
	info.endSec = int64(max)
	return info, true
}

// readCast is record_cast_read: the cast's bytes, decompressing the gzip copy
// stop leaves. Go's own decompressor needs no gzip on PATH, which is a
// difference from the bash reader the spike notes.
func readCast(file string) (string, error) {
	raw, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer raw.Close()
	var reader io.Reader = raw
	if strings.HasSuffix(file, ".gz") {
		gz, err := gzip.NewReader(raw)
		if err != nil {
			return "", err
		}
		defer gz.Close()
		reader = gz
	}
	data, err := io.ReadAll(reader)
	if err != nil {
		return "", err
	}
	return string(data), nil
}

// sidecarValue is one `key=value` line of the sidecar start wrote, first match,
// which is what the bash `sed -n 's/^key=//p' | head -n 1` answers.
func sidecarValue(wt, key string) string {
	raw, err := os.ReadFile(filepath.Join(wt, recordStateFile))
	if err != nil {
		return ""
	}
	prefix := key + "="
	for _, line := range strings.Split(string(raw), "\n") {
		if strings.HasPrefix(line, prefix) {
			return strings.TrimSuffix(line[len(prefix):], "\r")
		}
	}
	return ""
}

// recordSidecar is record_state's duration and bytes: the sidecar's own numbers
// when it has them, the started_ns age when the session is still writing, and
// the cast file's size otherwise.
func recordSidecar(wt string) (duration, bytes, name string) {
	if !isDir(wt) {
		return "", "", ""
	}
	file := sidecarValue(wt, "file")
	if file == "-" {
		file = ""
	}
	if file != "" && !isFile(filepath.Join(wt, file)) {
		file = ""
	}
	if isFile(filepath.Join(wt, recordFile+".gz")) {
		file = recordFile + ".gz"
	} else if file == "" && isFile(filepath.Join(wt, recordFile)) {
		file = recordFile
	}
	if file == "" {
		return "", "", ""
	}
	// A header-only cast is named, never given numbers: they would read as
	// evidence a run that captured nothing did not leave.
	if sidecarValue(wt, "empty") == "1" {
		return "", "", file
	}
	duration = sidecarValue(wt, "duration")
	if !isNum(duration) {
		duration = ""
	}
	startedNS := sidecarValue(wt, "started_ns")
	if duration == "" && isNum(startedNS) {
		diff := nsNow() - int64(mustParseInt(startedNS))
		if diff < 0 {
			diff = 0
		}
		duration = strconv.FormatInt(diff/1000000000, 10)
	}
	bytes = sidecarValue(wt, "bytes")
	if !isNum(bytes) {
		bytes = ""
	}
	if bytes == "" {
		bytes = strconv.FormatInt(castPartsBytes(castPartPaths(filepath.Join(wt, file))), 10)
	}
	return duration, bytes, file
}

// recordDiskBytes is record_disk_bytes: what every worktree's cast occupies.
func recordDiskBytes() int64 {
	var total int64
	for _, wt := range worktreeDirs() {
		file := ""
		if isFile(filepath.Join(wt, recordFile+".gz")) {
			file = filepath.Join(wt, recordFile+".gz")
		} else if isFile(filepath.Join(wt, recordFile)) {
			file = filepath.Join(wt, recordFile)
		}
		if file == "" {
			continue
		}
		total += castPartsBytes(castPartPaths(file))
	}
	return total
}

// castExcerpt is record_cast_text FILE LINES: the output bytes the cast
// recorded, decoded, with the last LINES lines kept.
func castExcerpt(file string, lines int) string {
	data, err := readCast(file)
	if err != nil {
		return ""
	}
	var out strings.Builder
	prefix := regexp.MustCompile(`^\[[0-9]+\.[0-9]+, "o", `)
	for _, line := range strings.Split(data, "\n") {
		match := prefix.FindString(line)
		if match == "" {
			continue
		}
		payload := strings.TrimSuffix(line[len(match):], "]")
		if len(payload) < 2 {
			continue
		}
		out.WriteString(castUnescape(payload[1 : len(payload)-1]))
	}
	return lastLines(out.String(), lines)
}

// castUnescape decodes the escapes json_str emits in an event payload.
func castUnescape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c != '\\' || i+1 >= len(s) {
			b.WriteByte(c)
			continue
		}
		i++
		switch s[i] {
		case 'n':
			b.WriteByte('\n')
		case 't':
			b.WriteByte('\t')
		case 'r':
			b.WriteByte('\r')
		case 'b':
			b.WriteByte('\b')
		case 'f':
			b.WriteByte('\f')
		case 'u':
			if i+4 < len(s) {
				if v, err := strconv.ParseUint(s[i+1:i+5], 16, 32); err == nil {
					b.WriteRune(rune(v))
					i += 4
					continue
				}
			}
			b.WriteByte('u')
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

// lastLines is `printf '%s\n' "$text" | tail -n LINES` with the trailing
// newlines the command substitution strips.
func lastLines(text string, lines int) string {
	parts := strings.Split(text+"\n", "\n")
	if len(parts) > lines {
		parts = parts[len(parts)-lines:]
	}
	return strings.TrimRight(strings.Join(parts, "\n"), "\n")
}

// redactText is redact_text from src/90-watch.sh, rule for rule and in the same
// order: the one redaction list, so a cast read here and a cast read by bash
// hide the same things.
var redactRules = []struct {
	re   string
	with string
}{
	{`(?m)[[:space:]]+$`, ""},
	{`([Bb]earer)[[:space:]]+[A-Za-z0-9._~+/=-]+`, "${1} <token>"},
	{`"authToken"[[:space:]]*:[[:space:]]*"[^"]*"`, `"authToken": "<token>"`},
	{`"accessTier"[[:space:]]*:[[:space:]]*"[^"]*"`, `"accessTier": "<redacted>"`},
	{`"email"[[:space:]]*:[[:space:]]*"[^"]*"`, `"email": "<email>"`},
	{`(?m)(^|[^A-Za-z0-9_])sk-[A-Za-z0-9_-]{8,}`, "${1}<token>"},
	{`[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+[.][A-Za-z]{2,}`, "<email>"},
	{`[0-9a-fA-F]{16,}`, "<token>"},
	{`[A-Za-z0-9+/]{32,}={0,2}`, "<token>"},
	{`/data/data/com[.]termux/files/home`, "~"},
}

func redactText(text string) string {
	out := text
	// The literal rules run first, as the bash array prepends them: HOME, then
	// the `=path` form, then a bare path after a space, then the checkout's own
	// .worktrees prefix.
	if home := os.Getenv("HOME"); home != "" {
		out = regexp.MustCompile(regexp.QuoteMeta(home)).ReplaceAllLiteralString(out, "~")
	}
	out = regexp.MustCompile(`=[^[:space:]]*/[.]worktrees/[^/[:space:]]*`).
		ReplaceAllLiteralString(out, "=<worktree>")
	out = regexp.MustCompile(`(?m)(^|[[:space:]])[^[:space:]]*/[.]worktrees/[^/[:space:]]*`).
		ReplaceAllString(out, "${1}<worktree>")
	literal := regexp.QuoteMeta(filepath.Join(root, ".worktrees")) + `/[^/[:space:]]*`
	out = regexp.MustCompile(literal).ReplaceAllLiteralString(out, "<worktree>")
	for _, rule := range redactRules {
		out = regexp.MustCompile(rule.re).ReplaceAllString(out, rule.with)
	}
	return out
}

// worktreeBranch is worktree_branch: the gitdir's HEAD, then git, then the
// launch record. The HEAD file is read rather than run, which is the point of
// #230 and the reason a row costs no process.
func worktreeBranch(wt string) string {
	branch := ""
	gitdir := ""
	if st, err := os.Stat(filepath.Join(wt, ".git")); err == nil {
		if st.IsDir() {
			gitdir = filepath.Join(wt, ".git")
		} else if raw, err := os.ReadFile(filepath.Join(wt, ".git")); err == nil {
			line := strings.SplitN(string(raw), "\n", 2)[0]
			line = strings.TrimPrefix(line, "gitdir: ")
			if !filepath.IsAbs(line) {
				line = filepath.Join(wt, line)
			}
			gitdir = line
		}
	}
	if gitdir != "" {
		if raw, err := os.ReadFile(filepath.Join(gitdir, "HEAD")); err == nil {
			line := strings.SplitN(string(raw), "\n", 2)[0]
			if strings.HasPrefix(line, "ref: refs/heads/") {
				branch = strings.TrimPrefix(line, "ref: refs/heads/")
			}
		}
	}
	if branch == "" {
		branch = strings.TrimSpace(output("git", "-C", wt, "rev-parse", "--abbrev-ref", "HEAD"))
	}
	if branch == "" || branch == "HEAD" {
		branch = launchBranch(wt)
	}
	if branch == "" {
		branch = "?"
	}
	return branch
}

// launchBranch is launch_branch: the branch the launch recorded, which is what
// a detached HEAD or a fresh checkout still answers with.
func launchBranch(wt string) string {
	if raw, err := os.ReadFile(filepath.Join(wt, ghStateFile)); err == nil {
		for _, line := range strings.Split(string(raw), "\n") {
			if strings.HasPrefix(line, "branch=") {
				if v := strings.TrimSuffix(line[len("branch="):], "\r"); v != "" {
					return v
				}
			}
		}
	}
	if raw, err := os.ReadFile(filepath.Join(wt, ".task.md")); err == nil {
		re := regexp.MustCompile("(?m)^Repo: .*Branch: `([^`]*)`")
		if m := re.FindStringSubmatch(string(raw)); m != nil {
			return m[1]
		}
	}
	return ""
}

// worktreeIssue is worktree_issue: the gh record, then the brief's header.
func worktreeIssue(wt string) string {
	if raw, err := os.ReadFile(filepath.Join(wt, ghStateFile)); err == nil {
		for _, line := range strings.Split(string(raw), "\n") {
			if strings.HasPrefix(line, "issue=") {
				if v := strings.TrimSuffix(line[len("issue="):], "\r"); v != "" {
					return v
				}
			}
		}
	}
	if raw, err := os.ReadFile(filepath.Join(wt, ".task.md")); err == nil {
		re := regexp.MustCompile(`(?m)^# Task: issue #([0-9]+)`)
		if m := re.FindStringSubmatch(string(raw)); m != nil {
			return m[1]
		}
	}
	return ""
}

// resultState is result_state: done|blocked|failed, `unknown` for a value the
// tool does not know, empty for no file.
func resultState(wt string) string {
	raw, err := os.ReadFile(filepath.Join(wt, resultFile))
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(raw), "\n") {
		if strings.HasPrefix(line, "state=") {
			value := strings.TrimSuffix(line[len("state="):], "\r")
			switch value {
			case "done", "blocked", "failed":
				return value
			}
			return "unknown"
		}
	}
	return "unknown"
}

// sessionLive is `tmux has-session -t fb-NAME`, through the same binary the
// bash discovery resolves: FREEBUFF_TMUX, then PATH, then its cache.
func sessionLive(name string) bool {
	tmux := tmuxBin()
	if tmux == "" {
		return false
	}
	return execOK(tmux, "has-session", "-t", "fb-"+name)
}

func tmuxBin() string {
	if v := os.Getenv("FREEBUFF_TMUX"); v != "" {
		return v
	}
	if path, err := lookPath("tmux"); err == nil {
		return path
	}
	cache := filepath.Join(os.Getenv("XDG_CACHE_HOME"), "wireless-adb-keeper", "tmux.path")
	if os.Getenv("XDG_CACHE_HOME") == "" {
		cache = filepath.Join(os.Getenv("HOME"), ".cache", "wireless-adb-keeper", "tmux.path")
	}
	if st, err := os.Stat(cache); err == nil && st.Mode()&0o111 != 0 {
		return cache
	}
	return ""
}

// dateSeconds and nsNow read the same `date` the bash code reads, so a fake
// clock on PATH keeps working instead of silently dropping to the wall clock.
func dateSeconds() int64 {
	out := strings.TrimSpace(output("date", "+%s"))
	if isNum(out) {
		return int64(atoi(out))
	}
	return time.Now().Unix()
}

func nsNow() int64 {
	out := strings.TrimSpace(output("date", "+%s%N"))
	if isNum(out) {
		return int64(mustParseInt(out))
	}
	return time.Now().UnixNano()
}

// hourISO is hour_iso: the UTC second-precision stamp the JSON contract uses.
func hourISO(epoch int64) string {
	return time.Unix(epoch, 0).UTC().Format("2006-01-02T15:04:05Z")
}

func atoi(v string) int {
	n, err := strconv.Atoi(v)
	if err != nil {
		return 0
	}
	return n
}

func mustParseInt(v string) int64 {
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil {
		return 0
	}
	return n
}
