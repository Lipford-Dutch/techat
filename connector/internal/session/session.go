// Package session starts an agent's command for one work request and stops
// it with everything it started. The command, its arguments and its folder
// come from the local config; the request supplies only the text and a few
// checked values for the environment.
package session

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
)

// MarkerVar is the environment variable holding a session's random marker.
const MarkerVar = "CONNECTOR_SESSION"

// Exit statuses the connector reports when the command did not say.
const (
	ExitConnectorStopped = 125 // the connector stopped, or restarted, while it ran
	ExitCannotRun        = 126 // the folder or program could not be used
	ExitNotFound         = 127 // the program was not found
)

// Spec is everything needed to start one session.
type Spec struct {
	Program   string
	Args      []string // after the program
	Dir       string
	Env       []string // should hold MarkerVar=Marker
	Marker    string
	Stdin     string // written to standard input, then closed
	Output    *os.File
	OutputMax int64 // bytes kept in Output; the rest is discarded
}

// NewMarker makes a session's random marker: 32 hex digits.
func NewMarker() string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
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
	cmd       *exec.Cmd
	marker    string
	startTime string
	done      chan struct{}
	exit      int
	outR      *os.File
	outDone   chan struct{}
	closeJob  func()
}

// Start runs the session in a process group or Windows job, so it can be stopped with
// everything it started. On failure it returns the exit status to report.
func Start(s Spec) (*Proc, int, error) {
	path, err := config.ResolveProgram(s.Program)
	if err != nil {
		return nil, ExitNotFound, err
	}
	if info, err := os.Stat(s.Dir); err != nil || !info.IsDir() {
		return nil, ExitCannotRun, fmt.Errorf("the folder %s does not exist or is not a folder", s.Dir)
	}
	// Our own pipes, so Wait never waits on a child that keeps one open.
	inR, inW, err := os.Pipe()
	if err != nil {
		return nil, ExitCannotRun, err
	}
	outR, outW, err := os.Pipe()
	if err != nil {
		inR.Close()
		inW.Close()
		return nil, ExitCannotRun, err
	}
	cmd := exec.CommandContext(context.Background(), path, s.Args...)
	cmd.Args[0] = s.Program
	cmd.Dir, cmd.Env = s.Dir, s.Env
	cmd.Stdin, cmd.Stdout, cmd.Stderr = inR, outW, outW
	p := &Proc{cmd: cmd, marker: s.Marker, done: make(chan struct{}), outR: outR, outDone: make(chan struct{})}
	err = p.start()
	inR.Close()
	outW.Close()
	if err != nil {
		inW.Close()
		outR.Close()
		return nil, ExitCannotRun, err
	}

	go func() {
		inW.WriteString(s.Stdin)
		inW.Close()
	}()
	go func() {
		copyCapped(s.Output, outR, s.OutputMax)
		close(p.outDone)
	}()
	go func() {
		cmd.Wait()
		if p.closeJob != nil {
			p.closeJob()
		}
		inW.Close() // unblocks the writer if nothing read the text
		p.exit = exitStatus(cmd.ProcessState)
		close(p.done)
	}()
	return p, 0, nil
}

// copyCapped copies r to w up to max bytes, then says so once and discards
// the rest.
func copyCapped(w io.Writer, r io.Reader, max int64) {
	n, _ := io.Copy(w, io.LimitReader(r, max))
	if n < max {
		return
	}
	if m, _ := io.Copy(io.Discard, r); m > 0 {
		fmt.Fprintf(w, "\n[techat-connector: output past %d MB was discarded]\n", max>>20)
	}
}

// Pid is the session's process id.
func (p *Proc) Pid() int { return p.cmd.Process.Pid }

// StartTime is the session's start time as StartTime reported it, "" if
// it could not be read.
func (p *Proc) StartTime() string { return p.startTime }

// Done is closed when the session's process has exited.
func (p *Proc) Done() <-chan struct{} { return p.done }

// ExitStatus is the exit status, valid once Done is closed: the program's
// own, or 128 plus the signal that ended it.
func (p *Proc) ExitStatus() int { return p.exit }

// CloseOutput waits up to wait for the session's output to drain, then
// stops reading it, so a process that escaped and kept the pipe open cannot
// hold the output file.
func (p *Proc) CloseOutput(wait time.Duration) {
	select {
	case <-p.outDone:
	case <-time.After(wait):
	}
	p.outR.Close()
	<-p.outDone
}
