package helper

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

const appServerExecutable = "/Users/someone/.codex/packages/app-server-daemon/releases/0.177.3-aarch64-apple-darwin/bin/codex"

func writeAppServerPID(t *testing.T, startSeconds int64) string {
	t.Helper()
	home := t.TempDir()
	directory := filepath.Join(home, "app-server-daemon")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	// Shape of the file Codex 0.177 writes, trimmed to the fields that matter.
	record := `{"pid":12853,"processStartTime":"Fri Dec 11 21:31:59 2026","processIdentity":{"bootId":"B","uniqueId":904895,"startSeconds":` +
		strconv.FormatInt(startSeconds, 10) + `,"startMicroseconds":395058}}`
	if err := os.WriteFile(filepath.Join(directory, "daemon.pid"), []byte(record), 0o600); err != nil {
		t.Fatal(err)
	}
	return home
}

func TestDetectCodexAppServerConfirmsTheRecordedProcess(t *testing.T) {
	started := time.Date(2026, time.December, 11, 21, 31, 59, 0, time.UTC)
	home := writeAppServerPID(t, started.Unix())
	for _, fixture := range []struct {
		name    string
		process codexProcessInfo
		err     error
		running bool
	}{
		{name: "running", process: codexProcessInfo{Command: appServerExecutable, StartedAt: started}, running: true},
		{name: "pid reused", process: codexProcessInfo{Command: appServerExecutable, StartedAt: started.Add(time.Hour)}},
		{name: "other program", process: codexProcessInfo{Command: "/usr/bin/vim", StartedAt: started}},
		{name: "stopped", err: errors.New("no such process")},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			server, running := detectCodexAppServer(context.Background(), home, func(_ context.Context, pid int) (codexProcessInfo, error) {
				if pid != 12853 {
					t.Fatalf("inspected pid %d", pid)
				}
				return fixture.process, fixture.err
			})
			if running != fixture.running {
				t.Fatalf("running=%t, expected %t", running, fixture.running)
			}
			if running && (!server.StartedAt.Equal(started) || server.Version != "0.177.3") {
				t.Fatalf("unexpected app server %+v", server)
			}
		})
	}
	if _, running := detectCodexAppServer(context.Background(), t.TempDir(), nil); running {
		t.Fatal("a Codex home without a pid file reported a running app server")
	}
}

func TestNewerCodexVersionPrefersTheNewestValidVersion(t *testing.T) {
	for _, fixture := range [][3]string{
		{"0.176.2", "0.177.3", "0.177.3"},
		{"0.177.3", "0.177.1", "0.177.3"},
		{"0.177.3", "", "0.177.3"},
		{"unknown", "0.177.3", "0.177.3"},
		{"unknown", "", "unknown"},
		{"1.0.0", "0.999.9", "1.0.0"},
	} {
		if got := newerCodexVersion(fixture[0], fixture[1]); got != fixture[2] {
			t.Fatalf("newerCodexVersion(%q, %q)=%q, expected %q", fixture[0], fixture[1], got, fixture[2])
		}
	}
}

func TestNewCodexCommandCannotAcknowledgeWhileOlderAppServerRuns(t *testing.T) {
	called := false
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		called = true
		writer.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	updatedAt := time.Date(2026, time.December, 12, 22, 6, 56, 0, time.UTC)
	commandStarted := updatedAt.Add(4 * time.Minute)
	daemon := &Daemon{
		remote: &RemoteClient{BaseURL: server.URL, DeviceToken: "device-token", HTTP: server.Client()},
		status: LocalStatus{RestartRequired: true, CatalogUpdated: &updatedAt},
		appServer: func(context.Context) (codexAppServer, bool) {
			return codexAppServer{StartedAt: updatedAt.Add(-24 * time.Hour)}, true
		},
	}
	if err := daemon.acknowledgeCatalogRestart(context.Background(), &commandStarted); err != nil {
		t.Fatal(err)
	}
	if called || !daemon.currentStatus().RestartRequired {
		t.Fatal("a new codex command cleared the reminder while the app server still had the old catalog")
	}

	daemon.appServer = func(context.Context) (codexAppServer, bool) {
		return codexAppServer{StartedAt: updatedAt.Add(time.Minute)}, true
	}
	if err := daemon.acknowledgeCatalogRestart(context.Background(), &commandStarted); err != nil {
		t.Fatal(err)
	}
	if !called || daemon.currentStatus().RestartRequired {
		t.Fatal("the reminder stayed after the app server restarted with the new catalog")
	}
}

