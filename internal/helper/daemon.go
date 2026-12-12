package helper

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/Dodelidoo-Labs/open-cdx/internal/claudecode"
	"github.com/Dodelidoo-Labs/open-cdx/internal/providers/openai"
)

type LocalStatus struct {
	State              string             `json:"state"`
	Connected          bool               `json:"connected"`
	EnrollmentRequired bool               `json:"enrollment_required"`
	ActiveRequests     int                `json:"active_requests"`
	RouterURL          string             `json:"router_url"`
	DeviceName         string             `json:"device_name"`
	Accounts           []AccountAllowance `json:"accounts,omitempty"`
	Provider           string             `json:"provider,omitempty"`
	Model              string             `json:"model,omitempty"`
	Account            string             `json:"account,omitempty"`
	QuotaRemaining     float64            `json:"quota_remaining,omitempty"`
	QuotaResetAt       *time.Time         `json:"quota_reset_at,omitempty"`
	CatalogSynced      bool               `json:"catalog_synced"`
	CatalogUpdated     *time.Time         `json:"catalog_updated_at,omitempty"`
	// CatalogError is the latest failed catalog sync. It survives status
	// polls and clears on the next successful or unchanged sync.
	CatalogError    string             `json:"catalog_error,omitempty"`
	CatalogErrorAt  *time.Time         `json:"catalog_error_at,omitempty"`
	RestartRequired bool               `json:"codex_restart_required,omitempty"`
	CodexAppServer  bool               `json:"codex_app_server,omitempty"` // it, not the codex command, must restart to load a new catalog
	LastRequestAt   *time.Time         `json:"last_request_at,omitempty"`
	LastError       string             `json:"last_error,omitempty"`
	ClaudeAccounts  []AccountAllowance `json:"claude_accounts,omitempty"`
	ClaudeCode      ClaudeCodeStatus   `json:"claude_code"`
}

type AccountAllowance struct {
	ID             string               `json:"id"`
	Provider       string               `json:"provider,omitempty"`
	ResetTickets   []openai.ResetTicket `json:"reset_tickets,omitempty"`
	Credits        *openai.Credits      `json:"credits,omitempty"`
	MaskedEmail    string               `json:"masked_email"`
	Plan           string               `json:"plan,omitempty"`
	Status         string               `json:"status"`
	Paused         bool                 `json:"paused"`
	Primary        bool                 `json:"primary,omitempty"`
	QuotaRemaining float64              `json:"quota_remaining"`
	QuotaResetAt   *time.Time           `json:"quota_reset_at,omitempty"`
	QuotaWindows   []AllowanceWindow    `json:"quota_windows,omitempty"`
	ResetCredits   int                  `json:"reset_credits,omitempty"`
	ObservedAt     *time.Time           `json:"observed_at,omitempty"`
}

type AllowanceWindow struct {
	Label             string     `json:"label"`
	Remaining         float64    `json:"remaining"`
	DurationMinutes   int64      `json:"duration_minutes,omitempty"`
	ResetAt           *time.Time `json:"reset_at,omitempty"`
	PaceStatus        string     `json:"pace_status,omitempty"`
	PaceMarkerPercent float64    `json:"pace_marker_percent"`
	PaceBufferPercent float64    `json:"pace_buffer_percent,omitempty"`
}

type Daemon struct {
	configPath     string
	catalogPath    string
	config         Config
	secrets        SecretStore
	localSecret    string
	deviceToken    string
	remote         *RemoteClient
	statusMu       sync.RWMutex
	status         LocalStatus
	remoteStatusMu sync.Mutex
	catalogMu      sync.Mutex
	processInfo    func(context.Context, int) (codexProcessInfo, error)
	claude         *claudeCollector
	claudeUsage    func(context.Context) ([]byte, error)
	claudeAuth     func(context.Context) ([]byte, error)
	usageChecking  atomic.Bool
	shutdownOnce   sync.Once
	shutdown       chan struct{}
	server         *http.Server

	// appServer finds Codex's app-server daemon; restartAppServer restarts it.
	// Both are nil in tests that do not exercise the daemon.
	appServer           func(context.Context) (codexAppServer, bool)
	restartAppServer    func(context.Context) error
	appServerRestarting atomic.Bool
}

