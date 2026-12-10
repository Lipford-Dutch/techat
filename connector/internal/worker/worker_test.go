package worker

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/fakeapi"
)

// envMap reads a recorded `env` file. Values here are one line each.
func envMap(t *testing.T, path string) map[string]string {
	m := map[string]string{}
	for _, line := range strings.Split(read(t, path), "\n") {
		if k, v, ok := strings.Cut(line, "="); ok {
			m[k] = v
		}
	}
	return m
}

func realPath(t *testing.T, p string) string {
	r, err := filepath.EvalSymlinks(p)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func TestRunsMappedCommandWithTextOnStdin(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	text := "Fix the sign-in page\n\nThe button does nothing."
	id := h.add(f, room("Claude", text, f))
	it := h.waitStatus(f, id, "finished")
	if it.ExitStatus == nil || *it.ExitStatus != 0 || it.Started != 1 {
		t.Fatalf("got %+v", it)
	}
	runs := h.runs()
	if len(runs) != 1 {
		t.Fatalf("ran %d times, want 1", len(runs))
	}
	if got := strings.TrimSpace(read(t, filepath.Join(runs[0], "pwd"))); got != realPath(t, h.folder) {
		t.Errorf("ran in %s, want %s", got, h.folder)
	}
	if got := read(t, filepath.Join(runs[0], "stdin")); got != text {
		t.Errorf("stdin = %q, want %q", got, text)
	}
	if got := read(t, filepath.Join(runs[0], "args")); got != "" {
		t.Errorf("args = %q, want none", got)
	}
	env := envMap(t, filepath.Join(runs[0], "env"))
	want := map[string]string{
		"TECHAT_URL": f.URL, "TECHAT_ROOM": "website", "TECHAT_THREAD": "88",
		"TECHAT_WORK_ID": strconv.FormatInt(id, 10), "CONNECTOR_SERVER_URL": f.URL,
		"CONNECTOR_WORK_ID": strconv.FormatInt(id, 10), "CONNECTOR_SCOPE_KIND": "room",
		"CONNECTOR_SCOPE_ID": "3", "CONNECTOR_SOURCE_URL": f.URL + "/rooms/website/threads/88",
	}
	for k, v := range want {
		if env[k] != v {
			t.Errorf("%s = %q, want %q", k, env[k], v)
		}
	}
	if strings.Contains(read(t, filepath.Join(runs[0], "env")), testToken) {
		t.Error("the session's environment holds the connector token")
	}
}

func TestTextAsOneArgument(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken,
		h.agentTOML("Claude", []string{h.recorder(""), "-p", "--", "{text}"}, ""))), fastOptions())

	text := "two words\nand a line"
	id := h.add(f, room("Claude", text, f))
	h.waitStatus(f, id, "finished")
	runs := h.runs()
	if got, want := read(t, filepath.Join(runs[0], "args")), "-p\x00--\x00"+text+"\x00"; got != want {
		t.Errorf("args = %q, want %q", got, want)
	}
	if got := read(t, filepath.Join(runs[0], "stdin")); got != "" {
		t.Errorf("stdin = %q, want nothing", got)
	}
}

// hostile is text a shell would act on in every way it can.
const hostile = "it's \"quoted\"; touch pwned1 `touch pwned2` $(touch pwned3) && touch pwned4 | tee pwned5\n" +
	"-rf --output=/etc/passwd {text} $HOME ${PATH} > pwned6 \x00 after-null\n'; touch pwned7; echo '"

