package session

import (
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
)

// StartTime identifies a process beyond its reusable pid: its start time
// from the process table, as `ps -o lstart=` prints it (to the second).
func StartTime(pid int) (string, error) {
	cmd := exec.Command("/bin/ps", "-o", "lstart=", "-p", strconv.Itoa(pid))
	cmd.Env = append(os.Environ(), "LC_ALL=C")
	out, err := cmd.Output()
	s := strings.TrimSpace(string(out))
	if err != nil || s == "" {
		return "", fmt.Errorf("process %d not found", pid)
	}
	return s, nil
}

// MarkerFound is false on macOS: another process's environment can only be
// read reliably through a raw sysctl (KERN_PROCARGS2), which the standard
// library does not offer without cgo, and `ps -E` output cannot be parsed
// safely. Sessions are stopped by their process group only.
const MarkerFound = false

// MarkerPids finds nothing on macOS; see MarkerFound.
func MarkerPids(string) []int { return nil }
