package api

import (
	"encoding/json"
	"errors"
	"regexp"
)

// Work is a work request as the connector uses it. Every field is the
// server's text, never trusted as a path, a command or an environment value
// until checked where it is used; only ID is checked here (digits), because
// every route needs it.
type Work struct {
	ID        string // digits; always set
	Status    string
	AgentID   string
	AgentName string
	ScopeKind string
	ScopeID   string
	ScopeSlug string
	Thread    string
	SourceURL string
	Text      string
	Claim     string
}

var digitsRe = regexp.MustCompile(`^[0-9]{1,18}$`)

// ParseWork reads the request shape leniently: a field of the wrong type is
// left empty rather than failing the whole request, except the id, which
// every route needs.
func ParseWork(data []byte) (Work, error) {
	var raw struct {
		ID     json.RawMessage `json:"id"`
		Status json.RawMessage `json:"status"`
		Agent  json.RawMessage `json:"agent"`
		Scope  json.RawMessage `json:"scope"`
		Source json.RawMessage `json:"source"`
		Text   json.RawMessage `json:"text"`
		Claim  json.RawMessage `json:"claim"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return Work{}, errors.New("the answer is not a work request")
	}
	w := Work{
		ID:     digits(raw.ID),
		Status: str(raw.Status),
		Text:   str(raw.Text),
		Claim:  str(raw.Claim),
	}
	if w.ID == "" {
		return Work{}, errors.New("the work request has no usable id")
	}
	agent := object(raw.Agent)
	w.AgentID, w.AgentName = text(agent["id"]), str(agent["name"])
	scope := object(raw.Scope)
	w.ScopeKind, w.ScopeID, w.ScopeSlug = str(scope["kind"]), text(scope["id"]), str(scope["slug"])
	source := object(raw.Source)
	w.Thread, w.SourceURL = text(source["thread"]), str(source["url"])
	return w, nil
}

func digits(raw json.RawMessage) string {
	if digitsRe.Match(raw) {
		return string(raw)
	}
	return ""
}

// text is a JSON string's value, or any other value as written ("" for null).
func text(raw json.RawMessage) string {
	if s := str(raw); s != "" || len(raw) == 0 || string(raw) == "null" {
		return s
	}
	return string(raw)
}

func str(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	return s
}

func object(raw json.RawMessage) map[string]json.RawMessage {
	var m map[string]json.RawMessage
	if json.Unmarshal(raw, &m) != nil {
		return nil
	}
	return m
}
