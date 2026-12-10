package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestFetchCatalogReadsThePickerRows(t *testing.T) {
	var gotAuth, gotProtocol string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth, gotProtocol = r.Header.Get("Authorization"), r.Header.Get("x-freebuff-catalog-protocol")
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]any{
			"rows": []map[string]any{
				{"key": "m-fast", "displayName": "DeepSeek V4.1 Flash Fast",
					"premium": false, "placement": map[string]any{"recommended": true}},
				{"key": "m-pro", "displayName": "DeepSeek V4.1 Flash Pro", "premium": true},
			},
		})
	}))
	defer srv.Close()

	rows, err := fetchCatalog(srv.URL, "tok")
	if err != nil {
		t.Fatal(err)
	}
	if gotAuth != "Bearer tok" || gotProtocol != "1" {
		t.Fatalf("headers: auth=%q protocol=%q", gotAuth, gotProtocol)
	}
	if len(rows) != 2 || rows[0].DisplayName != "DeepSeek V4.1 Flash Fast" ||
		!rows[0].Placement.Recommended || !rows[1].Premium {
		t.Fatalf("rows = %+v", rows)
	}
}

func TestFetchCatalogNamesARejectedToken(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "no", http.StatusUnauthorized)
	}))
	defer srv.Close()

	if _, err := fetchCatalog(srv.URL, "expired"); err == nil || err != errCatalogUnauthorized {
		t.Fatalf("err = %v, want unauthorized", err)
	}
}

func TestModelsWithoutATokenIsNotAnEmptyList(t *testing.T) {
	t.Setenv("FREEBUFF_CONFIG_DIR", t.TempDir())
	if code := runModels(nil); code != 2 {
		t.Fatalf("code = %d, want 2", code)
	}
}

