package config

import (
	"bytes"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

//go:embed sample.toml
var sample []byte

// sampleTokenFile is the token_file the embedded sample names; SampleFor
// replaces it with the folder the sample is written to.
const sampleTokenFile = `"~/.config/techat-connector/techat.token"`

// Sample is the commented config init writes, as embedded.
func Sample() []byte { return sample }

// SampleFor is the sample to write at path: its token_file is techat.token
// beside the config, wherever that is (init honours XDG_CONFIG_HOME and
// --config), written with ~ for the home folder when it is under it.
func SampleFor(path string) []byte {
	token := filepath.Join(filepath.Dir(path), "techat.token")
	if abs, err := filepath.Abs(token); err == nil {
		token = abs
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		if rest, ok := strings.CutPrefix(token, home+string(filepath.Separator)); ok {
			token = "~/" + filepath.ToSlash(rest)
		}
	}
	quoted := `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(token) + `"`
	return bytes.Replace(sample, []byte(sampleTokenFile), []byte(quoted), 1)
}

// WriteSample writes the sample config to path with mode 0600, making its
// folder if needed, and refuses to overwrite an existing file.
func WriteSample(path string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return fmt.Errorf("cannot make the folder for %s: %s", path, errMsg(err))
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if errors.Is(err, os.ErrExist) {
		return fmt.Errorf("%s already exists; edit it, or move it away to write a fresh sample", path)
	}
	if err != nil {
		return fmt.Errorf("cannot write %s: %s", path, errMsg(err))
	}
	if _, err := f.Write(SampleFor(path)); err != nil {
		f.Close()
		return fmt.Errorf("cannot write %s: %s", path, errMsg(err))
	}
	return f.Close()
}
