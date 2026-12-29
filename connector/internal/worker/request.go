package worker

import (
	"context"
	"fmt"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/logx"
	"github.com/Lipford-Dutch/techat/connector/internal/session"
	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

func randN(n int64) int64 { return rand.Int64N(n) }

// handle decides what to do with a request just taken: decline it, drop it,
// or report it started and run it. It returns false when the request was
// dropped without an answer, so the caller backs off.
func (l *serverLoop) handle(ctx context.Context, w api.Work) bool {
	if l.store.Ran(l.cfg.Name, w.ID) {
		l.event(w.ID, "this connector started this request once already; not starting it again")
		return false
	}
	if w.Claim == "" || len(w.Claim) > 512 {
		l.event(w.ID, "the request came without a usable claim; skipped")
		return false
	}
	ai := l.findAgent(w)
	if ai < 0 {
		l.decline(ctx, w, api.ReasonAgentNotConfigured, fmt.Sprintf("no agent %s (id %s) in the config", logx.Quote(w.AgentName), logx.Quote(w.AgentID)))
		return true
	}
	agent := l.cfg.Agents[ai]
	scope, ok := findScope(agent, w)
	if !ok {
		l.decline(ctx, w, api.ReasonNoMapping, fmt.Sprintf("agent %s has no folder for this %s", agent.Label(), scopeLabel(w)))
		return true
	}
	if !l.slots.acquire(ai) {
		l.decline(ctx, w, api.ReasonBusy, fmt.Sprintf("agent %s is already running %d session(s)", agent.Label(), agent.MaxSessions))
		return true
	}

	rec := state.Record{Server: l.cfg.Name, ID: w.ID, Claim: w.Claim, Phase: state.Starting, GraceSecs: int(agent.StopGrace / time.Second)}
	if err := l.store.Put(rec); err != nil {
		l.event(w.ID, "cannot save the state file (%v); starting nothing", err)
		l.slots.release(ai)
		return true
	}
	switch l.reportStarted(ctx, w) {
	case startedYes:
	case startedUnsure:
		// The server may hold it as started; report it ended, so it does not
		// wait 12 hours. Nothing ran, so a new hand-out may start it.
		exit := session.ExitConnectorStopped
		rec.Phase, rec.Exit, rec.EndedAt = state.ToReport, &exit, time.Now().UTC()
		l.save(rec)
		l.kickReporter()
		l.slots.release(ai)
		return true
	default:
		l.forget(rec)
		l.slots.release(ai)
		return true
	}

	l.wg.Add(1)
	go func() {
		defer l.wg.Done()
		l.runSession(ctx, w, ai, scope, rec)
	}()
	return true
}

func (l *serverLoop) save(rec state.Record) {
	if err := l.store.Put(rec); err != nil {
		l.event(rec.ID, "cannot save the state file (%v)", err)
	}
}

func (l *serverLoop) forget(rec state.Record) {
	if err := l.store.Remove(rec.Server, rec.ID); err != nil {
		l.event(rec.ID, "cannot save the state file (%v)", err)
	}
}

// findAgent matches by id first, then by name, so a request whose id and
// name point at different entries goes to the one with its id.
func (l *serverLoop) findAgent(w api.Work) int {
	for i, a := range l.cfg.Agents {
		if a.ID != "" && a.ID == w.AgentID {
			return i
		}
	}
	for i, a := range l.cfg.Agents {
		if a.Name != "" && a.Name == w.AgentName {
			return i
		}
	}
	return -1
}

// findScope matches the request's scope to one of the agent's, by equality
// with values from the config, so nothing from the request reaches a path.
func findScope(a config.Agent, w api.Work) (config.Scope, bool) {
	for _, sc := range a.Scopes {
		if sc.Kind != w.ScopeKind {
			continue
		}
		if (sc.Kind == "room" && sc.Slug == w.ScopeSlug) || (sc.Kind == "project" && sc.ID == w.ScopeID) {
			return sc, true
		}
	}
	return config.Scope{}, false
}

func scopeLabel(w api.Work) string {
	switch {
	case w.ScopeKind == "room" && config.IsSlug(w.ScopeSlug):
		return "room " + w.ScopeSlug
	case config.IsDigits(w.ScopeID):
		return "scope " + w.ScopeID
	}
	return "scope"
}

// decline tells the server this connector will not start the request.
func (l *serverLoop) decline(ctx context.Context, w api.Work, reason, why string) {
	res, err := l.client.Declined(ctx, w.ID, w.Claim, reason)
	switch {
	case err != nil:
		l.event(w.ID, "not starting it (%s): %s; could not tell the server (%s)", reason, why, reachErr(err))
	case res.Status == 200:
		l.event(w.ID, "declined (%s): %s", reason, why)
	case res.Status == 404:
		l.event(w.ID, "not starting it (%s): %s; this server does not take declines, so it ends the request after its time limit", reason, why)
	case res.Status == 401:
		l.unauthorized()
	default:
		l.event(w.ID, "not starting it (%s): %s; the server answered the decline with %d %s", reason, why, res.Status, logx.Quote(res.Error))
	}
}

type startedOutcome int

const (
	startedNo     startedOutcome = iota // the server said no: nothing to report
	startedYes                          // run it
	startedUnsure                       // no answer; the server may hold it as started
)

// reportStarted reports the session started, retrying an unreachable or
// failing server (5xx, 429) within StartedWindow, well inside the server's
// two-minute hand-out.
func (l *serverLoop) reportStarted(ctx context.Context, w api.Work) startedOutcome {
	deadline := time.Now().Add(l.opts.StartedWindow)
	unsure := false // an earlier try may have landed
	// Say how often progress comes, to a server that times silence from
	// it, while this connector sends progress there at all.
	var every time.Duration
	if l.statesInterval.Load() && !l.noProgress.Load() {
		every = l.opts.ProgressEvery
	}
	for n := 0; ; n++ {
		res, err := l.client.Started(ctx, w.ID, w.Claim, every)
		var why string
		switch {
		case err != nil:
			unsure, why = true, reachErr(err)
		case res.Status == 200:
			return startedYes
		case res.Status == 409 && unsure && res.Work != nil && res.Work.Status == "started":
			return startedYes
		case res.Status == 401:
			l.unauthorized()
			return pick(unsure)
		case res.Status == 409:
			l.event(w.ID, "not started: the server says %s (now %s); starting nothing", logx.Quote(res.Error), workStatus(res.Work))
			return startedNo
		case res.Status == 429 || res.Status >= 500:
			unsure = unsure || res.Status >= 500
			why = fmt.Sprintf("%d %s", res.Status, logx.Quote(res.Error))
		default:
			l.event(w.ID, "not started: the server answered %d %s; starting nothing", res.Status, logx.Quote(res.Error))
			return startedNo
		}
		d := delay(l.opts.BackoffBase, l.opts.BackoffMax, n)
		if err == nil && res.RetryAfter > 0 {
			d = res.RetryAfter
		}
		if ctx.Err() != nil || time.Now().Add(d).After(deadline) {
			l.event(w.ID, "could not report it started (%s); starting nothing", why)
			return pick(unsure)
		}
		l.event(w.ID, "could not report it started (%s); trying again in %s", why, d.Round(time.Millisecond))
		sleep(ctx, d)
	}
}

func pick(unsure bool) startedOutcome {
	if unsure {
		return startedUnsure
	}
	return startedNo
}

func workStatus(w *api.Work) string {
	if w == nil || w.Status == "" {
		return "unknown"
	}
	return logx.Quote(w.Status)
}

// runSession starts the command, watches for a cancel, stops whatever is
// left, frees the agent's place, and hands the exit status to the reporter.
func (l *serverLoop) runSession(ctx context.Context, w api.Work, ai int, scope config.Scope, rec state.Record) {
	agent := l.cfg.Agents[ai]
	args, stdin := session.Args(agent, w.Text)
	if agent.UsesTextArg() && strings.ContainsRune(w.Text, 0) {
		l.event(w.ID, "removed null characters from the text, which an argument cannot carry")
	}
	marker := session.NewMarker()
	env, rejected := session.Env(os.Environ(), l.cfg.URL, w, marker, l.tokenEnvs, l.tokens)
	for _, k := range rejected {
		l.event(w.ID, "left %s unset: the request's value is not in the expected form", k)
	}

	// Saved before the process exists, so a crash at any point after this
	// leaves a record that refuses a second start and names the marker.
	rec.Phase, rec.Ran, rec.Marker = state.Running, true, marker
	l.save(rec)

	// Each path saves the end once: the reporter may report the record at any
	// moment after, and saving it again would have it reported again.
	outPath := filepath.Join(l.sessions, fmt.Sprintf("%s-%s.log", l.cfg.Name, w.ID))
	out, err := os.OpenFile(outPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		l.event(w.ID, "could not start: cannot open %s (%v)", outPath, err)
		l.saveEnded(rec, session.ExitCannotRun)
	} else {
		proc, status, err := session.Start(session.Spec{
			Program: agent.Program, Args: args, Dir: scope.Folder, Env: env, Marker: marker,
			Stdin: stdin, Output: out, OutputMax: l.outputMax,
		})
		if err != nil {
			l.event(w.ID, "could not start: %v", err)
			l.saveEnded(rec, status)
		} else {
			rec.Pid, rec.StartTime = proc.Pid(), proc.StartTime()
			l.save(rec)
			l.event(w.ID, "started agent %s in %s (process %d, output in %s)", agent.Label(), scope.Folder, proc.Pid(), outPath)
			l.saveEnded(rec, l.watch(ctx, w, agent, proc))
			proc.Cleanup(agent.StopGrace)
			proc.CloseOutput(time.Second)
		}
		out.Close()
	}
	l.slots.release(ai)
	l.kickReporter()
}

// saveEnded records the exit status for the reporter.
func (l *serverLoop) saveEnded(rec state.Record, exit int) {
	rec.Phase, rec.Exit, rec.EndedAt = state.ToReport, &exit, time.Now().UTC()
	l.save(rec)
}

// watch waits for the session, reading the request back every PollEvery to
// see a cancel, and reporting progress every ProgressEvery while the
// server takes it. It returns the exit status to report.
func (l *serverLoop) watch(ctx context.Context, w api.Work, agent config.Agent, proc *session.Proc) int {
	t := time.NewTicker(l.opts.PollEvery)
	defer t.Stop()
	began := time.Now()
	var progress <-chan time.Time
	if !l.noProgress.Load() {
		pt := time.NewTicker(l.opts.ProgressEvery)
		defer pt.Stop()
		progress = pt.C
	}
	for {
		select {
		case <-proc.Done():
			return proc.ExitStatus()
		case <-progress:
			if !l.reportProgress(ctx, w, time.Since(began)) {
				progress = nil
			}
		case <-ctx.Done():
			l.event(w.ID, "the connector is stopping; stopping the session")
			proc.Stop(agent.StopGrace)
			return session.ExitConnectorStopped
		case <-t.C:
			res, err := l.client.Get(ctx, w.ID)
			switch {
			case err != nil:
				// Unreachable for now; the session keeps running.
			case res.Status == 200 && isFinal(res.Work.Status):
				l.event(w.ID, "the request is %s on the server; stopping the session", workStatus(res.Work))
				proc.Stop(agent.StopGrace)
				return proc.ExitStatus()
			case res.Status == 404:
				l.event(w.ID, "the request is gone from the server; stopping the session")
				proc.Stop(agent.StopGrace)
				return proc.ExitStatus()
			case res.Status == 401:
				l.unauthorized()
			}
		}
	}
}

// reportProgress tells the server the session is still running, and for how
// long; the line holds nothing from the session or the request. It reports
// whether to keep sending for this session. A 404 from a server that does
// not name the feature means the server does not take progress: nothing
// more is sent to it.
func (l *serverLoop) reportProgress(ctx context.Context, w api.Work, ran time.Duration) bool {
	if l.noProgress.Load() {
		return false
	}
	res, err := l.client.Progress(ctx, w.ID, w.Claim, api.ProgressInfo, "running for "+runningFor(ran))
	switch {
	case err != nil:
		return true // unreachable for now; try at the next tick
	case res.Status == 200 || res.Status == 201:
		return true
	case res.Status == 401:
		l.unauthorized()
		return false
	case res.Status == 404 && !res.Has(api.FeatureProgress):
		l.noProgress.Store(true)
		l.progressNote.Do(func() {
			l.event(w.ID, "this server does not take progress reports; not sending them")
		})
		return false
	case res.Status == 429 || res.Status >= 500:
		return true
	default:
		// 409 (no longer started, or the claim moved on), 404, 422: the
		// poll sees a cancel; stop reporting for this session.
		return false
	}
}

// runningFor is a duration in words, to the minute.
func runningFor(d time.Duration) string {
	m := int(d / time.Minute)
	switch {
	case m < 1:
		return "less than a minute"
	case m == 1:
		return "1 minute"
	case m < 60:
		return fmt.Sprintf("%d minutes", m)
	case m%60 == 0:
		return fmt.Sprintf("%dh", m/60)
	default:
		return fmt.Sprintf("%dh %dm", m/60, m%60)
	}
}

func isFinal(status string) bool {
	return status == "cancelled" || status == "failed" || status == "finished"
}
