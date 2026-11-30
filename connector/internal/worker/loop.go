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
		if !l.slots.waitFree(ctx) {
			break
		}
		began := time.Now()
		res, err := l.client.Take(ctx, l.opts.Wait)
		if ctx.Err() != nil {
			break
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
	max     []int
	used    []int
	changed chan struct{}
}

func newSlots(agents []config.Agent) *slots {
	s := &slots{max: make([]int, len(agents)), used: make([]int, len(agents)), changed: make(chan struct{})}
	for i, a := range agents {
		s.max[i] = a.MaxSessions
	}
	return s
}

// waitFree waits until every agent has a free place, so whatever the server
// hands out next can be started. It reports false when ctx ends first.
func (s *slots) waitFree(ctx context.Context) bool {
	for {
		s.mu.Lock()
		free := true
		for i := range s.max {
			if s.used[i] >= s.max[i] {
				free = false
			}
		}
		ch := s.changed
		s.mu.Unlock()
		if free {
			return true
		}
		select {
		case <-ch:
		case <-ctx.Done():
			return false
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