func TestModelsReadsTheTokenFromTheClientConfig(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("FREEBUFF_CONFIG_DIR", dir)
	if err := os.WriteFile(filepath.Join(dir, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"},"other":{"authToken":"never"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := accountToken(); got != "tok" {
		t.Fatalf("accountToken = %q", got)
	}
	if got := clientConfigDir(); got != dir {
		t.Fatalf("clientConfigDir = %q", got)
	}
}

func TestPriceForMatchesTheCatalogNames(t *testing.T) {
	prices := map[string]int{
		"deepseek/deepseek-v4-flash":      0,
		"deepseek/deepseek-v4-flash-fast": 20,
		"upstage/solar-pro4":              10,
		"upstage/solar-mini4":             0,
		"meta/muse-spark-1.2-contributor": 15,
		"meta/muse-spark-1.3-contributor": 15,
		"fbc/beam-free":                   0,
		"fbc/claude-haiku-5.5-100k":       30,
		"openai/gpt-6.1-terra":            150,
	}
	cases := []struct {
		name  string
		price int
		found bool
	}{
		{"DeepSeek V4.1 Flash Fast", 20, true},
		{"DeepSeek V4.1 Flash", 0, true},
		{"Solar Pro 4", 10, true},
		{"Solar Mini 4.5", 0, true},
		{"Muse Spark 1.3", 15, true},
		{"Beam 1.0", 0, true},
		{"Claude Haiku 5.5 · 100k context", 30, true},
		{"GPT-6.1 Terra", 150, true},
		{"DeepSeek V4.1 Flash Efficient", 0, false},
		{"Unknown Model", 0, false},
	}
	for _, tc := range cases {
		got := priceFor(tc.name, prices)
		if tc.found {
			if got == nil || *got != tc.price {
				t.Errorf("%s: price = %v, want %d", tc.name, got, tc.price)
			}
		} else if got != nil {
			t.Errorf("%s: price = %d, want none", tc.name, *got)
		}
	}
}

func TestCollectModelsJoinsTheAccountPrice(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/catalog":
			json.NewEncoder(w).Encode(map[string]any{
				"rows": []map[string]any{
					{"key": "m-fast", "displayName": "DeepSeek V4.1 Flash Fast"},
					{"key": "m-flash", "displayName": "DeepSeek V4.1 Flash"},
					{"key": "m-none", "displayName": "No Price"},
					{"key": "m-daily", "displayName": "Daily Only"},
				},
			})
		case "/session":
			json.NewEncoder(w).Encode(map[string]any{
				"freebucks": map[string]any{"prices": map[string]int{
					"deepseek/deepseek-v4-flash-fast": 20,
					"deepseek/deepseek-v4-flash":      0,
				}},
				"rateLimitsByModel": map[string]any{"vendor/daily-only": map[string]any{"limit": 6}},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	dir := t.TempDir()
	t.Setenv("FREEBUFF_CONFIG_DIR", dir)
	if err := os.WriteFile(filepath.Join(dir, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	oldCatalog, oldSession := catalogEndpoint, sessionEndpoint
	catalogEndpoint, sessionEndpoint = srv.URL+"/catalog", srv.URL+"/session"
	defer func() { catalogEndpoint, sessionEndpoint = oldCatalog, oldSession }()

	reports, err := collectModels()
	if err != nil {
		t.Fatal(err)
	}
	if len(reports) != 4 {
		t.Fatalf("reports = %+v", reports)
	}
	if reports[0].Price == nil || *reports[0].Price != 20 || reports[0].Free == nil || *reports[0].Free {
		t.Fatalf("fast = %+v", reports[0])
	}
	if reports[1].Price == nil || *reports[1].Price != 0 || reports[1].Free == nil || !*reports[1].Free {
		t.Fatalf("flash = %+v", reports[1])
	}
	if reports[2].Price != nil || reports[2].Free != nil {
		t.Fatalf("no-price row = %+v", reports[2])
	}
	if reports[3].Price != nil || reports[3].Free == nil || !*reports[3].Free {
		t.Fatalf("daily-pool row = %+v", reports[3])
	}
	body, err := modelsJSON(reports)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`"free": 2`, `"name": "DeepSeek V4.1 Flash Fast"`, `"price": 20`} {
		if !strings.Contains(body, want) {
			t.Fatalf("json missing %s: %s", want, body)
		}
	}
}

func TestMCPModelsToolReturnsTheCatalog(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/catalog" {
			json.NewEncoder(w).Encode(map[string]any{"rows": []map[string]any{
				{"key": "m-fast", "displayName": "DeepSeek V4.1 Flash Fast"},
			}})
			return
		}
		json.NewEncoder(w).Encode(map[string]any{"freebucks": map[string]any{
			"prices": map[string]int{"deepseek/deepseek-v4-flash-fast": 0},
		}})
	}))
	defer srv.Close()

	dir := t.TempDir()
	t.Setenv("FREEBUFF_CONFIG_DIR", dir)
	if err := os.WriteFile(filepath.Join(dir, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	oldCatalog, oldSession := catalogEndpoint, sessionEndpoint
	catalogEndpoint, sessionEndpoint = srv.URL+"/catalog", srv.URL+"/session"
	defer func() { catalogEndpoint, sessionEndpoint = oldCatalog, oldSession }()

	text, isError := mcpCall(options{}, "", "models", nil)
	if isError {
		t.Fatalf("models tool failed: %s", text)
	}
	if !strings.Contains(text, `"name": "DeepSeek V4.1 Flash Fast"`) || !strings.Contains(text, `"free": true`) {
		t.Fatalf("models tool answered %q", text)
	}
}

// TestChooseModelResolvesTheCatalogKey is #673: the key is the identity, so a
// launch's key becomes the display name the picker draws, an absent key is
// refused instead of becoming a name the picker searches for, and the default
// is the catalog's recommended row rather than a hardcoded name.
func TestChooseModelResolvesTheCatalogKey(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(map[string]any{"rows": []map[string]any{
			{"key": "m-fast", "displayName": "DeepSeek V4.1 Flash Fast",
				"placement": map[string]any{"recommended": true}},
			{"key": "m-luna", "displayName": "GPT-6 Luna"},
		}})
	}))
	defer srv.Close()
	t.Setenv("SUPD_CATALOG_URL", srv.URL)

	cfg := t.TempDir()
	t.Setenv("FREEBUFF_CONFIG_DIR", cfg)
	if err := os.WriteFile(filepath.Join(cfg, "credentials.json"),
		[]byte(`{"default":{"authToken":"tok"}}`), 0o600); err != nil {
		t.Fatal(err)
	}

	name, err := chooseModel("m-luna", "")
	if err != nil || name != "GPT-6 Luna" {
		t.Fatalf("chooseModel(m-luna) = %q, %v; want GPT-6 Luna", name, err)
	}
	if name, err := chooseModel("", "GPT-6 Luna"); err != nil || name != "GPT-6 Luna" {
		t.Fatalf("chooseModel(name) = %q, %v; want the name as written", name, err)
	}
	if name, err := chooseModel("", ""); err != nil || name != "DeepSeek V4.1 Flash Fast" {
		t.Fatalf("chooseModel(default) = %q, %v; want the recommended row", name, err)
	}
	if _, err := chooseModel("m-ghost", ""); err == nil ||
		!strings.Contains(err.Error(), `"m-ghost"`) || !strings.Contains(err.Error(), "Nothing was created") {
		t.Fatalf("an absent key was not refused: %v", err)
	}
	if _, err := chooseModel("m-luna", "GPT-6 Luna"); err == nil {
		t.Fatal("two spellings of the same choice were accepted")
	}

	rows := []catalogRow{
		{Key: "m-fast", DisplayName: "DeepSeek V4.1 Flash Fast"},
		{Key: "m-luna", DisplayName: "GPT-6 Luna"},
	}
	if err := os.WriteFile(filepath.Join(cfg, "settings.json"),
		[]byte(`{"freebuffModelKey":"m-luna"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := defaultModelName(rows); got != "GPT-6 Luna" {
		t.Fatalf("defaultModelName without a recommended row = %q, want the client's key", got)
	}
	if got := defaultModelName(nil); got != defaultModel {
		t.Fatalf("defaultModelName without a catalog = %q, want %q", got, defaultModel)
	}
}
