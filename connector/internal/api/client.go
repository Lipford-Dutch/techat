// Package api speaks the connector API: take a work request, report it
// started, finished or declined, and read it back to see a cancel.
package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"time"
)

// Decline reasons techat understands.
const (
	ReasonNoMapping          = "no_mapping"
	ReasonAgentNotConfigured = "agent_not_configured"
	ReasonBusy               = "busy"
)

const maxBody = 1 << 20

// Client talks to one server with one connector token.
type Client struct {
	base      string
	token     string
	userAgent string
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

// Result is a server's answer. Work is set when the body held a request
// (200, or the "work" of a 409).
type Result struct {
	Status     int
	Work       *Work
	RetryAfter time.Duration // 0 when absent
	Error      string        // the server's "error", if any
}

// Take asks for the next request, waiting up to wait seconds.
func (c *Client) Take(ctx context.Context, wait int) (Result, error) {
	return c.do(ctx, http.MethodGet, "/api/connector/work?wait="+strconv.Itoa(wait), nil, time.Duration(wait)*time.Second+20*time.Second)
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

// Started reports that the session began.
func (c *Client) Started(ctx context.Context, id, claim string) (Result, error) {
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/started", map[string]any{"claim": claim}, 30*time.Second)
}

// Finished reports how the session ended.
func (c *Client) Finished(ctx context.Context, id, claim string, exitStatus int) (Result, error) {
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/finished", map[string]any{"claim": claim, "exit_status": exitStatus}, 30*time.Second)
}

// Declined reports that this connector will not start the request.
func (c *Client) Declined(ctx context.Context, id, claim, reason string) (Result, error) {
	return c.do(ctx, http.MethodPost, "/api/connector/work/"+id+"/declined", map[string]any{"claim": claim, "reason": reason}, 30*time.Second)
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

	res := Result{Status: resp.StatusCode, RetryAfter: retryAfter(resp.Header.Get("Retry-After"))}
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
