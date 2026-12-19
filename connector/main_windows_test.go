package main

import (
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
)

func TestWindowsInit(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("APPDATA", dir)
	t.Setenv("LOCALAPPDATA", filepath.Join(dir, "local"))
	for _, path := range []string{filepath.Join(dir, "techat-connector", "config.toml"), filepath.Join(dir, "other folder", "my.toml")} {
		args := []string{"init"}
		if filepath.Base(path) == "my.toml" {
			args = append(args, "--config", path)
		}
		if realMain(args, io.Discard, os.Stderr) != 0 {
			t.Fatal("init failed")
		}
		cfg, err := config.Load(path)
		if err != nil {
			t.Fatal(err)
		}
		if cfg.StateDir != filepath.Join(dir, "local", "techat-connector") || cfg.Servers[0].TokenSource() != "token_file "+filepath.Join(filepath.Dir(path), "techat.token") {
			t.Fatalf("state %s, token %s", cfg.StateDir, cfg.Servers[0].TokenSource())
		}
	}
}