func NewDaemon(configPath string, config Config, secrets SecretStore) (*Daemon, error) {
	localSecret, err := secrets.Get("local-token-secret")
	if err != nil {
		return nil, errors.New("local token secret is missing; run enroll again")
	}
	deviceToken, err := secrets.Get("device-token")
	if err != nil {
		return nil, errors.New("device credential is missing; complete enrollment first")
	}
	remote, err := NewRemoteClient(config, deviceToken)
	if err != nil {
		return nil, err
	}
	return &Daemon{
		configPath: configPath, catalogPath: config.CatalogPath, config: config, secrets: secrets, localSecret: localSecret,
		deviceToken: deviceToken, remote: remote, shutdown: make(chan struct{}), claude: newClaudeCollector(filepath.Join(filepath.Dir(configPath), "claude-accounts.json")),
		appServer: detectDefaultCodexAppServer, restartAppServer: restartCodexAppServer,
		processInfo: inspectCodexProcess,
		claudeUsage: func(ctx context.Context) ([]byte, error) { return runClaudeUsage(ctx, filepath.Dir(configPath)) },
		claudeAuth:  func(ctx context.Context) ([]byte, error) { return runClaudeAuthStatus(ctx, filepath.Dir(configPath)) },
		status:      LocalStatus{State: "connecting", RouterURL: config.RouterURL, DeviceName: config.DeviceName, CatalogSynced: CatalogExists(config), CatalogUpdated: config.CatalogUpdatedAt},
	}, nil
}

func (daemon *Daemon) Run(ctx context.Context) error {
	listener, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", daemon.config.ListenPort))
	if err != nil {
		return fmt.Errorf("start loopback helper: %w", err)
	}
	mux := http.NewServeMux()
	mux.Handle("GET /v1/models", daemon.localAuth(http.HandlerFunc(daemon.models)))
	proxy := daemon.trackInferenceActivity(daemon.responsesProxy())
	mux.Handle("POST /v1/responses", daemon.localAuth(proxy))
	mux.Handle("POST /v1/responses/compact", daemon.localAuth(proxy))
	mux.Handle("POST "+claudecode.OTLPLogsPath, daemon.scopedAuth(ClaudeOTLPScope, http.HandlerFunc(daemon.claudeOTLPLogs)))
	mux.Handle("POST /claude/statusline", daemon.localAuth(http.HandlerFunc(daemon.claudeStatusLine)))
	mux.HandleFunc("GET /healthz", func(writer http.ResponseWriter, _ *http.Request) {
		writeHelperJSON(writer, http.StatusOK, map[string]any{
			"status":          "ok",
			"active_requests": daemon.currentStatus().ActiveRequests,
			"build":           BuildIdentity(),
		})
	})
	mux.Handle("GET /control/status", daemon.controlAuth(http.HandlerFunc(daemon.controlStatus)))
	mux.Handle("POST /control/reconnect", daemon.controlAuth(http.HandlerFunc(daemon.controlReconnect)))
	mux.Handle("POST /control/catalog/refresh", daemon.controlAuth(http.HandlerFunc(daemon.controlCatalogRefresh)))
	mux.Handle("POST /control/catalog/restart-ack", daemon.controlAuth(http.HandlerFunc(daemon.controlCatalogRestartAck)))
	mux.Handle("POST /control/catalog/codex-started", daemon.controlAuth(http.HandlerFunc(daemon.controlCodexStarted)))
	mux.Handle("POST /control/codex/app-server/restart", daemon.controlAuth(http.HandlerFunc(daemon.controlCodexAppServerRestart)))
	mux.Handle("POST /control/accounts/{id}/resets/consume", daemon.controlAuth(http.HandlerFunc(daemon.controlConsumeReset)))
	mux.Handle("POST /control/quotas/refresh", daemon.controlAuth(http.HandlerFunc(daemon.controlQuotaRefresh)))
	mux.Handle("POST /control/quit", daemon.controlAuth(http.HandlerFunc(daemon.controlQuit)))
	daemon.server = &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 0, WriteTimeout: 0, IdleTimeout: 2 * time.Minute, MaxHeaderBytes: 1 << 20}
	serverErrors := make(chan error, 1)
	go func() { serverErrors <- daemon.server.Serve(listener) }()
	go daemon.syncLoop(ctx)
	go daemon.claudeLoop(ctx)
	select {
	case <-ctx.Done():
	case <-daemon.shutdown:
	case err = <-serverErrors:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
		return nil
	}
	shutdownContext, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return daemon.server.Shutdown(shutdownContext)
}

