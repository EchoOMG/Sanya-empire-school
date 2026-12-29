package relay

import (
	"context"
	"errors"
	"net/http"
	"time"

	"github.com/gorilla/websocket"
)

func (a *App) handleWS(w http.ResponseWriter, r *http.Request) {
	if !a.originAllowed(r) {
		clearOriginError(w)
		return
	}
	ip := a.clientIP(r)
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	if state, err := a.store.ServiceState(ctx); err != nil {
		cancel()
		a.log.Error("websocket service state lookup failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "unavailable", message: "服务暂时不可用"})
		return
	} else if !state.Online {
		cancel()
		writeServiceOffline(w)
		return
	}
	user, err := a.authenticate(ctx, r)
	cancel()
	if errors.Is(err, ErrNoSession) {
		// If the offline switch won the race after the state check above, the
		// session was deleted by that same transaction; report the precise 503.
		checkCtx, cancelCheck := context.WithTimeout(context.Background(), 2*time.Second)
		if state, sErr := a.store.ServiceState(checkCtx); sErr == nil && !state.Online {
			cancelCheck()
			writeServiceOffline(w)
			return
		}
		cancelCheck()
		writeAPIError(w, apiError{status: http.StatusUnauthorized, code: "unauthorized", message: "未登录或会话已失效"})
		return
	}
	if err != nil {
		a.log.Error("websocket session lookup failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "unavailable", message: "服务暂时不可用"})
		return
	}

	switch res := a.hub.reserve(ip); res {
	case reserveOK:
	case reservePerIP:
		setRetryAfter(w, 1)
		writeAPIError(w, apiError{status: http.StatusTooManyRequests, code: "too_many_connections", message: "该 IP 的实时连接数已达上限"})
		return
	default:
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "server_busy", message: "实时连接总数已达上限或服务正在关闭"})
		return
	}

	conn, err := a.upgrader.Upgrade(w, r, nil)
	if err != nil {
		a.hub.releaseReservation(ip)
		return
	}
	client := newWSClient(a.hub, user, ip, conn, time.Now())
	if !a.hub.addReserved(client) {
		_ = conn.Close()
		return
	}
	// Close the ban/kick/service-offline vs. in-flight-handshake race. If the
	// revoking transaction scanned the Hub before addReserved above, this post-add
	// revalidation observes the offline state or revoked session/ban; if
	// addReserved happened before the scan, DisconnectUser/DisconnectAllPlayers
	// sees this client. One of the two always removes it.
	revalCtx, cancelReval := context.WithTimeout(context.Background(), 3*time.Second)
	state, stateErr := a.store.ServiceState(revalCtx)
	if stateErr != nil {
		a.log.Error("websocket post-upgrade service state failed", "err", stateErr)
		cancelReval()
		a.hub.kickClient(client, "internal_error", "服务暂时不可用", "error", websocket.CloseInternalServerErr)
		a.hub.run(client)
		return
	}
	if !state.Online {
		cancelReval()
		a.hub.kickClient(client, serviceOfflineErrorCode, serviceOfflineMessage, serviceOfflineErrorCode, wsCloseServiceOffline)
		a.hub.run(client)
		return
	}
	_, revalErr := a.authenticate(revalCtx, r)
	cancelReval()
	if revalErr != nil {
		if errors.Is(revalErr, ErrNoSession) {
			code, msg, reason, closeCode := "kicked", "登录会话已失效，请重新登录", "kicked", wsCloseKicked
			checkCtx, cancelCheck := context.WithTimeout(context.Background(), 3*time.Second)
			if st, err := a.store.ServiceState(checkCtx); err == nil && !st.Online {
				code, msg, reason, closeCode = serviceOfflineErrorCode, serviceOfflineMessage, serviceOfflineErrorCode, wsCloseServiceOffline
			} else if u, err := a.store.UserByID(checkCtx, user.ID); err == nil && u.BannedAt.Valid {
				code, msg, reason, closeCode = "banned", "该账号已被封禁", "banned", wsCloseBanned
			}
			cancelCheck()
			a.hub.kickClient(client, code, msg, reason, closeCode)
		} else {
			a.log.Error("websocket post-upgrade revalidation failed", "err", revalErr)
			a.hub.kickClient(client, "internal_error", "服务暂时不可用", "error", websocket.CloseInternalServerErr)
		}
		a.hub.run(client)
		return
	}
	// Record the authenticated WebSocket establishment IP (source "ws") before
	// the welcome frame. If persistence fails, do not leave a half-initialized
	// connection in the Hub.
	recCtx, cancelRec := context.WithTimeout(context.Background(), 3*time.Second)
	recErr := a.store.RecordUserIPIfOnline(recCtx, user.ID, ip, IPSourceWS, time.Now())
	cancelRec()
	if recErr != nil {
		if errors.Is(recErr, ErrServiceOffline) {
			a.hub.kickClient(client, serviceOfflineErrorCode, serviceOfflineMessage, serviceOfflineErrorCode, wsCloseServiceOffline)
			a.hub.run(client)
			return
		}
		a.log.Error("websocket record IP failed", "err", recErr)
		a.hub.kickClient(client, "internal_error", "服务暂时不可用", "error", websocket.CloseInternalServerErr)
		a.hub.run(client)
		return
	}
	client.enqueue(encodeMessage(wsWelcome{
		Type:     "welcome",
		Protocol: ProtocolVersion,
		UserID:   user.ID,
		Username: user.Username,
	}))
	a.hub.run(client)
}
