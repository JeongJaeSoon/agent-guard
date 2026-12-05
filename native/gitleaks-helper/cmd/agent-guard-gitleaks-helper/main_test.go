package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/zricethezav/gitleaks/v8/version"

	"github.com/JeongJaeSoon/agent-guard/native/gitleaks-helper/internal/local"
	"github.com/JeongJaeSoon/agent-guard/native/gitleaks-helper/internal/wire"
)

// The client checks version and engine before it connects, so these
// branches only run for a client of another build; they must refuse.
func TestScanRefusesMismatches(t *testing.T) {
	s := &server{configSHA: "config", engine: "engine"}
	good := wire.Request{GitleaksVersion: version.Version, Engine: "engine", ConfigSHA256: "config", LogLevel: "error", ExitCode: 1}
	cases := map[string]func(*wire.Request){
		"version":       func(r *wire.Request) { r.GitleaksVersion = "0.0.0" },
		"engine":        func(r *wire.Request) { r.Engine = "other" },
		"config":        func(r *wire.Request) { r.ConfigSHA256 = "other" },
		"report-format": func(r *wire.Request) { r.ReportFormat = "sarif" },
		"payload":       func(r *wire.Request) { r.PayloadLen = 5 },
		"log-level":     func(r *wire.Request) { r.LogLevel = "debug" },
	}
	for reason, change := range cases {
		req := good
		change(&req)
		resp, stdout, stderr, report := s.scan(req, nil)
		if resp.Status != wire.StatusFallback || resp.Reason != reason || stdout != nil || stderr != nil || report != nil {
			t.Errorf("%s: got %+v", reason, resp)
		}
	}
}

// The inline allow comment is honored unless the request carries
// --ignore-gitleaks-allow, as the real gitleaks does.
func TestScanIgnoreAllow(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rules.toml")
	rule := "[[rules]]\nid = \"t\"\nregex = '''agtest_[a-z0-9]{20}'''\n"
	if err := os.WriteFile(path, []byte(rule), 0o600); err != nil {
		t.Fatal(err)
	}
	sum, err := local.FileSHA256(path)
	if err != nil {
		t.Fatal(err)
	}
	s := &server{configSHA: sum, engine: "engine"}
	if err := s.loadConfig(path); err != nil {
		t.Fatal(err)
	}
	value := "agtest_" + strings.Repeat("a1", 10)
	for _, c := range []struct {
		line   string
		ignore bool
		exit   int
	}{
		{"x = " + value, false, 1},
		{"x = " + value + " // gitleaks" + ":allow", false, 0},
		{"x = " + value + " // gitleaks" + ":allow", true, 1},
		{"x = " + value, true, 1},
	} {
		payload := []byte(c.line + "\n")
		req := wire.Request{GitleaksVersion: version.Version, Engine: "engine", ConfigSHA256: sum,
			ConfigPath: path, LogLevel: "error", ExitCode: 1, PayloadLen: int64(len(payload)), IgnoreAllow: c.ignore}
		resp, _, _, _ := s.scan(req, payload)
		if resp.Status != wire.StatusOK || resp.ExitCode != c.exit {
			t.Errorf("%q ignore=%v: got %+v", c.line, c.ignore, resp)
		}
	}
}
