package config

import (
	"fmt"
	"os"
	"os/exec"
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
			if _, err := exec.LookPath(a.Program); err != nil {
				add(a.Line, "agent %s: the program %q is not found or not executable; install it, or give its full path", a.Label(), a.Program)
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
