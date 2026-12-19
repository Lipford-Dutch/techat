//go:build !windows

package worker

import (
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