func (daemon *Daemon) responsesProxy() http.Handler {
	target, _ := url.Parse(daemon.config.RouterURL)
	transport := &http.Transport{
		Proxy: http.ProxyFromEnvironment, MaxIdleConns: 20, MaxIdleConnsPerHost: 10,
		IdleConnTimeout: 90 * time.Second, TLSHandshakeTimeout: 15 * time.Second,
		ExpectContinueTimeout: time.Second, ResponseHeaderTimeout: 5 * time.Minute,
	}
	proxy := &httputil.ReverseProxy{
		Rewrite: func(request *httputil.ProxyRequest) {
			request.SetURL(target)
			request.Out.Header.Set("Authorization", "Bearer "+daemon.deviceToken)
			request.Out.Header.Del("X-OpenCDX-Control")
		},
		Transport: transport, FlushInterval: -1,
		ModifyResponse: func(response *http.Response) error {
			daemon.observeRouteHeaders(response.Header)
			for name := range response.Header {
				if strings.HasPrefix(strings.ToLower(name), "x-opencdx-") {
					response.Header.Del(name)
				}
			}
			return nil
		},
		ErrorHandler: daemon.handleProxyError,
	}
	return proxy
}

func (daemon *Daemon) handleProxyError(writer http.ResponseWriter, request *http.Request, _ error) {
	// ReverseProxy reports a cancelled local request through ErrorHandler when
	// Codex stops reading or its context expires. That says nothing about the
	// remote router's health, and the downstream connection is already gone.
	if request.Context().Err() != nil {
		return
	}
	daemon.updateStatus(func(status *LocalStatus) {
		status.Connected = false
		status.State = "error"
		status.LastError = "remote router is unreachable"
	})
	writeHelperJSON(writer, http.StatusBadGateway, map[string]any{"error": map[string]string{"type": "router_unreachable", "message": "remote router is unreachable"}})
}

func (daemon *Daemon) trackInferenceActivity(next http.Handler) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		daemon.updateStatus(func(status *LocalStatus) { status.ActiveRequests++ })
		defer daemon.updateStatus(func(status *LocalStatus) {
			if status.ActiveRequests > 0 {
				status.ActiveRequests--
			}
		})
		next.ServeHTTP(writer, request)
	})
}

func (daemon *Daemon) localAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		parts := strings.Fields(request.Header.Get("Authorization"))
		if len(parts) != 2 || !strings.EqualFold(parts[0], "Bearer") || !VerifyLocalToken(daemon.localSecret, parts[1], time.Now().UTC()) {
			writer.Header().Set("WWW-Authenticate", "Bearer")
			writeHelperJSON(writer, http.StatusUnauthorized, map[string]any{"error": map[string]string{"type": "invalid_local_token", "message": "local helper authentication failed"}})
			return
		}
		request.Header.Del("Authorization")
		next.ServeHTTP(writer, request)
	})
}

func (daemon *Daemon) controlAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if !constantStringEqual(request.Header.Get("X-OpenCDX-Control"), daemon.localSecret) {
			http.Error(writer, "forbidden", http.StatusForbidden)
			return
		}
		next.ServeHTTP(writer, request)
	})
}

func (daemon *Daemon) controlStatus(writer http.ResponseWriter, _ *http.Request) {
	// login-openai runs as a short-lived sibling process and can write the
	// catalog while this daemon is already running. Reflect the file immediately
	// instead of leaving the menu at Pending until the next catalog poll.
	daemon.reloadCatalogState()
	writeHelperJSON(writer, http.StatusOK, daemon.currentStatus())
}

func (daemon *Daemon) controlReconnect(writer http.ResponseWriter, request *http.Request) {
	if err := daemon.refreshStatus(request.Context()); err != nil {
		writeHelperJSON(writer, http.StatusBadGateway, daemon.currentStatus())
		return
	}
	writeHelperJSON(writer, http.StatusOK, daemon.currentStatus())
}

func (daemon *Daemon) controlCatalogRefresh(writer http.ResponseWriter, request *http.Request) {
	result, err := daemon.syncCatalog(request.Context(), true)
	if err != nil {
		daemon.updateStatus(func(status *LocalStatus) { status.State = "degraded"; status.LastError = err.Error() })
		writeHelperJSON(writer, http.StatusBadGateway, daemon.currentStatus())
		return
	}
	_ = daemon.refreshStatus(request.Context())
	writeHelperJSON(writer, http.StatusOK, struct {
		LocalStatus
		CatalogChanged bool `json:"catalog_changed"`
	}{LocalStatus: daemon.currentStatus(), CatalogChanged: result.Changed})
}

