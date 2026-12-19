//go:build !windows

package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/fakeapi"
)

const testToken = "tcc_MainTestTokenNeverInALogLine0123456789xyz"

// TestMain lets the test binary act as the connector, so a test can run it as
// a real process and kill it.
func TestMain(m *testing.M) {
	if os.Getenv("TECHAT_CONNECTOR_TEST_MAIN") == "1" {
		os.Exit(realMain(os.Args[1:], os.Stdout, os.Stderr))
	}
	os.Exit(m.Run())
}

type setup struct {
	dir, folder, tokenFile, config string
}

// newSetup writes a config for server url with the given command and token.
func newSetup(t *testing.T, url, token string, command string) setup {
	t.Helper()
	dir := t.TempDir()
	s := setup{dir: dir, folder: filepath.Join(dir, "work"), tokenFile: filepath.Join(dir, "token"), config: filepath.Join(dir, "config.toml")}
	os.MkdirAll(s.folder, 0o700)
	os.WriteFile(s.tokenFile, []byte(token+"\n"), 0o600)
	s.write(t, fmt.Sprintf(`state_dir = %q

[[servers]]
name = "techat"
url = %q
token_file = %q

[[servers.agents]]
name = "Claude"
command = [%q]

[[servers.agents.scopes]]
kind = "room"
slug = "website"
folder = %q
`, filepath.Join(dir, "state"), url, s.tokenFile, command, s.folder))
	return s
}

func (s setup) write(t *testing.T, body string) {
	t.Helper()
	if err := os.WriteFile(s.config, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func run(args ...string) (int, string, string) {
	var out, errb bytes.Buffer
	code := realMain(args, &out, &errb)
	return code, out.String(), errb.String()
}

func TestUsageAndVersion(t *testing.T) {
	if code, _, _ := run(); code != 2 {
		t.Errorf("no command: exit %d, want 2", code)
	}
	if code, _, errs := run("start"); code != 2 || !strings.Contains(errs, "unknown command") {
		t.Errorf("unknown command: exit %d %q", code, errs)
	}
	if code, _, _ := run("run", "--nope"); code != 2 {
		t.Errorf("unknown flag: exit %d, want 2", code)
	}
	if code, out, _ := run("version"); code != 0 || !strings.HasPrefix(out, "techat-connector ") {
		t.Errorf("version: exit %d %q", code, out)
	}
}

func TestInitWritesAPrivateSampleOnce(t *testing.T) {
	path := filepath.Join(t.TempDir(), "techat-connector", "config.toml")
	if code, out, errs := run("init", "--config", path); code != 0 || !strings.Contains(out, path) {
		t.Fatalf("exit %d %q %q", code, out, errs)
	}
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("mode %v %v, want 0600", info.Mode().Perm(), err)
	}
	os.WriteFile(path, []byte("# mine\n"), 0o600)
	if code, _, errs := run("init", "--config", path); code != 1 || !strings.Contains(errs, "already exists") {
		t.Errorf("second init: exit %d %q", code, errs)
	}
	if b, _ := os.ReadFile(path); string(b) != "# mine\n" {
		t.Error("init overwrote an existing config")
	}
}

func TestInitNamesTheTokenFileBesideTheConfigItWrote(t *testing.T) {
	// The default path: under XDG_CONFIG_HOME on Linux, rather than
	// ~/.config; in ~/Library/Application Support on macOS.
	xdg := filepath.Join(t.TempDir(), "xdg")
	home := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", xdg)
	t.Setenv("HOME", home)
	code, out, errs := run("init")
	if code != 0 {
		t.Fatalf("exit %d %q %q", code, out, errs)
	}
	path, err := config.DefaultPath()
	if err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("init did not write %s: %v (%q)", path, err, out)
	}
	token := filepath.Join(filepath.Dir(path), "techat.token")
	if rest, ok := strings.CutPrefix(token, home+"/"); ok {
		token = "~/" + rest
	}
	want := fmt.Sprintf("token_file = %q", token)
	if !strings.Contains(string(b), want) || strings.Contains(string(b), "~/.config/") {
		t.Errorf("the sample's token_file is not beside the config; want %s in:\n%s", want, b)
	}

	// --config somewhere under the home folder: written with ~.
	path = filepath.Join(home, "conf", "connector.toml")
	if code, _, errs := run("init", "--config", path); code != 0 {
		t.Fatalf("exit %d %q", code, errs)
	}
	if b, _ := os.ReadFile(path); !strings.Contains(string(b), `token_file = "~/conf/techat.token"`) {
		t.Errorf("want token_file under ~/conf in:\n%s", b)
	}
}

