//go:build !windows

package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"syscall"
)

var stopSignals = []os.Signal{syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP}

const modeNote = " (mode 0600)"

func warnDir(path string, stderr io.Writer) {
	dir := filepath.Dir(path)
	if info, err := os.Stat(dir); err == nil && info.Mode().Perm()&0o022 != 0 {
		fmt.Fprintf(stderr, "warning: other users can write to %s (mode %04o), so they could replace the config; run `chmod go-w %s`\n", dir, info.Mode().Perm(), dir)
	}
}
