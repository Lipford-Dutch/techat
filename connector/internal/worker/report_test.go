package worker

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

// Finding 1: a finished report that fails is retried until the server
// gives a final answer.
func TestFinishedIsRetriedUntilAccepted(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.FinishedFailures.Store(3)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	id := h.add(f, room("Claude", "reported after three failures", f))
	if it := h.waitStatus(f, id, "finished"); *it.ExitStatus != 0 {
		t.Errorf("got %+v", it)
	}
	if n := f.Count(fmt.Sprintf("POST /api/connector/work/%d/finished", id)); n != 4 {
		t.Errorf("finished was sent %d times, want 4", n)
	}
}

func TestFinishedHonoursRetryAfter(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.FinishedFailures.Store(1)
	f.FinishedStatus.Store(429)
	f.FinishedRetryAfter.Store(1)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	id := h.add(f, room("Claude", "reported after a 429", f))
	h.waitStatus(f, id, "started")
	time.Sleep(600 * time.Millisecond)
	if it := f.Item(id); it.Status != "started" {
		t.Fatalf("reported again before Retry-After: %+v", it)
	}
	h.waitStatus(f, id, "finished")
}

func TestUnreportedSessionDoesNotHoldTheAgentsPlace(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.FinishedFailures.Store(1 << 30)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	first := h.add(f, room("Claude", "first, never reported", f))
	second := h.add(f, room("Claude", "second, runs anyway", f))
	if !f.WaitFor(5*time.Second, func() bool { return len(h.runs()) == 2 }) {
		t.Fatalf("ran %d sessions, want 2:\n%s", len(h.runs()), h.log)
	}
	if a, b := f.Item(first).Status, f.Item(second).Status; a != "started" || b != "started" {
		t.Errorf("statuses %s, %s; want both still started (unreported)", a, b)
	}
}

func TestUnreportedSessionIsReportedAfterARestart(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.FinishedFailures.Store(1 << 30)
	starts := filepath.Join(h.dir, "starts")
	command := h.script("three.sh", "echo started >> "+shellQuote(starts)+"\nexit 3\n")
	cfg := h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{command}, "")))
	h.start(cfg, fastOptions())

	id := h.add(f, room("Claude", "reported by the next run", f))
	if !f.WaitFor(5*time.Second, func() bool { return f.Count(fmt.Sprintf("POST /api/connector/work/%d/finished", id)) >= 2 }) {
		t.Fatalf("no finished tries:\n%s", h.log)
	}
	h.stop()
	if !strings.Contains(read(t, filepath.Join(h.dir, "state", "state.json")), `"phase": "to_report"`) {
		t.Fatal("the unreported session is not kept in the state file")
	}

	f.FinishedFailures.Store(0)
	h.start(cfg, fastOptions())
	if it := h.waitStatus(f, id, "failed"); *it.ExitStatus != 3 {
		t.Errorf("reported exit status %d, want the session's own 3", *it.ExitStatus)
	}
	if got := read(t, starts); got != "started\n" {
		t.Errorf("expected one local start, got %q", got)
	}
	if n := f.Item(id).Started; n != 1 {
		t.Errorf("server accepted %d starts, want 1", n)
	}
}

func TestFinalAnswersAreNotRetried(t *testing.T) {
	for _, status := range []int64{404, 422} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			h := newHarness(t)
			f := newFake(t, testToken)
			f.FinishedFailures.Store(1 << 30)
			f.FinishedStatus.Store(status)
			h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

			id := h.add(f, room("Claude", "refused for good", f))
			path := fmt.Sprintf("POST /api/connector/work/%d/finished", id)
			if !f.WaitFor(5*time.Second, func() bool { return f.Count(path) == 1 }) {
				t.Fatalf("no finished sent:\n%s", h.log)
			}
			time.Sleep(500 * time.Millisecond)
			if n := f.Count(path); n != 1 {
				t.Errorf("finished sent %d times, want 1", n)
			}
			if !strings.Contains(h.log.String(), "will not accept it") {
				t.Errorf("the log does not say so plainly:\n%s", h.log)
			}
		})
	}
}

func TestReportingGivesUpAfterTheLimit(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.FinishedFailures.Store(1 << 30)
	opts := fastOptions()
	opts.ReportGiveUp = 300 * time.Millisecond
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), opts)

	h.add(f, room("Claude", "never accepted", f))
	if !f.WaitFor(5*time.Second, func() bool { return strings.Contains(h.log.String(), "gave up reporting") }) {
		t.Fatalf("did not give up:\n%s", h.log)
	}
}

// Finding 5: a failing started is retried, and a request never acknowledged
// as started is taken normally when handed out again.
func TestStartedIsRetriedOn5xx(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.StartedFailures.Store(2)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	id := h.add(f, room("Claude", "started on the third try", f))
	if it := h.waitStatus(f, id, "finished"); it.Started != 1 {
		t.Errorf("got %+v", it)
	}
	if n := len(h.runs()); n != 1 {
		t.Errorf("ran %d times, want 1", n)
	}
}

