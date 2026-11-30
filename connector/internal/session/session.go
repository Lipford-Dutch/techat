// Package session starts an agent's command for one work request and stops
// it with its children. The command, its arguments and its folder come from
// the local config; the request supplies only the text and a few checked
// values for the environment.
package session

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
)

// Exit statuses the connector reports when the command did not say.
const (
	ExitCannotRun        = 126 // the folder or program could not be used
	ExitNotFound         = 127 // the program was not found
	ExitConnectorStopped = 125 // the connector stopped, or restarted, while it ran
)

// Spec is everything needed to start one session.
type Spec struct {
	Program string
	Args    []string // after the program
	Dir     string
	Env     []string
	Stdin   string // written to standard input, then closed
	Output  *os.File
}

// Args returns the command's arguments with the text in place of the
// placeholder, as one argument, and whether the text goes on standard input
// instead. A null byte cannot be passed in an argument, so it is removed
// there; standard input carries the text exactly.
func Args(a config.Agent, text string) (args []string, stdin string) {
	if !a.UsesTextArg() {
		return append([]string(nil), a.Args...), text
	}
	args = make([]string, len(a.Args))
	for i, x := range a.Args {
		if x == config.TextPlaceholder {
			x = strings.ReplaceAll(text, "\x00", "")
		}
		args[i] = x
	}
	return args, ""
}

// Proc is a running session.
type Proc struct {
	cmd  *exec.Cmd
	done chan struct{}
	exit int
}

// Start runs the session in its own process group, so it can be stopped with
// everything it started. On failure it returns the exit status to report.
func Start(s Spec) (*Proc, int, error) {
	path, err := exec.LookPath(s.Program)
	if err != nil {
		return nil, ExitNotFound, fmt.Errorf("the program %q is not found or not executable", s.Program)
	}
	if info, err := os.Stat(s.Dir); err != nil || !info.IsDir() {
		return nil, ExitCannotRun, fmt.Errorf("the folder %s does not exist or is not a folder", s.Dir)
	}
	cmd := &exec.Cmd{
		Path:        path,
		Args:        append([]string{s.Program}, s.Args...),
		Dir:         s.Dir,
		Env:         s.Env,
		Stdout:      s.Output,
		Stderr:      s.Output,
		SysProcAttr: &syscall.SysProcAttr{Setpgid: true},
	}
	// Our own pipe, so Wait never waits on a child that holds standard input.
	r, w, err := os.Pipe()
	if err != nil {
		return nil, ExitCannotRun, err
	}
	cmd.Stdin = r
	if err := cmd.Start(); err != nil {
		r.Close()
		w.Close()
		return nil, ExitCannotRun, err
	}
	r.Close()
	go func() {
		w.WriteString(s.Stdin)
		w.Close()
	}()

	p := &Proc{cmd: cmd, done: make(chan struct{})}
	go func() {
		cmd.Wait()
		w.Close() // unblocks the writer if nothing read the text
		p.exit = exitStatus(cmd.ProcessState)
		close(p.done)
	}()
	return p, 0, nil
}

// Pid is the session's process id, which is also its process group.
func (p *Proc) Pid() int { return p.cmd.Process.Pid }

// Done is closed when the session's process has exited.
func (p *Proc) Done() <-chan struct{} { return p.done }

// ExitStatus is the exit status, valid once Done is closed: the program's
// own, or 128 plus the signal that ended it.
func (p *Proc) ExitStatus() int { return p.exit }

// Stop asks the whole process group to end (SIGTERM), waits up to grace for
// the session to exit, then kills whatever is left of the group (SIGKILL).
func (p *Proc) Stop(grace time.Duration) {
	pgid := p.cmd.Process.Pid
	syscall.Kill(-pgid, syscall.SIGTERM)
	select {
	case <-p.done:
	case <-time.After(grace):
	}
	syscall.Kill(-pgid, syscall.SIGKILL)
	<-p.done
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
