// Package config reads and checks the connector's local config file: the
// servers it serves, their agents, the command for each and the folder each
// scope maps to. Nothing here ever comes from a work request.
package config

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"

	"github.com/pelletier/go-toml/v2"
)

// TextPlaceholder, as a whole argument, is replaced by the request's text.
const TextPlaceholder = "{text}"

// Config is a loaded, validated config file.
type Config struct {
	Path          string
	StateDir      string
	SessionLogMax int64 // bytes of output kept per session
	Servers       []Server
}

// Server is one app that speaks the connector API.
type Server struct {
	Name          string
	URL           string // no trailing slash
	AllowInsecure bool
	Agents        []Agent
	Line          int

	tokenFile   string
	tokenEnv    string
	tokenInline string
}

// Agent is one agent, matched by the name its owner gave it or by its id.
type Agent struct {
	Name        string
	ID          string // digits, or "" when matched by name
	Program     string
	Args        []string // after the program; may hold TextPlaceholder once
	MaxSessions int
	StopGrace   time.Duration
	Scopes      []Scope
	Line        int
}

// Scope maps a room (by slug) or a project (by id) to a local folder.
type Scope struct {
	Kind   string // "room" or "project"
	Slug   string // for a room
	ID     string // for a project, digits
	Folder string // absolute
	Line   int
}

// Problem is one thing wrong with the config, at a line when known.
type Problem struct {
	File string
	Line int
	Msg  string
}

func (p Problem) String() string {
	if p.Line > 0 {
		return fmt.Sprintf("%s:%d: %s", p.File, p.Line, p.Msg)
	}
	return fmt.Sprintf("%s: %s", p.File, p.Msg)
}

// Error is every problem found in a config file.
type Error struct{ Problems []Problem }

func (e *Error) Error() string {
	lines := make([]string, len(e.Problems))
	for i, p := range e.Problems {
		lines[i] = p.String()
	}
	return strings.Join(lines, "\n")
}

var (
	serverNameRe = regexp.MustCompile(`^[A-Za-z0-9._-]{1,40}$`)
	slugRe       = regexp.MustCompile(`^[a-z0-9-]{1,80}$`)
	digitsRe     = regexp.MustCompile(`^[0-9]{1,18}$`)
	envNameRe    = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)
)

type rawFile struct {
	StateDir     string      `toml:"state_dir"`
	SessionLogMB *int64      `toml:"session_log_max_mb"`
	Servers      []rawServer `toml:"servers"`
}

type rawServer struct {
	Name          string     `toml:"name"`
	URL           string     `toml:"url"`
	TokenFile     string     `toml:"token_file"`
	TokenEnv      string     `toml:"token_env"`
	Token         string     `toml:"token"`
	AllowInsecure bool       `toml:"allow_insecure"`
	Agents        []rawAgent `toml:"agents"`
}

type rawAgent struct {
	Name             string     `toml:"name"`
	ID               *int64     `toml:"id"`
	Command          any        `toml:"command"`
	MaxSessions      *int64     `toml:"max_sessions"`
	StopGraceSeconds *int64     `toml:"stop_grace_seconds"`
	Scopes           []rawScope `toml:"scopes"`
}

type rawScope struct {
	Kind   string `toml:"kind"`
	Slug   string `toml:"slug"`
	ID     *int64 `toml:"id"`
	Folder string `toml:"folder"`
}

// Load reads, parses and validates the config at path. Any problem comes back
// as *Error naming the line.
func Load(path string) (*Config, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, &Error{[]Problem{{File: path, Msg: readMsg(err)}}}
	}
	defer f.Close()
	data, err := io.ReadAll(f)
	if err != nil {
		return nil, &Error{[]Problem{{File: path, Msg: readMsg(err)}}}
	}

	var raw rawFile
	dec := toml.NewDecoder(bytes.NewReader(data)).DisallowUnknownFields()
	if err := dec.Decode(&raw); err != nil {
		return nil, &Error{decodeProblems(path, err)}
	}

	v := validator{file: path, lines: scanLines(data), source: f}
	cfg := v.build(raw)
	if len(v.problems) > 0 {
		return nil, &Error{v.problems}
	}
	cfg.Path = path
	return cfg, nil
}

func readMsg(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "no config file here; run `techat-connector init` to write a sample, or pass --config"
	case errors.Is(err, os.ErrPermission):
		if runtime.GOOS == "windows" {
			return "cannot read the config file; check Properties > Security"
		}
		return "cannot read the config file; check its owner and mode (it should be 0600)"
	default:
		return "cannot read the config file: " + err.Error()
	}
}