func TestRequestNeverStartedIsTakenAgain(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	f.StartedFailures.Store(1 << 30)
	opts := fastOptions()
	opts.StartedWindow = 300 * time.Millisecond
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), opts)

	id := h.add(f, room("Claude", "started only the second time", f))
	if !f.WaitFor(5*time.Second, func() bool {
		return strings.Contains(h.log.String(), "could not report it started (503") && strings.Contains(h.log.String(), "starting nothing")
	}) {
		t.Fatalf("did not give up on started:\n%s", h.log)
	}
	if n := len(h.runs()); n != 0 {
		t.Fatalf("ran %d times, want 0", n)
	}
	f.StartedFailures.Store(0)
	f.Requeue(id)
	if it := h.waitStatus(f, id, "finished"); it.Started != 1 {
		t.Errorf("got %+v", it)
	}
	if n := len(h.runs()); n != 1 {
		t.Errorf("ran %d times, want 1", n)
	}
}

// Finding 9: an id read back from the state file is checked before it goes
// into a URL.
func TestDamagedStateRecordIsDropped(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	exit := 0
	recs := []state.Record{
		{Server: "techat", ID: "../../1", Claim: "c", Phase: state.ToReport, Exit: &exit, EndedAt: time.Now()},
		{Server: "techat", ID: "2?x=1", Claim: "c", Phase: state.Running, Ran: true},
	}
	writeState(t, h, recs)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	if !f.WaitFor(5*time.Second, func() bool { return strings.Count(h.log.String(), "dropped a damaged record") == 2 }) {
		t.Fatalf("damaged records not dropped:\n%s", h.log)
	}
	for _, c := range f.Calls() {
		if strings.Contains(c, "..") || strings.Contains(c, "/2") {
			t.Errorf("a damaged id reached a request: %s", c)
		}
	}
}

func writeState(t *testing.T, h *harness, recs []state.Record) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(h.dir, "state"), 0o700); err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(recs)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(h.dir, "state", "state.json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

// Finding 10: a request handed out again and again that this connector will
// not start does not spin the loop.
func TestRehandedRequestDoesNotSpinTheLoop(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	id := h.add(f, room("Claude", "run once, then handed out forever", f))
	h.waitStatus(f, id, "finished")
	f.AlwaysHandOut.Store(id)
	if !f.WaitFor(5*time.Second, func() bool { return strings.Contains(h.log.String(), "once already") }) {
		t.Fatalf("not handed out again:\n%s", h.log)
	}
	before := f.Takes.Load()
	time.Sleep(time.Second)
	if n := f.Takes.Load() - before; n > 20 {
		t.Errorf("%d takes in a second for a request it will not start, want at most 20", n)
	}
	if n := len(h.runs()); n != 1 {
		t.Errorf("ran %d times, want 1", n)
	}
}

// Finding 8: an id match wins over a name match.
func TestAgentIdWinsOverName(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	byName := h.agentTOML("Claude", []string{h.script("by-name.sh", "touch "+shellQuote(filepath.Join(h.dir, "by-name"))+"\n")}, "")
	byID := strings.Replace(h.agentTOML("unused", []string{h.script("by-id.sh", "touch "+shellQuote(filepath.Join(h.dir, "by-id"))+"\n")}, ""),
		`name = "unused"`, "id = 9", 1)
	h.start(h.config(h.serverTOML("techat", f, testToken, byName+byID)), fastOptions())

	w := room("Claude", "id 9 named Claude", f)
	w.AgentID = 9
	h.waitStatus(f, h.add(f, w), "finished")
	if _, err := os.Stat(filepath.Join(h.dir, "by-id")); err != nil {
		t.Error("the agent matched by id did not run")
	}
	if _, err := os.Stat(filepath.Join(h.dir, "by-name")); err == nil {
		t.Error("the agent matched by name ran")
	}
}

// Finding 11: a session's output is capped.
func TestSessionOutputIsCapped(t *testing.T) {
	h := newHarness(t)
	h.top = "session_log_max_mb = 1\n"
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken,
		h.agentTOML("Claude", []string{h.script("loud.sh", "head -c 3000000 /dev/zero\necho after\n")}, ""))), fastOptions())

	id := h.add(f, room("Claude", "a loud session", f))
	h.waitStatus(f, id, "finished")
	out := read(t, filepath.Join(h.dir, "state", "sessions", fmt.Sprintf("techat-%d.log", id)))
	if len(out) > 1<<20+200 || !strings.Contains(out, "output past 1 MB was discarded") {
		t.Errorf("output is %d bytes; ends %q", len(out), out[max(0, len(out)-80):])
	}
}
