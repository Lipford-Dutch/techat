package config

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

const goodAgent = `
[[servers.agents]]
name = "Claude"
command = ["sh", "-c", "true"]

[[servers.agents.scopes]]
kind = "room"
slug = "website"
folder = "~/tmp"
`

func write(t *testing.T, body string, mode os.FileMode) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "config.toml")
	if err := os.WriteFile(path, []byte(body), mode); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, mode); err != nil {
		t.Fatal(err)
	}
	return path
}

func server(extra string) string {
	return "[[servers]]\nname = \"techat\"\nurl = \"https://chat.example.com\"\ntoken_env = \"TOKEN\"\n" + extra
}

// problemAt loads body and returns the first problem, failing if there is none.
func problemAt(t *testing.T, body string, mode os.FileMode) Problem {
	t.Helper()
	_, err := Load(write(t, body, mode))
	var ce *Error
	if !errors.As(err, &ce) || len(ce.Problems) == 0 {
		t.Fatalf("Load accepted:\n%s", body)
	}
	return ce.Problems[0]
}

func TestLoadsTheSample(t *testing.T) {
	cfg, err := Load(write(t, string(Sample()), 0o600))
	if err != nil {
		t.Fatal(err)
	}
	s := cfg.Servers[0]
	if s.Name != "techat" || len(s.Agents) != 2 || s.Agents[0].Program != "claude" || s.Agents[1].Program != "codex" {
		t.Fatalf("got %+v", s)
	}
	if s.Agents[0].UsesTextArg() || s.Agents[0].MaxSessions != 1 {
		t.Errorf("got %+v", s.Agents[0])
	}
	if !filepath.IsAbs(s.Agents[0].Scopes[0].Folder) {
		t.Errorf("~/ was not expanded: %s", s.Agents[0].Scopes[0].Folder)
	}
}

func TestMistakesNameTheLine(t *testing.T) {
	cases := []struct {
		name string
		body string
		line int
		want string
	}{
		{"unknown key", server(goodAgent) + "foldr = \"/tmp\"\n", 14, `unknown key "servers.agents.scopes.foldr"`},
		{"syntax", server(goodAgent) + "kind = \n", 14, "fix this line"},
		{"relative folder", server(strings.Replace(goodAgent, `"~/tmp"`, `"src/website"`, 1)), 13, "relative path"},
		{"command as one string", server(strings.Replace(goodAgent, `["sh", "-c", "true"]`, `"claude -p --verbose"`, 1)), 8, "not one string"},
		{"relative program", server(strings.Replace(goodAgent, `"sh"`, `"./run.sh"`, 1)), 8, "relative path"},
		{"text inside an argument", server(strings.Replace(goodAgent, `"true"`, `"--prompt={text}"`, 1)), 8, "whole argument"},
		{"text twice", server(strings.Replace(goodAgent, `"-c", "true"`, `"{text}", "{text}"`, 1)), 8, "once"},
		{"plain http elsewhere", strings.Replace(server(goodAgent), "https://chat.example.com", "http://chat.example.com", 1), 3, "plain http"},
		{"two token sources", server("token_file = \"~/x\"\n" + goodAgent), 1, "exactly one"},
		{"no agents", server(""), 1, "no agents"},
		{"no scopes", server("[[servers.agents]]\nname = \"Claude\"\ncommand = [\"sh\"]\n"), 5, "no scopes"},
		{"unknown kind", server(strings.Replace(goodAgent, `"room"`, `"channel"`, 1)), 11, `kind must be`},
		{"bad slug", server(strings.Replace(goodAgent, `"website"`, `"../etc"`, 1)), 10, "slug"},
		{"name and id", server(strings.Replace(goodAgent, `name = "Claude"`, "name = \"Claude\"\nid = 7", 1)), 6, "exactly one of name"},
		{"wrong type", server(strings.Replace(goodAgent, `name = "Claude"`, "name = 5", 1)), 7, "fix this line"},
		{"no servers", "", 0, "no servers"},
		{"same name twice", server(goodAgent + goodAgent), 15, "listed twice"},
		{"same id twice", server(strings.Replace(goodAgent, `name = "Claude"`, "id = 7", 1) + strings.Replace(goodAgent, `name = "Claude"`, "id = 7", 1)), 15, "listed twice"},
		{"bad log cap", "session_log_max_mb = 0\n" + server(goodAgent), 1, "session_log_max_mb"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := problemAt(t, tc.body, 0o600)
			if p.Line != tc.line || !strings.Contains(p.Msg, tc.want) {
				t.Errorf("got line %d %q, want line %d containing %q\n%s", p.Line, p.Msg, tc.line, tc.want, tc.body)
			}
		})
	}
}

