//go:build !windows

package config

import (
	"fmt"
	"os"
)

func privateFile(f *os.File) error {
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if mode := info.Mode().Perm(); mode&0o077 != 0 {
		return fmt.Errorf("other users can read %s (mode %04o); run chmod 600 %s", f.Name(), mode, f.Name())
	}
	return nil
}
