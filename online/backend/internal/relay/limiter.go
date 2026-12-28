package relay

import (
	"math"
	"sync"
	"time"
)

// tokenBucket is a tiny monotonic token bucket. It is not safe for concurrent
// use; callers either own one per connection or guard it with a mutex.
type tokenBucket struct {
	tokens float64
	burst  float64
	refill float64 // tokens per second
	last   time.Time
}

func newTokenBucket(burst, refill float64, now time.Time) tokenBucket {
	return tokenBucket{tokens: burst, burst: burst, refill: refill, last: now}
}

func (b *tokenBucket) allow(now time.Time) bool {
	if now.Before(b.last) {
		now = b.last
	}
	elapsed := now.Sub(b.last).Seconds()
	b.last = now
	b.tokens = math.Min(b.burst, b.tokens+elapsed*b.refill)
	if b.tokens >= 1 {
		b.tokens--
		return true
	}
	return false
}

func (b *tokenBucket) retryAfter() int {
	missing := 1 - b.tokens
	if missing <= 0 || b.refill <= 0 {
		return 1
	}
	return clampRetry(int(math.Ceil(missing / b.refill)))
}

func clampRetry(seconds int) int {
	if seconds < 1 {
		return 1
	}
	return seconds
}

// IPLimiter is a bounded in-memory per-IP token bucket map.
type IPLimiter struct {
	mu         sync.Mutex
	burst      float64
	refill     float64
	maxEntries int
	staleAfter time.Duration
	entries    map[string]*ipLimitEntry
}

type ipLimitEntry struct {
	bucket tokenBucket
	seen   time.Time
}

func newIPLimiter(burst, refill float64) *IPLimiter {
	return &IPLimiter{
		burst:      burst,
		refill:     refill,
		maxEntries: 20000,
		staleAfter: 10 * time.Minute,
		entries:    make(map[string]*ipLimitEntry),
	}
}

func (l *IPLimiter) take(ip string, now time.Time) (allowed bool, retryAfter int) {
	l.mu.Lock()
	defer l.mu.Unlock()

	e := l.entries[ip]
	if e == nil {
		if len(l.entries) >= l.maxEntries {
			l.pruneLocked(now)
		}
		if len(l.entries) >= l.maxEntries {
			l.evictOldestLocked()
		}
		e = &ipLimitEntry{bucket: newTokenBucket(l.burst, l.refill, now)}
		l.entries[ip] = e
	}
	e.seen = now
	if e.bucket.allow(now) {
		return true, 0
	}
	return false, e.bucket.retryAfter()
}

func (l *IPLimiter) pruneLocked(now time.Time) {
	for k, e := range l.entries {
		if now.Sub(e.seen) > l.staleAfter {
			delete(l.entries, k)
		}
	}
	if len(l.entries) >= l.maxEntries {
		l.evictOldestLocked()
	}
}

func (l *IPLimiter) evictOldestLocked() {
	var oldestKey string
	var oldest time.Time
	first := true
	for k, e := range l.entries {
		if first || e.seen.Before(oldest) {
			oldestKey, oldest, first = k, e.seen, false
		}
	}
	if !first {
		delete(l.entries, oldestKey)
	}
}

// LoginGuard locks an IP+username key after repeated failures. Unknown users
// take the exact same path as existing users, so lock behavior is not an
// account-existence oracle.
type LoginGuard struct {
	mu          sync.Mutex
	maxFailures int
	base        time.Duration
	max         time.Duration
	maxEntries  int
	staleAfter  time.Duration
	entries     map[string]*loginFailEntry
}

type loginFailEntry struct {
	failures    int
	lockedUntil time.Time
	last        time.Time
}

func newLoginGuard(maxFailures int, base, max time.Duration) *LoginGuard {
	return &LoginGuard{
		maxFailures: maxFailures,
		base:        base,
		max:         max,
		maxEntries:  10000,
		staleAfter:  time.Hour,
		entries:     make(map[string]*loginFailEntry),
	}
}

// Locked reports how long the key is still locked (zero when not locked).
func (g *LoginGuard) Locked(key string, now time.Time) time.Duration {
	g.mu.Lock()
	defer g.mu.Unlock()
	e := g.entries[key]
	if e == nil {
		return 0
	}
	rem := e.lockedUntil.Sub(now)
	if rem > 0 {
		return rem
	}
	return 0
}

// Fail records a failed login and returns the lock duration applied (zero if
// the failure threshold has not been reached yet).
func (g *LoginGuard) Fail(key string, now time.Time) time.Duration {
	g.mu.Lock()
	defer g.mu.Unlock()

	e := g.entries[key]
	if e == nil {
		if len(g.entries) >= g.maxEntries {
			g.pruneLocked(now)
		}
		if len(g.entries) >= g.maxEntries {
			g.evictOldestLocked()
		}
		e = &loginFailEntry{}
		g.entries[key] = e
	}
	e.failures++
	e.last = now
	if e.failures < g.maxFailures {
		e.lockedUntil = time.Time{}
		return 0
	}
	exp := e.failures - g.maxFailures
	d := g.base
	for i := 0; i < exp && d < g.max; i++ {
		d *= 2
		if d > g.max || d <= 0 { // also guards duration overflow
			d = g.max
			break
		}
	}
	if d > g.max {
		d = g.max
	}
	e.lockedUntil = now.Add(d)
	return d
}

func (g *LoginGuard) Reset(key string) {
	g.mu.Lock()
	delete(g.entries, key)
	g.mu.Unlock()
}

func (g *LoginGuard) pruneLocked(now time.Time) {
	for k, e := range g.entries {
		if now.Sub(e.last) > g.staleAfter {
			delete(g.entries, k)
		}
	}
	if len(g.entries) >= g.maxEntries {
		g.evictOldestLocked()
	}
}

func (g *LoginGuard) evictOldestLocked() {
	var oldestKey string
	var oldest time.Time
	first := true
	for k, e := range g.entries {
		if first || e.last.Before(oldest) {
			oldestKey, oldest, first = k, e.last, false
		}
	}
	if !first {
		delete(g.entries, oldestKey)
	}
}
