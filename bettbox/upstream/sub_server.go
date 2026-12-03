// SPDX-License-Identifier: GPL-3.0
// Z_bett OpenWrt extension: lightweight HTTP/HTTPS subscription distributor
// (/sub?token=... and /sub/<token>) with Subscription-Userinfo headers.
package bettbox

import (
	"context"
	"crypto/subtle"
	"crypto/tls"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const subRefreshCooldown = 15 * time.Second

type subMeta struct {
	Token         string `json:"token"`
	Userinfo      string `json:"userinfo"`
	IntervalHours int    `json:"interval_hours"`
	Filename      string `json:"filename"`
}

type subServer struct {
	dir        string
	refreshCmd string

	mu          sync.Mutex
	lastRefresh map[string]time.Time
}

func validSubProfileID(id string) bool {
	if len(id) == 0 || len(id) > 64 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		isAlphaNum := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if !isAlphaNum && c != '_' && c != '-' {
			return false
		}
	}
	return true
}

func (s *subServer) targetDir(profile string) string {
	if profile == "" {
		return s.dir
	}
	return filepath.Join(s.dir, "profiles", profile)
}

func (s *subServer) readMeta(profile string) (subMeta, error) {
	var meta subMeta
	data, err := os.ReadFile(filepath.Join(s.targetDir(profile), "meta.json"))
	if err != nil {
		return meta, err
	}
	if err := json.Unmarshal(data, &meta); err != nil {
		return meta, err
	}
	return meta, nil
}

func (s *subServer) refreshLocked(ctx context.Context, profile string) error {
	if s.refreshCmd == "" {
		return errors.New("refresh command not configured")
	}
	runCtx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	var cmd *exec.Cmd
	if profile == "" {
		cmd = exec.CommandContext(runCtx, "/bin/sh", "-c", s.refreshCmd)
	} else {
		cmd = exec.CommandContext(runCtx, "/bin/sh", "-c", s.refreshCmd+` "$1"`, "sub-refresh", profile)
	}
	out, err := cmd.CombinedOutput()
	if err != nil {
		msg := strings.TrimSpace(string(out))
		if msg != "" {
			return fmt.Errorf("%w: %s", err, msg)
		}
		return err
	}
	return nil
}

