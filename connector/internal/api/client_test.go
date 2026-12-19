package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

func TestMachineName(t *testing.T) {
	for in, want := range map[string]string{
		"  omarchy ":                 "omarchy",
		"bad\x07bell\r\n":            "badbell",
		"":                           "",
		"\t":                         "",
		strings.Repeat("é", 70):      strings.Repeat("é", 64),
		"Keith’s MacBook Pro (2026)": "Keith’s MacBook Pro (2026)",
	} {
		if got := MachineName(in); got != want {
			t.Errorf("MachineName(%q) = %q, want %q", in, got, want)
		}
	}
}

// seen records what a server was sent.
type seen struct {
	mu       sync.Mutex
	machines []string
	queries  []string
	bodies   []map[string]any
}

func server(t *testing.T, s *seen, features string, status int) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		s.machines = append(s.machines, r.Header.Get("X-Connector-Machine"))
		s.queries = append(s.queries, r.URL.RawQuery)
		var b map[string]any
		json.NewDecoder(r.Body).Decode(&b)
		s.bodies = append(s.bodies, b)
		s.mu.Unlock()
		if features != "" {
			w.Header().Set("X-Connector-Features", features)
		}
		w.WriteHeader(status)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestTakeNamesAgentsAndReadsFeatures(t *testing.T) {
	var s seen
	srv := server(t, &s, " agent_ids ,progress,, machine", 204)
	c := New(srv.URL, "tcc_x", "test").WithMachine("box")

	res, err := c.Take(context.Background(), 0, []string{"7", "8"})
	if err != nil || res.Status != 204 {
		t.Fatalf("%v %v", res, err)
	}
	if !res.Has(FeatureAgentIDs) || !res.Has(FeatureProgress) || res.Has("nope") {
		t.Errorf("features %q", res.Features)
	}
	c.Take(context.Background(), 0, nil)
	if s.queries[0] != "wait=0&agent_ids=7,8" || s.queries[1] != "wait=0" {
		t.Errorf("queries %q", s.queries)
	}
	if s.machines[0] != "box" || s.machines[1] != "box" {
		t.Errorf("machines %q", s.machines)
	}
}

func TestNoMachineSendsNoHeader(t *testing.T) {
	var s seen
	srv := server(t, &s, "", 204)
	res, _ := New(srv.URL, "tcc_x", "test").WithMachine(" \x00 ").Take(context.Background(), 0, nil)
	if s.machines[0] != "" {
		t.Errorf("sent machine %q", s.machines[0])
	}
	if res.Has(FeatureAgentIDs) {
		t.Error("a server naming no features has none")
	}
}

func TestProgressIsOneBoundedLine(t *testing.T) {
	var s seen
	srv := server(t, &s, "", 201)
	c := New(srv.URL, "tcc_x", "test")
	res, err := c.Progress(context.Background(), "41", "claim", ProgressInfo, "  a\nb\t c "+strings.Repeat("x", 300))
	if err != nil || res.Status != 201 || res.Work != nil {
		t.Fatalf("%+v %v", res, err)
	}
	b := s.bodies[0]
	msg := b["message"].(string)
	if !strings.HasPrefix(msg, "a b c x") || len([]rune(msg)) != 200 || strings.ContainsAny(msg, "\n\t") {
		t.Errorf("message %q", msg)
	}
	if b["claim"] != "claim" || b["kind"] != "info" {
		t.Errorf("body %v", b)
	}
}