func TestInlineTokenNeedsAPrivateFile(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Unix permissions")
	}
	body := "[[servers]]\nname = \"techat\"\nurl = \"https://chat.example.com\"\ntoken = \"tcc_abc\"\n" + goodAgent
	p := problemAt(t, body, 0o644)
	if p.Line != 4 || !strings.Contains(p.Msg, "chmod 600") || strings.Contains(p.Msg, "tcc_abc") {
		t.Errorf("got %v", p)
	}
	if _, err := Load(write(t, body, 0o600)); err != nil {
		t.Errorf("a 0600 file with a token was refused: %v", err)
	}
}

func TestUnreadableFile(t *testing.T) {
	_, err := Load(filepath.Join(t.TempDir(), "missing.toml"))
	if err == nil || !strings.Contains(err.Error(), "techat-connector init") {
		t.Errorf("got %v", err)
	}
	if runtime.GOOS != "windows" && os.Getuid() != 0 {
		_, err = Load(write(t, server(goodAgent), 0o000))
		if err == nil || !strings.Contains(err.Error(), "cannot read") {
			t.Errorf("got %v", err)
		}
	}
}

func TestToken(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "tok")
	os.WriteFile(file, []byte("tcc_fromfile\n"), 0o600)
	t.Setenv("TOKEN", "tcc_fromenv")
	for _, tc := range []struct {
		s    Server
		want string
	}{
		{Server{tokenFile: file}, "tcc_fromfile"},
		{Server{tokenEnv: "TOKEN"}, "tcc_fromenv"},
		{Server{tokenInline: "tcc_inline"}, "tcc_inline"},
	} {
		if got, err := tc.s.Token(); err != nil || got != tc.want {
			t.Errorf("got %q %v, want %q", got, err, tc.want)
		}
	}
	if runtime.GOOS != "windows" {
		os.Chmod(file, 0o644)
		if _, err := (Server{tokenFile: file}).Token(); err == nil || !strings.Contains(err.Error(), "chmod 600 "+file) {
			t.Errorf("a token file others can read: got %v", err)
		}
		os.Chmod(file, 0o600)
	}
	os.WriteFile(file, []byte("two words"), 0o600)
	if _, err := (Server{tokenFile: file}).Token(); err == nil {
		t.Error("a token with a space inside was accepted")
	}
	if _, err := (Server{tokenEnv: "NO_SUCH_VARIABLE_HERE"}).Token(); err == nil || !strings.Contains(err.Error(), "NO_SUCH_VARIABLE_HERE") {
		t.Errorf("got %v", err)
	}
}

func TestWriteSample(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sub", "config.toml")
	if err := WriteSample(path); err != nil {
		t.Fatal(err)
	}
	info, _ := os.Stat(path)
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Errorf("mode %v, want 0600", info.Mode().Perm())
	}
	os.WriteFile(path, []byte("mine"), 0o600)
	if err := WriteSample(path); err == nil || !strings.Contains(err.Error(), "already exists") {
		t.Errorf("got %v", err)
	}
	if b, _ := os.ReadFile(path); string(b) != "mine" {
		t.Error("init overwrote the file")
	}
}
