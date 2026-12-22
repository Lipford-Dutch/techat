package worker

import (
	"context"
	"errors"
	"net/url"
	"sync"
	"sync/atomic"
	"time"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
	"github.com/Lipford-Dutch/techat/connector/internal/config"
	"github.com/Lipford-Dutch/techat/connector/internal/logx"
	"github.com/Lipford-Dutch/techat/connector/internal/state"
)

// serverLoop serves one server.
type serverLoop struct {
	cfg       config.Server
	client    *api.Client
	store     *state.Store
	log       *logx.Logger
	opts      Options
	tokens    []string
	tokenEnvs []string
	sessions  string
	outputMax int64
	slots     *slots
	kick      chan struct{} // wakes the reporter

	stop    context.CancelFunc
	refused sync.Once
	denied  atomic.Bool
	wg      sync.WaitGroup

	// filters is set while the server says it filters takes by agent
	// (X-Connector-Features: agent_ids); only then does a take name some
	// agents and not others.
	filters atomic.Bool
	// statesInterval is set while the server says it times a quiet
	// session from the interval a started report states
	// (X-Connector-Features: progress_interval).
	statesInterval atomic.Bool
	// noProgress is set once the server answers a progress report 404
	// without naming the feature: it does not take them (Cairn before
	// v1.1, techat before v1.1).
	noProgress   atomic.Bool
	progressNote sync.Once
}

func (l *serverLoop) event(id, format string, args ...any) {
	l.log.Event(l.cfg.Name, id, format, args...)
}

// run takes and runs requests until ctx ends or the server refuses the
// token, then waits for its sessions. It reports whether the token was refused.
func (l *serverLoop) run(parent context.Context) bool {
	ctx, cancel := context.WithCancel(parent)
	l.stop = cancel
	defer cancel()

	l.event("", "serving %s for %d agent(s)", l.cfg.URL, len(l.cfg.Agents))
	l.recover()

	// The reporter outlives the loop: it reports the sessions the loop stops.
	rctx, stopReporter := context.WithCancel(context.Background())
	reporterDone := make(chan struct{})
	go l.reporter(rctx, reporterDone)
	defer func() {
		l.wg.Wait()
		stopReporter()
		<-reporterDone
	}()

	bo := newBackoff(l.opts.BackoffBase, l.opts.BackoffMax)
	for ctx.Err() == nil {
		ids, ok := l.slots.waitTake(ctx, l.filters.Load())
		if !ok {
			break
		}
		wait := l.opts.Wait
		if ids != nil && len(ids) < len(l.cfg.Agents) {
			// Some agents are busy: a shorter wait, so an agent that frees
			// up meanwhile is asked for again soon.
			wait = min(wait, l.opts.PartialWait)
		}
		began := time.Now()
		res, err := l.client.Take(ctx, wait, ids)
		if ctx.Err() != nil {
			break
		}
		if err == nil && (res.Status == 200 || res.Status == 204) {
			l.noteFilters(res.Has(api.FeatureAgentIDs))
			l.statesInterval.Store(res.Has(api.FeatureProgressInterval))
		}
		if err != nil {
			d := bo.next()
			if res.Status == 200 {
				l.event("", "skipped a work request this connector cannot read (%v)", err)
			} else {
				l.event("", "cannot reach the server (%s); trying again in %s", reachErr(err), d.Round(time.Millisecond))
			}
			sleep(ctx, d)
			continue
		}
		switch res.Status {
		case 200:
			if l.handle(ctx, *res.Work) {
				bo.reset()
			} else {
				// Not taken up: a server that keeps handing it out must not
				// spin this loop.
				sleep(ctx, bo.next())
			}
		case 204:
			switch {
			case res.RetryAfter > 0:
				sleep(ctx, res.RetryAfter)
			case time.Since(began) < l.opts.MinTakeInterval:
				sleep(ctx, bo.next())
			default:
				bo.reset()
			}
		case 401:
			l.unauthorized()
		case 429:
			d := res.RetryAfter
			if d == 0 {
				d = 60 * time.Second
			}
			l.event("", "the server asks the connector to slow down; waiting %s", d)
			sleep(ctx, d)
		default:
			d := bo.next()
			l.event("", "the server answered %d %s; trying again in %s", res.Status, logx.Quote(res.Error), d.Round(time.Millisecond))
			sleep(ctx, d)
		}
	}
	return l.denied.Load()
}