func TestInitWarnsAboutAFolderOthersCanWrite(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "shared")
	os.Mkdir(dir, 0o777)
	os.Chmod(dir, 0o777)
	path := filepath.Join(dir, "config.toml")
	code, _, errs := run("init", "--config", path)
	if code != 0 || !strings.Contains(errs, "warning: other users can write to "+dir) {
		t.Errorf("exit %d %q", code, errs)
	}
	if _, err := os.Stat(path); err != nil {
		t.Error("init did not write the config")
	}
}

func TestRunRefusesATokenFileOthersCanRead(t *testing.T) {
	s := newSetup(t, "http://127.0.0.1:1", testToken, "/bin/sh")
	os.Chmod(s.tokenFile, 0o644)
	if code, _, errs := run("run", "--config", s.config); code != 2 || !strings.Contains(errs, "chmod 600 "+s.tokenFile) {
		t.Errorf("exit %d %q", code, errs)
	}
}

// TestRunEndsWithAStatusThatSaysWhetherToRestart: a config mistake and a
// refused token each have their own exit status, and the service files keep
// systemd and launchd from starting the connector again and again over them.
func TestRunEndsWithAStatusThatSaysWhetherToRestart(t *testing.T) {
	f := fakeapi.New(testToken)
	defer f.Close()

	s := newSetup(t, f.URL, "tcc_RevokedToken", "/bin/sh")
	code, _, errs := run("run", "--config", s.config)
	if code != 3 || !strings.Contains(errs, "every server refused its connector token") {
		t.Errorf("refused token: exit %d %q, want 3", code, errs)
	}

	for name, spoil := range map[string]func(s setup){
		"no config":   func(s setup) { os.Remove(s.config) },
		"unknown key": func(s setup) { appendTo(t, s.config, "colour = \"red\"\n") },
		"no token":    func(s setup) { os.Remove(s.tokenFile) },
	} {
		s := newSetup(t, f.URL, testToken, "/bin/sh")
		spoil(s)
		if code, _, errs := run("run", "--config", s.config); code != 2 {
			t.Errorf("%s: exit %d %q, want 2", name, code, errs)
		}
	}

	for file, want := range map[string]string{
		"contrib/techat-connector.service": "\nRestartPreventExitStatus=2 3\n",
		"contrib/techat.connector.plist":   "<key>ThrottleInterval</key>\n  <integer>300</integer>",
	} {
		if b, err := os.ReadFile(file); err != nil || !strings.Contains(string(b), want) {
			t.Errorf("%s does not hold %q (%v)", file, want, err)
		}
	}
}

