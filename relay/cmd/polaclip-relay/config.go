package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"strings"
	"time"

	"polaclip-relay/internal/v3proto"
)

// Limits are the §10.5.1 profile limits (effective values). 0 = unlimited
// except MaxText/MaxImage, which must be 1..MAX_RAW_BYTES.
type Limits struct {
	MaxTextBytes      int64 `json:"max_text_bytes"`
	MaxImageBytes     int64 `json:"max_image_bytes"`
	MaxDevicesPerRoom int64 `json:"max_devices_per_room"`
	MaxClipsPerMin    int64 `json:"max_clips_per_min"`
	MaxBytesPerDay    int64 `json:"max_bytes_per_day"`
	HistoryTTLSeconds int64 `json:"history_ttl_seconds"`
	RoomsPerIPHour    int64 `json:"-"` // never published (§10.5.1)
}

// profileLimits returns the §10.5.1 defaults.
func profileLimits(profile string) Limits {
	if profile == "public" {
		return Limits{262144, 5242880, 6, 60, 209715200, 600, 5}
	}
	return Limits{v3proto.MaxRawBytes, v3proto.MaxRawBytes, 24, 0, 0, 0, 5}
}

// Guard are the non-profile guardrails kept from v2.1 (§10.2).
type Guard struct {
	MaxRooms        int
	MaxSubsPerRoom  int
	MaxBody         int64
	MaxHistItems    int
	MaxRoomBytes    int64
	MaxGlobalBytes  int64
	MaxInflight     int64
	CatchUpWindow   time.Duration
	SubQueueFrames  int
	SubQueueBytes   int64
	PairTimeout     time.Duration // relay waits this long for the owner's /respond (§10.1: 25 s)
	UnpairedRoomTTL time.Duration // §10.2 S7: 24 h, not configurable
	IdleRoomTTL     time.Duration // §10.2: 90 days
	MailboxTTL      time.Duration // §6.5: 30 days
	PingInterval    time.Duration
	BodyReadTimeout time.Duration
}

func defaultGuard() Guard {
	return Guard{
		MaxRooms:        4096,
		MaxSubsPerRoom:  24,
		MaxBody:         v3proto.MaxBody,
		MaxHistItems:    24,
		MaxRoomBytes:    16 << 20,
		MaxGlobalBytes:  512 << 20,
		MaxInflight:     64 << 20,
		CatchUpWindow:   10 * time.Minute,
		SubQueueFrames:  64,
		SubQueueBytes:   48 << 20,
		PairTimeout:     25 * time.Second,
		UnpairedRoomTTL: 24 * time.Hour,
		IdleRoomTTL:     90 * 24 * time.Hour,
		MailboxTTL:      30 * 24 * time.Hour,
		PingInterval:    20 * time.Second,
		BodyReadTimeout: 60 * time.Second,
	}
}

// Config is the full relay configuration.
type Config struct {
	Listen       string
	AdminListen  string
	BasePath     string
	StateFile    string // "" disables persistence (tests only)
	Profile      string // private | public
	Rooms        string // token | open
	AdminToken   []byte // nil: admin routes not mounted; required in token mode
	TrustedProxy []netip.Prefix
	Limits       Limits
	Guard        Guard
}

const (
	defaultListen    = "127.0.0.1:8768"
	defaultStateFile = "./polaclip-relay-state.json"
)