func TestHostileTextArrivesAsPlainText(t *testing.T) {
	for _, mode := range []string{"stdin", "argument"} {
		t.Run(mode, func(t *testing.T) {
			h := newHarness(t)
			f := newFake(t, testToken)
			command := []string{h.recorder("")}
			if mode == "argument" {
				command = append(command, "{text}")
			}
			h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", command, ""))), fastOptions())

			id := h.add(f, room("Claude", hostile, f))
			h.waitStatus(f, id, "finished")
			runs := h.runs()
			if len(runs) != 1 {
				t.Fatalf("ran %d times, want 1", len(runs))
			}
			if mode == "stdin" {
				if got := read(t, filepath.Join(runs[0], "stdin")); got != hostile {
					t.Errorf("stdin = %q, want the text exactly", got)
				}
			} else {
				want := strings.ReplaceAll(hostile, "\x00", "") + "\x00"
				if got := read(t, filepath.Join(runs[0], "args")); got != want {
					t.Errorf("args = %q, want the text as one argument", got)
				}
			}
			for _, dir := range []string{h.dir, h.folder, runs[0]} {
				matches, _ := filepath.Glob(filepath.Join(dir, "pwned*"))
				if len(matches) > 0 {
					t.Errorf("the text ran something: %v", matches)
				}
			}
		})
	}
}

func TestHostileScopeSourceAndIdsSetNothing(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	// A slug with path or shell characters matches no folder: nothing runs.
	for _, slug := range []string{"../../etc", "website; touch pwned", "website/..", "WEBSITE", "website\n"} {
		w := room("Claude", "text for a bad slug", f)
		w.Scope = map[string]any{"kind": "room", "id": 3, "slug": slug}
		id := h.add(f, w)
		if it := h.waitStatus(f, id, "failed"); it.Declined != "no_mapping" {
			t.Errorf("slug %q: declined %q, want no_mapping", slug, it.Declined)
		}
	}
	if n := len(h.runs()); n != 0 {
		t.Fatalf("ran %d times for bad slugs, want 0", n)
	}

	// The right slug with hostile ids and links runs in the configured
	// folder, with the configured command, and sets none of them.
	w := room("Claude", "text with hostile ids", f)
	w.AgentID = "7; touch pwned"
	w.Scope = map[string]any{"kind": "room", "id": "3 && touch pwned", "slug": "website", "name": "$(touch pwned)"}
	w.Source = map[string]any{"kind": "message", "id": "1`touch pwned`", "thread": "../88",
		"url": f.URL + "/rooms/website/../../etc/passwd"}
	id := h.add(f, w)
	h.waitStatus(f, id, "finished")
	runs := h.runs()
	if len(runs) != 1 {
		t.Fatalf("ran %d times, want 1", len(runs))
	}
	if got := strings.TrimSpace(read(t, filepath.Join(runs[0], "pwd"))); got != realPath(t, h.folder) {
		t.Errorf("ran in %s, want %s", got, h.folder)
	}
	if got := read(t, filepath.Join(runs[0], "args")); got != "" {
		t.Errorf("args = %q, want none", got)
	}
	env := envMap(t, filepath.Join(runs[0], "env"))
	for _, k := range []string{"TECHAT_THREAD", "CONNECTOR_SCOPE_ID", "CONNECTOR_SOURCE_URL"} {
		if v, ok := env[k]; ok {
			t.Errorf("%s is set to %q from a hostile request", k, v)
		}
	}
	if env["TECHAT_ROOM"] != "website" {
		t.Errorf("TECHAT_ROOM = %q, want website", env["TECHAT_ROOM"])
	}
	matches, _ := filepath.Glob(filepath.Join(h.folder, "pwned*"))
	if len(matches) > 0 {
		t.Errorf("a hostile request ran something: %v", matches)
	}
	if !strings.Contains(h.log.String(), "left TECHAT_THREAD unset") {
		t.Errorf("the log does not say TECHAT_THREAD was left unset:\n%s", h.log)
	}

	// A different kind of scope with the same slug matches nothing either.
	w = room("Claude", "text for a project", f)
	w.Scope = map[string]any{"kind": "project", "id": 3, "slug": "website"}
	if it := h.waitStatus(f, h.add(f, w), "failed"); it.Declined != "no_mapping" {
		t.Errorf("a project scope: declined %q, want no_mapping", it.Declined)
	}
}

