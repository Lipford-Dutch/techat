package worker

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/fakeapi"
	"github.com/Lipford-Dutch/techat/connector/internal/logx"
)

const testToken = "tcc_TestTokenThatMustNeverBeLogged0123456789abc"

// syncBuffer is a log sink safe for concurrent writes.
type syncBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *syncBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.Write(p)
}

func (s *syncBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.b.String()
}

// harness runs the connector in-process against one or more fakes.
type harness struct {
	t      *testing.T
	dir    string
	folder string // the folder rooms map to
	rec    string // where test commands record what they saw
	log    *syncBuffer
	top    string // extra top-level config lines
	texts  []string
	cancel context.CancelFunc
	done   chan error
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	dir := t.TempDir()
	h := &harness{t: t, dir: dir, folder: filepath.Join(dir, "work"), rec: filepath.Join(dir, "rec"), log: &syncBuffer{}}
	for _, d := range []string{h.folder, h.rec} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(h.checkLog)
	return h
}

// script writes an executable shell script and returns its path.
func (h *harness) script(name, body string) string {
	h.t.Helper()
	if runtime.GOOS == "windows" {
		h.t.Skip("requires a POSIX shell script")
	}
	path := filepath.Join(h.dir, name)
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"+body), 0o700); err != nil {
		h.t.Fatal(err)
	}
	return path
}

// recorder is a command that saves its folder, arguments, standard input
// and environment under rec/<pid>/ and then runs extra.
func (h *harness) recorder(extra string) string {
	if runtime.GOOS == "windows" {
		h.t.Setenv("TECHAT_TEST_RECORD", h.rec)
		return os.Args[0]
	}
	return h.script("record.sh", fmt.Sprintf(`d=%q/$$
mkdir -p "$d"
pwd -P > "$d/pwd"
cat > "$d/stdin"
if [ $# -gt 0 ]; then printf '%%s\0' "$@"; fi > "$d/args"
env > "$d/env"
%s
`, h.rec, extra))
}

// runs lists the folders the recorder made, one per run.
func (h *harness) runs() []string {
	entries, _ := os.ReadDir(h.rec)
	var out []string
	for _, e := range entries {
		if e.IsDir() {
			out = append(out, filepath.Join(h.rec, e.Name()))
		}
	}
	return out
}

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// serverTOML is one [[servers]] table with the given agents.
func (h *harness) serverTOML(name string, f *fakeapi.Server, token string, agents string) string {
	tokenFile := filepath.Join(h.dir, name+".token")
	if err := os.WriteFile(tokenFile, []byte(token+"\n"), 0o600); err != nil {
		h.t.Fatal(err)
	}
	return fmt.Sprintf("[[servers]]\nname = %q\nurl = %q\ntoken_file = %q\n%s\n", name, f.URL, tokenFile, agents)
}

// agentTOML is one agent mapping the room "website" to the harness folder.
func (h *harness) agentTOML(name string, command []string, extra string) string {
	q := make([]string, len(command))
	for i, c := range command {
		q[i] = fmt.Sprintf("%q", c)
	}
	return fmt.Sprintf(`[[servers.agents]]
name = %q
command = [%s]
stop_grace_seconds = 2
%s
[[servers.agents.scopes]]
kind = "room"
slug = "website"
folder = %q
`, name, strings.Join(q, ", "), extra, h.folder)
}

func (h *harness) config(servers ...string) *config.Config {
	h.t.Helper()
	path := filepath.Join(h.dir, "config.toml")
	body := fmt.Sprintf("state_dir = %q\n%s\n%s", filepath.Join(h.dir, "state"), h.top, strings.Join(servers, "\n"))
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		h.t.Fatal(err)
	}
	cfg, err := config.Load(path)
	if err != nil {
		h.t.Fatalf("config: %v\n%s", err, body)
	}
	return cfg
}

// newFake starts a fake API that closes after the connector stops (cleanups
// run last first), so closing never waits on a long take.
func newFake(t *testing.T, token string) *fakeapi.Server {
	f := fakeapi.New(token)
	t.Cleanup(f.Close)
	return f
}

func fastOptions() Options {
	return Options{
		Wait: 1, PollEvery: 50 * time.Millisecond, BackoffBase: 20 * time.Millisecond,
		BackoffMax: 200 * time.Millisecond, MinTakeInterval: 50 * time.Millisecond,
		StartedWindow: 2 * time.Second, ReportTimeout: 2 * time.Second,
	}
}

// start runs the connector until stop or the end of the test.
func (h *harness) start(cfg *config.Config, opts Options) {
	ctx, cancel := context.WithCancel(context.Background())
	h.cancel, h.done = cancel, make(chan error, 1)
	go func() { h.done <- Run(ctx, cfg, opts, logx.New(h.log)) }()
	h.t.Cleanup(func() { h.stop() })
}

// stop cancels the connector and waits for Run to return.
func (h *harness) stop() error {
	if h.cancel == nil {
		return nil
	}
	h.cancel()
	h.cancel = nil
	select {
	case err := <-h.done:
		return err
	case <-time.After(10 * time.Second):
		h.t.Fatal("the connector did not stop within 10s")
		return nil
	}
}

// add queues a request on f and remembers its text for the log check.
func (h *harness) add(f *fakeapi.Server, w fakeapi.Work) int64 {
	h.texts = append(h.texts, w.Text)
	return f.Add(w)
}

// room is a request for agent in the room "website" of f.
func room(agent, text string, f *fakeapi.Server) fakeapi.Work {
	return fakeapi.Work{AgentID: 7, AgentName: agent, Scope: fakeapi.Room(3, "website"),
		Source: fakeapi.Message(f.URL, 90, 88, "website"), Text: text}
}

// waitStatus waits for a request to reach status.
func (h *harness) waitStatus(f *fakeapi.Server, id int64, status string) fakeapi.Item {
	h.t.Helper()
	if !f.WaitFor(10*time.Second, func() bool { return f.Item(id).Status == status }) {
		h.t.Fatalf("request %d is %q, want %q\nlog:\n%s", id, f.Item(id).Status, status, h.log)
	}
	return f.Item(id)
}

// checkLog fails the test if the log holds a token or a request's text.
func (h *harness) checkLog() {
	log := h.log.String()
	if strings.Contains(log, testToken) || strings.Contains(log, "tcc_") {
		h.t.Errorf("the log holds a token:\n%s", log)
	}
	for _, text := range h.texts {
		for _, line := range strings.Split(text, "\n") {
			if line = strings.TrimSpace(line); len(line) >= 6 && strings.Contains(log, line) {
				h.t.Errorf("the log holds request text %q:\n%s", line, log)
			}
		}
	}
}
