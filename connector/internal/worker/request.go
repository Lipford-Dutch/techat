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
// or report it started and run it.
func (l *serverLoop) handle(ctx context.Context, w api.Work) {
	if l.store.Seen(l.cfg.Name, w.ID) {
		l.event(w.ID, "this connector started this request once already; not starting it again")
		return
	}
	if w.Claim == "" || len(w.Claim) > 512 {
		l.event(w.ID, "the request came without a usable claim; skipped")
		return
	}
	ai := l.findAgent(w)
	if ai < 0 {
		l.decline(ctx, w, api.ReasonAgentNotConfigured, fmt.Sprintf("no agent %s (id %s) in the config", logx.Quote(w.AgentName), orDash(w.AgentID)))
		return
	}
	agent := l.cfg.Agents[ai]
	scope, ok := findScope(agent, w)
	if !ok {
		l.decline(ctx, w, api.ReasonNoMapping, fmt.Sprintf("agent %s has no folder for this %s", agent.Label(), scopeLabel(w)))
		return
	}
	if !l.slots.acquire(ai) {
		l.decline(ctx, w, api.ReasonBusy, fmt.Sprintf("agent %s is already running %d session(s)", agent.Label(), agent.MaxSessions))
		return
	}

	rec := state.Record{Server: l.cfg.Name, ID: w.ID, Claim: w.Claim, Phase: state.Starting}
	if err := l.store.Put(rec); err != nil {
		l.event(w.ID, "cannot save the state file (%v); starting nothing", err)
		l.slots.release(ai)
		return
	}
	if !l.reportStarted(ctx, w) {
		rec.Phase = state.Done
		l.save(rec)
		l.slots.release(ai)
		return
	}
	rec.Phase = state.Running
	l.save(rec)

	l.wg.Add(1)
	go func() {
		defer l.wg.Done()
		defer l.slots.release(ai)
		l.runSession(ctx, w, agent, scope, rec)
	}()
}

func (l *serverLoop) save(rec state.Record) {
	if err := l.store.Put(rec); err != nil {
		l.event(rec.ID, "cannot save the state file (%v)", err)
	}
}