func (s *subServer) ensureClientYAML(ctx context.Context, profile string, forceRefresh bool) (string, subMeta, error) {
	yamlPath := filepath.Join(s.targetDir(profile), "client.yaml")

	if !forceRefresh {
		if info, err := os.Stat(yamlPath); err == nil && info.Mode().IsRegular() {
			meta, merr := s.readMeta(profile)
			if merr == nil {
				return yamlPath, meta, nil
			}
		}
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.lastRefresh == nil {
		s.lastRefresh = make(map[string]time.Time)
	}

	if !forceRefresh {
		if info, err := os.Stat(yamlPath); err == nil && info.Mode().IsRegular() {
			meta, merr := s.readMeta(profile)
			if merr == nil {
				return yamlPath, meta, nil
			}
		}
	} else {
		last := s.lastRefresh[profile]
		if !last.IsZero() && time.Since(last) < subRefreshCooldown {
			meta, merr := s.readMeta(profile)
			if merr == nil {
				if info, serr := os.Stat(yamlPath); serr == nil && info.Mode().IsRegular() {
					return yamlPath, meta, nil
				}
			}
		}
	}

	if err := s.refreshLocked(ctx, profile); err != nil {
		var exitErr *exec.ExitError
		if forceRefresh && !(errors.As(err, &exitErr) && exitErr.ExitCode() == 4) {
			// Fall back to existing snapshot on explicit refresh failure if present.
			if info, serr := os.Stat(yamlPath); serr == nil && info.Mode().IsRegular() {
				if meta, merr := s.readMeta(profile); merr == nil {
					s.lastRefresh[profile] = time.Now()
					return yamlPath, meta, nil
				}
			}
		}
		return "", subMeta{}, err
	}
	s.lastRefresh[profile] = time.Now()
	meta, err := s.readMeta(profile)
	if err != nil {
		return "", subMeta{}, err
	}
	return yamlPath, meta, nil
}

func extractSubRequest(r *http.Request) (token string, profile string, ok bool) {
	path := r.URL.Path
	if path == "/sub" {
		return strings.TrimSpace(r.URL.Query().Get("token")), strings.TrimSpace(r.URL.Query().Get("profile")), true
	}
	if strings.HasPrefix(path, "/sub/") {
		rest := path[len("/sub/"):]
		parts := strings.Split(rest, "/")
		switch len(parts) {
		case 1:
			seg := strings.TrimSpace(parts[0])
			if seg == "" {
				return "", "", false
			}
			return seg, strings.TrimSpace(r.URL.Query().Get("profile")), true
		case 2:
			t := strings.TrimSpace(parts[0])
			p := strings.TrimSpace(parts[1])
			if t == "" || p == "" {
				return "", "", false
			}
			return t, p, true
		default:
			return "", "", false
		}
	}
	return "", "", false
}

func safeDownloadName(raw string) string {
	name := strings.TrimSpace(raw)
	name = strings.Map(func(r rune) rune {
		if r < 0x20 || r == '/' || r == '\\' || r == '"' || r == ';' {
			return -1
		}
		return r
	}, name)
	if name == "" {
		name = "Bettbox"
	}
	if !strings.HasSuffix(strings.ToLower(name), ".yaml") && !strings.HasSuffix(strings.ToLower(name), ".yml") {
		name += ".yaml"
	}
	return name
}

func (s *subServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
		return
	}

	reqToken, reqProfile, ok := extractSubRequest(r)
	if !ok {
		http.NotFound(w, r)
		return
	}

	meta, err := s.readMeta("")
	if err != nil || meta.Token == "" || reqToken == "" ||
		subtle.ConstantTimeCompare([]byte(reqToken), []byte(meta.Token)) != 1 {
		http.Error(w, "Forbidden", http.StatusForbidden)
		return
	}

	if reqProfile != "" && !validSubProfileID(reqProfile) {
		http.Error(w, "Bad Request", http.StatusBadRequest)
		return
	}

	forceRefresh := r.URL.Query().Get("refresh") == "1"
	yamlPath, freshMeta, err := s.ensureClientYAML(r.Context(), reqProfile, forceRefresh)
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) && exitErr.ExitCode() == 4 {
			http.NotFound(w, r)
			return
		}
		http.Error(w, "Subscription Unavailable", http.StatusServiceUnavailable)
		return
	}
	if freshMeta.Token != "" {
		meta = freshMeta
	}

	f, err := os.Open(yamlPath)
	if err != nil {
		http.Error(w, "Subscription Not Found", http.StatusServiceUnavailable)
		return
	}
	defer f.Close()

	stat, err := f.Stat()
	if err != nil || !stat.Mode().IsRegular() {
		http.Error(w, "Subscription Not Found", http.StatusServiceUnavailable)
		return
	}

	dlName := safeDownloadName(meta.Filename)
	w.Header().Set("Content-Type", "text/yaml; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition",
		fmt.Sprintf(`attachment; filename="Bettbox.yaml"; filename*=UTF-8''%s`, url.PathEscape(dlName)))
	if meta.Userinfo != "" {
		w.Header().Set("Subscription-Userinfo", meta.Userinfo)
	}
	if meta.IntervalHours > 0 {
		w.Header().Set("Profile-Update-Interval", strconv.Itoa(meta.IntervalHours))
	}
	w.Header().Set("Content-Length", strconv.FormatInt(stat.Size(), 10))
	w.WriteHeader(http.StatusOK)

	if r.Method == http.MethodHead {
		return
	}
	_, _ = io.Copy(w, f)
}

// SubServeCLI starts the lightweight HTTP/HTTPS subscription server used by procd.
func SubServeCLI(args []string) int {
	fs := flag.NewFlagSet("bettbox-sub-serve", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	var dir, listenAddr, certFile, keyFile, refreshCmd string
	fs.StringVar(&dir, "dir", "/var/run/bettbox-sub", "directory containing client.yaml and meta.json")
	fs.StringVar(&listenAddr, "listen", "0.0.0.0:8790", "listen host:port")
	fs.StringVar(&certFile, "cert", "", "optional TLS certificate PEM path")
	fs.StringVar(&keyFile, "key", "", "optional TLS private key PEM path")
	fs.StringVar(&refreshCmd, "refresh-cmd", "", "optional shell command to regenerate client.yaml")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	if (certFile != "") != (keyFile != "") {
		fmt.Fprintln(os.Stderr, "--cert and --key must be provided together")
		return 2
	}

	ln, err := net.Listen("tcp", listenAddr)
	if err != nil {
		fmt.Fprintf(os.Stderr, "listen %s failed: %v\n", listenAddr, err)
		return 1
	}

	handler := &subServer{
		dir:         dir,
		refreshCmd:  strings.TrimSpace(refreshCmd),
		lastRefresh: make(map[string]time.Time),
	}

	srv := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      90 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	if certFile != "" && keyFile != "" {
		srv.TLSConfig = &tls.Config{
			MinVersion: tls.VersionTLS12,
		}
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	errCh := make(chan error, 1)
	go func() {
		var serveErr error
		if certFile != "" && keyFile != "" {
			serveErr = srv.ServeTLS(ln, certFile, keyFile)
		} else {
			serveErr = srv.Serve(ln)
		}
		if serveErr != nil && !errors.Is(serveErr, http.ErrServerClosed) {
			errCh <- serveErr
			return
		}
		errCh <- nil
	}()

	select {
	case <-ctx.Done():
		shutCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutCtx)
		<-errCh
		return 0
	case serveErr := <-errCh:
		if serveErr != nil {
			fmt.Fprintf(os.Stderr, "serve failed: %v\n", serveErr)
			return 1
		}
		return 0
	}
}
