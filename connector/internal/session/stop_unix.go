//go:build !windows

package session

import (
	"os"
	"syscall"
	"time"
)

func (p *Proc) start() error {
	p.cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := p.cmd.Start(); err != nil {
		return err
	}
	p.startTime, _ = StartTime(p.Pid())
	return nil
}

// Stop ends the session and everything it started: SIGTERM, up to grace,
// then SIGKILL (see StopAll).
func (p *Proc) Stop(grace time.Duration) { StopAll(p.Pid(), p.marker, grace, p.done) }

// Cleanup stops whatever the session left behind once it has exited.
func (p *Proc) Cleanup(grace time.Duration) {
	<-p.done
	StopAll(p.Pid(), p.marker, grace, nil)
}

func exitStatus(ps *os.ProcessState) int {
	if ps == nil {
		return ExitCannotRun
	}
	if ws, ok := ps.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal())
	}
	return ps.ExitCode()
}

// StopAll stops what is left of a session: its process group (pgid, 0 for
// none) and, where the system allows, every process of this user carrying
// its marker. It sends SIGTERM, waits up to grace for all of them (and for
// leaderDone, if given) to be gone, then sends SIGKILL to whatever is left.
// It returns at once when nothing is left.
func StopAll(pgid int, marker string, grace time.Duration, leaderDone <-chan struct{}) {
	if !anyLeft(pgid, marker, leaderDone) {
		return
	}
	signalAll(pgid, marker, syscall.SIGTERM)
	deadline := time.Now().Add(grace)
	for time.Now().Before(deadline) && anyLeft(pgid, marker, leaderDone) {
		time.Sleep(50 * time.Millisecond)
	}
	if anyLeft(pgid, marker, leaderDone) {
		signalAll(pgid, marker, syscall.SIGKILL)
	}
	if leaderDone != nil {
		<-leaderDone
	}
	// Give the killed processes a moment to be reaped.
	for end := time.Now().Add(2 * time.Second); time.Now().Before(end) && anyLeft(pgid, marker, nil); {
		time.Sleep(20 * time.Millisecond)
	}
}

func anyLeft(pgid int, marker string, leaderDone <-chan struct{}) bool {
	if leaderDone != nil {
		select {
		case <-leaderDone:
		default:
			return true
		}
	}
	if pgid > 0 && syscall.Kill(-pgid, 0) == nil {
		return true
	}
	return len(MarkerPids(marker)) > 0
}

func signalAll(pgid int, marker string, sig syscall.Signal) {
	if pgid > 0 {
		syscall.Kill(-pgid, sig)
	}
	for _, pid := range MarkerPids(marker) {
		syscall.Kill(pid, sig)
	}
}