func decodeProblems(path string, err error) []Problem {
	var strict *toml.StrictMissingError
	if errors.As(err, &strict) {
		out := make([]Problem, 0, len(strict.Errors))
		for _, e := range strict.Errors {
			row, _ := e.Position()
			out = append(out, Problem{File: path, Line: row, Msg: fmt.Sprintf(
				"unknown key %q; check the spelling against the sample (`techat-connector init --config /tmp/sample.toml` writes one)",
				strings.Join(e.Key(), "."))})
		}
		return out
	}
	var de *toml.DecodeError
	if errors.As(err, &de) {
		row, _ := de.Position()
		return []Problem{{File: path, Line: row, Msg: strings.TrimPrefix(de.Error(), "toml: ") + "; fix this line and run `techat-connector check`"}}
	}
	return []Problem{{File: path, Msg: err.Error()}}
}

type validator struct {
	file     string
	lines    map[string]int
	source   *os.File
	problems []Problem
}

func (v *validator) add(path string, format string, args ...any) {
	v.problems = append(v.problems, Problem{File: v.file, Line: v.line(path), Msg: fmt.Sprintf(format, args...)})
}

// line finds the line of a key path such as "servers.0.agents.1.command",
// falling back to the table that holds it.
func (v *validator) line(path string) int {
	for path != "" {
		if n, ok := v.lines[path]; ok {
			return n
		}
		i := strings.LastIndex(path, ".")
		if i < 0 {
			break
		}
		path = path[:i]
	}
	return 0
}

func (v *validator) build(raw rawFile) *Config {
	cfg := &Config{}
	if raw.StateDir != "" {
		cfg.StateDir = v.absPath("state_dir", raw.StateDir)
	} else {
		cfg.StateDir = DefaultStateDir()
		if cfg.StateDir == "" {
			v.add("", "cannot find a folder for the connector's state; set state_dir to a full path")
		}
	}
	cfg.SessionLogMax = 50 << 20
	if raw.SessionLogMB != nil {
		if *raw.SessionLogMB < 1 || *raw.SessionLogMB > 10000 {
			v.add("session_log_max_mb", "session_log_max_mb must be from 1 to 10000")
		} else {
			cfg.SessionLogMax = *raw.SessionLogMB << 20
		}
	}
	if len(raw.Servers) == 0 {
		v.add("", "no servers; add a [[servers]] table (see the sample from `techat-connector init`)")
	}
	names := map[string]bool{}
	for i, rs := range raw.Servers {
		p := fmt.Sprintf("servers.%d", i)
		s := v.server(p, rs)
		if names[s.Name] {
			v.add(p+".name", "two servers are named %q; give each a different name", s.Name)
		}
		names[s.Name] = true
		cfg.Servers = append(cfg.Servers, s)
	}
	return cfg
}

func (v *validator) server(p string, rs rawServer) Server {
	s := Server{Name: rs.Name, AllowInsecure: rs.AllowInsecure, Line: v.line(p)}
	if !serverNameRe.MatchString(rs.Name) {
		v.add(p+".name", "name must be 1 to 40 letters, digits, dots, hyphens or underscores, such as \"techat\"")
	}
	s.URL = v.serverURL(p+".url", rs.URL, rs.AllowInsecure)

	sources := 0
	if rs.TokenFile != "" {
		sources++
		s.tokenFile = v.absPath(p+".token_file", rs.TokenFile)
	}
	if rs.TokenEnv != "" {
		sources++
		s.tokenEnv = rs.TokenEnv
		if !envNameRe.MatchString(rs.TokenEnv) {
			v.add(p+".token_env", "token_env must be the name of an environment variable, such as \"TECHAT_CONNECTOR_TOKEN\"")
		}
	}
	if rs.Token != "" {
		sources++
		s.tokenInline = rs.Token
		if err := privateFile(v.source); err != nil {
			v.add(p+".token", "the token is in this file: %v", err)
		}
	}
	if sources != 1 {
		v.add(p, "give the connector token in exactly one of token_file or token_env (or token, in a file only you can read)")
	}

	if len(rs.Agents) == 0 {
		v.add(p, "server %q has no agents; add a [[servers.agents]] table", rs.Name)
	}
	seen := map[string]bool{}
	for j, ra := range rs.Agents {
		ap := fmt.Sprintf("%s.agents.%d", p, j)
		a := v.agent(ap, ra)
		key := "name:" + a.Name
		if a.ID != "" {
			key = "id:" + a.ID
		}
		if seen[key] {
			v.add(ap, "this agent is listed twice under server %q; keep one entry", rs.Name)
		}
		seen[key] = true
		s.Agents = append(s.Agents, a)
	}
	return s
}