// noteFilters records whether the server filters takes by agent, and says
// so when that changes.
func (l *serverLoop) noteFilters(on bool) {
	if l.filters.Swap(on) == on || len(l.cfg.Agents) < 2 {
		return
	}
	byID := true
	for _, a := range l.cfg.Agents {
		if a.ID == "" {
			byID = false
		}
	}
	switch {
	case on && byID:
		l.event("", "the server takes work per agent; a busy agent no longer holds back the others")
	case on:
		// A take can name an agent only by its id (waitTake).
		l.event("", "agents given by name share one queue: while one is busy, no more work is taken for the others; give each agent its id (id = 7) to take work per agent")
	default:
		l.event("", "the server no longer takes work per agent; waiting until every agent is free before taking more")
	}
}

// unauthorized stops this server's work: its token was refused.
func (l *serverLoop) unauthorized() {
	l.refused.Do(func() {
		l.denied.Store(true)
		l.event("", "the server refused the connector token from %s (401); stopped work for this server. Make a new connector token on your profile, put it there and restart the connector", l.cfg.TokenSource())
		l.stop()
	})
}

// reachErr shortens a transport error to its cause, without the URL.
func reachErr(err error) string {
	var ue *url.Error
	if errors.As(err, &ue) {
		return ue.Err.Error()
	}
	return err.Error()
}

// backoff is capped exponential backoff with jitter: each delay is between
// half and all of base doubled per failure, never above max.
type backoff struct{ base, max, cur time.Duration }

func newBackoff(base, max time.Duration) *backoff { return &backoff{base: base, max: max} }

func (b *backoff) next() time.Duration {
	if b.cur == 0 {
		b.cur = b.base
	} else {
		b.cur = min(b.cur*2, b.max)
	}
	half := b.cur / 2
	return half + time.Duration(randN(int64(half)+1))
}

func (b *backoff) reset() { b.cur = 0 }

// delay is the n-th (from 0) capped, jittered delay of a backoff.
func delay(base, max time.Duration, n int) time.Duration {
	d := base
	for i := 0; i < n && d < max; i++ {
		d *= 2
	}
	d = min(d, max)
	half := d / 2
	return half + time.Duration(randN(int64(half)+1))
}

// sleep waits d or until ctx ends, and reports whether ctx is still live.
func sleep(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
		return true
	case <-ctx.Done():
		return false
	}
}

// slots counts running sessions per agent (by index in the server's list).
type slots struct {
	mu      sync.Mutex
	ids     []string // each agent's id from the config; "" for one matched by name
	max     []int
	used    []int
	changed chan struct{}
}

func newSlots(agents []config.Agent) *slots {
	s := &slots{ids: make([]string, len(agents)), max: make([]int, len(agents)), used: make([]int, len(agents)), changed: make(chan struct{})}
	for i, a := range agents {
		s.ids[i], s.max[i] = a.ID, a.MaxSessions
	}
	return s
}

// waitTake waits until a take can be made, and returns the agent ids to
// name in it, so whatever the server hands out next can be started:
//
//   - When every agent has a free place, every agent's id, or nil when
//     some agent is matched by name (a take cannot name it).
//   - With perAgent (the server filters by agent) and every agent given
//     by id, as soon as any agent has a free place: the free agents' ids,
//     so a busy agent never holds back the others.
//
// It reports false when ctx ends first.
func (s *slots) waitTake(ctx context.Context, perAgent bool) ([]string, bool) {
	for {
		s.mu.Lock()
		byID := true
		var free []string
		for i := range s.max {
			if s.ids[i] == "" {
				byID = false
			}
			if s.used[i] < s.max[i] {
				free = append(free, s.ids[i])
			}
		}
		all := len(free) == len(s.max)
		ch := s.changed
		s.mu.Unlock()
		switch {
		case all && byID:
			return free, true
		case all:
			return nil, true
		case perAgent && byID && len(free) > 0:
			return free, true
		}
		select {
		case <-ch:
		case <-ctx.Done():
			return nil, false
		}
	}
}

func (s *slots) acquire(i int) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.used[i] >= s.max[i] {
		return false
	}
	s.used[i]++
	return true
}

func (s *slots) release(i int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.used[i]--
	close(s.changed)
	s.changed = make(chan struct{})
}
