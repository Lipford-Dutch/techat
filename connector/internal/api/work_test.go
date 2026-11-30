package api

import (
	"testing"
	"time"
)

func TestParseWorkNeedsADigitId(t *testing.T) {
	for _, body := range []string{`{"id":"41"}`, `{"id":"../41"}`, `{"id":-1}`, `{"id":4.5}`, `{"id":null}`, `[]`, `nope`} {
		if _, err := ParseWork([]byte(body)); err == nil {
			t.Errorf("%s was accepted", body)
		}
	}
	w, err := ParseWork([]byte(`{"id":41,"agent":"not an object","scope":{"kind":"room","id":"3; ls","slug":7},
		"source":{"thread":[1]},"text":"hi","claim":"c"}`))
	if err != nil {
		t.Fatal(err)
	}
	if w.ID != "41" || w.AgentName != "" || w.ScopeKind != "room" || w.ScopeID != "3; ls" || w.ScopeSlug != "" ||
		w.Thread != "[1]" || w.Text != "hi" || w.Claim != "c" {
		t.Errorf("got %+v", w)
	}
}

func TestRetryAfter(t *testing.T) {
	for in, want := range map[string]time.Duration{"": 0, "5": 5 * time.Second, "-3": 0, "junk": 0, "99999": 10 * time.Minute} {
		if got := retryAfter(in); got != want {
			t.Errorf("retryAfter(%q) = %v, want %v", in, got, want)
		}
	}
}
