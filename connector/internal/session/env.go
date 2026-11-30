package session

import (
	"regexp"
	"strings"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
	"github.com/Lipford-Dutch/techat/connector/internal/config"
)

// The variables the connector sets. Any of them already in the connector's
// own environment is dropped, so a value that fails its check is unset, not
// inherited.
var managed = []string{
	"TECHAT_URL", "TECHAT_ROOM", "TECHAT_THREAD", "TECHAT_WORK_ID",
	"CONNECTOR_SERVER_URL", "CONNECTOR_WORK_ID", "CONNECTOR_SCOPE_KIND",
	"CONNECTOR_SCOPE_ID", "CONNECTOR_SOURCE_URL", MarkerVar,
}

var (
	// After the server's own address, a link may hold only these.
	urlRestRe = regexp.MustCompile(`^[A-Za-z0-9\-._~:/?#\[\]@%=+,]*$`)
)

// Env builds the session's environment: base (the connector's own) without
// the connector tokens and the managed variables, plus the managed variables
// from the request whose values pass their checks. rejected names each
// variable left unset because its value failed.
func Env(base []string, serverURL string, w api.Work, marker string, tokenEnvs []string, tokens []string) (env []string, rejected []string) {
	drop := map[string]bool{}
	for _, k := range managed {
		drop[k] = true
	}
	for _, k := range tokenEnvs {
		drop[k] = true
	}
	for _, kv := range base {
		k, v, _ := strings.Cut(kv, "=")
		if drop[k] || containsAny(v, tokens) {
			continue
		}
		env = append(env, kv)
	}

	set := func(k, v string, ok bool) {
		if ok {
			env = append(env, k+"="+v)
		} else if v != "" {
			rejected = append(rejected, k)
		}
	}
	room := w.ScopeKind == "room"
	set("CONNECTOR_SERVER_URL", serverURL, true)
	set("CONNECTOR_WORK_ID", w.ID, config.IsDigits(w.ID))
	set(MarkerVar, marker, true)
	set("CONNECTOR_SCOPE_KIND", w.ScopeKind, w.ScopeKind == "room" || w.ScopeKind == "project")
	set("CONNECTOR_SCOPE_ID", w.ScopeID, config.IsDigits(w.ScopeID))
	set("CONNECTOR_SOURCE_URL", w.SourceURL, sourceURLOK(serverURL, w.SourceURL))
	if room {
		set("TECHAT_URL", serverURL, true)
		set("TECHAT_ROOM", w.ScopeSlug, config.IsSlug(w.ScopeSlug))
		set("TECHAT_THREAD", w.Thread, config.IsDigits(w.Thread))
		set("TECHAT_WORK_ID", w.ID, config.IsDigits(w.ID))
	}
	return env, rejected
}

// sourceURLOK accepts a link only on the configured server, followed by
// letters, digits and -._~:/?#[]@%=+, only (no quotes, $, ;, &, !, *, spaces
// or control characters) and no "..".
func sourceURLOK(serverURL, u string) bool {
	rest, ok := strings.CutPrefix(u, serverURL+"/")
	return ok && len(u) <= 2000 && urlRestRe.MatchString(rest) && !strings.Contains(rest, "..")
}

func containsAny(v string, needles []string) bool {
	for _, n := range needles {
		if n != "" && strings.Contains(v, n) {
			return true
		}
	}
	return false
}
