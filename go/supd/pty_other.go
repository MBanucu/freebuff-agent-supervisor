//go:build !linux

package main

// The browser terminal needs a pty (#593), and this repository only knows how
// to allocate one with Linux's ioctls. The dashboard still serves on anything
// else; the terminal route says why it cannot open.

import "os"

func openPTY() (*os.File, *os.File, error) {
	return nil, nil, errNoPTY
}

func resizePTY(master *os.File, cols, rows int) error {
	return errNoPTY
}
