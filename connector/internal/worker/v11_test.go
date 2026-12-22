package worker

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/fakeapi"
)

// agentByID is agentTOML for an agent given by id instead of name.
func (h *harness) agentByID(id int, command []string, extra string) string {
	toml := h.agentTOML("x", command, extra)
	return strings.Replace(toml, `name = "x"`, fmt.Sprintf("id = %d", id), 1)
}

// forAgent is a request for the agent with this id in the room "website".
func forAgent(id int, text string, f *fakeapi.Server) fakeapi.Work {
	w := room("", text, f)
	w.AgentID, w.AgentName = id, fmt.Sprintf("Agent %d", id)
	return w
}

// twoAgents runs a connector serving agents 7 (whose sessions run until
// cancelled) and 8 (whose sessions end at once).
func twoAgents(t *testing.T, f *fakeapi.Server) *harness {
	h := newHarness(t)
	long := h.script("long.sh", "sleep 300\n")
	short := h.script("short.sh", "exit 0\n")
	h.start(h.config(h.serverTOML("techat", f, testToken,
		h.agentByID(7, []string{long}, "")+h.agentByID(8, []string{short}, ""))), fastOptions())
	return h
}

func TestEveryRequestNamesTheMachine(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	opts := fastOptions()
	opts.Machine = "build-box\x07 "
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), opts)
	id := h.add(f, room("Claude", "names the machine", f))
	h.waitStatus(f, id, "finished")
	h.stop()

	machines := f.Machines()
	if len(machines) < 3 {
		t.Fatalf("only %d requests reached the server", len(machines))
	}
	for _, m := range machines {
		if m != "build-box" {
			t.Fatalf("a request named machine %q, want %q (all: %q)", m, "build-box", machines)
		}
	}
	if !strings.Contains(h.log.String(), `as machine "build-box"`) {
		t.Errorf("the log does not say which machine:\n%s", h.log)
	}
}

func TestTheMachineDefaultsToTheHostName(t *testing.T) {
	var o Options
	o.defaults()
	if o.Machine == "" {
		t.Skip("no host name here")
	}
	if strings.ContainsAny(o.Machine, "\r\n\t") || len([]rune(o.Machine)) > 64 {
		t.Errorf("machine %q is not tidied", o.Machine)
	}
}

// The heart of v1.1: a busy agent's queued work never holds back a free one.
func TestABusyAgentDoesNotHoldBackAFreeOne(t *testing.T) {
	f := newFake(t, testToken)
	h := twoAgents(t, f)

	running := h.add(f, forAgent(7, "runs a long time", f))
	h.waitStatus(f, running, "started")
	blocked := h.add(f, forAgent(7, "waits for agent 7", f))
	free := h.add(f, forAgent(8, "agent 8 is free", f))

	h.waitStatus(f, free, "finished")
	if it := f.Item(blocked); it.Status != "queued" || it.HandedOut || it.Declined != "" {
		t.Fatalf("agent 7's second request is %+v; it should wait in the queue, not be taken or declined", it)
	}
	ids := f.TakeAgentIDs()
	sawOnly8 := false
	for _, q := range ids {
		if q == "8" {
			sawOnly8 = true
		}
	}
	if !sawOnly8 {
		t.Errorf("no take named only the free agent; takes named %q", ids)
	}

	// Agent 7 frees up: its waiting request is taken and started.
	f.Cancel(running)
	h.waitStatus(f, blocked, "started")
	f.Cancel(blocked)
	if f.MaxActive() > 1 {
		t.Errorf("%d requests were handed out at once", f.MaxActive())
	}
}

// Against a server that does not filter (Cairn, techat 1.0), the connector
// keeps the 1.0 rule: it takes nothing while any agent is busy, so it never
// has to decline work as busy.
func TestAServerThatDoesNotFilterKeepsTheOldRule(t *testing.T) {
	f := newFake(t, testToken)
	f.V11.Store(false)
	h := twoAgents(t, f)

	running := h.add(f, forAgent(7, "runs a long time", f))
	h.waitStatus(f, running, "started")
	blocked := h.add(f, forAgent(7, "waits for agent 7", f))
	other := h.add(f, forAgent(8, "waits behind agent 7", f))

	time.Sleep(500 * time.Millisecond)
	for _, id := range []int64{blocked, other} {
		if it := f.Item(id); it.Status != "queued" || it.HandedOut || it.Declined != "" {
			t.Fatalf("request %d is %+v; with a busy agent nothing more is taken", id, it)
		}
	}
	f.Cancel(running)
	h.waitStatus(f, blocked, "started")
	f.Cancel(blocked)
	h.waitStatus(f, other, "finished")
	if n := f.Count("POST /api/connector/work/" + fmt.Sprint(blocked) + "/declined"); n != 0 {
		t.Errorf("a request was declined %d times", n)
	}
}