func TestUnmappedRoomAndUnknownAgentAreDeclined(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	w := room("Claude", "text for another room", f)
	w.Scope = fakeapi.Room(4, "other")
	if it := h.waitStatus(f, h.add(f, w), "failed"); it.Declined != "no_mapping" || it.Started != 0 {
		t.Errorf("unmapped room: %+v", it)
	}
	w = room("Codex", "text for another agent", f)
	w.AgentID = 8
	if it := h.waitStatus(f, h.add(f, w), "failed"); it.Declined != "agent_not_configured" || it.Started != 0 {
		t.Errorf("unknown agent: %+v", it)
	}
	if n := len(h.runs()); n != 0 {
		t.Errorf("ran %d times, want 0", n)
	}
}

func TestDeclineWithoutTheRouteDropsTheRequest(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.DeclineRoute.Store(false)
	h.start(h.config(h.serverTOML("cairn", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	w := room("Claude", "text for another room", f)
	w.Scope = fakeapi.Room(4, "other")
	unmapped := h.add(f, w)
	// The connector carries on: the next request runs.
	h.waitStatus(f, h.add(f, room("Claude", "text that runs", f)), "finished")
	if it := f.Item(unmapped); it.Status != "queued" || it.Started != 0 {
		t.Errorf("unmapped request: %+v", it)
	}
	if !strings.Contains(h.log.String(), "does not take declines") {
		t.Errorf("the log does not say the server takes no declines:\n%s", h.log)
	}
	if n := len(h.runs()); n != 1 {
		t.Errorf("ran %d times, want 1", n)
	}
}

func TestConflictOnStartedRunsNothing(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.ConflictOnStarted.Store(true)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	id := h.add(f, room("Claude", "text that must not run", f))
	if !f.WaitFor(5*time.Second, func() bool { return strings.Contains(h.log.String(), "not started: the server says") }) {
		t.Fatalf("no 409 seen:\n%s", h.log)
	}
	time.Sleep(200 * time.Millisecond)
	if n := len(h.runs()); n != 0 {
		t.Errorf("ran %d times after a 409, want 0", n)
	}
	if it := f.Item(id); it.Started != 0 {
		t.Errorf("got %+v", it)
	}
}

func alive(pid int) bool { return syscall.Kill(pid, 0) == nil }

func readPid(t *testing.T, path string) int {
	var pid int
	ok := (&fakeapi.Server{}).WaitFor(5*time.Second, func() bool {
		b, err := os.ReadFile(path)
		if err != nil {
			return false
		}
		pid, err = strconv.Atoi(strings.TrimSpace(string(b)))
		return err == nil && pid > 0
	})
	if !ok {
		t.Fatalf("no pid in %s", path)
	}
	return pid
}

// spawner starts a child that would outlive it, records both pids and waits.
func (h *harness) spawner() string {
	return h.script("spawn.sh", "sleep 300 &\necho $! > "+strconvQuote(filepath.Join(h.dir, "child.pid"))+
		"\necho $$ > "+strconvQuote(filepath.Join(h.dir, "parent.pid"))+"\nwait\n")
}

func strconvQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

func TestCancelStopsTheSessionAndItsChildren(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.spawner()}, ""))), fastOptions())

	id := h.add(f, room("Claude", "a long session", f))
	h.waitStatus(f, id, "started")
	parent, child := readPid(t, filepath.Join(h.dir, "parent.pid")), readPid(t, filepath.Join(h.dir, "child.pid"))
	if !alive(parent) || !alive(child) {
		t.Fatal("the session is not running")
	}
	f.Cancel(id)
	if !f.WaitFor(5*time.Second, func() bool { return !alive(parent) && !alive(child) }) {
		t.Fatalf("still running after a cancel: parent %v, child %v", alive(parent), alive(child))
	}
	if !f.WaitFor(5*time.Second, func() bool { return strings.Contains(h.log.String(), "already moved it on") }) {
		t.Errorf("the log does not show the finished report meeting the cancel:\n%s", h.log)
	}
}

