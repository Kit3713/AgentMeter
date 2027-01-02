// One user-local relay shares active (computer, preset) subscriptions. It
// accepts only checked Glance selections. Nothing is persisted from the CLI.
package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	maxSubscriptions = 4
	idleTimeout      = 60 * time.Second
	readTimeout      = 38 * time.Second
)

func folder() string {
	base := os.TempDir()
	name := fmt.Sprintf("am-panel-%d", os.Getuid())
	if !filepath.IsAbs(base) || len(filepath.Join(base, name, "v1.sock")) > 98 {
		base = "/tmp"
	}
	return filepath.Join(base, name)
}

// Startup files and project tools often prepend project-local executables to
// PATH. Only use the standard user launcher or a system installation folder.
func findCLI() string {
	var dirs []string
	if home, err := os.UserHomeDir(); err == nil && filepath.IsAbs(home) {
		dirs = append(dirs, filepath.Join(home, ".local/bin"))
	}
	for _, dir := range filepath.SplitList(os.Getenv("PATH")) {
		switch dir {
		case "/opt/homebrew/bin", "/home/linuxbrew/.linuxbrew/bin", "/usr/local/bin", "/usr/bin":
			dirs = append(dirs, dir)
		}
	}
	trusted := func(path string, dir bool) bool {
		info, err := os.Stat(path)
		if err != nil || info.IsDir() != dir || info.Mode().Perm()&0022 != 0 {
			return false
		}
		if !dir && (!info.Mode().IsRegular() || info.Mode().Perm()&0111 == 0) {
			return false
		}
		st, ok := info.Sys().(*syscall.Stat_t)
		return ok && (st.Uid == 0 || st.Uid == uint32(os.Getuid()))
	}
	for _, dir := range dirs {
		p, err := filepath.EvalSymlinks(filepath.Join(dir, "agentmeter"))
		if err == nil && filepath.Base(p) == "agentmeter" && trusted(p, false) && trusted(filepath.Dir(p), true) {
			return p
		}
	}
	return ""
}

func relayEnvironment() []string {
	var env []string
	for _, name := range []string{"PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "TZ", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"} {
		if value, exists := os.LookupEnv(name); exists {
			env = append(env, name+"="+value)
		}
	}
	return env
}

