// Package worker is the connector's loop: for each server, take a work
// request, start the agent's command in the mapped folder, watch for a
// cancel, and report how it ended.
package worker

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/logx"
	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

// Options tunes timings; tests shorten them. Zero values take the defaults.
type Options struct {
	Version         string
	Machine         string        // sent as X-Connector-Machine (the host name)
	Wait            int           // seconds a take may wait on the server (25)
	PartialWait     int           // seconds a take may wait while some agents are busy (5)
	ProgressEvery   time.Duration // how often a running session reports progress (60s)
	PollEvery       time.Duration // how often a running request is read back (5s)
	BackoffBase     time.Duration // first retry delay when a server is unreachable (1s)
	BackoffMax      time.Duration // longest retry delay (60s)
	MinTakeInterval time.Duration // a take answered 204 sooner than this backs off (1s)
	StartedWindow   time.Duration // how long to keep trying to report started (60s)
	ReportTimeout   time.Duration // how long reports may take while stopping (10s)
	ReportGiveUp    time.Duration // how long after a session ends to keep reporting it (12h)
}

func (o *Options) defaults() {
	set := func(d *time.Duration, v time.Duration) {
		if *d == 0 {
			*d = v
		}
	}
	if o.Wait == 0 {
		o.Wait = 25
	}
	if o.PartialWait == 0 {
		o.PartialWait = 5
	}
	if o.Version == "" {
		o.Version = "dev"
	}
	if o.Machine = api.MachineName(o.Machine); o.Machine == "" {
		o.Machine = api.Hostname()
	}
	set(&o.PollEvery, 5*time.Second)
	set(&o.ProgressEvery, 60*time.Second)
	set(&o.BackoffBase, time.Second)
	set(&o.BackoffMax, 60*time.Second)
	set(&o.MinTakeInterval, time.Second)
	set(&o.StartedWindow, 60*time.Second)
	set(&o.ReportTimeout, 10*time.Second)
	set(&o.ReportGiveUp, 12*time.Hour)
}

// ConfigError is a problem with the config or a token source, found before
// any work starts.
type ConfigError struct{ Err error }

func (e ConfigError) Error() string { return e.Err.Error() }

// ErrAllRefused is returned when every server refused its token.
var ErrAllRefused = errors.New("every server refused its connector token; nothing left to serve")

// Run serves every server in cfg until ctx is cancelled, then stops the
// sessions it started and reports what it can.
func Run(ctx context.Context, cfg *config.Config, opts Options, log *logx.Logger) error {
	opts.defaults()

	var tokens, tokenEnvs []string
	clients := make([]*api.Client, len(cfg.Servers))
	for i, s := range cfg.Servers {
		tok, err := s.Token()
		if err != nil {
			return ConfigError{err}
		}
		tokens = append(tokens, tok)
		if s.TokenEnv() != "" {
			tokenEnvs = append(tokenEnvs, s.TokenEnv())
		}
		clients[i] = api.New(s.URL, tok, opts.Version).WithMachine(opts.Machine)
	}

	store, err := state.Open(cfg.StateDir)
	if err != nil {
		return err
	}
	defer store.Close()
	sessions := filepath.Join(cfg.StateDir, "sessions")
	if err := os.MkdirAll(sessions, 0o700); err != nil {
		return fmt.Errorf("cannot make %s: %w", sessions, err)
	}
	pruneOutput(sessions, 14*24*time.Hour)

	log.Event("", "", "techat-connector %s serving %d server(s) as machine %s; config %s; state %s", opts.Version, len(cfg.Servers), logx.Quote(opts.Machine), cfg.Path, cfg.StateDir)
	for _, p := range cfg.CheckLocal() {
		log.Event("", "", "warning: %s", p)
	}
	for _, p := range cfg.Warnings() {
		log.Event("", "", "warning: %s", p)
	}

	var wg sync.WaitGroup
	refused := make([]bool, len(cfg.Servers))
	for i, s := range cfg.Servers {
		l := &serverLoop{
			cfg: s, client: clients[i], store: store, log: log, opts: opts,
			tokens: tokens, tokenEnvs: tokenEnvs, sessions: sessions, outputMax: cfg.SessionLogMax,
			slots: newSlots(s.Agents), kick: make(chan struct{}, 1),
		}
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			refused[i] = l.run(ctx)
		}(i)
	}
	wg.Wait()

	if ctx.Err() == nil {
		for _, r := range refused {
			if !r {
				return nil
			}
		}
		return ErrAllRefused
	}
	log.Event("", "", "stopped")
	return nil
}

// pruneOutput removes session output older than age.
func pruneOutput(dir string, age time.Duration) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-age)
	for _, e := range entries {
		if info, err := e.Info(); err == nil && info.ModTime().Before(cutoff) {
			os.Remove(filepath.Join(dir, e.Name()))
		}
	}
}
