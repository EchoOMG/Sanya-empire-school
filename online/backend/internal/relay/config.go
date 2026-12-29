package relay

import (
	"encoding/base64"
	"errors"
	"fmt"
	"math"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

const (
	Version         = "0.3.0"
	ProtocolVersion = 1
	cookieName      = "__Host-sid"
	adminCookieName = "__Host-sidadmin"
	maxBodyBytes    = int64(1 << 20)
)

// ArgonParams are the Argon2id costs used for newly created password hashes.
// Existing hashes carry their own parameters in the PHC string.
type ArgonParams struct {
	Memory      uint32
	Iterations  uint32
	Parallelism uint8
	SaltLength  uint32
	KeyLength   uint32
	Concurrency int
}

// Config is the complete runtime configuration. Duration/int limits are kept
// here so tests can tighten them without changing production defaults.
type Config struct {
	Addr              string
	DBPath            string
	CookieSecure      bool
	AllowedOrigins    []string
	TrustedProxyCIDRs []string
	SessionTTL        time.Duration
	LoginIPBurst      float64
	LoginIPRefill     float64
	RegisterIPBurst   float64
	RegisterIPRefill  float64
	WSMaxPerIP        int
	WSMaxTotal        int
	WSMaxMessage      int64
	WSStateBurst      float64
	WSStateRefill     float64
	MoveMaxSpeed      float64
	MoveBurst         float64
	Argon             ArgonParams
	LoginMaxFailures  int
	LoginLockBase     time.Duration
	LoginLockMax      time.Duration

	// Admin panel. Disabled unless both ADMIN_USERNAME and an admin hash are set.
	AdminEnabled      bool
	AdminUsername     string
	AdminPasswordHash string
	AdminSessionTTL   time.Duration
	AdminIdleTimeout  time.Duration
	AdminIPBurst      float64
	AdminIPRefill     float64
	AdminMaxFailures  int
	AdminLockBase     time.Duration
	AdminLockMax      time.Duration
}

// DefaultConfig returns security-first defaults for the 2C/4G relay host.
func DefaultConfig() Config {
	return Config{
		Addr:              "127.0.0.1:8080",
		DBPath:            "./data/app.db",
		CookieSecure:      true,
		TrustedProxyCIDRs: []string{"127.0.0.0/8", "::1/128"},
		SessionTTL:        7 * 24 * time.Hour,
		LoginIPBurst:      30,
		LoginIPRefill:     0.5,
		RegisterIPBurst:   10,
		RegisterIPRefill:  0.2,
		WSMaxPerIP:        128,
		WSMaxTotal:        256,
		WSMaxMessage:      8 * 1024,
		WSStateBurst:      20,
		WSStateRefill:     20,
		MoveMaxSpeed:      12,
		MoveBurst:         24,
		Argon: ArgonParams{
			Memory:      64 * 1024, // 64 MiB
			Iterations:  2,
			Parallelism: 1,
			SaltLength:  16,
			KeyLength:   32,
			Concurrency: 2,
		},
		LoginMaxFailures: 5,
		LoginLockBase:    30 * time.Second,
		LoginLockMax:     15 * time.Minute,

		AdminSessionTTL:  8 * time.Hour,
		AdminIdleTimeout: 30 * time.Minute,
		AdminIPBurst:     5,
		AdminIPRefill:    0.05,
		AdminMaxFailures: 5,
		AdminLockBase:    30 * time.Second,
		AdminLockMax:     15 * time.Minute,
	}
}

// LoadConfig reads the environment overrides documented in README.md.
func LoadConfig() (Config, error) {
	c := DefaultConfig()

	if v, ok := os.LookupEnv("LISTEN_ADDR"); ok {
		c.Addr = strings.TrimSpace(v)
	}
	if v, ok := os.LookupEnv("DB_PATH"); ok {
		c.DBPath = strings.TrimSpace(v)
	}
	if v, ok := os.LookupEnv("COOKIE_SECURE"); ok {
		b, err := strconv.ParseBool(strings.TrimSpace(v))
		if err != nil {
			return Config{}, errors.New("COOKIE_SECURE must be true or false")
		}
		c.CookieSecure = b
	}
	if v, ok := os.LookupEnv("ALLOWED_ORIGINS"); ok && strings.TrimSpace(v) != "" {
		for _, part := range strings.Split(v, ",") {
			o, err := normalizeOrigin(part)
			if err != nil {
				return Config{}, fmt.Errorf("ALLOWED_ORIGINS: %w", err)
			}
			c.AllowedOrigins = append(c.AllowedOrigins, o)
		}
	}
	if v, ok := os.LookupEnv("TRUST_PROXY_CIDRS"); ok {
		raw := strings.TrimSpace(v)
		c.TrustedProxyCIDRs = nil
		if raw != "" {
			for _, part := range strings.Split(raw, ",") {
				part = strings.TrimSpace(part)
				if part == "" {
					continue
				}
				c.TrustedProxyCIDRs = append(c.TrustedProxyCIDRs, part)
			}
		}
	}
	if v, ok := os.LookupEnv("SESSION_TTL_HOURS"); ok {
		h, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
		if err != nil || h <= 0 || math.IsInf(h, 0) || math.IsNaN(h) || h > 24*365*10 {
			return Config{}, errors.New("SESSION_TTL_HOURS must be a positive number up to 87600")
		}
		c.SessionTTL = time.Duration(h * float64(time.Hour))
		if c.SessionTTL <= 0 {
			return Config{}, errors.New("SESSION_TTL_HOURS is out of range")
		}
	}
	floatEnvs := []struct {
		name string
		dst  *float64
	}{
		{"LOGIN_IP_BURST", &c.LoginIPBurst},
		{"LOGIN_IP_REFILL_PER_SEC", &c.LoginIPRefill},
		{"REGISTER_IP_BURST", &c.RegisterIPBurst},
		{"REGISTER_IP_REFILL_PER_SEC", &c.RegisterIPRefill},
		{"ADMIN_LOGIN_IP_BURST", &c.AdminIPBurst},
		{"ADMIN_LOGIN_IP_REFILL_PER_SEC", &c.AdminIPRefill},
	}
	for _, e := range floatEnvs {
		if err := loadPositiveFloat(e.name, e.dst); err != nil {
			return Config{}, err
		}
	}
	intEnvs := []struct {
		name string
		dst  *int
	}{
		{"WS_MAX_CONNS_PER_IP", &c.WSMaxPerIP},
		{"WS_MAX_CONNS_TOTAL", &c.WSMaxTotal},
	}
	for _, e := range intEnvs {
		if err := loadPositiveInt(e.name, e.dst); err != nil {
			return Config{}, err
		}
	}
	if err := loadAdminConfig(&c); err != nil {
		return Config{}, err
	}
	if err := c.Validate(); err != nil {
		return Config{}, err
	}
	return c, nil
}

func loadAdminConfig(c *Config) error {
	username := strings.TrimSpace(os.Getenv("ADMIN_USERNAME"))
	rawHash := strings.TrimSpace(os.Getenv("ADMIN_PASSWORD_HASH"))
	b64Hash := strings.TrimSpace(os.Getenv("ADMIN_PASSWORD_HASH_B64"))

	if v, ok := os.LookupEnv("ADMIN_SESSION_TTL_MIN"); ok {
		m, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
		if err != nil || !positive(m) || m > 24*60*30 {
			return errors.New("ADMIN_SESSION_TTL_MIN must be positive and at most 43200")
		}
		c.AdminSessionTTL = time.Duration(m * float64(time.Minute))
	}
	if v, ok := os.LookupEnv("ADMIN_IDLE_TIMEOUT_MIN"); ok {
		m, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
		if err != nil || !positive(m) || m > 24*60*30 {
			return errors.New("ADMIN_IDLE_TIMEOUT_MIN must be positive and at most 43200")
		}
		c.AdminIdleTimeout = time.Duration(m * float64(time.Minute))
	}

	if username == "" && rawHash == "" && b64Hash == "" {
		c.AdminEnabled = false
		return nil
	}
	if username == "" || (rawHash == "" && b64Hash == "") {
		return errors.New("admin requires both ADMIN_USERNAME and one of ADMIN_PASSWORD_HASH / ADMIN_PASSWORD_HASH_B64")
	}
	if rawHash != "" && b64Hash != "" {
		return errors.New("set only one of ADMIN_PASSWORD_HASH or ADMIN_PASSWORD_HASH_B64")
	}
	hash := rawHash
	if b64Hash != "" {
		decoded, err := base64.StdEncoding.DecodeString(b64Hash)
		if err != nil || len(decoded) == 0 || len(decoded) > 4096 {
			return errors.New("ADMIN_PASSWORD_HASH_B64 is not valid base64")
		}
		hash = string(decoded)
	}
	c.AdminEnabled = true
	c.AdminUsername = username
	c.AdminPasswordHash = hash
	return nil
}

func loadPositiveFloat(name string, dst *float64) error {
	raw, ok := os.LookupEnv(name)
	if !ok {
		return nil
	}
	v, err := strconv.ParseFloat(strings.TrimSpace(raw), 64)
	if err != nil || v <= 0 || math.IsInf(v, 0) || math.IsNaN(v) {
		return fmt.Errorf("%s must be a positive finite number", name)
	}
	*dst = v
	return nil
}

func loadPositiveInt(name string, dst *int) error {
	raw, ok := os.LookupEnv(name)
	if !ok {
		return nil
	}
	v, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil || v <= 0 {
		return fmt.Errorf("%s must be a positive integer", name)
	}
	*dst = v
	return nil
}

// Validate rejects unsafe or nonsensical combinations before sockets are opened.
func (c Config) Validate() error {
	if err := validateLoopbackAddr(c.Addr); err != nil {
		return err
	}
	if strings.TrimSpace(c.DBPath) == "" {
		return errors.New("DB_PATH must not be empty")
	}
	if c.SessionTTL <= 0 {
		return errors.New("session TTL must be positive")
	}
	if !positive(c.LoginIPBurst) || !positive(c.LoginIPRefill) ||
		!positive(c.RegisterIPBurst) || !positive(c.RegisterIPRefill) {
		return errors.New("auth rate limits must be positive")
	}
	if c.WSMaxPerIP <= 0 || c.WSMaxTotal <= 0 || c.WSMaxMessage <= 0 {
		return errors.New("websocket limits must be positive")
	}
	if !positive(c.WSStateBurst) || !positive(c.WSStateRefill) ||
		!positive(c.MoveMaxSpeed) || !positive(c.MoveBurst) {
		return errors.New("websocket state/movement limits must be positive")
	}
	a := c.Argon
	if a.Memory == 0 || a.Iterations == 0 || a.Parallelism == 0 || a.SaltLength < 16 || a.KeyLength < 16 || a.Concurrency < 1 {
		return errors.New("invalid Argon2id parameters")
	}
	if uint64(a.Memory) < 8*uint64(a.Parallelism) {
		return errors.New("Argon2id memory must be at least 8*parallelism KiB")
	}
	if c.LoginMaxFailures < 1 || c.LoginLockBase <= 0 || c.LoginLockMax < c.LoginLockBase {
		return errors.New("invalid login lockout parameters")
	}
	if c.AdminSessionTTL <= 0 || c.AdminIdleTimeout <= 0 {
		return errors.New("admin session timeouts must be positive")
	}
	if !positive(c.AdminIPBurst) || !positive(c.AdminIPRefill) ||
		c.AdminMaxFailures < 1 || c.AdminLockBase <= 0 || c.AdminLockMax < c.AdminLockBase {
		return errors.New("invalid admin rate limit parameters")
	}
	if c.AdminEnabled {
		if !validAdminUsername(c.AdminUsername) {
			return errors.New("ADMIN_USERNAME must match [A-Za-z0-9_.-]{1,64}")
		}
		if err := validateAdminPasswordHash(c.AdminPasswordHash); err != nil {
			return fmt.Errorf("invalid admin password hash: %w", err)
		}
	}
	for _, o := range c.AllowedOrigins {
		if _, err := normalizeOrigin(o); err != nil {
			return fmt.Errorf("invalid allowed origin: %w", err)
		}
	}
	for _, cidr := range c.TrustedProxyCIDRs {
		if _, err := parseTrustedProxyCIDR(cidr); err != nil {
			return fmt.Errorf("TRUST_PROXY_CIDRS: %w", err)
		}
	}
	return nil
}

func positive(v float64) bool { return v > 0 && !math.IsInf(v, 0) && !math.IsNaN(v) }

func validateLoopbackAddr(addr string) error {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return errors.New("LISTEN_ADDR must be host:port")
	}
	ip := net.ParseIP(host)
	if ip == nil || !ip.IsLoopback() {
		return errors.New("LISTEN_ADDR must bind a loopback address (127.0.0.1 or ::1)")
	}
	p, err := strconv.Atoi(port)
	if err != nil || p < 0 || p > 65535 {
		return errors.New("LISTEN_ADDR has an invalid port")
	}
	return nil
}

// normalizeOrigin accepts only scheme://host[:port] and canonicalizes case.
func normalizeOrigin(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", errors.New("origin is empty")
	}
	u, err := url.Parse(raw)
	if err != nil {
		return "", errors.New("origin is not a valid URL")
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return "", errors.New("origin scheme must be http or https")
	}
	if u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return "", errors.New("origin must contain only scheme, host and optional port")
	}
	if _, err := url.ParseRequestURI(scheme + "://" + u.Host); err != nil || strings.ContainsAny(u.Host, " /\\") {
		return "", errors.New("origin has an invalid host")
	}
	return scheme + "://" + strings.ToLower(u.Host), nil
}
