// Package api speaks the connector API: take a work request (for any agent,
// or only the free ones), report it started, finished or declined, report
// progress while it runs, and read it back to see a cancel. Every request
// names this machine in X-Connector-Machine.
package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
	"unicode"
)

// Decline reasons techat understands.
const (
	ReasonNoMapping          = "no_mapping"
	ReasonAgentNotConfigured = "agent_not_configured"
	ReasonBusy               = "busy"
)

// Progress kinds the contract knows.
const (
	ProgressInfo  = "info"
	ProgressTool  = "tool"
	ProgressError = "error"
)

// Features a server names in X-Connector-Features (techat v1.1 on).
const (
	FeatureAgentIDs = "agent_ids"
	FeatureProgress = "progress"
	// FeatureProgressInterval: started takes progress_interval_seconds,
	// and the server times a quiet session from it (techat v1.4 on).
	FeatureProgressInterval = "progress_interval"
)

// The progress intervals a server that names FeatureProgressInterval takes.
const (
	ProgressIntervalMin = 10 * time.Second
	ProgressIntervalMax = time.Hour
)

const (
	maxBody     = 1 << 20
	machineMax  = 64
	progressMax = 200
)

// Client talks to one server with one connector token.
type Client struct {
	base      string
	token     string
	userAgent string
	machine   string
	hc        *http.Client
}

