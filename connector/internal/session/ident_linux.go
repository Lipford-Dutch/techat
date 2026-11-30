package session

import (
	"bytes"
	"fmt"
	"os"
	"strconv"
	"strings"
)

// StartTime identifies a process beyond its reusable pid: its start time in
// clock ticks after boot, field 22 of /proc/<pid>/stat.
func StartTime(pid int) (string, error) {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return "", err
	}
	// The command name (field 2) is in parentheses and may hold anything,
	// so count fields after the last ')'. Field 3 is the first one there.
	i := bytes.LastIndexByte(data, ')')
	if i < 0 {
		return "", fmt.Errorf("unexpected /proc/%d/stat", pid)
	}
	fields := strings.Fields(string(data[i+1:]))
	if len(fields) < 20 {
		return "", fmt.Errorf("unexpected /proc/%d/stat", pid)
	}
	return fields[19], nil
}

// MarkerFound is true where MarkerPids can see a session's processes by the
// marker in their environment.
const MarkerFound = true

// MarkerPids finds this user's processes whose environment holds
// CONNECTOR_SESSION=<marker>, wherever they moved to (a new session or
// process group, a daemon). Processes of other users cannot be read and are
// never listed.
func MarkerPids(marker string) []int {
	if marker == "" {
		return nil
	}
	want := []byte(MarkerVar + "=" + marker)
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil
	}
	self := os.Getpid()
	var out []int
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil || pid == self {
			continue
		}
		env, err := os.ReadFile("/proc/" + e.Name() + "/environ")
		if err != nil {
			continue
		}
		for _, kv := range bytes.Split(env, []byte{0}) {
			if bytes.Equal(kv, want) {
				out = append(out, pid)
				break
			}
		}
	}
	return out
}
