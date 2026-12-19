// Command techat-connector runs on a person's own machine, takes work
// requests for their agents from techat (or another app that speaks the
// connector API) and starts each agent's session in the folder its local
// config names.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/logx"
	"github.com/Lipford-Dutch/techat/connector/internal/worker"
)

// version is set at build time with -ldflags "-X main.version=...".
var version = "dev"

// Exit codes.
const (
	exitOK      = 0
	exitFailure = 1
	exitUsage   = 2
	exitRefused = 3 // run: every server refused its token
)

const usage = `techat-connector starts your agents' sessions when someone asks them to work.

Usage:
  techat-connector init    [--config PATH]   write a commented sample config (mode 0600)
  techat-connector check   [--config PATH]   check the config and each server's token
  techat-connector run     [--config PATH]   take work requests and run them
  techat-connector version                   print the version

The config is at %s unless --config says otherwise.
Exit status: 0 ok, 1 a failure, 2 a usage or config error, 3 (run) every
server refused its token. Starting it again after 2 or 3 changes nothing
until the config or the token is put right.
`

func main() {
	os.Exit(realMain(os.Args[1:], os.Stdout, os.Stderr))
}

// realMain runs one command and returns its exit code.
func realMain(args []string, stdout, stderr io.Writer) int {
	defPath, defErr := config.DefaultPath()
	if len(args) == 0 {
		fmt.Fprintf(stderr, usage, displayPath(defPath))
		return exitUsage
	}
	cmd := args[0]
	switch cmd {
	case "help", "-h", "--help":
		fmt.Fprintf(stdout, usage, displayPath(defPath))
		return exitOK
	case "version", "--version":
		fmt.Fprintf(stdout, "techat-connector %s\n", version)
		return exitOK
	case "init", "check", "run":
	default:
		fmt.Fprintf(stderr, "techat-connector: unknown command %q; run `techat-connector help`\n", cmd)
		return exitUsage
	}

	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	fs.SetOutput(stderr)
	path := fs.String("config", "", "path to the config file")
	if err := fs.Parse(args[1:]); err != nil {
		return exitUsage
	}
	if fs.NArg() > 0 {
		fmt.Fprintf(stderr, "techat-connector %s: unexpected %q; run `techat-connector help`\n", cmd, fs.Arg(0))
		return exitUsage
	}
	if *path == "" {
		if defErr != nil {
			fmt.Fprintf(stderr, "techat-connector: %v\n", defErr)
			return exitUsage
		}
		*path = defPath
	}

	switch cmd {
	case "init":
		return runInit(*path, stdout, stderr)
	case "check":
		return runCheck(*path, stdout, stderr)
	default:
		return runRun(*path, stderr)
	}
}

func displayPath(p string) string {
	if p == "" {
		return "(no default on this system)"
	}
	return p
}

func runInit(path string, stdout, stderr io.Writer) int {
	dir := filepath.Dir(path)
	if info, err := os.Stat(dir); err == nil && info.Mode().Perm()&0o022 != 0 {
		fmt.Fprintf(stderr, "warning: other users can write to %s (mode %04o), so they could replace the config; run `chmod go-w %s`\n", dir, info.Mode().Perm(), dir)
	}
	if err := config.WriteSample(path); err != nil {
		fmt.Fprintf(stderr, "techat-connector init: %v\n", err)
		return exitFailure
	}
	fmt.Fprintf(stdout, "Wrote a sample config to %s (mode 0600).\nEdit it, then run `techat-connector check`.\n", path)
	return exitOK
}

func runCheck(path string, stdout, stderr io.Writer) int {
	cfg, err := config.Load(path)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return exitUsage
	}
	if problems := cfg.CheckLocal(); len(problems) > 0 {
		for _, p := range problems {
			fmt.Fprintln(stderr, p)
		}
		return exitUsage
	}
	for _, w := range cfg.Warnings() {
		fmt.Fprintf(stderr, "warning: %s\n", w)
	}
	code := exitOK
	for _, s := range cfg.Servers {
		tok, _ := s.Token() // CheckLocal resolved it
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		res, err := api.New(s.URL, tok, version).WithMachine(api.Hostname()).Ping(ctx)
		cancel()
		switch {
		case err != nil:
			fmt.Fprintf(stderr, "server %q: cannot reach %s: %v\n", s.Name, s.URL, err)
			code = exitFailure
		case res.Status == 401:
			fmt.Fprintf(stderr, "server %q: the token from %s was refused; make a new connector token on your profile and put it there\n", s.Name, s.TokenSource())
			code = exitFailure
		case res.Status == 404 || res.Status == 200:
			extra := ""
			if res.Has(api.FeatureAgentIDs) {
				extra = "; it takes work per agent"
			}
			fmt.Fprintf(stdout, "server %q: %s accepted the token%s\n", s.Name, s.URL, extra)
		default:
			fmt.Fprintf(stderr, "server %q: %s answered %d; is this the server's address?\n", s.Name, s.URL, res.Status)
			code = exitFailure
		}
	}
	if code == exitOK {
		fmt.Fprintf(stdout, "%s is ready; start with `techat-connector run --config %s`\n", path, path)
	}
	return code
}

func runRun(path string, stderr io.Writer) int {
	cfg, err := config.Load(path)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return exitUsage
	}
	// SIGHUP (a closed terminal) stops it cleanly too.
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	go func() {
		<-ctx.Done()
		stop() // a second signal ends the connector at once
	}()

	err = worker.Run(ctx, cfg, worker.Options{Version: version}, logx.New(stderr))
	var ce worker.ConfigError
	switch {
	case err == nil:
		return exitOK
	case errors.As(err, &ce):
		fmt.Fprintf(stderr, "techat-connector: %v\n", err)
		return exitUsage
	case errors.Is(err, worker.ErrAllRefused):
		fmt.Fprintf(stderr, "techat-connector: %v\n", err)
		return exitRefused
	default:
		fmt.Fprintf(stderr, "techat-connector: %v\n", err)
		return exitFailure
	}
}
