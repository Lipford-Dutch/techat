package config

import (
	_ "embed"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

//go:embed sample.toml
var sample []byte

// Sample is the commented config init writes.
func Sample() []byte { return sample }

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
	if _, err := f.Write(sample); err != nil {
		f.Close()
		return fmt.Errorf("cannot write %s: %s", path, errMsg(err))
	}
	return f.Close()
}
