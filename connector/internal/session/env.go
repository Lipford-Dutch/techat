package session

import (
	"net"
	"net/url"
	"regexp"
	"runtime"
	"slices"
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
		drop[envKey(k)] = true
	}
	for _, k := range tokenEnvs {
		drop[envKey(k)] = true
	}
	for _, kv := range base {
		k, v, _ := strings.Cut(kv, "=")
		if drop[envKey(k)] || containsAny(v, tokens) {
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
// or control characters) and no "..". A server on this machine may spell
// its own address with another loopback name (127.0.0.1 for localhost) on
// the same scheme and port, and that is the same server.
func sourceURLOK(serverURL, u string) bool {
	if len(u) > 2000 {
		return false
	}
	for _, base := range sameServer(serverURL) {
		if rest, ok := strings.CutPrefix(u, base+"/"); ok {
			return urlRestRe.MatchString(rest) && !strings.Contains(rest, "..")
		}
	}
	return false
}

var loopbackNames = []string{"localhost", "127.0.0.1", "::1"}

// sameServer is the server's address and, when its host is a loopback name,
// the same address with each other loopback name.
func sameServer(serverURL string) []string {
	out := []string{serverURL}
	p, err := url.Parse(serverURL)
	if err != nil || !slices.Contains(loopbackNames, p.Hostname()) {
		return out
	}
	for _, name := range loopbackNames {
		if name == p.Hostname() {
			continue
		}
		q := *p
		if port := p.Port(); port != "" {
			q.Host = net.JoinHostPort(name, port)
		} else if strings.Contains(name, ":") {
			q.Host = "[" + name + "]"
		} else {
			q.Host = name
		}
		out = append(out, q.String())
	}
	return out
}

func containsAny(v string, needles []string) bool {
	for _, n := range needles {
		if n != "" && strings.Contains(v, n) {
			return true
		}
	}
	return false
}

func envKey(k string) string {
	if runtime.GOOS == "windows" {
		return strings.ToUpper(k)
	}
	return k
}
