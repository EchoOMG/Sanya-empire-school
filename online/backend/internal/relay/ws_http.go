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
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	user, err := a.authenticate(ctx, r)
	cancel()
	if errors.Is(err, ErrNoSession) {
		writeAPIError(w, apiError{status: http.StatusUnauthorized, code: "unauthorized", message: "未登录或会话已失效"})
		return
	}
	if err != nil {
		a.log.Error("websocket session lookup failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "unavailable", message: "服务暂时不可用"})
		return
	}

	ip := clientIP(r)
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
	// Close the ban/kick vs. in-flight-handshake race: a concurrent admin ban
	// commits to SQLite and then calls Hub.DisconnectUser. If that disconnect
	// scanned the hub before addReserved above, this post-add revalidation sees
	// the revoked session/ban; if addReserved happened before the scan, the
	// disconnect sees this client. One of the two always closes it.
	revalCtx, cancelReval := context.WithTimeout(context.Background(), 3*time.Second)
	_, revalErr := a.authenticate(revalCtx, r)
	cancelReval()
	if revalErr != nil {
		if errors.Is(revalErr, ErrNoSession) {
			code, msg, reason, closeCode := "kicked", "登录会话已失效，请重新登录", "kicked", wsCloseKicked
			checkCtx, cancelCheck := context.WithTimeout(context.Background(), 3*time.Second)
			if u, err := a.store.UserByID(checkCtx, user.ID); err == nil && u.BannedAt.Valid {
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
	client.enqueue(encodeMessage(wsWelcome{
		Type:     "welcome",
		Protocol: ProtocolVersion,
		UserID:   user.ID,
		Username: user.Username,
	}))
	a.hub.run(client)
}