func TestAppServerRestartClearsTheCatalogReminder(t *testing.T) {
	acknowledged := false
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/api/v1/catalog/restart-ack" {
			t.Fatalf("unexpected path %s", request.URL.Path)
		}
		acknowledged = true
		writer.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	updatedAt := time.Date(2026, time.December, 12, 22, 6, 56, 0, time.UTC)
	appServerStarted := updatedAt.Add(-24 * time.Hour)
	restarts := 0
	daemon := &Daemon{
		remote: &RemoteClient{BaseURL: server.URL, DeviceToken: "device-token", HTTP: server.Client()},
		status: LocalStatus{RestartRequired: true, CatalogUpdated: &updatedAt},
		appServer: func(context.Context) (codexAppServer, bool) {
			return codexAppServer{StartedAt: appServerStarted}, true
		},
		restartAppServer: func(context.Context) error {
			restarts++
			appServerStarted = updatedAt.Add(8 * time.Minute)
			return nil
		},
	}
	response := httptest.NewRecorder()
	daemon.controlCodexAppServerRestart(response, httptest.NewRequest(http.MethodPost, "/control/codex/app-server/restart", nil))
	if response.Code != http.StatusOK || restarts != 1 {
		t.Fatalf("restart response=%d restarts=%d body=%s", response.Code, restarts, response.Body.String())
	}
	status := daemon.currentStatus()
	if !acknowledged || status.RestartRequired || !status.CodexAppServer {
		t.Fatalf("acknowledged=%t status=%+v", acknowledged, status)
	}

	daemon.restartAppServer = func(context.Context) error { return errors.New("codex app-server daemon restart failed: socket busy") }
	response = httptest.NewRecorder()
	daemon.controlCodexAppServerRestart(response, httptest.NewRequest(http.MethodPost, "/control/codex/app-server/restart", nil))
	if response.Code != http.StatusBadGateway || !strings.Contains(response.Body.String(), "socket busy") {
		t.Fatalf("failed restart response=%d body=%s", response.Code, response.Body.String())
	}
}

func TestLastOutputLineSkipsShellNoise(t *testing.T) {
	output := []byte("Welcome to zsh\n\nError: daemon is not installed\n\n")
	if got := lastOutputLine(output, errors.New("exit status 1")); got != "Error: daemon is not installed" {
		t.Fatalf("lastOutputLine=%q", got)
	}
	if got := lastOutputLine(nil, errors.New("exit status 1")); got != "exit status 1" {
		t.Fatalf("lastOutputLine fallback=%q", got)
	}
}

func TestStatusTickNoticesAnAppServerRestartedElsewhere(t *testing.T) {
	acknowledgements := 0
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		acknowledgements++
		writer.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	updatedAt := time.Date(2026, time.December, 12, 22, 6, 56, 0, time.UTC)
	appServerStarted := updatedAt.Add(-time.Hour)
	daemon := &Daemon{
		remote: &RemoteClient{BaseURL: server.URL, DeviceToken: "device-token", HTTP: server.Client()},
		status: LocalStatus{RestartRequired: true, CodexAppServer: true, CatalogUpdated: &updatedAt},
		appServer: func(context.Context) (codexAppServer, bool) {
			return codexAppServer{StartedAt: appServerStarted}, true
		},
	}
	daemon.acknowledgeRestartedAppServer(context.Background())
	if acknowledgements != 0 || !daemon.currentStatus().RestartRequired {
		t.Fatal("the reminder cleared while the app server still had the old catalog")
	}
	appServerStarted = updatedAt.Add(8 * time.Minute)
	daemon.acknowledgeRestartedAppServer(context.Background())
	if acknowledgements != 1 || daemon.currentStatus().RestartRequired {
		t.Fatal("the reminder stayed after the app server was restarted in a terminal")
	}
}
