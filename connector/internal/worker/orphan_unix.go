//go:build !windows

package worker

import (
	"strconv"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/session"
	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

// stopOrphan stops a session left by a connector that died. It signals the
// process group only when its leader is still the same process (same start
// time), and, where the system allows, the processes carrying its marker.
// It never signals a process it cannot identify.
func (l *serverLoop) stopOrphan(rec state.Record) {
	grace := time.Duration(max(rec.GraceSecs, 1)) * time.Second
	pgid := 0
	if rec.Pid > 0 && rec.StartTime != "" {
		if now, err := session.StartTime(rec.Pid); err == nil && now == rec.StartTime {
			pgid = rec.Pid
		}
	}
	session.StopAll(pgid, rec.Marker, grace, nil)
	_, aliveErr := session.StartTime(rec.Pid)
	if pgid == 0 && (!session.MarkerFound || (rec.Pid > 0 && aliveErr == nil)) {
		swept := ""
		if session.MarkerFound {
			swept = "; processes carrying its marker were stopped"
		}
		l.event(rec.ID, "process %s could not be confirmed as this session's, so it was not signalled; a session may still be running%s", pidText(rec.Pid), swept)
	}
}

func pidText(pid int) string {
	if pid <= 0 {
		return "(not recorded)"
	}
	return strconv.Itoa(pid)
}
