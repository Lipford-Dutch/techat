package worker

import "github.com/Lipford-Dutch/techat/connector/internal/state"

// Windows closed the connector's job handles on exit. Never target a reused PID.
func (l *serverLoop) stopOrphan(state.Record) {}
