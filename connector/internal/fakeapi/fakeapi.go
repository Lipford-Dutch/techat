// Package fakeapi is an in-memory connector API for tests: the routes, states
// and claim rules of the contract, with switches to make it misbehave.
package fakeapi

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Work is a request to queue. Scope and Source are sent as given, so a test
// can put anything in them.
type Work struct {
	AgentID   any
	AgentName any
	Scope     any
	Source    any
	Text      string
}

// Item is a request as the fake holds it.
type Item struct {
	ID         int64
	Status     string
	HandedOut  bool
	Claim      string
	ExitStatus *int
	Reason     string
	Started    int // times started was accepted
	Declined   string
	Progress   []string // "kind: message" for every progress line accepted
	// Interval is the progress_interval_seconds the accepted started report
	// stated, as decoded from JSON (nil when it stated none).
	Interval any
	Work     Work
}

// Server is the fake API.
type Server struct {
	*httptest.Server
	Token string

	// DeclineRoute makes POST .../declined exist (techat); off, it is 404 (Cairn).
	DeclineRoute atomic.Bool
	// V11 makes the server techat v1.1: a take honours agent_ids, POST
	// .../progress exists, and every authenticated answer names the
	// features in X-Connector-Features. Off, it is a v1.0 server: agent_ids
	// is ignored, progress is 404 and no features are named.
	V11 atomic.Bool
	// NoInterval leaves progress_interval out of a V11 server's features:
	// techat 1.1 to 1.3, which time a quiet session at 60 s.
	NoInterval atomic.Bool
	// Down makes every request fail at the connection.
	Down atomic.Bool
	// RetryAfter, when set, is sent with every 204.
	RetryAfter atomic.Int64
	// IgnoreWait answers a take at once.
	IgnoreWait atomic.Bool
	// TooMany answers every request 429 with Retry-After: 1.
	TooMany atomic.Bool
	// ConflictOnStarted answers every started with 409.
	ConflictOnStarted atomic.Bool
	// StartedFailures is how many more started reports to answer 503.
	StartedFailures atomic.Int64
	// FinishedFailures is how many more finished reports to answer with
	// FinishedStatus (503 when 0), with Retry-After FinishedRetryAfter if set.
	FinishedFailures   atomic.Int64
	FinishedStatus     atomic.Int64
	FinishedRetryAfter atomic.Int64
	// AlwaysHandOut, set to an id, makes every take hand that request out
	// again with a new claim, whatever its state.
	AlwaysHandOut atomic.Int64
	revoked       atomic.Bool
	// Takes counts GET /api/connector/work that reached the handler.
	Takes atomic.Int64
	// Attempts counts every connection that reached the server, down or not.
	Attempts atomic.Int64

	mu        sync.Mutex
	maxActive int
	items     []*Item
	claims    int
	changed   chan struct{}
	calls     []string
	machines  []string
	takeIDs   []string
}

// New starts a fake that accepts token.
func New(token string) *Server {
	s := &Server{Token: token, changed: make(chan struct{})}
	s.DeclineRoute.Store(true)
	s.V11.Store(true)
	s.Server = httptest.NewServer(http.HandlerFunc(s.serve))
	return s
}

// Add queues a request and returns its id.
func (s *Server) Add(w Work) int64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	it := &Item{ID: int64(len(s.items) + 1), Status: "queued", Work: w}
	s.items = append(s.items, it)
	s.signal()
	return it.ID
}

// Cancel cancels a request, as a person would.
func (s *Server) Cancel(id int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if it := s.find(id); it != nil {
		it.Status = "cancelled"
		it.HandedOut = false
	}
}

// Revoke revokes the token: every later request, and any take waiting now,
// is answered 401 at once.
func (s *Server) Revoke() {
	s.revoked.Store(true)
	s.mu.Lock()
	s.signal()
	s.mu.Unlock()
}

// ForceStarted puts a request in the started state with claim, as if a
// connector had started it.
func (s *Server) ForceStarted(id int64, claim string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if it := s.find(id); it != nil {
		it.Status, it.HandedOut, it.Claim, it.Started = "started", false, claim, it.Started+1
	}
}

