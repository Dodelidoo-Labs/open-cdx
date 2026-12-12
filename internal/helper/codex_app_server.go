package helper

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/Dodelidoo-Labs/open-cdx/internal/usagehistory"
)

// codexAppServer is Codex's long-running app-server daemon. Codex TUIs attach
// to it, and it reads model_catalog_json only when the daemon starts, so
// restarting the codex command alone keeps the old model list. Codex installs
// and updates the daemon on its own, separately from the codex on PATH.
type codexAppServer struct {
	StartedAt time.Time
	// Version is empty when the daemon's release could not be identified.
	Version string
}

// restartCodexAppServer runs `codex app-server daemon restart` through the
// user's interactive login shell. The new daemon keeps the environment of
// whoever started it, and the helper only has the bare one macOS gives apps;
// without the shell's PATH and exports, Codex could not start MCP servers such
// as npx or uv. The codex path is passed as an argument, never interpolated.
func restartCodexAppServer(ctx context.Context) error {
	executable := codexExecutable()
	if executable == "" {
		return errors.New("codex was not found; run codex app-server daemon restart in a terminal")
	}
	shell := os.Getenv("SHELL")
	if !filepath.IsAbs(shell) {
		shell = "/bin/zsh"
	}
	restartContext, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	command := exec.CommandContext(restartContext, shell, "-i", "-l", "-c", `exec "$1" app-server daemon restart`, "opencdx-restart", executable)
	output, err := command.CombinedOutput()
	if err == nil {
		return nil
	}
	if restartContext.Err() != nil {
		return errors.New("codex app-server daemon restart timed out")
	}
	return errors.New("codex app-server daemon restart failed: " + lastOutputLine(output, err))
}

// lastOutputLine keeps the reason short; shell startup files may print noise
// before Codex reports the actual error.
func lastOutputLine(output []byte, fallback error) string {
	lines := strings.Split(strings.TrimSpace(string(output)), "\n")
	for index := len(lines) - 1; index >= 0; index-- {
		if line := strings.TrimSpace(lines[index]); line != "" {
			if len(line) > 300 {
				line = line[:300]
			}
			return line
		}
	}
	return fallback.Error()
}

func detectDefaultCodexAppServer(ctx context.Context) (codexAppServer, bool) {
	home, err := usagehistory.DefaultCodexHome()
	if err != nil {
		return codexAppServer{}, false
	}
	return detectCodexAppServer(ctx, home, inspectCodexProcess)
}

// detectCodexAppServer reads the daemon's pid file and confirms that the
// process is still the one recorded there. A stale file (daemon stopped, or
// its pid reused) does not count as a running daemon.
func detectCodexAppServer(ctx context.Context, codexHome string, inspect func(context.Context, int) (codexProcessInfo, error)) (codexAppServer, bool) {
	raw, err := os.ReadFile(filepath.Join(codexHome, "app-server-daemon", "daemon.pid"))
	if err != nil {
		return codexAppServer{}, false
	}
	var record struct {
		PID             int `json:"pid"`
		ProcessIdentity struct {
			StartSeconds int64 `json:"startSeconds"`
		} `json:"processIdentity"`
	}
	if err = json.Unmarshal(raw, &record); err != nil || record.PID <= 0 || record.ProcessIdentity.StartSeconds <= 0 {
		return codexAppServer{}, false
	}
	inspectContext, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	process, err := inspect(inspectContext, record.PID)
	if err != nil || !process.isCodex() {
		return codexAppServer{}, false
	}
	recorded := time.Unix(record.ProcessIdentity.StartSeconds, 0)
	// ps reports whole seconds; allow for rounding on either side.
	if difference := process.StartedAt.Sub(recorded); difference < -2*time.Second || difference > 2*time.Second {
		return codexAppServer{}, false
	}
	return codexAppServer{StartedAt: recorded, Version: codexAppServerVersion(process.Command)}, true
}

// codexAppServerVersion reads the version from the managed release path,
// .../app-server-daemon/releases/<version>-<target>/bin/codex.
func codexAppServerVersion(executable string) string {
	release := filepath.Base(filepath.Dir(filepath.Dir(strings.TrimSpace(executable))))
	if version := normalizeCodexVersion(release); version != "unknown" {
		return version
	}
	return ""
}

// newerCodexVersion returns the higher of two x.y.z versions, or whichever one
// is valid. The router discovers models for this version, so it must match the
// newest Codex that reads the catalog.
func newerCodexVersion(left, right string) string {
	leftParts, leftOK := codexVersionParts(left)
	rightParts, rightOK := codexVersionParts(right)
	switch {
	case !leftOK && !rightOK:
		return left
	case !leftOK:
		return right
	case !rightOK:
		return left
	}
	for index := range leftParts {
		if rightParts[index] != leftParts[index] {
			if rightParts[index] > leftParts[index] {
				return right
			}
			return left
		}
	}
	return left
}

func codexVersionParts(value string) ([3]uint64, bool) {
	var parts [3]uint64
	fields := strings.Split(value, ".")
	if len(fields) != len(parts) {
		return parts, false
	}
	for index, field := range fields {
		number, err := strconv.ParseUint(field, 10, 64)
		if err != nil {
			return parts, false
		}
		parts[index] = number
	}
	return parts, true
}