func (daemon *Daemon) controlCatalogRestartAck(writer http.ResponseWriter, request *http.Request) {
	if err := daemon.acknowledgeCatalogRestart(request.Context(), nil); err != nil {
		writeHelperJSON(writer, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	writeHelperJSON(writer, http.StatusOK, daemon.currentStatus())
}

func (daemon *Daemon) controlCodexStarted(writer http.ResponseWriter, request *http.Request) {
	pid, err := strconv.Atoi(request.URL.Query().Get("pid"))
	if err != nil || pid <= 0 {
		http.Error(writer, "invalid process ID", http.StatusBadRequest)
		return
	}
	inspect := daemon.processInfo
	if inspect == nil {
		inspect = inspectCodexProcess
	}
	process, err := inspect(request.Context(), pid)
	if err != nil || !process.isCodex() {
		writer.WriteHeader(http.StatusNoContent)
		return
	}
	writer.WriteHeader(http.StatusAccepted)
	go func(startedAt time.Time) {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		_ = daemon.acknowledgeCatalogRestart(ctx, &startedAt)
	}(process.StartedAt)
}

func (daemon *Daemon) acknowledgeCatalogRestart(ctx context.Context, codexStartedAt *time.Time) error {
	// Serialize acknowledgement with both catalog and status requests so an
	// older in-flight response cannot immediately restore the reminder.
	daemon.catalogMu.Lock()
	defer daemon.catalogMu.Unlock()
	daemon.remoteStatusMu.Lock()
	defer daemon.remoteStatusMu.Unlock()
	status := daemon.currentStatus()
	if !status.RestartRequired {
		return nil
	}
	if codexStartedAt != nil {
		if startedBeforeCatalog(*codexStartedAt, status.CatalogUpdated) {
			return nil
		}
		// A new codex command proves nothing while an older app-server daemon
		// still serves the previous model list.
		if server, running := daemon.findAppServer(ctx); running && startedBeforeCatalog(server.StartedAt, status.CatalogUpdated) {
			return nil
		}
	}
	_, err := daemon.remote.JSON(ctx, http.MethodPost, "/api/v1/catalog/restart-ack", nil, nil, true)
	if err != nil {
		return err
	}
	daemon.updateStatus(func(status *LocalStatus) {
		status.RestartRequired = false
	})
	return nil
}

// acknowledgeRestartedAppServer clears the reminder after the operator
// restarted Codex's app server outside the menu, for example in a terminal.
func (daemon *Daemon) acknowledgeRestartedAppServer(ctx context.Context) {
	if status := daemon.currentStatus(); !status.RestartRequired || !status.CodexAppServer {
		return
	}
	if server, running := daemon.findAppServer(ctx); running {
		_ = daemon.acknowledgeCatalogRestart(ctx, &server.StartedAt)
	}
}

func startedBeforeCatalog(startedAt time.Time, catalogUpdated *time.Time) bool {
	return catalogUpdated == nil || startedAt.Truncate(time.Second).Before(catalogUpdated.Truncate(time.Second))
}

func (daemon *Daemon) findAppServer(ctx context.Context) (codexAppServer, bool) {
	if daemon.appServer == nil {
		return codexAppServer{}, false
	}
	return daemon.appServer(ctx)
}

// controlCodexAppServerRestart restarts Codex's app-server daemon on the
// operator's request (it interrupts running Codex sessions), then clears the
// catalog reminder once the new daemon has loaded the current catalog.
func (daemon *Daemon) controlCodexAppServerRestart(writer http.ResponseWriter, request *http.Request) {
	if daemon.restartAppServer == nil {
		writeHelperJSON(writer, http.StatusNotImplemented, map[string]string{"error": "Codex app server restart is unavailable"})
		return
	}
	if !daemon.appServerRestarting.CompareAndSwap(false, true) {
		writeHelperJSON(writer, http.StatusConflict, map[string]string{"error": "Codex app server restart is already running"})
		return
	}
	defer daemon.appServerRestarting.Store(false)
	if err := daemon.restartAppServer(request.Context()); err != nil {
		writeHelperJSON(writer, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	server, running := daemon.findAppServer(request.Context())
	daemon.updateStatus(func(status *LocalStatus) { status.CodexAppServer = running })
	if running {
		if err := daemon.acknowledgeCatalogRestart(request.Context(), &server.StartedAt); err != nil {
			writeHelperJSON(writer, http.StatusBadGateway, map[string]string{"error": "Codex app server restarted, but the catalog reminder could not be cleared: " + err.Error()})
			return
		}
	}
	writeHelperJSON(writer, http.StatusOK, daemon.currentStatus())
}

func (daemon *Daemon) controlQuotaRefresh(writer http.ResponseWriter, request *http.Request) {
	// The Claude reading takes a few seconds and arrives with the next upload.
	go daemon.checkClaudeUsage(context.WithoutCancel(request.Context()), true)
	_, err := daemon.remote.JSON(request.Context(), http.MethodPost, "/api/v1/quotas/refresh", nil, nil, true)
	if err != nil {
		writeHelperJSON(writer, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	_ = daemon.refreshStatus(request.Context())
	writeHelperJSON(writer, http.StatusOK, daemon.currentStatus())
}

func (daemon *Daemon) controlQuit(writer http.ResponseWriter, _ *http.Request) {
	writeHelperJSON(writer, http.StatusOK, map[string]string{"status": "stopping"})
	daemon.shutdownOnce.Do(func() { close(daemon.shutdown) })
}

func (daemon *Daemon) syncLoop(ctx context.Context) {
	_ = daemon.refreshStatus(ctx)
	_, _ = daemon.syncCatalog(ctx, false)
	statusTicker := time.NewTicker(15 * time.Second)
	catalogTicker := time.NewTicker(time.Minute)
	defer statusTicker.Stop()
	defer catalogTicker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-daemon.shutdown:
			return
		case <-statusTicker.C:
			_ = daemon.refreshStatus(ctx)
			daemon.acknowledgeRestartedAppServer(ctx)
		case <-catalogTicker.C:
			_, _ = daemon.syncCatalog(ctx, false)
		}
	}
}

func (daemon *Daemon) recordCatalogResult(result CatalogResult) {
	daemon.updateStatus(func(status *LocalStatus) {
		status.CatalogSynced = true
		status.CatalogError, status.CatalogErrorAt = "", nil
		if result.Changed {
			updatedAt := result.UpdatedAt
			if updatedAt.IsZero() {
				updatedAt = time.Now().UTC()
			}
			status.CatalogUpdated = timePointer(updatedAt)
		}
		// An unchanged (304) catalog is not evidence that Codex reloaded the
		// last changed file. Keep the reminder until the user acknowledges it.
		status.RestartRequired = status.RestartRequired || result.RestartRequired
	})
}

func (daemon *Daemon) reloadCatalogState() {
	if !CatalogExists(Config{CatalogPath: daemon.catalogPath}) {
		return
	}
	daemon.catalogMu.Lock()
	defer daemon.catalogMu.Unlock()
	loaded, err := LoadConfig(daemon.configPath)
	if err != nil {
		daemon.updateStatus(func(status *LocalStatus) { status.CatalogSynced = true })
		return
	}
	previousETag := daemon.config.CatalogETag
	daemon.config.CatalogETag = loaded.CatalogETag
	daemon.config.CatalogUpdatedAt = loaded.CatalogUpdatedAt
	daemon.updateStatus(func(status *LocalStatus) {
		status.CatalogSynced = true
		if loaded.CatalogUpdatedAt != nil &&
			(status.CatalogUpdated == nil || loaded.CatalogUpdatedAt.After(*status.CatalogUpdated)) {
			status.CatalogUpdated = loaded.CatalogUpdatedAt
		}
		if previousETag != "" && loaded.CatalogETag != "" && previousETag != loaded.CatalogETag {
			status.RestartRequired = true
		}
	})
}

func (daemon *Daemon) syncCatalog(ctx context.Context, force bool) (CatalogResult, error) {
	daemon.catalogMu.Lock()
	defer daemon.catalogMu.Unlock()
	result, err := SyncCatalog(ctx, daemon.remote, daemon.configPath, &daemon.config, DetectCodexVersion(ctx), force)
	if err == nil {
		daemon.recordCatalogResult(result)
	} else {
		daemon.recordCatalogError(err)
	}
	return result, err
}

func (daemon *Daemon) recordCatalogError(err error) {
	daemon.updateStatus(func(status *LocalStatus) {
		if status.CatalogError != err.Error() || status.CatalogErrorAt == nil {
			status.CatalogErrorAt = timePointer(time.Now().UTC())
		}
		status.CatalogError = err.Error()
	})
}

func (daemon *Daemon) refreshStatus(ctx context.Context) error {
	daemon.remoteStatusMu.Lock()
	defer daemon.remoteStatusMu.Unlock()
	var remoteStatus struct {
		Accounts []struct {
			ID             string               `json:"id"`
			ResetTickets   []openai.ResetTicket `json:"reset_tickets"`
			Credits        *openai.Credits      `json:"credits"`
			MaskedEmail    string               `json:"masked_email"`
			Plan           string               `json:"plan"`
			Status         string               `json:"status"`
			Paused         bool                 `json:"paused"`
			Primary        bool                 `json:"primary"`
			QuotaRemaining float64              `json:"quota_remaining"`
			QuotaResetAt   time.Time            `json:"quota_reset_at"`
			QuotaWindows   []struct {
				Label             string    `json:"label"`
				Remaining         float64   `json:"remaining"`
				DurationMinutes   int64     `json:"duration_minutes"`
				ResetAt           time.Time `json:"reset_at"`
				PaceStatus        string    `json:"pace_status"`
				PaceMarkerPercent float64   `json:"pace_marker_percent"`
				PaceBufferPercent float64   `json:"pace_buffer_percent"`
			} `json:"quota_windows"`
			ResetCredits int `json:"reset_credits"`
		} `json:"accounts"`
		ClaudeAccounts []struct {
			ID           string `json:"id"`
			MaskedEmail  string `json:"masked_email"`
			ObservedAt   string `json:"observed_at"`
			QuotaWindows []struct {
				Label             string    `json:"label"`
				Remaining         float64   `json:"remaining"`
				DurationMinutes   int64     `json:"duration_minutes"`
				ResetAt           time.Time `json:"reset_at"`
				PaceStatus        string    `json:"pace_status"`
				PaceMarkerPercent float64   `json:"pace_marker_percent"`
				PaceBufferPercent float64   `json:"pace_buffer_percent"`
			} `json:"quota_windows"`
		} `json:"claude_accounts"`
		Route struct {
			Connected       bool      `json:"connected"`
			State           string    `json:"state"`
			Provider        string    `json:"provider"`
			Model           string    `json:"model"`
			Account         string    `json:"account"`
			QuotaRemaining  float64   `json:"quota_remaining"`
			QuotaResetAt    time.Time `json:"quota_reset_at"`
			RestartRequired bool      `json:"codex_restart_required"`
			CatalogUpdated  time.Time `json:"catalog_updated_at"`
			LastRequestAt   time.Time `json:"last_request_at"`
			LastError       string    `json:"last_error"`
		} `json:"route"`
	}
	response, err := daemon.remote.JSON(ctx, http.MethodGet, "/api/v1/device/status", nil, &remoteStatus, true)
	_, appServerRunning := daemon.findAppServer(ctx)
	daemon.updateStatus(func(status *LocalStatus) { status.CodexAppServer = appServerRunning })
	if err != nil {
		daemon.updateStatus(func(status *LocalStatus) {
			status.Connected = false
			status.State = "error"
			status.LastError = err.Error()
			if response != nil && response.StatusCode == http.StatusUnauthorized {
				status.EnrollmentRequired = true
			}
		})
		return err
	}
	daemon.updateStatus(func(status *LocalStatus) {
		status.Connected = true
		status.State = remoteStatus.Route.State
		status.EnrollmentRequired = false
		if status.State == "" {
			status.State = "connected"
		}
		status.Provider, status.Model, status.Account = remoteStatus.Route.Provider, remoteStatus.Route.Model, remoteStatus.Route.Account
		status.QuotaRemaining = remoteStatus.Route.QuotaRemaining
		status.QuotaResetAt = nonZeroTimePointer(remoteStatus.Route.QuotaResetAt)
		status.Accounts = make([]AccountAllowance, 0, len(remoteStatus.Accounts))
		for _, account := range remoteStatus.Accounts {
			allowance := AccountAllowance{
				ID: account.ID, Provider: "openai", ResetTickets: account.ResetTickets, Credits: account.Credits,
				MaskedEmail: account.MaskedEmail, Plan: account.Plan, Status: account.Status,
				Paused: account.Paused, Primary: account.Primary, QuotaRemaining: account.QuotaRemaining,
				QuotaResetAt: nonZeroTimePointer(account.QuotaResetAt), ResetCredits: account.ResetCredits,
			}
			allowance.QuotaWindows = make([]AllowanceWindow, 0, len(account.QuotaWindows))
			for _, window := range account.QuotaWindows {
				allowance.QuotaWindows = append(allowance.QuotaWindows, AllowanceWindow{
					Label: window.Label, Remaining: window.Remaining, DurationMinutes: window.DurationMinutes,
					ResetAt: nonZeroTimePointer(window.ResetAt), PaceStatus: window.PaceStatus,
					PaceMarkerPercent: window.PaceMarkerPercent, PaceBufferPercent: window.PaceBufferPercent,
				})
			}
			status.Accounts = append(status.Accounts, allowance)
		}
		status.ClaudeAccounts = make([]AccountAllowance, 0, len(remoteStatus.ClaudeAccounts))
		for _, account := range remoteStatus.ClaudeAccounts {
			observed, _ := time.Parse(time.RFC3339, account.ObservedAt)
			allowance := AccountAllowance{ID: account.ID, Provider: "claude", MaskedEmail: account.MaskedEmail, Status: "ready", ObservedAt: nonZeroTimePointer(observed)}
			for _, window := range account.QuotaWindows {
				allowance.QuotaWindows = append(allowance.QuotaWindows, AllowanceWindow{
					Label: window.Label, Remaining: window.Remaining, DurationMinutes: window.DurationMinutes,
					ResetAt: nonZeroTimePointer(window.ResetAt), PaceStatus: window.PaceStatus,
					PaceMarkerPercent: window.PaceMarkerPercent, PaceBufferPercent: window.PaceBufferPercent,
				})
			}
			status.ClaudeAccounts = append(status.ClaudeAccounts, allowance)
		}
		status.RestartRequired = status.RestartRequired || remoteStatus.Route.RestartRequired
		if remoteStatus.Route.RestartRequired && !remoteStatus.Route.CatalogUpdated.IsZero() &&
			(status.CatalogUpdated == nil || remoteStatus.Route.CatalogUpdated.After(*status.CatalogUpdated)) {
			status.CatalogUpdated = timePointer(remoteStatus.Route.CatalogUpdated)
		}
		status.LastRequestAt, status.LastError = nonZeroTimePointer(remoteStatus.Route.LastRequestAt), remoteStatus.Route.LastError
	})
	return nil
}

func (daemon *Daemon) observeRouteHeaders(headers http.Header) {
	quota, _ := strconv.ParseFloat(headers.Get("X-OpenCDX-Quota-Remaining"), 64)
	reset, _ := time.Parse(time.RFC3339, headers.Get("X-OpenCDX-Quota-Reset"))
	daemon.updateStatus(func(status *LocalStatus) {
		status.Connected, status.State = true, "connected"
		status.Provider = headers.Get("X-OpenCDX-Provider")
		status.Model = headers.Get("X-OpenCDX-Model")
		status.Account = headers.Get("X-OpenCDX-Account")
		status.QuotaRemaining, status.QuotaResetAt = quota, nonZeroTimePointer(reset)
		status.LastRequestAt, status.LastError = timePointer(time.Now().UTC()), ""
	})
}

func (daemon *Daemon) updateStatus(update func(*LocalStatus)) {
	daemon.statusMu.Lock()
	defer daemon.statusMu.Unlock()
	update(&daemon.status)
}

func (daemon *Daemon) currentStatus() LocalStatus {
	daemon.statusMu.RLock()
	defer daemon.statusMu.RUnlock()
	return daemon.status
}

func writeHelperJSON(writer http.ResponseWriter, status int, value any) {
	writer.Header().Set("Content-Type", "application/json")
	writer.WriteHeader(status)
	_ = json.NewEncoder(writer).Encode(value)
}

func constantStringEqual(left, right string) bool {
	if len(left) != len(right) {
		return false
	}
	var difference byte
	for index := range left {
		difference |= left[index] ^ right[index]
	}
	return difference == 0
}

func timePointer(value time.Time) *time.Time {
	value = value.UTC()
	return &value
}

func nonZeroTimePointer(value time.Time) *time.Time {
	if value.IsZero() {
		return nil
	}
	return timePointer(value)
}
