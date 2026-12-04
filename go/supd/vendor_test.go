package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"testing"
)

// TestVendoredAssetsMatchTheirChecksums is the guard on the one dependency the
// daemon does not build from source (#593). The page runs these bytes on a
// phone, so the file in the repo has to be the file the manifest names: a
// silent edit or a swapped download fails here rather than in a browser.
func TestVendoredAssetsMatchTheirChecksums(t *testing.T) {
	raw, err := dashboardAssets.ReadFile("assets/vendor.json")
	if err != nil {
		t.Fatalf("cannot read the manifest: %v", err)
	}
	var manifest struct {
		Files []struct {
			Name   string `json:"name"`
			URL    string `json:"url"`
			SHA256 string `json:"sha256"`
		} `json:"files"`
	}
	if err := json.Unmarshal(raw, &manifest); err != nil {
		t.Fatalf("cannot read the manifest: %v", err)
	}
	if len(manifest.Files) == 0 {
		t.Fatal("the manifest names no files")
	}
	listed := make(map[string]bool, len(manifest.Files))
	for _, file := range manifest.Files {
		body, err := dashboardAssets.ReadFile("assets/" + file.Name)
		if err != nil {
			t.Errorf("%s is in the manifest but not in the build: %v", file.Name, err)
			continue
		}
		sum := sha256.Sum256(body)
		if got := hex.EncodeToString(sum[:]); got != file.SHA256 {
			t.Errorf("%s is not the file %s names: sha256 is %s", file.Name, file.URL, got)
		}
		listed[file.Name] = true
	}
	entries, err := dashboardAssets.ReadDir("assets")
	if err != nil {
		t.Fatalf("cannot list the assets: %v", err)
	}
	for _, entry := range entries {
		if entry.Name() == "vendor.json" || listed[entry.Name()] {
			continue
		}
		t.Errorf("assets/%s is embedded but the manifest does not name it", entry.Name())
	}
}
