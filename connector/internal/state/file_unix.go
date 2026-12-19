//go:build !windows

package state

import (
	"os"
	"syscall"
)

func lockFile(f *os.File) error         { return syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) }
func replaceFile(src, dst string) error { return os.Rename(src, dst) }
