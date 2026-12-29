//go:build !windows

package worker

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/session"
	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

// Finding 3: a child left in the session's group is stopped after a normal
// exit too.
func TestChildrenLeftAfterANormalExitAreStopped(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	script := h.script("leave.sh", "sleep 300 &\necho $! > "+strconvQuote(filepath.Join(h.dir, "child.pid"))+"\nexit 0\n")
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{script}, ""))), fastOptions())

	id := h.add(f, room("Claude", "leaves a child behind", f))
	h.waitStatus(f, id, "finished")
	child := readPid(t, filepath.Join(h.dir, "child.pid"))
	if !f.WaitFor(5*time.Second, func() bool { return !alive(child) }) {
		t.Errorf("the child %d outlived the session", child)
	}
}

// While a slow child of an ended session is being stopped, another session's
// end wakes the reporter, which reports both. The first is not reported a
// second time once its child is gone.
func TestASessionReportedDuringItsCleanupIsReportedOnce(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	pidFile := strconvQuote(filepath.Join(h.dir, "child.pid"))
	// The child ignores SIGTERM, so the cleanup lasts until the test kills it.
	slow := h.script("slow.sh", "sh -c 'trap \"\" TERM; echo $$ > \"$1\"; exec sleep 300' sh "+pidFile+" &\n"+
		"while [ ! -s "+pidFile+" ]; do sleep 0.05; done\nexit 0\n")
	quick := h.script("quick.sh", "exit 0\n")
	patient := strings.Replace(h.agentByID(7, []string{slow}, ""), "stop_grace_seconds = 2", "stop_grace_seconds = 60", 1)
	h.start(h.config(h.serverTOML("techat", f, testToken, patient+h.agentByID(8, []string{quick}, ""))), fastOptions())

	first := h.add(f, forAgent(7, "leaves a slow child", f))
	child := readPid(t, filepath.Join(h.dir, "child.pid"))
	if !f.WaitFor(10*time.Second, func() bool {
		b, _ := os.ReadFile(filepath.Join(h.dir, "state", "state.json"))
		return strings.Contains(string(b), `"phase": "`+state.ToReport+`"`)
	}) {
		t.Fatal("the first session's end was not saved while its child still ran")
	}
	second := h.add(f, forAgent(8, "ends at once", f))
	h.waitStatus(f, second, "finished")
	h.waitStatus(f, first, "finished")
	if err := syscall.Kill(child, syscall.SIGKILL); err != nil {
		t.Fatalf("the child was gone before the report, so nothing overlapped: %v", err)
	}
	if err := os.Remove(filepath.Join(h.dir, "child.pid")); err != nil {
		t.Fatal(err)
	}

	// Agent 7 is free only once its cleanup is over, so its next session
	// ending means any second report of the first has been sent.
	third := h.add(f, forAgent(7, "", f))
	syscall.Kill(readPid(t, filepath.Join(h.dir, "child.pid")), syscall.SIGKILL)
	h.waitStatus(f, third, "finished")
	path := fmt.Sprintf("POST /api/connector/work/%d/finished", first)
	if n := f.Count(path); n != 1 {
		t.Errorf("reported %d times, want 1:\n%s", n, strings.Join(f.Calls(), "\n"))
	}
}

// Finding 4: a child that moved to its own session (setsid) and ignores
// SIGTERM is still found by its marker and stopped, on a cancel and after a
// normal exit. Linux only: macOS finds sessions by process group alone.
func TestDaemonisedChildIsStoppedByItsMarker(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("marker search is Linux only")
	}
	if _, err := exec.LookPath("setsid"); err != nil {
		t.Skip("no setsid here")
	}
	for _, how := range []string{"cancel", "exit"} {
		t.Run(how, func(t *testing.T) {
			h := newHarness(t)
			f := newFake(t, testToken)
			markerFile := filepath.Join(h.dir, "marker")
			release := filepath.Join(h.dir, "release")
			body := "setsid bash -c 'trap \"\" TERM HUP; echo \"$CONNECTOR_SESSION\" > \"$1\"; sleep 60' bash " + strconvQuote(markerFile) + " &\n"
			if how == "cancel" {
				body += "sleep 300\n"
			} else {
				// Keep the leader alive until the test observes the detached child.
				body += "while [ ! -f " + strconvQuote(release) + " ]; do sleep 0.05; done\nexit 0\n"
			}
			h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.script("daemon.sh", body)}, ""))), fastOptions())

			id := h.add(f, room("Claude", "starts a daemon", f))
			h.waitStatus(f, id, "started")
			var marker string
			f.WaitFor(5*time.Second, func() bool {
				b, _ := os.ReadFile(markerFile)
				marker = strings.TrimSpace(string(b))
				return len(marker) == 32 && len(session.MarkerPids(marker)) >= 2
			})
			if len(session.MarkerPids(marker)) < 2 {
				t.Fatalf("the daemon did not start (marker %q)", marker)
			}
			if how == "cancel" {
				f.Cancel(id)
			} else if err := os.WriteFile(release, nil, 0o600); err != nil {
				t.Fatal(err)
			}
			// The daemon ignores SIGTERM, so it goes at SIGKILL after the 2s grace.
			if !f.WaitFor(8*time.Second, func() bool { return len(session.MarkerPids(marker)) == 0 }) {
				t.Errorf("still running: %v", session.MarkerPids(marker))
			}
		})
	}
}

// Finding 2: after a crash, a record whose process cannot be confirmed (its
// start time differs) is reported ended and its pid is never signalled.
func TestUnconfirmedOrphanIsNotSignalled(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	other := exec.Command("sleep", "30")
	if err := other.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { other.Process.Kill(); other.Wait() })

	id := f.Add(room("Claude", "", f))
	f.ForceStarted(id, "old-claim")
	writeState(t, h, []state.Record{{Server: "techat", ID: "1", Claim: "old-claim", Phase: state.Running, Ran: true,
		Pid: other.Process.Pid, StartTime: "not-its-start-time", Marker: session.NewMarker(), GraceSecs: 1}})
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", []string{h.recorder("")}, ""))), fastOptions())

	if it := h.waitStatus(f, id, "failed"); *it.ExitStatus != 125 {
		t.Errorf("got %+v, want exit status 125", it)
	}
	if !alive(other.Process.Pid) {
		t.Error("a process that is not the session's was signalled")
	}
	if !strings.Contains(h.log.String(), "could not be confirmed as this session's") {
		t.Errorf("the log does not say a session may still be running:\n%s", h.log)
	}
}

func alive(pid int) bool { return syscall.Kill(pid, 0) == nil }

// spawner starts a child that would outlive it, records both pids and waits.
func (h *harness) spawner() []string {
	return []string{h.script("spawn.sh", "sleep 300 &\necho $! > "+strconvQuote(filepath.Join(h.dir, "child.pid"))+
		"\necho $$ > "+strconvQuote(filepath.Join(h.dir, "parent.pid"))+"\nwait\n")}
}