func (v *validator) serverURL(p, raw string, insecure bool) string {
	u, err := url.Parse(raw)
	if raw == "" || err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		v.add(p, "url must be the server's address, such as \"https://chat.example.com\"")
		return ""
	}
	if u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		v.add(p, "url must be only the server's address, with no user, query or fragment")
		return ""
	}
	if u.Scheme == "http" && !insecure && !isLoopback(u.Hostname()) {
		v.add(p, "plain http is only allowed for this machine (127.0.0.1, ::1, localhost); use https, or set allow_insecure = true if you accept that the token travels unencrypted")
	}
	return strings.TrimRight(u.String(), "/")
}

func isLoopback(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func (v *validator) agent(p string, ra rawAgent) Agent {
	a := Agent{Name: ra.Name, MaxSessions: 1, StopGrace: 10 * time.Second, Line: v.line(p)}
	if ra.ID != nil {
		if *ra.ID <= 0 {
			v.add(p+".id", "id must be a whole number above 0")
		}
		a.ID = fmt.Sprint(*ra.ID)
	}
	if (ra.Name == "") == (ra.ID == nil) {
		v.add(p, "give the agent exactly one of name (as its owner named it) or id")
	}
	if ra.MaxSessions != nil {
		if *ra.MaxSessions < 1 || *ra.MaxSessions > 16 {
			v.add(p+".max_sessions", "max_sessions must be from 1 to 16")
		} else {
			a.MaxSessions = int(*ra.MaxSessions)
		}
	}
	if ra.StopGraceSeconds != nil {
		if *ra.StopGraceSeconds < 1 || *ra.StopGraceSeconds > 600 {
			v.add(p+".stop_grace_seconds", "stop_grace_seconds must be from 1 to 600")
		} else {
			a.StopGrace = time.Duration(*ra.StopGraceSeconds) * time.Second
		}
	}
	a.Program, a.Args = v.command(p+".command", ra.Command)

	if len(ra.Scopes) == 0 {
		v.add(p, "this agent has no scopes; add a [[servers.agents.scopes]] table mapping a room to a folder")
	}
	seen := map[string]bool{}
	for k, rs := range ra.Scopes {
		sp := fmt.Sprintf("%s.scopes.%d", p, k)
		sc := v.scope(sp, rs)
		key := sc.Kind + ":" + sc.Slug + sc.ID
		if seen[key] {
			v.add(sp, "this %s is mapped twice for one agent; keep one folder for it", sc.Kind)
		}
		seen[key] = true
		a.Scopes = append(a.Scopes, sc)
	}
	return a
}

func (v *validator) command(p string, raw any) (string, []string) {
	const how = `command must be a list of the program and its arguments, such as ["claude", "-p"]`
	switch c := raw.(type) {
	case nil:
		v.add(p, "%s; it is missing", how)
		return "", nil
	case string:
		v.add(p, "%s, not one string; the connector never runs a shell", how)
		return "", nil
	case []any:
		if len(c) == 0 {
			v.add(p, "%s; it is empty", how)
			return "", nil
		}
		parts := make([]string, len(c))
		for i, e := range c {
			s, ok := e.(string)
			if !ok {
				v.add(p, "%s; every item must be a quoted string", how)
				return "", nil
			}
			if strings.ContainsRune(s, 0) {
				v.add(p, "command items cannot hold a null character")
				return "", nil
			}
			parts[i] = s
		}
		return v.program(p, parts[0]), v.args(p, parts[1:])
	default:
		v.add(p, "%s", how)
		return "", nil
	}
}

func (v *validator) program(p, prog string) string {
	switch {
	case prog == "" || prog == TextPlaceholder:
		v.add(p, "the first item of command must be the program to run, such as \"claude\"")
		return ""
	case runtime.GOOS == "windows" && (strings.EqualFold(filepath.Ext(prog), ".bat") || strings.EqualFold(filepath.Ext(prog), ".cmd")):
		v.add(p, "the program %q is a batch shim; use the native .exe", prog)
		return ""
	case strings.HasPrefix(prog, "~/"):
		return v.absPath(p, prog)
	case (strings.Contains(prog, "/") || filepath.Base(prog) != prog) && !filepath.IsAbs(prog):
		v.add(p, "the program %q is a relative path; give a full path or a name found on PATH", prog)
		return ""
	}
	return prog
}

func (v *validator) args(p string, args []string) []string {
	n := 0
	for _, a := range args {
		if a == TextPlaceholder {
			n++
		} else if strings.Contains(a, TextPlaceholder) {
			v.add(p, "%s must be a whole argument on its own, not part of %q", TextPlaceholder, a)
		}
	}
	if n > 1 {
		v.add(p, "%s may appear once in command", TextPlaceholder)
	}
	return args
}

func (v *validator) scope(p string, rs rawScope) Scope {
	sc := Scope{Kind: rs.Kind, Slug: rs.Slug, Line: v.line(p)}
	switch rs.Kind {
	case "room":
		if !slugRe.MatchString(rs.Slug) || rs.ID != nil {
			v.add(p, "a room scope takes slug, the room's short name from its address (lowercase letters, digits and hyphens), and no id")
		}
	case "project":
		if rs.ID == nil || *rs.ID <= 0 || rs.Slug != "" {
			v.add(p, "a project scope takes id, the project's number, and no slug")
		} else {
			sc.ID = fmt.Sprint(*rs.ID)
		}
	default:
		v.add(p+".kind", "kind must be \"room\" (techat) or \"project\" (Cairn)")
	}
	if rs.Folder == "" {
		v.add(p+".folder", "folder is missing; give the full path of the folder to work in")
	} else {
		sc.Folder = v.absPath(p+".folder", rs.Folder)
	}
	return sc
}

// absPath expands a leading ~/ and refuses a relative path.
func (v *validator) absPath(p, raw string) string {
	path := raw
	if strings.HasPrefix(path, "~/") {
		home, err := os.UserHomeDir()
		if err != nil {
			v.add(p, "cannot find the home folder to expand %q; give a full path", raw)
			return ""
		}
		path = filepath.Join(home, path[2:])
	}
	if !filepath.IsAbs(path) {
		v.add(p, "%q is a relative path; give an absolute path or start with ~/", raw)
		return ""
	}
	return filepath.Clean(path)
}

// TokenSource names where a server's token comes from, for messages. It never
// includes the token.
func (s Server) TokenSource() string {
	switch {
	case s.tokenFile != "":
		return "token_file " + s.tokenFile
	case s.tokenEnv != "":
		return "environment variable " + s.tokenEnv
	default:
		return "the token in the config file"
	}
}

// TokenEnv is the environment variable holding the token, if any.
func (s Server) TokenEnv() string { return s.tokenEnv }

// Token reads the server's connector token from its source.
func (s Server) Token() (string, error) {
	var tok string
	switch {
	case s.tokenFile != "":
		data, err := readToken(s.tokenFile)
		if err != nil {
			return "", fmt.Errorf("server %q: cannot read %s: %s; write the connector token from your techat profile into that file", s.Name, s.TokenSource(), errMsg(err))
		}
		tok = strings.TrimSpace(string(data))
	case s.tokenEnv != "":
		tok = strings.TrimSpace(os.Getenv(s.tokenEnv))
	default:
		tok = strings.TrimSpace(s.tokenInline)
	}
	if tok == "" {
		return "", fmt.Errorf("server %q: %s is empty or unset; put the connector token from your techat profile there", s.Name, s.TokenSource())
	}
	if len(tok) > 512 || strings.IndexFunc(tok, func(r rune) bool { return r <= ' ' || r == 0x7f }) >= 0 {
		return "", fmt.Errorf("server %q: %s does not hold a token (it has spaces or control characters inside); put only the token there", s.Name, s.TokenSource())
	}
	return tok, nil
}

func errMsg(err error) string {
	var pe *os.PathError
	if errors.As(err, &pe) {
		return pe.Err.Error()
	}
	return err.Error()
}

// Label names an agent for log lines and messages.
func (a Agent) Label() string {
	if a.ID != "" {
		return "id " + a.ID
	}
	return fmt.Sprintf("%q", a.Name)
}

// UsesTextArg reports whether the text goes in an argument rather than on
// standard input.
func (a Agent) UsesTextArg() bool {
	for _, x := range a.Args {
		if x == TextPlaceholder {
			return true
		}
	}
	return false
}

// DefaultPath is where init writes and the other commands read the config.
func DefaultPath() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", fmt.Errorf("cannot find your config folder (%v); pass --config", err)
	}
	return filepath.Join(dir, "techat-connector", "config.toml"), nil
}

// DefaultStateDir holds the state file and session output when the config
// does not name state_dir.
func DefaultStateDir() string {
	if runtime.GOOS == "windows" {
		if dir, err := os.UserCacheDir(); err == nil {
			return filepath.Join(dir, "techat-connector")
		}
		return ""
	}
	if runtime.GOOS == "darwin" {
		if dir, err := os.UserConfigDir(); err == nil {
			return filepath.Join(dir, "techat-connector")
		}
	}
	if dir := os.Getenv("XDG_STATE_HOME"); filepath.IsAbs(dir) {
		return filepath.Join(dir, "techat-connector")
	}
	if home, err := os.UserHomeDir(); err == nil {
		return filepath.Join(home, ".local", "state", "techat-connector")
	}
	return ""
}

// IsDigits reports whether s is a plain id: 1 to 18 digits.
func IsDigits(s string) bool { return digitsRe.MatchString(s) }

// IsSlug reports whether s is a room slug.
func IsSlug(s string) bool { return slugRe.MatchString(s) }

func readToken(path string) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	if err := privateFile(f); err != nil {
		return nil, err
	}
	return io.ReadAll(f)
}
