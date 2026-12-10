package main

// The model catalog without a session (#135). The client's picker draws rows
// the account already answers for: the catalog at /api/v1/freebuff/models,
// and the price of each row in the session body's freebucks.prices. `models`
// reads both with the Bearer token credentials.json holds, so a supervisor can
// choose a model — and see whether it costs hours — before a pane exists.

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

var (
	catalogEndpoint = "https://www.codebuff.com/api/v1/freebuff/models"
	sessionEndpoint = "https://freebuff.com/api/web/freebuff-session"
)

var (
	errCatalogUnauthorized = errors.New("unauthorized")
	errNoAccountToken      = errors.New("no account token")
	errAccountRejected     = errors.New("account token rejected")
)

// catalogRow is the picker fields this command reads.
type catalogRow struct {
	Key         string `json:"key"`
	DisplayName string `json:"displayName"`
	Premium     bool   `json:"premium"`
	Access      string `json:"access"`
	Placement   struct {
		Recommended bool `json:"recommended"`
	} `json:"placement"`
}

type catalogBody struct {
	Rows []catalogRow `json:"rows"`
}

type sessionBody struct {
	Freebucks struct {
		Prices map[string]int `json:"prices"`
	} `json:"freebucks"`
	RateLimitsByModel map[string]json.RawMessage `json:"rateLimitsByModel"`
}

// modelReport is one catalog row joined with what the account charges for it.
// Price is Freebucks per hour, the unit the client's picker multiplies into
// hours; Free is true only when that price is zero, and nil when the account
// named no price for the row.
type modelReport struct {
	Key         string `json:"key"`
	Name        string `json:"name"`
	Price       *int   `json:"price"`
	Free        *bool  `json:"free"`
	Premium     bool   `json:"premium"`
	Recommended bool   `json:"recommended"`
}

func accountCredentialsPath() string {
	dir := clientConfigDir()
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, "credentials.json")
}

