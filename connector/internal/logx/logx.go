// Package logx writes the connector's log: one line per event with the time,
// the server and the request id. Callers never pass a token or a request's
// text; values from a server go through Quote.
package logx

import (
	"fmt"
	"io"
	"strconv"
	"sync"
	"time"
)

// Logger writes event lines to w.
type Logger struct {
	mu sync.Mutex
	w  io.Writer
}

// New makes a logger writing to w.
func New(w io.Writer) *Logger { return &Logger{w: w} }

// Event writes one line. server and id may be empty.
func (l *Logger) Event(server, id, format string, args ...any) {
	if server == "" {
		server = "-"
	}
	if id == "" {
		id = "-"
	}
	line := fmt.Sprintf("%s server=%s work=%s %s\n",
		time.Now().UTC().Format("2006-01-02T15:04:05.000Z"), server, id, fmt.Sprintf(format, args...))
	l.mu.Lock()
	defer l.mu.Unlock()
	io.WriteString(l.w, line)
}

// Quote makes a value from a server safe for one log line: quoted, escaped
// and cut to 120 characters.
func Quote(s string) string {
	r := []rune(s)
	if len(r) > 120 {
		s = string(r[:120]) + "…"
	}
	return strconv.Quote(s)
}
