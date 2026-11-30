// Package state remembers, across restarts, every request this connector has
// started, so none is ever started twice and a session cut off by a restart
// is reported.
package state

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

// Phases of a record.
const (
	Starting = "starting" // saved before reporting started
	Running  = "running"  // the server took started; the command was run
	Ended    = "ended"    // the command ended; finished not yet accepted
	Done     = "done"     // nothing more to report
)

// keepDone is how long a finished record is kept to refuse a second start.
// The server fails anything older than 12 hours, so a day is ample.
const keepDone = 24 * time.Hour

// Record is one request this connector started.
type Record struct {
	Server string    `json:"server"`
	ID     string    `json:"id"`
	Claim  string    `json:"claim"`
	Phase  string    `json:"phase"`
	Exit   *int      `json:"exit,omitempty"`
	At     time.Time `json:"at"`
}

// Store is the state file, shared by every server's loop.
type Store struct {
	mu   sync.Mutex
	path string
	recs []Record
	lock *os.File
}

// Open takes the state folder's lock (one connector per folder) and reads its
// state file.
func Open(dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("cannot make the state folder %s: %w", dir, err)
	}
	lockPath := filepath.Join(dir, "lock")
	lock, err := os.OpenFile(lockPath, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return nil, fmt.Errorf("cannot open %s: %w", lockPath, err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		lock.Close()
		return nil, fmt.Errorf("another connector is already running with the state folder %s; stop it first", dir)
	}
	s := &Store{path: filepath.Join(dir, "state.json"), lock: lock}
	data, err := os.ReadFile(s.path)
	switch {
	case errors.Is(err, os.ErrNotExist):
	case err != nil:
		s.Close()
		return nil, fmt.Errorf("cannot read %s: %w", s.path, err)
	default:
		if err := json.Unmarshal(data, &s.recs); err != nil {
			s.Close()
			return nil, fmt.Errorf("%s is damaged (%v); move it away to start afresh", s.path, err)
		}
	}
	cutoff := time.Now().Add(-keepDone)
	kept := s.recs[:0]
	for _, r := range s.recs {
		if r.Phase != Done || r.At.After(cutoff) {
			kept = append(kept, r)
		}
	}
	s.recs = kept
	return s, nil
}

// Close releases the lock.
func (s *Store) Close() { s.lock.Close() }

// Seen reports whether this connector has started (or tried to start) the
// request before.
func (s *Store) Seen(server, id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.find(server, id) >= 0
}

// Put saves a record, replacing any for the same request, and writes the
// file before returning.
func (s *Store) Put(r Record) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	r.At = time.Now().UTC()
	if i := s.find(r.Server, r.ID); i >= 0 {
		s.recs[i] = r
	} else {
		s.recs = append(s.recs, r)
	}
	return s.write()
}

// Pending lists a server's records that still have something to report.
func (s *Store) Pending(server string) []Record {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []Record
	for _, r := range s.recs {
		if r.Server == server && r.Phase != Done {
			out = append(out, r)
		}
	}
	return out
}

func (s *Store) find(server, id string) int {
	for i, r := range s.recs {
		if r.Server == server && r.ID == id {
			return i
		}
	}
	return -1
}

// write replaces the file atomically: a temporary file, synced, renamed.
func (s *Store) write() error {
	data, err := json.MarshalIndent(s.recs, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}
