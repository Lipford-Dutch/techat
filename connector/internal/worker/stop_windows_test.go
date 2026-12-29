package worker

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"golang.org/x/sys/windows"
)

func alive(pid int) bool {
	p, err := windows.OpenProcess(windows.SYNCHRONIZE, false, uint32(pid))
	if err != nil {
		return false
	}
	defer windows.CloseHandle(p)
	status, err := windows.WaitForSingleObject(p, 0)
	return err == nil && status == uint32(windows.WAIT_TIMEOUT)
}

func (h *harness) spawner() []string {
	return []string{os.Args[0], "-test.run=^TestWindowsAgent$", "--", h.dir, "{text}"}
}

// Run this test binary as both the agent and its long-lived child.
func TestWindowsAgent(t *testing.T) {
	if len(os.Args) < 4 || os.Args[2] != "--" {
		return
	}
	if os.Args[3] == "child" {
		time.Sleep(time.Minute)
		return
	}
	dir := os.Args[3]
	child := exec.Command(os.Args[0], "-test.run=^TestWindowsAgent$", "--", "child")
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	for name, pid := range map[string]int{"parent": os.Getpid(), "child": child.Process.Pid} {
		if err := os.WriteFile(filepath.Join(dir, name+".pid"), []byte(strconv.Itoa(pid)), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if len(os.Args) != 5 {
		t.Fatal("request was split")
	}
	if err := os.WriteFile(filepath.Join(dir, "prompt"), []byte(os.Args[4]), 0600); err != nil {
		t.Fatal(err)
	}
	if os.Args[4] != hostilePrompt {
		child.Wait()
	}
}

const hostilePrompt = `a "quoted" prompt & echo %PATH% > injected | $(exit) \`

func TestWindowsNormalExitStopsChildAndPreservesArgument(t *testing.T) {
	h := newHarness(t)
	f := newFake(t, testToken)
	h.start(h.config(h.serverTOML("techat", f, testToken, h.agentTOML("Claude", h.spawner(), ""))), fastOptions())
	h.waitStatus(f, h.add(f, room("Claude", hostilePrompt, f)), "finished")
	if got := read(t, filepath.Join(h.dir, "prompt")); got != hostilePrompt {
		t.Fatalf("got %q", got)
	}
	pid := readPid(t, f, filepath.Join(h.dir, "child.pid"))
	if !f.WaitFor(5*time.Second, func() bool { return !alive(pid) }) {
		t.Fatal("child survived")
	}
}