// Count is how many answered calls match "METHOD path" exactly.
func (s *Server) Count(prefix string) int {
	n := 0
	for _, c := range s.Calls() {
		if strings.HasPrefix(c, prefix+" ") {
			n++
		}
	}
	return n
}

// Requeue puts a request back in the queue whatever its state, as if its
// hand-out had expired, so the next take hands it out with a new claim.
func (s *Server) Requeue(id int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if it := s.find(id); it != nil {
		it.Status, it.HandedOut = "queued", false
		s.signal()
	}
}

// Item returns a copy of a request.
func (s *Server) Item(id int64) Item {
	s.mu.Lock()
	defer s.mu.Unlock()
	if it := s.find(id); it != nil {
		return *it
	}
	return Item{}
}

// Calls lists "METHOD path status" for every request answered.
func (s *Server) Calls() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.calls...)
}

// Machines lists the X-Connector-Machine of every request that reached the
// server ("" when absent).
func (s *Server) Machines() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.machines...)
}

// TakeAgentIDs lists the agent_ids of every take that reached the handler
// ("" when absent).
func (s *Server) TakeAgentIDs() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.takeIDs...)
}

// WaitFor polls cond every 10ms until it holds or d passes.
func (s *Server) WaitFor(d time.Duration, cond func() bool) bool {
	end := time.Now().Add(d)
	for time.Now().Before(end) {
		if cond() {
			return true
		}
		time.Sleep(10 * time.Millisecond)
	}
	return cond()
}

// MaxActive is the most requests that were handed out and not yet answered
// (started or declined) at once.
func (s *Server) MaxActive() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.maxActive
}

func (s *Server) noteActive() {
	n := 0
	for _, it := range s.items {
		if it.HandedOut {
			n++
		}
	}
	s.maxActive = max(s.maxActive, n)
}

func (s *Server) find(id int64) *Item {
	for _, it := range s.items {
		if it.ID == id {
			return it
		}
	}
	return nil
}

func (s *Server) signal() {
	close(s.changed)
	s.changed = make(chan struct{})
}

var routeRe = regexp.MustCompile(`^/api/connector/work/([0-9]+)(/(started|finished|declined|progress))?$`)

func (s *Server) serve(w http.ResponseWriter, r *http.Request) {
	s.Attempts.Add(1)
	if s.Down.Load() {
		if hj, ok := w.(http.Hijacker); ok {
			if conn, _, err := hj.Hijack(); err == nil {
				conn.Close()
				return
			}
		}
	}
	rec := &recorder{ResponseWriter: w, status: 200}
	defer func() {
		s.mu.Lock()
		s.calls = append(s.calls, fmt.Sprintf("%s %s %d", r.Method, r.URL.Path, rec.status))
		s.mu.Unlock()
	}()
	w = rec
	s.mu.Lock()
	s.machines = append(s.machines, r.Header.Get("X-Connector-Machine"))
	s.mu.Unlock()

	if r.Header.Get("Authorization") != "Bearer "+s.Token || s.revoked.Load() {
		writeJSON(w, 401, map[string]any{"error": "unauthorized"})
		return
	}
	if s.V11.Load() {
		features := "agent_ids, progress, machine, progress_interval"
		if s.NoInterval.Load() {
			features = "agent_ids, progress, machine"
		}
		w.Header().Set("X-Connector-Features", features)
	}
	if s.TooMany.Load() {
		w.Header().Set("Retry-After", "1")
		writeJSON(w, 429, map[string]any{"error": "too many requests"})
		return
	}
	if r.URL.Path == "/api/connector/work" && r.Method == http.MethodGet {
		s.take(w, r)
		return
	}
	m := routeRe.FindStringSubmatch(r.URL.Path)
	if m == nil {
		writeJSON(w, 404, map[string]any{"error": "not found"})
		return
	}
	id, _ := strconv.ParseInt(m[1], 10, 64)
	switch {
	case m[3] == "" && r.Method == http.MethodGet:
		s.mu.Lock()
		it := s.find(id)
		var body map[string]any
		if it != nil {
			body = render(it, false)
		}
		s.mu.Unlock()
		if it == nil {
			writeJSON(w, 404, map[string]any{"error": "not found"})
			return
		}
		writeJSON(w, 200, body)
	case r.Method == http.MethodPost && m[3] != "":
		s.report(w, r, id, m[3])
	default:
		writeJSON(w, 404, map[string]any{"error": "not found"})
	}
}

