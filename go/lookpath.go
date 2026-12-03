package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

// errNotFound mirrors that function's "executable file not found in $PATH".
var errNotFound = errors.New("executable file not found in $PATH")

// lookPath resolves NAME to an absolute path without faccessat2, which
// Android's seccomp policy forbids (issue #550). It uses os.Stat only.
func lookPath(name string) (string, error) {
	if name == "" {
		return "", errNotFound
	}
	if strings.ContainsRune(name, os.PathSeparator) || strings.ContainsRune(name, '/') {
		st, err := os.Stat(name)
		if err != nil {
			return "", err
		}
		if st.IsDir() || !st.Mode().IsRegular() || st.Mode()&0o111 == 0 {
			return "", errNotFound
		}
		return name, nil
	}
	for _, dir := range filepath.SplitList(os.Getenv("PATH")) {
		if dir == "" {
			dir = "."
		}
		candidate := filepath.Join(dir, name)
		st, err := os.Stat(candidate)
		if err != nil {
			continue
		}
		if st.IsDir() || !st.Mode().IsRegular() || st.Mode()&0o111 == 0 {
			continue
		}
		return candidate, nil
	}
	return "", errNotFound
}