// Agents given by name cannot be named in a take, so the connector waits for
// every agent even on a server that filters.
func TestAgentsByNameKeepTheOldRule(t *testing.T) {
	f := newFake(t, testToken)
	h := newHarness(t)
	long := h.script("long.sh", "sleep 300\n")
	h.start(h.config(h.serverTOML("techat", f, testToken,
		h.agentTOML("Claude", []string{long}, "")+h.agentByID(8, []string{h.script("short.sh", "exit 0\n")}, ""))), fastOptions())

	running := h.add(f, room("Claude", "runs a long time", f))
	h.waitStatus(f, running, "started")
	other := h.add(f, forAgent(8, "waits behind Claude", f))
	time.Sleep(500 * time.Millisecond)
	if it := f.Item(other); it.Status != "queued" || it.HandedOut {
		t.Fatalf("request is %+v; it should wait", it)
	}
	for _, q := range f.TakeAgentIDs() {
		if q != "" {
			t.Fatalf("a take named agents %q though one is matched by name", q)
		}
	}
	f.Cancel(running)
	h.waitStatus(f, other, "finished")
}

// The log says per-agent takes only when they happen: every agent given by
// id. With an agent given by name it says they share one queue, and how to
// give each its own.
func TestTheLogSaysWhetherAgentsShareAQueue(t *testing.T) {
	perAgent := "the server takes work per agent; a busy agent no longer holds back the others"
	shared := "agents given by name share one queue"
	for _, tc := range []struct {
		name   string
		agents func(h *harness) string
		want   string
		not    string
	}{
		{"by id", func(h *harness) string {
			return h.agentByID(7, []string{h.script("a.sh", "exit 0\n")}, "") + h.agentByID(8, []string{h.script("b.sh", "exit 0\n")}, "")
		}, perAgent, shared},
		{"by name", func(h *harness) string {
			return h.agentTOML("Claude", []string{h.script("a.sh", "exit 0\n")}, "") + h.agentTOML("Codex", []string{h.script("b.sh", "exit 0\n")}, "")
		}, shared, perAgent},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newFake(t, testToken)
			h := newHarness(t)
			h.start(h.config(h.serverTOML("techat", f, testToken, tc.agents(h))), fastOptions())
			deadline := time.Now().Add(5 * time.Second)
			for !strings.Contains(h.log.String(), tc.want) && time.Now().Before(deadline) {
				time.Sleep(20 * time.Millisecond)
			}
			h.stop()
			log := h.log.String()
			if !strings.Contains(log, tc.want) {
				t.Fatalf("the log does not say %q:\n%s", tc.want, log)
			}
			if strings.Contains(log, tc.not) {
				t.Errorf("the log says %q:\n%s", tc.not, log)
			}
			if tc.name == "by name" && !strings.Contains(log, "give each agent its id (id = 7)") {
				t.Errorf("the log does not say how to take work per agent:\n%s", log)
			}
		})
	}
}

func TestProgressIsReportedWhileASessionRuns(t *testing.T) {
	f := newFake(t, testToken)
	h := newHarness(t)
	opts := fastOptions()
	opts.ProgressEvery = 50 * time.Millisecond
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.script("s.sh", "sleep 0.6\n")}, ""))), opts)

	id := h.add(f, room("Claude", "reports progress", f))
	h.waitStatus(f, id, "finished")
	it := f.Item(id)
	if len(it.Progress) < 2 {
		t.Fatalf("progress lines: %q", it.Progress)
	}
	for _, p := range it.Progress {
		if p != "info: running for less than a minute" {
			t.Errorf("progress line %q", p)
		}
	}
	h.stop()
	n := f.Count(fmt.Sprintf("POST /api/connector/work/%d/progress", id))
	if n != len(it.Progress) {
		t.Errorf("%d progress calls, %d accepted", n, len(it.Progress))
	}
}

func TestStartedStatesTheProgressInterval(t *testing.T) {
	for _, tc := range []struct {
		name       string
		v11        bool
		noInterval bool
		every      time.Duration
		want       any
	}{
		{"a server that takes it", true, false, 90 * time.Second, float64(90)},
		{"rounded up and held at the minimum", true, false, 50 * time.Millisecond, float64(10)},
		{"a v1.1 server without the feature", true, true, 90 * time.Second, nil},
		{"a v1.0 server", false, false, 90 * time.Second, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newFake(t, testToken)
			f.V11.Store(tc.v11)
			f.NoInterval.Store(tc.noInterval)
			h := newHarness(t)
			opts := fastOptions()
			opts.ProgressEvery = tc.every
			h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.script("s.sh", "sleep 0.1\n")}, ""))), opts)

			// The take that hands the request out names the features.
			id := h.add(f, room("Claude", "states its interval", f))
			h.waitStatus(f, id, "finished")
			h.stop()
			if got := f.Item(id).Interval; got != tc.want {
				t.Errorf("progress_interval_seconds = %v; want %v", got, tc.want)
			}
		})
	}
}