func (s *Server) take(w http.ResponseWriter, r *http.Request) {
	s.Takes.Add(1)
	wait, err := strconv.Atoi(r.URL.Query().Get("wait"))
	if err != nil || wait < 0 {
		writeJSON(w, 422, map[string]any{"error": "wait must be a whole number."})
		return
	}
	if s.IgnoreWait.Load() {
		wait = 0
	}
	raw := r.URL.Query().Get("agent_ids")
	s.mu.Lock()
	s.takeIDs = append(s.takeIDs, raw)
	s.mu.Unlock()
	var only map[string]bool
	if raw != "" && s.V11.Load() {
		only = map[string]bool{}
		for _, id := range strings.Split(raw, ",") {
			only[id] = true
		}
	}
	deadline := time.Now().Add(time.Duration(min(wait, 25)) * time.Second)
	if id := s.AlwaysHandOut.Load(); id > 0 {
		s.mu.Lock()
		if it := s.find(id); it != nil {
			s.claims++
			it.Status, it.HandedOut, it.Claim = "queued", true, fmt.Sprintf("claim-%d", s.claims)
			body := render(it, true)
			s.mu.Unlock()
			writeJSON(w, 200, body)
			return
		}
		s.mu.Unlock()
	}
	for {
		s.mu.Lock()
		for _, it := range s.items {
			if it.Status == "queued" && !it.HandedOut && (only == nil || only[fmt.Sprint(it.Work.AgentID)]) {
				s.claims++
				it.HandedOut, it.Claim = true, fmt.Sprintf("claim-%d", s.claims)
				s.noteActive()
				body := render(it, true)
				s.mu.Unlock()
				writeJSON(w, 200, body)
				return
			}
		}
		ch := s.changed
		s.mu.Unlock()
		if s.revoked.Load() {
			writeJSON(w, 401, map[string]any{"error": "unauthorized"})
			return
		}
		left := time.Until(deadline)
		if left <= 0 {
			break
		}
		select {
		case <-ch:
		case <-time.After(left):
		case <-r.Context().Done():
			return
		}
	}
	if ra := s.RetryAfter.Load(); ra > 0 {
		w.Header().Set("Retry-After", strconv.FormatInt(ra, 10))
	}
	w.WriteHeader(204)
}