// parseConfig parses CLI arguments (§10.1, §10.5).
func parseConfig(args []string, stderr io.Writer) (Config, bool, error) {
	fs := flag.NewFlagSet("polaclip-relay", flag.ContinueOnError)
	fs.SetOutput(stderr)
	var c Config
	var adminFile, proxies string
	var maxRooms int
	var version bool
	fs.StringVar(&c.Listen, "listen", defaultListen, "address to listen on (put a TLS reverse proxy in front)")
	fs.StringVar(&c.AdminListen, "admin-listen", "", "optional extra loopback-only listener that serves only /admin/ (e.g. 127.0.0.1:8769)")
	fs.StringVar(&c.BasePath, "base-path", "", "path prefix the relay is mounted under, e.g. /polaclip (§5.1)")
	fs.StringVar(&c.StateFile, "state-file", defaultStateFile, "registry state file (0600, atomic write)")
	fs.StringVar(&c.Profile, "profile", "private", "operating profile: private | public (§10.5)")
	fs.StringVar(&c.Rooms, "rooms", "", "room creation: token | open (default: token for private, open for public)")
	fs.StringVar(&adminFile, "admin-token-file", "", "file with the b64u 32-byte admin token (must be 0600); required for -rooms=token and admin close")
	fs.StringVar(&proxies, "trusted-proxy", "", "comma-separated CIDRs whose X-Forwarded-For is trusted for per-IP quotas")
	fs.IntVar(&maxRooms, "max-rooms", 4096, "maximum number of rooms (oldest unpaired room is evicted when full)")
	fs.BoolVar(&version, "version", false, "print version and exit")

	ov := Limits{-1, -1, -1, -1, -1, -1, -1}
	fs.Int64Var(&ov.MaxTextBytes, "max-text-bytes", -1, "override max_text_bytes (default: profile)")
	fs.Int64Var(&ov.MaxImageBytes, "max-image-bytes", -1, "override max_image_bytes (default: profile)")
	fs.Int64Var(&ov.MaxDevicesPerRoom, "max-devices-per-room", -1, "override max_devices_per_room (default: profile)")
	fs.Int64Var(&ov.MaxDevicesPerRoom, "max-devices", -1, "alias of -max-devices-per-room")
	fs.Int64Var(&ov.MaxClipsPerMin, "max-clips-per-min", -1, "override max_clips_per_min, 0 = unlimited (default: profile)")
	fs.Int64Var(&ov.MaxBytesPerDay, "max-bytes-per-day", -1, "override max_bytes_per_day, 0 = unlimited (default: profile)")
	fs.Int64Var(&ov.HistoryTTLSeconds, "history-ttl-seconds", -1, "override history_ttl_seconds, 0 = no time expiry (default: profile)")
	fs.Int64Var(&ov.HistoryTTLSeconds, "history-ttl", -1, "alias of -history-ttl-seconds")
	fs.Int64Var(&ov.RoomsPerIPHour, "rooms-per-ip-hour", -1, "override rooms_per_ip_hour, 0 = unlimited (default 5)")
	if err := fs.Parse(args); err != nil {
		return c, false, err
	}
	if fs.NArg() > 0 {
		return c, false, fmt.Errorf("unexpected arguments: %v", fs.Args())
	}
	if version {
		return c, true, nil
	}
	switch c.Profile {
	case "private", "public":
	default:
		return c, false, fmt.Errorf("-profile must be private or public")
	}
	if c.Rooms == "" {
		c.Rooms = map[string]string{"private": "token", "public": "open"}[c.Profile]
	}
	if c.Rooms != "token" && c.Rooms != "open" {
		return c, false, fmt.Errorf("-rooms must be token or open")
	}
	c.Limits = profileLimits(c.Profile)
	for _, p := range []struct {
		dst *int64
		v   int64
	}{{&c.Limits.MaxTextBytes, ov.MaxTextBytes}, {&c.Limits.MaxImageBytes, ov.MaxImageBytes},
		{&c.Limits.MaxDevicesPerRoom, ov.MaxDevicesPerRoom}, {&c.Limits.MaxClipsPerMin, ov.MaxClipsPerMin},
		{&c.Limits.MaxBytesPerDay, ov.MaxBytesPerDay}, {&c.Limits.HistoryTTLSeconds, ov.HistoryTTLSeconds},
		{&c.Limits.RoomsPerIPHour, ov.RoomsPerIPHour}} {
		if p.v >= 0 {
			*p.dst = p.v
		} else if p.v < -1 {
			return c, false, fmt.Errorf("limits must be >= 0")
		}
	}
	if adminFile != "" {
		tok, err := loadAdminToken(adminFile)
		if err != nil {
			return c, false, err
		}
		c.AdminToken = tok
	}
	for _, s := range strings.Split(proxies, ",") {
		if s = strings.TrimSpace(s); s == "" {
			continue
		}
		p, err := netip.ParsePrefix(s)
		if err != nil {
			return c, false, fmt.Errorf("-trusted-proxy %q: %v", s, err)
		}
		c.TrustedProxy = append(c.TrustedProxy, p.Masked())
	}
	c.Guard = defaultGuard()
	if maxRooms < 1 {
		return c, false, fmt.Errorf("-max-rooms must be >= 1")
	}
	c.Guard.MaxRooms = maxRooms
	return c, false, c.validate()
}

func (c *Config) validate() error {
	l := c.Limits
	if l.MaxTextBytes < 1 || l.MaxTextBytes > v3proto.MaxRawBytes || l.MaxImageBytes < 1 || l.MaxImageBytes > v3proto.MaxRawBytes {
		return errors.New("max_text_bytes / max_image_bytes must be 1..12574720 (MAX_RAW_BYTES)")
	}
	if l.MaxDevicesPerRoom < 1 {
		return errors.New("max_devices_per_room must be >= 1")
	}
	if c.Rooms == "token" && c.AdminToken == nil {
		return errors.New("-rooms=token (the private default) requires -admin-token-file")
	}
	bp := strings.TrimRight(c.BasePath, "/")
	if bp != "" && (!strings.HasPrefix(bp, "/") || strings.ContainsAny(bp, "?#")) {
		return errors.New("-base-path must start with / and contain no query or fragment")
	}
	c.BasePath = bp
	if c.AdminListen != "" {
		host, _, err := net.SplitHostPort(c.AdminListen)
		ip, perr := netip.ParseAddr(host)
		if err != nil || perr != nil || !ip.IsLoopback() {
			return errors.New("-admin-listen must be a loopback IP:port")
		}
		if c.AdminToken == nil {
			return errors.New("-admin-listen requires -admin-token-file")
		}
	}
	return nil
}

// loadAdminToken reads the b64u 32-byte admin token; the file MUST be 0600.
func loadAdminToken(path string) ([]byte, error) {
	st, err := os.Stat(path)
	if err != nil {
		return nil, fmt.Errorf("-admin-token-file: %v", err)
	}
	if !st.Mode().IsRegular() || st.Mode().Perm()&0o077 != 0 {
		return nil, fmt.Errorf("-admin-token-file %s must be a regular file with mode 0600 (got %#o)", path, st.Mode().Perm())
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	tok, err := v3proto.DecodeB64u(strings.TrimSpace(string(b)), 32)
	if err != nil {
		return nil, fmt.Errorf("-admin-token-file must contain a b64u (unpadded base64url) 32-byte token")
	}
	return tok, nil
}