func TestAServerWithoutProgressIsAskedOnce(t *testing.T) {
	f := newFake(t, testToken)
	f.V11.Store(false)
	h := newHarness(t)
	opts := fastOptions()
	opts.ProgressEvery = 30 * time.Millisecond
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.script("s.sh", "sleep 0.4\n")}, ""))), opts)

	first := h.add(f, room("Claude", "first session", f))
	h.waitStatus(f, first, "finished")
	second := h.add(f, room("Claude", "second session", f))
	h.waitStatus(f, second, "finished")
	h.stop()

	calls := 0
	for _, c := range f.Calls() {
		if strings.Contains(c, "/progress ") {
			calls++
			if !strings.HasSuffix(c, " 404") {
				t.Errorf("progress answered %q", c)
			}
		}
	}
	if calls != 1 {
		t.Errorf("%d progress calls; want 1, then none", calls)
	}
	if !strings.Contains(h.log.String(), "does not take progress reports") {
		t.Errorf("the log does not say progress is off:\n%s", h.log)
	}
}

func TestProgressStopsForACancelledSession(t *testing.T) {
	f := newFake(t, testToken)
	h := newHarness(t)
	opts := fastOptions()
	opts.ProgressEvery = 20 * time.Millisecond
	opts.PollEvery = time.Second // the cancel is seen by progress first
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.script("s.sh", "sleep 300\n")}, ""))), opts)

	id := h.add(f, room("Claude", "a person stops this one", f))
	h.waitStatus(f, id, "started")
	f.WaitFor(2*time.Second, func() bool { return len(f.Item(id).Progress) > 0 })
	f.Cancel(id)
	path := fmt.Sprintf("POST /api/connector/work/%d/progress", id)
	f.WaitFor(2*time.Second, func() bool {
		for _, c := range f.Calls() {
			if c == path+" 409" {
				return true
			}
		}
		return false
	})
	before := f.Count(path)
	time.Sleep(300 * time.Millisecond)
	if after := f.Count(path); after != before {
		t.Errorf("progress kept coming after a 409: %d then %d", before, after)
	}
}

func TestWaitTake(t *testing.T) {
	agents := []config.Agent{{ID: "7", MaxSessions: 1}, {ID: "8", MaxSessions: 2}}
	s := newSlots(agents)
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()

	if ids, ok := s.waitTake(ctx, false); !ok || strings.Join(ids, ",") != "7,8" {
		t.Fatalf("all free: %q %v", ids, ok)
	}
	s.acquire(0)
	if ids, ok := s.waitTake(ctx, true); !ok || strings.Join(ids, ",") != "8" {
		t.Fatalf("7 busy, per agent: %q %v", ids, ok)
	}
	if _, ok := s.waitTake(ctx, false); ok {
		t.Fatal("7 busy, not per agent: should wait")
	}
	s.acquire(1)
	s.acquire(1)
	ctx2, cancel2 := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel2()
	if _, ok := s.waitTake(ctx2, true); ok {
		t.Fatal("every agent busy: should wait")
	}
	done := make(chan []string)
	go func() {
		ids, _ := s.waitTake(context.Background(), true)
		done <- ids
	}()
	s.release(1)
	select {
	case ids := <-done:
		if strings.Join(ids, ",") != "8" {
			t.Fatalf("after a release: %q", ids)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("a release did not wake the wait")
	}

	byName := newSlots([]config.Agent{{Name: "Claude", MaxSessions: 1}, {ID: "8", MaxSessions: 1}})
	if ids, ok := byName.waitTake(context.Background(), true); !ok || ids != nil {
		t.Fatalf("an agent by name: %q %v; want nil (no filter)", ids, ok)
	}
}

func TestRunningFor(t *testing.T) {
	for d, want := range map[time.Duration]string{
		10 * time.Second:  "less than a minute",
		time.Minute:       "1 minute",
		12 * time.Minute:  "12 minutes",
		2 * time.Hour:     "2h",
		125 * time.Minute: "2h 5m",
	} {
		if got := runningFor(d); got != want {
			t.Errorf("runningFor(%s) = %q, want %q", d, got, want)
		}
	}
}
