package config

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

// CheckLocal finds what would stop a session from starting on this machine:
// a folder that is missing or not a folder, a program that is not found, a
// token source that does not resolve.
func (c *Config) CheckLocal() []Problem {
	var out []Problem
	add := func(line int, format string, args ...any) {
		out = append(out, Problem{File: c.Path, Line: line, Msg: fmt.Sprintf(format, args...)})
	}
	for _, s := range c.Servers {
		if _, err := s.Token(); err != nil {
			add(s.Line, "%s", err.Error())
		}
		for _, a := range s.Agents {
			if _, err := ResolveProgram(a.Program); err != nil {
				add(a.Line, "agent %s: %v", a.Label(), err)
			}
			for _, sc := range a.Scopes {
				info, err := os.Stat(sc.Folder)
				switch {
				case err != nil:
					add(sc.Line, "folder %s: %s; make it, or fix the path", sc.Folder, errMsg(err))
				case !info.IsDir():
					add(sc.Line, "folder %s is not a folder; give the folder to work in", sc.Folder)
				}
			}
		}
	}
	return out
}

// Warnings finds what works but is unwise: a command whose {text} argument
// does not follow "--", so a request whose text starts with "-" could be
// read by the program as an option (docs/CONNECTOR.md).
func (c *Config) Warnings() []Problem {
	var out []Problem
	for _, s := range c.Servers {
		for _, a := range s.Agents {
			for i, arg := range a.Args {
				before := a.Program
				if i > 0 {
					before = a.Args[i-1]
				}
				if arg == TextPlaceholder && before != "--" {
					out = append(out, Problem{File: c.Path, Line: a.Line, Msg: fmt.Sprintf(
						"agent %s: %s is not after \"--\", so a request's text that starts with \"-\" could be read as an option; put \"--\" before it if the program accepts that",
						a.Label(), TextPlaceholder)})
				}
			}
		}
	}
	return out
}

// ResolveProgram applies the same executable policy at check and launch time.
func ResolveProgram(program string) (string, error) {
	path, err := exec.LookPath(program)
	if err != nil {
		return "", fmt.Errorf("the program %q is not found or not executable; install it, or give its full path", program)
	}
	if runtime.GOOS == "windows" {
		switch strings.ToLower(filepath.Base(path)) {
		case "cmd.exe", "powershell.exe", "powershell_ise.exe", "pwsh.exe", "bash.exe", "sh.exe", "wscript.exe", "cscript.exe":
			return "", fmt.Errorf("cannot run shell %q; configure the agent executable directly", path)
		}
		if !filepath.IsAbs(path) || !strings.EqualFold(filepath.Ext(path), ".exe") {
			return "", fmt.Errorf("use a native .exe instead of %q; shell scripts and batch shims are unsupported", path)
		}
	}
	return path, nil
}
