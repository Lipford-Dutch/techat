package session

import (
	"strings"
	"testing"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
)

const server = "https://chat.example.com"

func envOf(t *testing.T, w api.Work) (map[string]string, []string) {
	t.Helper()
	env, rejected := Env([]string{"HOME=/home/x", "TECHAT_ROOM=stale", "TOKEN_VAR=tcc_secret", "OTHER=has tcc_secret inside"},
		server, w, "m4rk3r", []string{"TOKEN_VAR"}, []string{"tcc_secret"})
	m := map[string]string{}
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		m[k] = v
	}
	return m, rejected
}

func TestSourceURLAllowsOnlyPlainCharacters(t *testing.T) {
	good := []string{server + "/rooms/website/threads/88", server + "/rooms/a-b/threads/1?at=2#m-3", server + "/x/%20y/@z+1,2=[3]~"}
	for _, u := range good {
		if m, _ := envOf(t, api.Work{ID: "1", SourceURL: u}); m["CONNECTOR_SOURCE_URL"] != u {
			t.Errorf("%q was refused", u)
		}
	}
	bad := []string{
		server + "/rooms/x'y", server + "/rooms/$(id)", server + "/a;b", server + "/a&b", server + "/a!b",
		server + "/a*b", server + "/a b", server + "/a\"b", server + "/a`b", server + "/a\nb", server + "/a/../b",
		server + "evil.example/x", "https://evil.example/rooms/x", server,
	}
	for _, u := range bad {
		m, rejected := envOf(t, api.Work{ID: "1", SourceURL: u})
		if _, ok := m["CONNECTOR_SOURCE_URL"]; ok {
			t.Errorf("%q was accepted", u)
		}
		if len(rejected) == 0 {
			t.Errorf("%q was not reported as left unset", u)
		}
	}
}

func TestPatternsMatchTheDocs(t *testing.T) {
	m, rejected := envOf(t, api.Work{ID: "41", ScopeKind: "room", ScopeID: "3", ScopeSlug: "web-site-2", Thread: "88"})
	want := map[string]string{"TECHAT_URL": server, "TECHAT_ROOM": "web-site-2", "TECHAT_THREAD": "88", "TECHAT_WORK_ID": "41",
		"CONNECTOR_SERVER_URL": server, "CONNECTOR_WORK_ID": "41", "CONNECTOR_SCOPE_KIND": "room", "CONNECTOR_SCOPE_ID": "3",
		MarkerVar: "m4rk3r", "HOME": "/home/x"}
	for k, v := range want {
		if m[k] != v {
			t.Errorf("%s = %q, want %q", k, m[k], v)
		}
	}
	if len(rejected) != 0 {
		t.Errorf("rejected %v", rejected)
	}
	if _, ok := m["TOKEN_VAR"]; ok {
		t.Error("the token's variable reached the session")
	}
	if _, ok := m["OTHER"]; ok {
		t.Error("a variable holding the token reached the session")
	}

	m, rejected = envOf(t, api.Work{ID: "41", ScopeKind: "room", ScopeID: "3 ", ScopeSlug: "Web_Site", Thread: "-1"})
	for _, k := range []string{"TECHAT_ROOM", "TECHAT_THREAD", "CONNECTOR_SCOPE_ID"} {
		if _, ok := m[k]; ok {
			t.Errorf("%s was set from a bad value", k)
		}
	}
	if len(rejected) != 3 {
		t.Errorf("rejected %v, want 3", rejected)
	}

	m, _ = envOf(t, api.Work{ID: "41", ScopeKind: "channel"})
	if _, ok := m["CONNECTOR_SCOPE_KIND"]; ok {
		t.Error("a scope kind other than room or project was set")
	}
	if _, ok := m["TECHAT_URL"]; ok {
		t.Error("TECHAT_ variables were set for a scope that is not a room")
	}
}
