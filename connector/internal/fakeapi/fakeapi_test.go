package fakeapi

import (
	"strconv"
	"testing"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
)

func TestV11FiltersAndTakesProgress(t *testing.T) {
	s := New("tok")
	defer s.Close()
	seven := s.Add(Work{AgentID: 7})
	eight := s.Add(Work{AgentID: 8})
	client := api.New(s.URL, s.Token, "test").WithMachine("box")
	ctx := t.Context()

	take, err := client.Take(ctx, 0, []string{"8"})
	if err != nil || take.Status != 200 || !take.Has(api.FeatureAgentIDs) || !take.Has(api.FeatureProgress) {
		t.Fatalf("take: %+v, %v", take, err)
	}
	w := take.Work
	if w.ID != strconv.FormatInt(eight, 10) || w.AgentID != "8" || w.Claim == "" || s.Item(seven).HandedOut {
		t.Fatalf("wanted agent 8's request with a claim, got %+v", w)
	}
	if r, err := client.Progress(ctx, w.ID, w.Claim, api.ProgressInfo, "x"); err != nil || r.Status != 409 {
		t.Fatalf("progress before started: %+v, %v", r, err)
	}
	if r, err := client.Started(ctx, w.ID, w.Claim, 0); err != nil || r.Status != 200 || r.Work.Status != "started" {
		t.Fatalf("started: %+v, %v", r, err)
	}
	if r, err := client.Progress(ctx, w.ID, w.Claim, api.ProgressInfo, "go"); err != nil || r.Status != 201 {
		t.Fatalf("progress: %+v, %v", r, err)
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
	client := api.New(s.URL, s.Token, "test")
	ctx := t.Context()

	take, err := client.Take(ctx, 0, []string{"8"})
	if err != nil || take.Status != 200 || len(take.Features) != 0 {
		t.Fatalf("take: %+v, %v", take, err)
	}
	w := take.Work
	if w.ID != strconv.FormatInt(seven, 10) || w.AgentID != "7" || w.Claim == "" {
		t.Fatalf("wanted the oldest request, got %+v", w)
	}
	if r, err := client.Started(ctx, w.ID, w.Claim, 0); err != nil || r.Status != 200 {
		t.Fatalf("started: %+v, %v", r, err)
	}
	if r, err := client.Progress(ctx, w.ID, w.Claim, api.ProgressInfo, "x"); err != nil || r.Status != 404 {
		t.Fatalf("progress on v1.0: %+v, %v", r, err)
	}
}