func TestCheck(t *testing.T) {
	f := fakeapi.New(testToken)
	defer f.Close()
	good := func(t *testing.T) setup { return newSetup(t, f.URL, testToken, "/bin/sh") }

	t.Run("ok", func(t *testing.T) {
		s := good(t)
		code, out, errs := run("check", "--config", s.config)
		if code != 0 || !strings.Contains(out, "accepted the token") {
			t.Errorf("exit %d %q %q", code, out, errs)
		}
	})

	mistakes := []struct {
		name string
		edit func(t *testing.T, s setup)
		want string
	}{
		{"unreadable", func(t *testing.T, s setup) { os.Remove(s.config) }, "no config file"},
		{"unknown key", func(t *testing.T, s setup) { appendTo(t, s.config, "colour = \"red\"\n") }, "unknown key"},
		{"relative folder", func(t *testing.T, s setup) { replaceIn(t, s.config, s.folder, "work") }, "relative path"},
		{"command as one string", func(t *testing.T, s setup) { replaceIn(t, s.config, `["/bin/sh"]`, `"/bin/sh -c true"`) }, "not one string"},
		{"folder missing", func(t *testing.T, s setup) { os.Remove(s.folder) }, "no such file"},
		{"folder is a file", func(t *testing.T, s setup) { os.Remove(s.folder); os.WriteFile(s.folder, nil, 0o600) }, "is not a folder"},
		{"program not found", func(t *testing.T, s setup) { replaceIn(t, s.config, "/bin/sh", "/no/such/program") }, "not found"},
		{"token file missing", func(t *testing.T, s setup) { os.Remove(s.tokenFile) }, "cannot read token_file"},
		{"token env unset", func(t *testing.T, s setup) {
			replaceIn(t, s.config, fmt.Sprintf("token_file = %q", s.tokenFile), `token_env = "TECHAT_TEST_UNSET_TOKEN"`)
		}, "TECHAT_TEST_UNSET_TOKEN is empty or unset"},
		{"token file others can read", func(t *testing.T, s setup) { os.Chmod(s.tokenFile, 0o644) }, "chmod 600 "},
		{"token in a readable file", func(t *testing.T, s setup) {
			replaceIn(t, s.config, fmt.Sprintf("token_file = %q", s.tokenFile), fmt.Sprintf("token = %q", testToken))
			os.Chmod(s.config, 0o644)
		}, "chmod 600"},
	}
	for _, m := range mistakes {
		t.Run(m.name, func(t *testing.T) {
			s := good(t)
			m.edit(t, s)
			code, _, errs := run("check", "--config", s.config)
			if code != 2 || !strings.Contains(errs, m.want) {
				t.Errorf("exit %d %q, want 2 with %q", code, errs, m.want)
			}
			if strings.Contains(errs, testToken) {
				t.Error("check printed the token")
			}
		})
	}

	t.Run("{text} not after --", func(t *testing.T) {
		s := good(t)
		body, _ := os.ReadFile(s.config)
		bare := strings.Replace(string(body), `command = ["/bin/sh"]`, `command = ["/bin/sh", "-c", "{text}"]`, 1)
		s.write(t, bare)
		code, out, errs := run("check", "--config", s.config)
		if code != 0 || !strings.Contains(errs, `warning: `+s.config) || !strings.Contains(errs, `{text} is not after "--"`) {
			t.Errorf("exit %d %q %q", code, out, errs)
		}
		s.write(t, strings.Replace(string(body), `command = ["/bin/sh"]`, `command = ["/bin/sh", "--", "{text}"]`, 1))
		if code, _, errs := run("check", "--config", s.config); code != 0 || strings.Contains(errs, "warning") {
			t.Errorf("with --: exit %d %q", code, errs)
		}
	})

	t.Run("refused token", func(t *testing.T) {
		s := newSetup(t, f.URL, "tcc_RevokedToken", "/bin/sh")
		code, _, errs := run("check", "--config", s.config)
		if code != 1 || !strings.Contains(errs, "was refused") || !strings.Contains(errs, s.tokenFile) {
			t.Errorf("exit %d %q", code, errs)
		}
	})
	t.Run("unreachable", func(t *testing.T) {
		s := newSetup(t, "http://127.0.0.1:1", testToken, "/bin/sh")
		if code, _, errs := run("check", "--config", s.config); code != 1 || !strings.Contains(errs, "cannot reach") {
			t.Errorf("exit %d %q", code, errs)
		}
	})
}

func appendTo(t *testing.T, path, s string) {
	b, _ := os.ReadFile(path)
	os.WriteFile(path, append(b, s...), 0o600)
}

func replaceIn(t *testing.T, path, old, new string) {
	b, _ := os.ReadFile(path)
	if !bytes.Contains(b, []byte(old)) {
		t.Fatalf("%q not in config", old)
	}
	os.WriteFile(path, bytes.ReplaceAll(b, []byte(old), []byte(new)), 0o600)
}

// lockedBuffer is a buffer safe to read while a process writes to it.
type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}

func (l *lockedBuffer) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.String()
}

// connector is the connector running as its own process.
type connector struct {
	cmd *exec.Cmd
	log *lockedBuffer
}

func startConnector(t *testing.T, config string) *connector {
	t.Helper()
	c := &connector{log: &lockedBuffer{}}
	c.cmd = exec.Command(os.Args[0], "run", "--config", config)
	c.cmd.Env = append(os.Environ(), "TECHAT_CONNECTOR_TEST_MAIN=1")
	c.cmd.Stderr = c.log
	if err := c.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.cmd.Process.Kill(); c.cmd.Wait() })
	return c
}