func secure(dir string) bool {
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode().Perm() != 0700 {
		return false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	return ok && st.Uid == uint32(os.Getuid())
}

func request(line string, auto bool) []byte {
	dir := folder()
	if auto && !secure(dir) {
		_ = os.Mkdir(dir, 0700)
	}
	if !secure(dir) {
		return nil
	}
	path := filepath.Join(dir, "v1.sock")
	deadline := time.Now().Add(110 * time.Millisecond)
	var conn net.Conn
	var err error
	for i := 0; i < 8; i++ {
		conn, err = net.DialTimeout("unix", path, 8*time.Millisecond)
		if err == nil {
			break
		}
		if !auto || (!errors.Is(err, syscall.ENOENT) && !errors.Is(err, syscall.ECONNREFUSED)) {
			return nil
		}
		if i == 0 {
			if findCLI() == "" {
				return nil
			}
			exe, e := os.Executable()
			if e != nil {
				return nil
			}
			cmd := exec.Command(exe, "_relay")
			cmd.Env = relayEnvironment()
			cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
			cmd.Dir = "/"
			if cmd.Start() != nil {
				return nil
			}
			_ = cmd.Process.Release()
		}
		time.Sleep(5 * time.Millisecond)
	}
	if conn == nil {
		return nil
	}
	defer conn.Close()
	if conn.SetDeadline(deadline) != nil {
		return nil
	}
	if _, err = io.WriteString(conn, line+"\n"); err != nil {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(conn, maxReading+1))
	if err != nil || len(data) > maxReading {
		return nil
	}
	return data
}

type source struct {
	lastUse  time.Time // owned by the relay loop
	started  time.Time
	cancel   context.CancelFunc
	first    chan struct{}
	done     chan struct{}
	mu       sync.Mutex
	raw      []byte
	received time.Time
	ended    bool
}

func (s *source) publish(data []byte, finished bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.received.IsZero() {
		close(s.first)
	}
	clear(s.raw)
	s.raw = append(s.raw[:0], data...)
	s.received = time.Now()
	s.ended = finished
}

func (s *source) follow(ctx context.Context, cli string, key selection) {
	defer close(s.done)
	defer s.publish(nil, true)
	args := []string{"glance", "--preset", key.Preset, "--json", "--watch", "--interval", "15"}
	switch key.Target {
	case "@local":
	case "@fleet":
		args = append(args, "--fleet")
	default:
		args = append(args, "--machine", key.Target)
	}
	cmd := exec.CommandContext(ctx, cli, args...)
	pipe, err := cmd.StdoutPipe()
	if err != nil {
		return
	}
	if cmd.Start() != nil {
		pipe.Close()
		return
	}
	defer cmd.Wait()
	defer s.cancel()
	reader := bufio.NewReaderSize(pipe, maxReading+1)
	for {
		line, err := reader.ReadSlice('\n')
		if err != nil {
			return
		}
		s.publish(key.project(line[:len(line)-1], time.Now().Unix()), false)
	}
}

func start(cli string, key selection) *source {
	ctx, cancel := context.WithCancel(context.Background())
	now := time.Now()
	s := &source{cancel: cancel, lastUse: now, started: now, first: make(chan struct{}), done: make(chan struct{})}
	go s.follow(ctx, cli, key)
	return s
}

func (s *source) snapshot() []byte {
	select {
	case <-s.first:
	case <-time.After(45 * time.Millisecond):
		return []byte("loading")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if time.Since(s.received) > readTimeout || time.Now().Unix() < s.received.Unix() {
		return nil
	}
	return append([]byte(nil), s.raw...)
}

type subscriptions map[selection]*source

func (all subscriptions) trim(now time.Time) {
	for key, s := range all {
		s.mu.Lock()
		quiet := now.Sub(s.lastUse) > idleTimeout
		lost := now.Sub(s.received) > readTimeout
		if s.received.IsZero() {
			lost = now.Sub(s.started) > 8*time.Second
		}
		retry := s.ended && now.Sub(s.received) > 15*time.Second
		s.mu.Unlock()
		if quiet || retry || lost {
			s.cancel()
			if s.done != nil {
				select {
				case <-s.done:
				case <-time.After(100 * time.Millisecond):
				}
			}
			delete(all, key)
		}
	}
}

func (all subscriptions) serveOne(c net.Conn, cli string) bool {
	defer c.Close()
	if c.SetDeadline(time.Now().Add(90*time.Millisecond)) != nil {
		return true
	}
	line, err := bufio.NewReaderSize(c, 64).ReadSlice('\n')
	if err != nil {
		return true
	}
	arg := string(line[:len(line)-1])
	if arg == "stop" {
		return false
	}
	host, preset, _ := strings.Cut(arg, " ")
	key := selection{host, preset}
	if !key.valid() {
		return true
	}
	if all[key] == nil && len(all) < maxSubscriptions {
		all[key] = start(cli, key)
	}
	if s := all[key]; s != nil {
		s.lastUse = time.Now()
		_, _ = c.Write(s.snapshot())
	}
	return true
}

func serve() {
	syscall.Umask(0077)
	dir := folder()
	if !secure(dir) {
		return
	}
	cli := findCLI()
	if cli == "" {
		return
	}
	lock, err := os.Open(dir)
	if err != nil {
		return
	}
	defer lock.Close()
	if syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		return
	}
	path := filepath.Join(dir, "v1.sock")
	if info, e := os.Lstat(path); e == nil && info.Mode()&os.ModeSocket != 0 {
		_ = os.Remove(path)
	}
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return
	}
	defer ln.Close()
	all := subscriptions{}
	defer func() {
		for _, s := range all {
			s.cancel()
		}
		deadline := time.After(time.Second)
		for _, s := range all {
			select {
			case <-s.done:
			case <-deadline:
				return
			}
		}
	}()
	last := time.Now()
	for {
		now := time.Now()
		all.trim(now)
		if len(all) == 0 && now.Sub(last) > 3*time.Second {
			return
		}
		if ln.SetDeadline(now.Add(time.Second)) != nil {
			return
		}
		conn, e := ln.AcceptUnix()
		if e != nil {
			if errors.Is(e, os.ErrDeadlineExceeded) {
				continue
			}
			return
		}
		last = time.Now()
		if !all.serveOne(conn, cli) {
			return
		}
	}
}
