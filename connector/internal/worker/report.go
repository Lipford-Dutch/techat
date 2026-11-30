package worker

import (
	"context"
	"fmt"
	"strconv"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/logx"
	"github.com/Lipford-Dutch/techat/connector/internal/session"
	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

func (l *serverLoop) kickReporter() {
	select {
	case l.kick <- struct{}{}:
	default:
	}
}

// reporter reports every ended session of this server ("to_report" in the
// state file) until the server gives a final answer, retrying with capped
// backoff and Retry-After. When ctx ends it makes one last try at each,
// within ReportTimeout; what is left is reported at the next start.
func (l *serverLoop) reporter(ctx context.Context, done chan struct{}) {
	defer close(done)
	due := map[string]time.Time{}
	tries := map[string]int{}
	for {
		wait := time.Hour
		for _, rec := range l.store.List(l.cfg.Name, state.ToReport) {
			if ctx.Err() != nil || l.denied.Load() {
				break
			}
			if t, ok := due[rec.ID]; ok && time.Now().Before(t) {
				wait = min(wait, time.Until(t))
				continue
			}
			if retry, again := l.reportFinished(ctx, rec, tries[rec.ID]); again {
				tries[rec.ID]++
				due[rec.ID] = time.Now().Add(retry)
				wait = min(wait, retry)
			} else {
				delete(due, rec.ID)
				delete(tries, rec.ID)
			}
		}
		select {
		case <-l.kick:
		case <-time.After(wait):
		case <-ctx.Done():
			l.flush()
			return
		}
	}
}

// flush makes one last try at each unreported session while stopping.
func (l *serverLoop) flush() {
	if l.denied.Load() {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), l.opts.ReportTimeout)
	defer cancel()
	for _, rec := range l.store.List(l.cfg.Name, state.ToReport) {
		if _, again := l.reportFinished(ctx, rec, 0); again {
			l.event(rec.ID, "could not report exit status %s yet; it will be reported when the connector next starts", exitText(rec))
		}
	}
}

func exitText(rec state.Record) string {
	if rec.Exit == nil {
		return "-"
	}
	return strconv.Itoa(*rec.Exit)
}

// reportFinished sends one finished report. It returns whether to try again,
// and when. A final answer (200, 409, 404, 422 and other 4xx) ends the
// record; 401 stops the server and keeps it for the next start; anything
// else is tried again until ReportGiveUp after the session ended.
func (l *serverLoop) reportFinished(ctx context.Context, rec state.Record, n int) (time.Duration, bool) {
	if !config.IsDigits(rec.ID) || rec.Exit == nil {
		l.event("", "dropped a damaged record from the state file (id %s)", logx.Quote(rec.ID))
		l.forget(rec)
		return 0, false
	}
	exit := *rec.Exit
	res, err := l.client.Finished(ctx, rec.ID, rec.Claim, exit)
	var why string
	switch {
	case err != nil:
		why = reachErr(err)
	case res.Status == 200:
		l.event(rec.ID, "reported exit status %d; the request is %s", exit, workStatus(res.Work))
		l.markDone(rec)
		return 0, false
	case res.Status == 409:
		l.event(rec.ID, "the server had already moved it on (it is %s); exit status %d not recorded", workStatus(res.Work), exit)
		l.markDone(rec)
		return 0, false
	case res.Status == 401:
		l.unauthorized()
		return 0, false
	case res.Status == 429 || res.Status >= 500 || res.Status < 300:
		why = fmt.Sprintf("%d %s", res.Status, logx.Quote(res.Error))
	default:
		l.event(rec.ID, "the server refused exit status %d with %d %s; it will not accept it, so it is not sent again", exit, res.Status, logx.Quote(res.Error))
		l.markDone(rec)
		return 0, false
	}
	if time.Since(rec.EndedAt) > l.opts.ReportGiveUp {
		l.event(rec.ID, "gave up reporting exit status %d (%s): the session ended over %s ago", exit, why, l.opts.ReportGiveUp)
		l.markDone(rec)
		return 0, false
	}
	d := delay(l.opts.BackoffBase, l.opts.BackoffMax, n)
	if err == nil && res.RetryAfter > 0 {
		d = res.RetryAfter
	}
	l.event(rec.ID, "could not report exit status %d (%s); trying again in %s", exit, why, d.Round(time.Millisecond))
	return d, true
}

func (l *serverLoop) markDone(rec state.Record) {
	rec.Phase = state.Done
	l.save(rec)
}

// recover deals with what a previous run left in the state file: a request
// it was starting is reported ended (125, nothing ran); a session that was
// running when the connector died is stopped, if it is still running and
// can be identified, then reported ended (125). The reporter sends both.
func (l *serverLoop) recover() {
	for _, phase := range []string{state.Starting, state.Running} {
		for _, rec := range l.store.List(l.cfg.Name, phase) {
			if !config.IsDigits(rec.ID) {
				l.event("", "dropped a damaged record from the state file (id %s)", logx.Quote(rec.ID))
				l.forget(rec)
				continue
			}
			if phase == state.Running {
				l.event(rec.ID, "the connector stopped while this request ran; stopping what is left of it")
				l.stopOrphan(rec)
			}
			l.saveEnded(rec, session.ExitConnectorStopped)
		}
	}
}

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