// TestRestartMidRequestDoesNotStartItAgain kills the connector while a
// session runs, starts it again, and checks the request is reported ended
// and never run a second time, even if the server hands it out again.
func TestRestartMidRequestDoesNotStartItAgain(t *testing.T) {
	for _, rehand := range []bool{false, true} {
		t.Run(fmt.Sprintf("handed out again %v", rehand), func(t *testing.T) {
			f := fakeapi.New(testToken)
			defer f.Close()
			dir := t.TempDir()
			script := filepath.Join(dir, "session.sh")
			os.WriteFile(script, []byte(fmt.Sprintf("#!/bin/sh\necho $$ >> %q\nexec sleep 30\n", filepath.Join(dir, "runs"))), 0o700)
			s := newSetup(t, f.URL, testToken, script)

			text := "a request that must run once"
			id := f.Add(fakeapi.Work{AgentID: 7, AgentName: "Claude", Scope: fakeapi.Room(3, "website"),
				Source: fakeapi.Message(f.URL, 90, 88, "website"), Text: text})

			first := startConnector(t, s.config)
			if !f.WaitFor(10*time.Second, func() bool { return countLines(filepath.Join(dir, "runs")) == 1 }) {
				t.Fatalf("the first connector did not run it:\n%s", first.log)
			}
			pid := firstPid(t, filepath.Join(dir, "runs"))
			t.Cleanup(func() { syscall.Kill(-pid, syscall.SIGKILL) })
			// The connector saves the session's process and start time just
			// after starting it, and a restart stops only a session it can
			// identify: kill the connector once that is saved, not in the
			// moment between (which a slow machine makes long enough to hit).
			saved := func() bool {
				b, _ := os.ReadFile(filepath.Join(s.dir, "state", "state.json"))
				return strings.Contains(string(b), `"start_time"`)
			}
			if !f.WaitFor(10*time.Second, saved) {
				t.Fatalf("the first connector did not save the session it started:\n%s", first.log)
			}
			first.cmd.Process.Signal(syscall.SIGKILL)
			first.cmd.Wait()
			if rehand {
				f.Requeue(id)
			}

			second := startConnector(t, s.config)
			if rehand {
				if !f.WaitFor(10*time.Second, func() bool { return f.Item(id).HandedOut }) {
					t.Fatalf("the second connector did not take it again:\n%s", second.log)
				}
				time.Sleep(500 * time.Millisecond)
			} else if !f.WaitFor(10*time.Second, func() bool { return f.Item(id).Status == "failed" }) {
				t.Fatalf("not reported after the restart: %+v\n%s", f.Item(id), second.log)
			}
			if !f.WaitFor(5*time.Second, func() bool { return syscall.Kill(pid, 0) != nil }) {
				t.Errorf("the session %d left by the killed connector is still running", pid)
			}
			if !strings.Contains(second.log.String(), "stopping what is left of it") {
				t.Errorf("the log does not say the old session was stopped:\n%s", second.log)
			}
			second.cmd.Process.Signal(syscall.SIGTERM)
			if err := second.cmd.Wait(); err != nil {
				t.Errorf("the connector did not exit cleanly on SIGTERM: %v", err)
			}

			it := f.Item(id)
			if n := countLines(filepath.Join(dir, "runs")); n != 1 || it.Started != 1 {
				t.Errorf("ran %d times, started %d times; want once each", n, it.Started)
			}
			if !rehand && (it.ExitStatus == nil || *it.ExitStatus != 125) {
				t.Errorf("got %+v, want failed with exit status 125", it)
			}
			if rehand && !strings.Contains(second.log.String(), "started this request once already") {
				t.Errorf("the log does not say why it was not started:\n%s", second.log)
			}
			for _, log := range []string{first.log.String(), second.log.String()} {
				if strings.Contains(log, testToken) || strings.Contains(log, text) {
					t.Errorf("a log holds the token or the text:\n%s", log)
				}
			}
		})
	}
}

// TestSIGHUPStopsCleanly: a closed terminal stops the session and reports it.
func TestSIGHUPStopsCleanly(t *testing.T) {
	f := fakeapi.New(testToken)
	defer f.Close()
	dir := t.TempDir()
	script := filepath.Join(dir, "session.sh")
	os.WriteFile(script, []byte(fmt.Sprintf("#!/bin/sh\necho $$ >> %q\nexec sleep 30\n", filepath.Join(dir, "runs"))), 0o700)
	s := newSetup(t, f.URL, testToken, script)
	id := f.Add(fakeapi.Work{AgentID: 7, AgentName: "Claude", Scope: fakeapi.Room(3, "website"), Text: "hang up on me"})

	c := startConnector(t, s.config)
	if !f.WaitFor(10*time.Second, func() bool { return countLines(filepath.Join(dir, "runs")) == 1 }) {
		t.Fatalf("it did not run:\n%s", c.log)
	}
	pid := firstPid(t, filepath.Join(dir, "runs"))
	t.Cleanup(func() { syscall.Kill(-pid, syscall.SIGKILL) })
	c.cmd.Process.Signal(syscall.SIGHUP)
	if err := c.cmd.Wait(); err != nil {
		t.Errorf("the connector did not exit cleanly on SIGHUP: %v\n%s", err, c.log)
	}
	if syscall.Kill(pid, 0) == nil {
		t.Error("the session outlived the connector")
	}
	if it := f.Item(id); it.Status != "failed" || it.ExitStatus == nil || *it.ExitStatus != 125 {
		t.Errorf("got %+v, want failed with exit status 125", it)
	}
}

func countLines(path string) int {
	b, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	return strings.Count(string(b), "\n")
}

func firstPid(t *testing.T, path string) int {
	b, _ := os.ReadFile(path)
	pid, err := strconv.Atoi(strings.TrimSpace(strings.SplitN(string(b), "\n", 2)[0]))
	if err != nil {
		t.Fatal(err)
	}
	return pid
}