// accountToken is the `default.authToken` the account API accepts. Another
// account's token is never used.
func accountToken() string {
	path := accountCredentialsPath()
	if path == "" {
		return ""
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	var doc struct {
		Default struct {
			AuthToken string `json:"authToken"`
		} `json:"default"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		return ""
	}
	return doc.Default.AuthToken
}

func accountGet(endpoint, token string, into any) error {
	req, err := http.NewRequest(http.MethodGet, endpoint, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("x-freebuff-catalog-protocol", "1")
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusUnauthorized {
		return errCatalogUnauthorized
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("the account answered HTTP %d", resp.StatusCode)
	}
	if err := json.NewDecoder(resp.Body).Decode(into); err != nil {
		return fmt.Errorf("the account answered without a readable body: %v", err)
	}
	return nil
}

func fetchCatalog(endpoint, token string) ([]catalogRow, error) {
	var body catalogBody
	if err := accountGet(endpoint, token, &body); err != nil {
		return nil, err
	}
	return body.Rows, nil
}

// fetchAccount reads the prices and the daily pools in the one session body.
func endpointURL(env, fallback string) string {
	if value := os.Getenv(env); value != "" {
		return value
	}
	return fallback
}

func fetchAccount(token string) (map[string]int, []string, error) {
	var body sessionBody
	if err := accountGet(endpointURL("SUPD_SESSION_URL", sessionEndpoint), token, &body); err != nil {
		return nil, nil, err
	}
	pools := make([]string, 0, len(body.RateLimitsByModel))
	for id := range body.RateLimitsByModel {
		pools = append(pools, id)
	}
	return body.Freebucks.Prices, pools, nil
}

// catalogModels reads the picker rows with the account token. It is the one
// read choosing a model needs: a key and the display name the picker draws,
// not the price `models` joins on.
func catalogModels() ([]catalogRow, error) {
	token := accountToken()
	if token == "" {
		return nil, fmt.Errorf("%w in %s; log in with the Freebuff client", errNoAccountToken, accountCredentialsPath())
	}
	rows, err := fetchCatalog(endpointURL("SUPD_CATALOG_URL", catalogEndpoint), token)
	if err != nil {
		if errors.Is(err, errCatalogUnauthorized) {
			return nil, fmt.Errorf("%w (401); log in again with the Freebuff client", errAccountRejected)
		}
		return nil, err
	}
	return rows, nil
}

// chooseModel turns a launch's model choice into the display name the picker
// draws (#673). The key is the catalog's identity, so it is resolved, and an
// absent key refused, before any pane exists; the name is the compatibility
// spelling and is taken as written. A launch that names neither runs the
// default: the row the catalog recommends, else the row the client's settings
// hold, else defaultModel. A catalog that cannot be read leaves the default as
// that constant rather than failing a start that asked for no choice.
func chooseModel(key, name string) (string, error) {
	if key != "" && name != "" {
		return "", errors.New("--model and --model-key both name the model; pass one. Nothing was created.")
	}
	if name != "" {
		return name, nil
	}
	rows, err := catalogModels()
	if key != "" {
		if err != nil {
			return "", fmt.Errorf("model key %q cannot be checked against the catalog: %v. Nothing was created.", key, err)
		}
		for _, row := range rows {
			if row.Key == key && row.DisplayName != "" {
				return row.DisplayName, nil
			}
		}
		return "", fmt.Errorf("no catalog row has model key %q; run `models` for the keys. Nothing was created.", key)
	}
	if err != nil {
		return defaultModel, nil
	}
	return defaultModelName(rows), nil
}

// defaultModelName is the model a launch runs when it names none.
func defaultModelName(rows []catalogRow) string {
	for _, row := range rows {
		if row.Placement.Recommended && row.DisplayName != "" {
			return row.DisplayName
		}
	}
	if key, ok := heldModelKey(); ok {
		for _, row := range rows {
			if row.Key == key && row.DisplayName != "" {
				return row.DisplayName
			}
		}
	}
	return defaultModel
}

// heldModelKey is the key the client's settings.json already holds, if any.
func heldModelKey() (string, bool) {
	snap, err := snapshotModelKey()
	if err != nil || !snap.had || snap.key == "" {
		return "", false
	}
	return snap.key, true
}

// collectModels joins the catalog to the account's prices. A failed session
// read is not an empty catalog: the rows still list, with price unknown.
func collectModels() ([]modelReport, error) {
	rows, err := catalogModels()
	if err != nil {
		return nil, err
	}
	prices, pools, _ := fetchAccount(accountToken())
	reports := make([]modelReport, 0, len(rows))
	for _, row := range rows {
		report := modelReport{
			Key:         row.Key,
			Name:        row.DisplayName,
			Premium:     row.Premium,
			Recommended: row.Placement.Recommended,
		}
		if price := priceFor(row.DisplayName, prices); price != nil {
			report.Price = price
			free := *price == 0
			report.Free = &free
		} else if poolFor(row.DisplayName, pools) {
			// A row with no Freebucks price but a daily pool spends no
			// hours until its cap; the picker draws it without a multiplier.
			free := true
			report.Free = &free
		}
		reports = append(reports, report)
	}
	return reports, nil
}

// priceFor finds the account price whose model id names the catalog row. The
// ids and the display names disagree on digits (`V4.1` vs `v4`, `Beam 1.0` vs
// `beam-free`), so a match is tried with digits, then without them, exact
// before prefix, and only a unique hit is used: an ambiguous row stays
// unknown rather than guessing which model the account priced.
func priceFor(displayName string, prices map[string]int) *int {
	keys := make([]string, 0, len(prices))
	for id := range prices {
		keys = append(keys, id)
	}
	id, ok := matchKey(displayName, keys)
	if !ok {
		return nil
	}
	value := prices[id]
	return &value
}

func poolFor(displayName string, pools []string) bool {
	_, ok := matchKey(displayName, pools)
	return ok
}

// matchKey finds the one account model id that names the catalog row.
func matchKey(displayName string, keys []string) (string, bool) {
	if len(keys) == 0 {
		return "", false
	}
	type candidate struct {
		id                string
		withDigits, plain string
	}
	candidates := make([]candidate, 0, len(keys))
	for _, id := range keys {
		segment := id
		if slash := strings.LastIndex(segment, "/"); slash >= 0 {
			segment = segment[slash+1:]
		}
		candidates = append(candidates, candidate{
			id:         id,
			withDigits: slug(segment, true),
			plain:      slug(segment, false),
		})
	}
	// Catalog names carry descriptive suffixes the account ids do not
	// (`· 100k context`); stripping them lets the name meet the id.
	clean := strings.ToLower(displayName)
	clean = strings.ReplaceAll(clean, "context", "")
	clean = strings.ReplaceAll(clean, "contributor", "")
	nameWithDigits, namePlain := slug(clean, true), slug(clean, false)
	if nameWithDigits == "" {
		return "", false
	}
	for _, match := range []func(candidate) bool{
		func(c candidate) bool { return c.withDigits == nameWithDigits },
		func(c candidate) bool { return c.plain == namePlain },
		func(c candidate) bool { return strings.HasPrefix(c.withDigits, nameWithDigits) },
		func(c candidate) bool { return strings.HasPrefix(c.plain, namePlain) },
	} {
		found := ""
		for _, c := range candidates {
			if match(c) {
				if found != "" {
					found = ""
					break
				}
				found = c.id
			}
		}
		if found != "" {
			return found, true
		}
	}
	return "", false
}

// slug reduces a name or a model id to lowercase letters, keeping digits only
// when asked: `DeepSeek V4.1 Flash Fast` -> `deepseekv41flashfast`, or
// `deepseekvflashfast` without them.
func slug(value string, digits bool) string {
	var b strings.Builder
	for _, r := range strings.ToLower(value) {
		switch {
		case r >= 'a' && r <= 'z':
			b.WriteRune(r)
		case digits && r >= '0' && r <= '9':
			b.WriteRune(r)
		}
	}
	return b.String()
}

func modelsJSON(reports []modelReport) (string, error) {
	free := 0
	for _, report := range reports {
		if report.Free != nil && *report.Free {
			free++
		}
	}
	body, err := json.MarshalIndent(struct {
		Source string        `json:"source"`
		Count  int           `json:"count"`
		Free   int           `json:"free"`
		Models []modelReport `json:"models"`
	}{Source: "account", Count: len(reports), Free: free, Models: reports}, "", "  ")
	if err != nil {
		return "", err
	}
	return string(body), nil
}

func runModels(args []string) int {
	jsonOut := false
	for _, arg := range args {
		switch arg {
		case "--json":
			jsonOut = true
		case "-h", "--help":
			fmt.Println("usage: supd models [--json]")
			return 0
		default:
			return fail(2, "models: unsupported argument: "+arg)
		}
	}
	reports, err := collectModels()
	if err != nil {
		code := 1
		if errors.Is(err, errNoAccountToken) || errors.Is(err, errAccountRejected) {
			code = 2
		}
		return fail(code, "models: "+err.Error())
	}
	if jsonOut {
		text, err := modelsJSON(reports)
		if err != nil {
			return fail(1, "models: cannot encode the catalog: "+err.Error())
		}
		fmt.Println(text)
		return 0
	}
	free := 0
	for _, report := range reports {
		price, state := "-", "unknown"
		if report.Price != nil {
			price = strconv.Itoa(*report.Price)
		}
		if report.Free != nil {
			if *report.Free {
				state = "yes"
			} else {
				state = "no"
			}
		}
		if report.Free != nil && *report.Free {
			free++
		}
		fmt.Printf("model=%s price=%s free=%s\n", report.Name, price, state)
	}
	fmt.Printf("models=%d free=%d source=account\n", len(reports), free)
	return 0
}
