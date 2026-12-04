package main

// The dashboard's browser assets, embedded (#593). The page is served by the
// daemon on a phone, so a CDN is not something it can assume: xterm.js and its
// fit addon travel in the binary. assets/vendor.json records where each file
// came from and its sha256, and vendor_test.go checks both, so an upgrade is a
// version in that file rather than a file nobody can account for.

import "embed"

//go:embed assets
var dashboardAssets embed.FS