func TestOneSessionPerAgentWithThreeQueued(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	lock := filepath.Join(h.dir, "running")
	body := "mkdir " + strconvQuote(lock) + " || touch " + strconvQuote(filepath.Join(h.dir, "overlap")) +
		"\nsleep 0.3\nrmdir " + strconvQuote(lock) + "\n"
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.script("one.sh", body)}, ""))), fastOptions())

	ids := []int64{h.add(f, room("Claude", "first request", f)), h.add(f, room("Claude", "second request", f)), h.add(f, room("Claude", "third request", f))}
	for _, id := range ids {
		h.waitStatus(f, id, "finished")
	}
	if _, err := os.Stat(filepath.Join(h.dir, "overlap")); err == nil {
		t.Error("two sessions of one agent ran at once")
	}
	if n := f.MaxActive(); n != 1 {
		t.Errorf("%d requests were handed out at once, want 1", n)
	}
}

func TestUnreachableServerBacksOffThenResumes(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.Down.Store(true)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	time.Sleep(time.Second)
	// With 20ms doubling to a 200ms cap and jitter, a second holds about 8
	// tries; a tight loop would make thousands.
	if n := f.Attempts.Load(); n < 3 || n > 20 {
		t.Errorf("%d tries in a second while unreachable, want 3 to 20", n)
	}
	f.Down.Store(false)
	h.waitStatus(f, h.add(f, room("Claude", "after the outage", f)), "finished")
	if !strings.Contains(h.log.String(), "cannot reach the server") {
		t.Errorf("the log does not say the server was unreachable:\n%s", h.log)
	}
}

func TestRetryAfterIsHonoured(t *testing.T) {
	for _, tc := range []struct {
		name string
		set  func(*fakeapi.Server)
	}{
		{"204", func(f *fakeapi.Server) { f.IgnoreWait.Store(true); f.RetryAfter.Store(1) }},
		{"429", func(f *fakeapi.Server) { f.TooMany.Store(true) }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t)
			f := newFake(t, testToken)
			tc.set(f)
			h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())
			time.Sleep(1500 * time.Millisecond)
			if n := f.Attempts.Load(); n < 1 || n > 2 {
				t.Errorf("%d tries in 1.5s with Retry-After: 1, want 1 or 2", n)
			}
		})
	}
}

func TestFast204WithoutRetryAfterBacksOff(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.IgnoreWait.Store(true)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())
	time.Sleep(time.Second)
	if n := f.Attempts.Load(); n > 20 {
		t.Errorf("%d takes in a second from a server answering at once, want at most 20", n)
	}
}

func TestUnauthorizedStopsOnlyThatServer(t *testing.T) {
	h := newHarness(t)
	good, bad := newFake(t, testToken), newFake(t, "tcc_TheOtherServersRealToken")
	cmd := []string{h.recorder("")}
	h.start(h.config(
		h.serverTOML("good", good, testToken, h.agentTOML("Claude", cmd, "")),
		h.serverTOML("bad", bad, "tcc_RevokedTokenNeverLogged", h.agentTOML("Claude", cmd, "")),
	), fastOptions())

	if !good.WaitFor(5*time.Second, func() bool {
		return strings.Contains(h.log.String(), "server=bad work=- the server refused the connector token")
	}) {
		t.Fatalf("no refusal logged for bad:\n%s", h.log)
	}
	if !strings.Contains(h.log.String(), "token_file "+filepath.Join(h.dir, "bad.token")) {
		t.Errorf("the refusal does not name the token source:\n%s", h.log)
	}
	before := bad.Attempts.Load()
	h.waitStatus(good, h.add(good, room("Claude", "still served", good)), "finished")
	time.Sleep(300 * time.Millisecond)
	if after := bad.Attempts.Load(); after != before {
		t.Errorf("the refused server was asked %d more times", after-before)
	}
	if strings.Contains(h.log.String(), "RevokedTokenNeverLogged") {
		t.Error("the log holds the refused token")
	}
}