// New makes a client for the server at base (no trailing slash). Redirects
// are not followed, so the token only ever goes to base.
func New(base, token, version string) *Client {
	return &Client{
		base:      base,
		token:     token,
		userAgent: "techat-connector/" + version,
		hc: &http.Client{
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
}

// WithMachine sets the name sent in X-Connector-Machine, tidied by
// MachineName; an empty name sends no header. It returns c.
func (c *Client) WithMachine(name string) *Client {
	c.machine = MachineName(name)
	return c
}

// MachineName tidies a machine name for the header: printable characters
// only, trimmed, at most 64 characters. "" when nothing is left.
func MachineName(name string) string {
	name = strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, name)
	name = strings.TrimSpace(name)
	if r := []rune(name); len(r) > machineMax {
		name = strings.TrimSpace(string(r[:machineMax]))
	}
	return name
}

// Hostname is this machine's host name as MachineName tidies it, or "".
func Hostname() string {
	h, err := os.Hostname()
	if err != nil {
		return ""
	}
	return MachineName(h)
}

// Result is a server's answer. Work is set when the body held a request
// (200, or the "work" of a 409).
type Result struct {
	Status     int
	Work       *Work
	RetryAfter time.Duration // 0 when absent
	Error      string        // the server's "error", if any
	Features   []string      // X-Connector-Features, if sent
}

// Has reports whether the server named feature in X-Connector-Features.
func (r Result) Has(feature string) bool {
	for _, f := range r.Features {
		if f == feature {
			return true
		}
	}
	return false
}

// Take asks for the next request, waiting up to wait seconds. With agentIDs
// (digits), only work for those agents is asked for; nil asks for any. A
// server that does not filter (Cairn, techat before v1.1) ignores them and
// does not name FeatureAgentIDs in the answer.
func (c *Client) Take(ctx context.Context, wait int, agentIDs []string) (Result, error) {
	path := "/api/connector/work?wait=" + strconv.Itoa(wait)
	if len(agentIDs) > 0 {
		path += "&agent_ids=" + strings.Join(agentIDs, ",")
	}
	return c.do(ctx, http.MethodGet, path, nil, time.Duration(wait)*time.Second+20*time.Second)
}

// Get reads a request as it stands.
func (c *Client) Get(ctx context.Context, id string) (Result, error) {
	return c.do(ctx, http.MethodGet, "/api/connector/work/"+id, nil, 30*time.Second)
}

// Ping makes one authenticated request that changes nothing: request 0 never
// exists, so a good token gets 404 and a bad one 401.
func (c *Client) Ping(ctx context.Context) (Result, error) {
	return c.do(ctx, http.MethodGet, "/api/connector/work/0", nil, 30*time.Second)
}

// Started reports that the session began. A progressEvery above zero says
// how often progress will be reported, as progress_interval_seconds: whole
// seconds rounded up and held within ProgressIntervalMin and
// ProgressIntervalMax. Send it only to a server that names
// FeatureProgressInterval.
func (c *Client) Started(ctx context.Context, id, claim string, progressEvery time.Duration) (Result, error) {
	body := map[string]any{"claim": claim}
	if progressEvery > 0 {
		body["progress_interval_seconds"] = ProgressIntervalSeconds(progressEvery)
	}
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/started", body, 30*time.Second)
}

// ProgressIntervalSeconds is d in whole seconds, rounded up, within the
// range a server takes. Reporting more often than stated is harmless; d
// is never above the maximum in this connector.
func ProgressIntervalSeconds(d time.Duration) int {
	d = max(min(d, ProgressIntervalMax), ProgressIntervalMin)
	return int((d + time.Second - 1) / time.Second)
}

// Finished reports how the session ended.
func (c *Client) Finished(ctx context.Context, id, claim string, exitStatus int) (Result, error) {
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/finished", map[string]any{"claim": claim, "exit_status": exitStatus}, 30*time.Second)
}

// Declined reports that this connector will not start the request.
func (c *Client) Declined(ctx context.Context, id, claim, reason string) (Result, error) {
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/declined", map[string]any{"claim": claim, "reason": reason}, 30*time.Second)
}

// Progress reports a progress line for a running request: one line, cut to
// 200 characters. A server without the route answers 404.
func (c *Client) Progress(ctx context.Context, id, claim, kind, message string) (Result, error) {
	message = strings.Join(strings.Fields(message), " ")
	if r := []rune(message); len(r) > progressMax {
		message = string(r[:progressMax])
	}
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/progress", map[string]any{"claim": claim, "kind": kind, "message": message}, 15*time.Second)
}

// do sends one request. The error is for a request that got no answer.
func (c *Client) do(ctx context.Context, method, path string, body any, timeout time.Duration) (Result, error) {
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return Result{}, err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.base+path, rd)
	if err != nil {
		return Result{}, err
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", c.userAgent)
	if c.machine != "" {
		req.Header.Set("X-Connector-Machine", c.machine)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}

	resp, err := c.hc.Do(req)
	if err != nil {
		return Result{}, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody))
	if err != nil {
		return Result{}, fmt.Errorf("reading the answer: %w", err)
	}

	res := Result{Status: resp.StatusCode, RetryAfter: retryAfter(resp.Header.Get("Retry-After")), Features: features(resp.Header.Get("X-Connector-Features"))}
	switch {
	case resp.StatusCode == http.StatusOK:
		w, err := ParseWork(data)
		if err != nil {
			return res, err
		}
		res.Work = &w
	case resp.StatusCode >= 400:
		var e struct {
			Error string          `json:"error"`
			Work  json.RawMessage `json:"work"`
		}
		if json.Unmarshal(data, &e) == nil {
			res.Error = e.Error
			if len(e.Work) > 0 {
				if w, err := ParseWork(e.Work); err == nil {
					res.Work = &w
				}
			}
		}
	}
	return res, nil
}

// features reads a comma-separated feature list.
func features(v string) []string {
	var out []string
	for _, f := range strings.Split(v, ",") {
		if f = strings.TrimSpace(f); f != "" {
			out = append(out, f)
		}
	}
	return out
}

// retryAfter reads Retry-After as seconds or an HTTP date, capped at 10 minutes.
func retryAfter(v string) time.Duration {
	if v == "" {
		return 0
	}
	var d time.Duration
	if n, err := strconv.Atoi(v); err == nil && n >= 0 {
		d = time.Duration(n) * time.Second
	} else if t, err := http.ParseTime(v); err == nil {
		d = time.Until(t)
	}
	if d < 0 {
		return 0
	}
	return min(d, 10*time.Minute)
}
