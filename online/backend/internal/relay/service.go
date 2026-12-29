package relay

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"
)

const (
	serviceOfflineMessage     = "联机服务已下线，暂停游玩，请稍后再试。"
	serviceOfflineAuditReason = "管理员一键下线"
	serviceOnlineAuditReason  = "管理员一键恢复联机"
	serviceOfflineErrorCode   = "service_offline"
	wsCloseServiceOffline     = 4004
)

func formatUnixMillisUTC(ms int64) string {
	return time.UnixMilli(ms).UTC().Format(time.RFC3339Nano)
}

type serviceOfflineResponse struct {
	Error   string `json:"error"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

func writeServiceOffline(w http.ResponseWriter) {
	writeJSON(w, http.StatusServiceUnavailable, serviceOfflineResponse{
		Error:   serviceOfflineErrorCode,
		Code:    serviceOfflineErrorCode,
		Message: serviceOfflineMessage,
	})
}

// handleServiceStatus is the public, read-only status probe for clients. It
// exposes only the global online flag and offlineSince, never counts or admin data.
func (a *App) handleServiceStatus(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	st, err := a.store.ServiceState(ctx)
	if err != nil {
		a.log.Error("service status query failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "service_unavailable", message: "服务状态暂不可用"})
		return
	}
	var offlineSince *string
	if !st.Online && st.OfflineSince.Valid {
		s := formatUnixUTC(st.OfflineSince.Int64)
		offlineSince = &s
	}
	writeJSON(w, http.StatusOK, struct {
		Online       bool    `json:"online"`
		OfflineSince *string `json:"offlineSince"`
	}{Online: st.Online, OfflineSince: offlineSince})
}

// decodeEmptyJSONBody requires JSON Content-Type and accepts only an empty body
// or an empty JSON object. Service switch reason text is fixed by the server and
// cannot be supplied by the admin client.
func decodeEmptyJSONBody(w http.ResponseWriter, r *http.Request) *apiError {
	if e := requireJSONContentType(r); e != nil {
		return e
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		return decodeError(err)
	}
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return nil
	}
	if trimmed[0] != '{' {
		return errInvalidRequest()
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.DisallowUnknownFields()
	var req struct{}
	if err := dec.Decode(&req); err != nil {
		return decodeError(err)
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		return decodeError(err)
	}
	return nil
}

func (a *App) handleAdminServiceSwitch(w http.ResponseWriter, r *http.Request, sess adminSession, goOffline bool) {
	if !a.requireAdminMutationGuard(w, r) {
		return
	}
	if decErr := decodeEmptyJSONBody(w, r); decErr != nil {
		writeAPIError(w, *decErr)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	now := time.Now()
	if goOffline {
		st, revoked, err := a.store.SetServiceOffline(ctx, sess.Username, serviceOfflineAuditReason, now)
		if err != nil {
			if errors.Is(err, ErrAlreadyOffline) {
				writeAPIError(w, apiError{status: http.StatusConflict, code: "already_offline", message: "联机服务已处于下线状态"})
				return
			}
			a.log.Error("admin service offline failed", "err", err)
			writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
			return
		}
		// State is committed offline and all player sessions are already gone.
		// Now synchronously unlink every live player WebSocket from the Hub and
		// send error service_offline + Close 4004. Connections racing the
		// upgrade path are rejected by the post-add service/session check.
		closed := a.hub.DisconnectAllPlayers(serviceOfflineErrorCode, serviceOfflineMessage, serviceOfflineErrorCode, wsCloseServiceOffline)
		var offlineSince *string
		if st.OfflineSince.Valid {
			s := formatUnixUTC(st.OfflineSince.Int64)
			offlineSince = &s
		}
		writeJSON(w, http.StatusOK, struct {
			OK                bool    `json:"ok"`
			Action            string  `json:"action"`
			ServiceOnline     bool    `json:"serviceOnline"`
			OfflineSince      *string `json:"offlineSince"`
			ClosedConnections int     `json:"closedConnections"`
			RevokedSessions   int64   `json:"revokedSessions"`
		}{
			OK: true, Action: "service_offline", ServiceOnline: false, OfflineSince: offlineSince,
			ClosedConnections: closed, RevokedSessions: revoked,
		})
		return
	}
	_, err := a.store.SetServiceOnline(ctx, sess.Username, serviceOnlineAuditReason, now)
	if err != nil {
		if errors.Is(err, ErrAlreadyOnline) {
			writeAPIError(w, apiError{status: http.StatusConflict, code: "already_online", message: "联机服务已处于在线状态"})
			return
		}
		a.log.Error("admin service online failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	writeJSON(w, http.StatusOK, struct {
		OK                bool    `json:"ok"`
		Action            string  `json:"action"`
		ServiceOnline     bool    `json:"serviceOnline"`
		OfflineSince      *string `json:"offlineSince"`
		ClosedConnections int     `json:"closedConnections"`
		RevokedSessions   int64   `json:"revokedSessions"`
	}{
		OK: true, Action: "service_online", ServiceOnline: true, OfflineSince: nil,
		ClosedConnections: 0, RevokedSessions: 0,
	})
}