// A token revoked while a take waits ends that take with 401: the connector
// stops that server at once, names the token source and keeps the others.
func TestRevokedDuringATakeStopsOnlyThatServer(t *testing.T) {
	h := newHarness(t)
	good, revoked := newFake(t, testToken), newFake(t, "tcc_SoonRevokedToken")
	opts := fastOptions()
	opts.Wait = 25 // the take is still waiting when the token is revoked
	cmd := []string{h.recorder("")}
	h.start(h.config(
		h.serverTOML("good", good, testToken, h.agentTOML("Claude", cmd, "")),
		h.serverTOML("revoked", revoked, "tcc_SoonRevokedToken", h.agentTOML("Claude", cmd, "")),
	), opts)

	if !revoked.WaitFor(5*time.Second, func() bool { return revoked.Takes.Load() == 1 }) {
		t.Fatal("no take is waiting")
	}
	began := time.Now()
	revoked.Revoke()
	if !revoked.WaitFor(5*time.Second, func() bool {
		return strings.Contains(h.log.String(), "server=revoked work=- the server refused the connector token from token_file "+filepath.Join(h.dir, "revoked.token"))
	}) {
		t.Fatalf("the refusal was not logged with its token source:\n%s", h.log)
	}
	if d := time.Since(began); d > 2*time.Second {
		t.Errorf("the waiting take took %s to end", d)
	}
	h.waitStatus(good, h.add(good, room("Claude", "the other server still works", good)), "finished")
	if n := revoked.Takes.Load(); n != 1 {
		t.Errorf("the revoked server was asked %d times, want 1", n)
	}
}

func TestEveryServerRefusedEndsRun(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, "tcc_WrongToken", h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())
	select {
	case err := <-h.done:
		h.cancel = nil
		if !errors.Is(err, ErrAllRefused) {
			t.Fatalf("Run returned %v, want ErrAllRefused", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not end")
	}
}

func TestStoppingTheConnectorStopsAndReportsSessions(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.spawner()}, ""))), fastOptions())

	id := h.add(f, room("Claude", "a session cut short", f))
	h.waitStatus(f, id, "started")
	parent, child := readPid(t, filepath.Join(h.dir, "parent.pid")), readPid(t, filepath.Join(h.dir, "child.pid"))
	if err := h.stop(); err != nil {
		t.Fatal(err)
	}
	if alive(parent) || alive(child) {
		t.Errorf("still running after the connector stopped: parent %v, child %v", alive(parent), alive(child))
	}
	if it := f.Item(id); it.Status != "failed" || it.ExitStatus == nil || *it.ExitStatus != 125 {
		t.Errorf("got %+v, want failed with exit status 125", it)
	}
}

func TestFailedCommandReportsItsStatus(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	agents := h.agentTOML("Claude", []string{h.script("fail.sh", "exit 3\n")}, "") +
		h.agentTOML("Missing", []string{filepath.Join(h.dir, "no-such-program")}, "")
	h.start(h.config(h.serverTOML("techat", f, testToken, agents)), fastOptions())

	if it := h.waitStatus(f, h.add(f, room("Claude", "exits three", f)), "failed"); *it.ExitStatus != 3 {
		t.Errorf("got exit status %d, want 3", *it.ExitStatus)
	}
	w := room("Missing", "no program", f)
	w.AgentID = 9
	if it := h.waitStatus(f, h.add(f, w), "failed"); *it.ExitStatus != 127 {
		t.Errorf("got exit status %d, want 127", *it.ExitStatus)
	}
}

// TestStartLogsConfigWarnings: what `check` warns about is in the log of a
// connector that was started without it.
func TestStartLogsConfigWarnings(t *testing.T) {
	const warning = `{text} is not after "--"`
	for _, c := range []struct {
		name string
		args []string
		want bool
	}{
		{"unwise", []string{"{text}"}, true},
		{"after --", []string{"--", "{text}"}, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			h := newHarness(t)
			f := newFake(t, testToken)
			command := append([]string{h.recorder("")}, c.args...)
			cfg := h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", command, "")))
			h.start(cfg, fastOptions())
			if !f.WaitFor(5*time.Second, func() bool { return f.Takes.Load() > 0 }) {
				t.Fatal("the connector did not start")
			}
			if got := strings.Contains(h.log.String(), "warning: "+cfg.Path) && strings.Contains(h.log.String(), warning); got != c.want {
				t.Errorf("warned %v, want %v:\n%s", got, c.want, h.log)
			}
		})
	}
}