func (s *Server) report(w http.ResponseWriter, r *http.Request, id int64, what string) {
	if (what == "declined" && !s.DeclineRoute.Load()) || (what == "progress" && !s.V11.Load()) {
		writeJSON(w, 404, map[string]any{"error": "not found"})
		return
	}
	var body struct {
		Claim      any `json:"claim"`
		ExitStatus any `json:"exit_status"`
		Reason     any `json:"reason"`
		Kind       any `json:"kind"`
		Message    any `json:"message"`
		Interval   any `json:"progress_interval_seconds"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writeJSON(w, 400, map[string]any{"error": "not JSON"})
		return
	}
	claim, ok := body.Claim.(string)
	if !ok {
		writeJSON(w, 422, map[string]any{"error": "claim is required."})
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	it := s.find(id)
	if it == nil {
		writeJSON(w, 404, map[string]any{"error": "not found"})
		return
	}
	conflict := func(msg string) { writeJSON(w, 409, map[string]any{"error": msg, "work": render(it, false)}) }
	if what == "started" && s.StartedFailures.Add(-1) >= 0 {
		writeJSON(w, 503, map[string]any{"error": "database busy"})
		return
	}
	if what == "finished" && s.FinishedFailures.Add(-1) >= 0 {
		status := int(s.FinishedStatus.Load())
		if status == 0 {
			status = 503
		}
		if ra := s.FinishedRetryAfter.Load(); ra > 0 {
			w.Header().Set("Retry-After", strconv.FormatInt(ra, 10))
		}
		writeJSON(w, status, map[string]any{"error": "not now"})
		return
	}
	if what == "started" && s.ConflictOnStarted.Load() {
		conflict("This request is not waiting to start.")
		return
	}
	switch what {
	case "progress":
		kind, _ := body.Kind.(string)
		msg, ok := body.Message.(string)
		if !ok || strings.TrimSpace(msg) == "" || len([]rune(msg)) > 200 || strings.ContainsAny(msg, "\r\n") {
			writeJSON(w, 422, map[string]any{"error": "message must be text with words in it."})
			return
		}
		if kind == "" {
			kind = "info"
		}
		if it.Status != "started" || claim != it.Claim {
			conflict("This request is not running.")
			return
		}
		it.Progress = append(it.Progress, kind+": "+msg)
		writeJSON(w, 201, map[string]any{"work_id": it.ID, "kind": kind, "message": msg})
		return
	case "started", "declined":
		takesInterval := s.V11.Load() && !s.NoInterval.Load()
		if n, ok := body.Interval.(float64); what == "started" && takesInterval && body.Interval != nil &&
			(!ok || n != float64(int(n)) || n < 10 || n > 3600) {
			writeJSON(w, 422, map[string]any{"error": "progress_interval_seconds must be a whole number from 10 to 3600."})
			return
		}
		if it.Status != "queued" || !it.HandedOut || claim != it.Claim {
			conflict("This request is not waiting to start.")
			return
		}
		if what == "started" {
			it.Status, it.Started, it.Interval = "started", it.Started+1, body.Interval
		} else {
			reason, _ := body.Reason.(string)
			it.Status, it.Declined, it.Reason = "failed", reason, "declined: "+reason
		}
		it.HandedOut = false
		s.noteActive()
	case "finished":
		n, ok := body.ExitStatus.(float64)
		if !ok || n != float64(int(n)) {
			writeJSON(w, 422, map[string]any{"error": "exit_status must be a whole number."})
			return
		}
		if it.Status != "started" || claim != it.Claim {
			conflict("This request is not running.")
			return
		}
		code := int(n)
		it.ExitStatus = &code
		if code == 0 {
			it.Status = "finished"
		} else {
			it.Status, it.Reason = "failed", fmt.Sprintf("ended with exit status %d", code)
		}
	}
	writeJSON(w, 200, render(it, false))
}

func render(it *Item, withClaim bool) map[string]any {
	m := map[string]any{
		"id":           it.ID,
		"status":       it.Status,
		"agent":        map[string]any{"id": it.Work.AgentID, "name": it.Work.AgentName},
		"scope":        it.Work.Scope,
		"source":       it.Work.Source,
		"text":         it.Work.Text,
		"requested_by": map[string]any{"id": 1, "name": "Sam"},
		"handed_out":   it.HandedOut,
		"exit_status":  it.ExitStatus,
		"reason":       nilIfEmpty(it.Reason),
	}
	if withClaim {
		m["claim"] = it.Claim
	}
	return m
}

func nilIfEmpty(s string) any {
	if s == "" {
		return nil
	}
	return s
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

type recorder struct {
	http.ResponseWriter
	status int
}

func (r *recorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}

// Room is a techat scope for a room slug.
func Room(id int, slug string) map[string]any {
	return map[string]any{"kind": "room", "id": id, "name": strings.ToUpper(slug[:1]) + slug[1:], "slug": slug}
}

// Message is a techat source for a message in a thread.
func Message(base string, id, thread int, slug string) map[string]any {
	return map[string]any{"kind": "message", "id": id, "thread": thread, "title": "Fix it",
		"url": fmt.Sprintf("%s/rooms/%s/threads/%d", base, slug, thread)}
}
