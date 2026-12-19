package fakeapi

import (
	"bytes"
	"encoding/json"
	"net/http"
	"testing"
)

func call(t *testing.T, s *Server, method, path string, body any) *http.Response {
	t.Helper()
	var rd *bytes.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	} else {
		rd = bytes.NewReader(nil)
	}
	req, _ := http.NewRequest(method, s.URL+path, rd)
	req.Header.Set("Authorization", "Bearer "+s.Token)
	req.Header.Set("X-Connector-Machine", "box")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func claimOf(t *testing.T, resp *http.Response) string {
	var w struct {
		Claim string `json:"claim"`
	}
	json.NewDecoder(resp.Body).Decode(&w)
	return w.Claim
}

func TestV11FiltersAndTakesProgress(t *testing.T) {
	s := New("tok")
	defer s.Close()
	seven := s.Add(Work{AgentID: 7})
	eight := s.Add(Work{AgentID: 8})

	resp := call(t, s, "GET", "/api/connector/work?wait=0&agent_ids=8", nil)
	if resp.StatusCode != 200 || resp.Header.Get("X-Connector-Features") == "" {
		t.Fatalf("take: %d %q", resp.StatusCode, resp.Header.Get("X-Connector-Features"))
	}
	claim := claimOf(t, resp)
	if !s.Item(eight).HandedOut || s.Item(seven).HandedOut {
		t.Fatal("the filter did not pick agent 8's request")
	}
	if r := call(t, s, "POST", "/api/connector/work/2/progress", map[string]any{"claim": claim, "message": "x"}); r.StatusCode != 409 {
		t.Fatalf("progress before started: %d", r.StatusCode)
	}
	call(t, s, "POST", "/api/connector/work/2/started", map[string]any{"claim": claim})
	if r := call(t, s, "POST", "/api/connector/work/2/progress", map[string]any{"claim": claim, "message": "go"}); r.StatusCode != 201 {
		t.Fatalf("progress: %d", r.StatusCode)
	}
	if p := s.Item(eight).Progress; len(p) != 1 || p[0] != "info: go" {
		t.Fatalf("progress kept: %q", p)
	}
	if m := s.Machines(); len(m) == 0 || m[0] != "box" {
		t.Fatalf("machines: %q", m)
	}
	if q := s.TakeAgentIDs(); len(q) != 1 || q[0] != "8" {
		t.Fatalf("take agent_ids: %q", q)
	}
}

func TestV10IgnoresTheFilterAndHasNoProgress(t *testing.T) {
	s := New("tok")
	defer s.Close()
	s.V11.Store(false)
	seven := s.Add(Work{AgentID: 7})
	s.Add(Work{AgentID: 8})

	resp := call(t, s, "GET", "/api/connector/work?wait=0&agent_ids=8", nil)
	if resp.StatusCode != 200 || resp.Header.Get("X-Connector-Features") != "" {
		t.Fatalf("take: %d %q", resp.StatusCode, resp.Header.Get("X-Connector-Features"))
	}
	claim := claimOf(t, resp)
	if !s.Item(seven).HandedOut {
		t.Fatal("a v1.0 server should hand out the oldest, ignoring agent_ids")
	}
	call(t, s, "POST", "/api/connector/work/1/started", map[string]any{"claim": claim})
	if r := call(t, s, "POST", "/api/connector/work/1/progress", map[string]any{"claim": claim, "message": "x"}); r.StatusCode != 404 {
		t.Fatalf("progress on v1.0: %d", r.StatusCode)
	}
}