func (l *serverLoop) findAgent(w api.Work) int {
	for i, a := range l.cfg.Agents {
		if (a.ID != "" && a.ID == w.AgentID) || (a.Name != "" && a.Name == w.AgentName) {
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

func orDash(s string) string {
	if s == "" {
		return "-"
	}
	return s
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

// reportStarted reports the session started, retrying while the server is
// unreachable, and says whether to run it.
func (l *serverLoop) reportStarted(ctx context.Context, w api.Work) bool {
	deadline := time.Now().Add(l.opts.StartedWindow)
	bo := newBackoff(l.opts.BackoffBase, l.opts.BackoffMax)
	unsure := false // an earlier try may have landed
	for {
		res, err := l.client.Started(ctx, w.ID, w.Claim)
		if err == nil {
			switch {
			case res.Status == 200:
				return true
			case res.Status == 409 && unsure && res.Work != nil && res.Work.Status == "started":
				return true
			case res.Status == 401:
				l.unauthorized()
				return false
			case res.Status == 409:
				l.event(w.ID, "not started: the server says %s (now %s); starting nothing", logx.Quote(res.Error), workStatus(res.Work))
				return false
			default:
				l.event(w.ID, "not started: the server answered %d %s; starting nothing", res.Status, logx.Quote(res.Error))
				return false
			}
		}
		unsure = true
		if ctx.Err() != nil || time.Now().After(deadline) {
			l.event(w.ID, "could not report it started (%s); starting nothing", reachErr(err))
			return false
		}
		d := bo.next()
		l.event(w.ID, "cannot reach the server to report started (%s); trying again in %s", reachErr(err), d.Round(time.Millisecond))
		sleep(ctx, d)
	}
}

func workStatus(w *api.Work) string {
	if w == nil || w.Status == "" {
		return "unknown"
	}
	return logx.Quote(w.Status)
}

// runSession starts the command, watches for a cancel, and reports how it ended.
func (l *serverLoop) runSession(ctx context.Context, w api.Work, agent config.Agent, scope config.Scope, rec state.Record) {
	args, stdin := session.Args(agent, w.Text)
	if agent.UsesTextArg() && strings.ContainsRune(w.Text, 0) {
		l.event(w.ID, "removed null characters from the text, which an argument cannot carry")
	}
	env, rejected := session.Env(os.Environ(), l.cfg.URL, w, l.tokenEnvs, l.tokens)
	for _, k := range rejected {
		l.event(w.ID, "left %s unset: the request's value is not in the expected form", k)
	}

	exit := session.ExitCannotRun
	outPath := filepath.Join(l.sessions, fmt.Sprintf("%s-%s.log", l.cfg.Name, w.ID))
	out, err := os.OpenFile(outPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		l.event(w.ID, "could not start: cannot open %s (%v)", outPath, err)
	} else {
		proc, status, err := session.Start(session.Spec{
			Program: agent.Program, Args: args, Dir: scope.Folder, Env: env, Stdin: stdin, Output: out,
		})
		if err != nil {
			exit = status
			l.event(w.ID, "could not start: %v", err)
		} else {
			l.event(w.ID, "started agent %s in %s (process %d, output in %s)", agent.Label(), scope.Folder, proc.Pid(), outPath)
			exit = l.watch(ctx, w, agent, proc)
		}
		out.Close()
	}

	rec.Phase, rec.Exit = state.Ended, &exit
	l.save(rec)
	l.reportFinished(ctx, rec, exit)
}

// watch waits for the session, reading the request back every PollEvery to
// see a cancel. It returns the exit status to report.
func (l *serverLoop) watch(ctx context.Context, w api.Work, agent config.Agent, proc *session.Proc) int {
	t := time.NewTicker(l.opts.PollEvery)
	defer t.Stop()
	for {
		select {
		case <-proc.Done():
			return proc.ExitStatus()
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

func isFinal(status string) bool {
	return status == "cancelled" || status == "failed" || status == "finished"
}

// reportFinished reports the exit status, retrying while the server is
// unreachable. While the connector stops it tries for ReportTimeout; what it
// cannot report stays in the state file for the next start.
func (l *serverLoop) reportFinished(ctx context.Context, rec state.Record, exit int) {
	rctx := ctx
	if ctx.Err() != nil {
		var cancel context.CancelFunc
		rctx, cancel = context.WithTimeout(context.Background(), l.opts.ReportTimeout)
		defer cancel()
	}
	bo := newBackoff(l.opts.BackoffBase, l.opts.BackoffMax)
	for {
		res, err := l.client.Finished(rctx, rec.ID, rec.Claim, exit)
		if err == nil {
			switch res.Status {
			case 200:
				l.event(rec.ID, "reported exit status %d; the request is %s", exit, workStatus(res.Work))
			case 401:
				l.unauthorized()
				return // kept for the next start, with a working token
			case 409:
				l.event(rec.ID, "the server had already ended it (%s); exit status %d not recorded", workStatus(res.Work), exit)
			default:
				l.event(rec.ID, "the server answered %d %s to exit status %d", res.Status, logx.Quote(res.Error), exit)
			}
			rec.Phase = state.Done
			l.save(rec)
			return
		}
		if rctx.Err() != nil {
			l.event(rec.ID, "could not report exit status %d (%s); it will be reported when the connector next starts", exit, reachErr(err))
			return
		}
		d := bo.next()
		l.event(rec.ID, "cannot reach the server to report exit status %d (%s); trying again in %s", exit, reachErr(err), d.Round(time.Millisecond))
		sleep(rctx, d)
	}
}

// recover reports the requests a previous run of the connector started and
// could not report: one cut off mid-session ends with ExitConnectorStopped.
func (l *serverLoop) recover(ctx context.Context) {
	for _, rec := range l.store.Pending(l.cfg.Name) {
		exit := session.ExitConnectorStopped
		if rec.Exit != nil {
			exit = *rec.Exit
		} else {
			l.event(rec.ID, "the connector stopped while this request ran; reporting it ended")
		}
		l.reportFinished(ctx, rec, exit)
	}
}
