package relay

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	adminui "sanya-relay/admin_ui"
)

const (
	adminMaxReasonRunes = 200
	adminMaxQueryRunes  = 64
)

var (
	adminActionPathRE = regexp.MustCompile(`^users/([^/]*)/(kick|ban|unban)$`)
	adminUserIDRE     = regexp.MustCompile(`^[1-9][0-9]*$`)
)

func (a *App) handleAdmin(w http.ResponseWriter, r *http.Request) {
	if !a.cfg.AdminEnabled {
		writeAPIError(w, apiError{status: http.StatusNotFound, code: "not_found", message: "接口不存在"})
		return
	}
	path := strings.TrimPrefix(r.URL.Path, "/api/admin/")
	if r.URL.Path == "/api/admin" {
		path = ""
	}
	if path == "login" {
		if r.Method != http.MethodPost {
			methodNotAllowed(w, http.MethodPost)
			return
		}
		a.handleAdminLogin(w, r)
		return
	}

	// Every non-login admin route requires an admin session before anything
	// else (including method/path/CSRF checks), so player cookies and missing
	// sessions get a uniform 401 without an account or route oracle.
	sess, ok := a.currentAdmin(r)
	if !ok {
		a.writeAdminAuth(w)
		return
	}

	switch {
	case path == "logout":
		if r.Method != http.MethodPost {
			methodNotAllowed(w, http.MethodPost)
			return
		}
		if !a.requireAdminMutationGuard(w, r) {
			return
		}
		if e := requireJSONContentType(r); e != nil {
			writeAPIError(w, *e)
			return
		}
		a.handleAdminLogout(w, r)
	case path == "me":
		if r.Method != http.MethodGet {
			methodNotAllowed(w, http.MethodGet)
			return
		}
		a.handleAdminMe(w, sess)
	case path == "overview":
		if r.Method != http.MethodGet {
			methodNotAllowed(w, http.MethodGet)
			return
		}
		a.handleAdminOverview(w, sess)
	case path == "users":
		if r.Method != http.MethodGet {
			methodNotAllowed(w, http.MethodGet)
			return
		}
		a.handleAdminUsers(w, r)
	case path == "audit":
		if r.Method != http.MethodGet {
			methodNotAllowed(w, http.MethodGet)
			return
		}
		a.handleAdminAudit(w, r)
	case path == "service/offline" || path == "service/online":
		if r.Method != http.MethodPost {
			methodNotAllowed(w, http.MethodPost)
			return
		}
		a.handleAdminServiceSwitch(w, r, sess, path == "service/offline")
	default:
		if m := adminActionPathRE.FindStringSubmatch(path); m != nil {
			if r.Method != http.MethodPost {
				methodNotAllowed(w, http.MethodPost)
				return
			}
			if !adminUserIDRE.MatchString(m[1]) {
				writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_user_id", message: "用户 ID 不合法"})
				return
			}
			targetID, err := strconv.ParseInt(m[1], 10, 64)
			if err != nil || targetID <= 0 {
				writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_user_id", message: "用户 ID 不合法"})
				return
			}
			a.handleAdminUserAction(w, r, sess, targetID, m[2])
			return
		}
		writeAPIError(w, apiError{status: http.StatusNotFound, code: "not_found", message: "接口不存在"})
	}
}

func methodNotAllowed(w http.ResponseWriter, allow string) {
	w.Header().Set("Allow", allow)
	writeAPIError(w, apiError{status: http.StatusMethodNotAllowed, code: "method_not_allowed", message: "请求方法不允许"})
}

func (a *App) requireAdminMutationGuard(w http.ResponseWriter, r *http.Request) bool {
	if !a.originAllowed(r) {
		clearOriginError(w)
		return false
	}
	vals := r.Header.Values(adminHeaderName)
	if len(vals) != 1 || vals[0] != adminHeaderValue {
		writeAPIError(w, apiError{status: http.StatusForbidden, code: "csrf_header_required", message: "缺少或无效的管理请求头"})
		return false
	}
	return true
}

func formatUnixUTC(sec int64) string {
	return time.Unix(sec, 0).UTC().Format(time.RFC3339)
}

func nullUnixUTC(v sql.NullInt64) *string {
	if !v.Valid {
		return nil
	}
	s := formatUnixUTC(v.Int64)
	return &s
}

func (a *App) handleAdminOverview(w http.ResponseWriter, sess adminSession) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	totalUsers, bannedUsers, err := a.store.CountUsers(ctx)
	if err != nil {
		a.log.Error("admin overview count failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	serviceState, err := a.store.ServiceState(ctx)
	if err != nil {
		a.log.Error("admin overview service state failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	connected, onlineConnections, inRoomUsers, roomCount := a.hub.PresenceSnapshot()
	info := adminSessionResponseFrom(sess)
	writeJSON(w, http.StatusOK, struct {
		TotalUsers        int         `json:"totalUsers"`
		BannedUsers       int         `json:"bannedUsers"`
		OnlineUsers       int         `json:"onlineUsers"`
		OnlineConnections int         `json:"onlineConnections"`
		InRoomUsers       int         `json:"inRoomUsers"`
		RoomCount         int         `json:"roomCount"`
		ServiceOnline     bool        `json:"serviceOnline"`
		OfflineSince      *string     `json:"offlineSince"`
		ServerTime        string      `json:"serverTime"`
		Admin             adminPublic `json:"admin"`
		ExpiresAt         string      `json:"expiresAt"`
		IdleExpiresAt     string      `json:"idleExpiresAt"`
	}{
		TotalUsers:        totalUsers,
		BannedUsers:       bannedUsers,
		OnlineUsers:       len(connected),
		OnlineConnections: onlineConnections,
		InRoomUsers:       inRoomUsers,
		RoomCount:         roomCount,
		ServiceOnline:     serviceState.Online,
		OfflineSince:      nullUnixUTC(serviceState.OfflineSince),
		ServerTime:        time.Now().UTC().Format(time.RFC3339),
		Admin:             info.Admin,
		ExpiresAt:         info.ExpiresAt,
		IdleExpiresAt:     info.IdleExpiresAt,
	})
}

type adminUserIPView struct {
	IP          string `json:"ip"`
	FirstSeenAt string `json:"firstSeenAt"`
	LastSeenAt  string `json:"lastSeenAt"`
	LastSource  string `json:"lastSource"`
	SeenCount   int64  `json:"seenCount"`
}

type adminUserView struct {
	ID            int64             `json:"id"`
	Username      string            `json:"username"`
	CreatedAt     string            `json:"createdAt"`
	LastLoginAt   *string           `json:"lastLoginAt"`
	Banned        bool              `json:"banned"`
	BannedAt      *string           `json:"bannedAt"`
	BannedReason  string            `json:"bannedReason"`
	BannedBy      string            `json:"bannedBy"`
	Online        bool              `json:"online"`
	WSConnections int               `json:"wsConnections"`
	InRoom        bool              `json:"inRoom"`
	RoomCode      string            `json:"roomCode"`
	LastIP        string            `json:"lastIp"`
	IPs           []adminUserIPView `json:"ips"`
}

func (a *App) handleAdminUsers(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if utf8.RuneCountInString(q) > adminMaxQueryRunes {
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_query", message: "搜索关键词过长"})
		return
	}
	status := r.URL.Query().Get("status")
	if status == "" {
		status = "all"
	}
	switch status {
	case "all", "online", "offline", "banned":
	default:
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_status", message: "状态筛选不合法"})
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	users, err := a.store.ListUsers(ctx)
	if err != nil {
		a.log.Error("admin users list failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	ipsByUser, err := a.store.ListAllUserIPs(ctx)
	if err != nil {
		a.log.Error("admin users IP list failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	connected, _, _, _ := a.hub.PresenceSnapshot()
	qLower := strings.ToLower(q)
	filtered := make([]adminUserView, 0, len(users))
	for _, u := range users {
		p := connected[u.ID]
		online := p.Connections > 0
		banned := u.BannedAt.Valid
		if status == "online" && !online {
			continue
		}
		if status == "offline" && online {
			continue
		}
		if status == "banned" && !banned {
			continue
		}
		if qLower != "" {
			idText := strconv.FormatInt(u.ID, 10)
			if !strings.Contains(strings.ToLower(u.Username), qLower) && !strings.Contains(idText, qLower) {
				continue
			}
		}
		ips := make([]adminUserIPView, 0, len(ipsByUser[u.ID]))
		for _, rec := range ipsByUser[u.ID] {
			ips = append(ips, adminUserIPView{
				IP:          rec.IP,
				FirstSeenAt: formatUnixMillisUTC(rec.FirstSeenAt),
				LastSeenAt:  formatUnixMillisUTC(rec.LastSeenAt),
				LastSource:  rec.LastSource,
				SeenCount:   rec.SeenCount,
			})
		}
		lastIP := ""
		if len(ips) > 0 {
			lastIP = ips[0].IP
		}
		view := adminUserView{
			ID:            u.ID,
			Username:      u.Username,
			CreatedAt:     formatUnixUTC(u.CreatedAt),
			LastLoginAt:   nullUnixUTC(u.LastLoginAt),
			Banned:        banned,
			BannedAt:      nullUnixUTC(u.BannedAt),
			Online:        online,
			WSConnections: p.Connections,
			InRoom:        p.InRoom,
			RoomCode:      p.RoomCode,
			LastIP:        lastIP,
			IPs:           ips,
		}
		if banned {
			view.BannedReason = u.BanReason.String
			view.BannedBy = u.BannedBy.String
		}
		filtered = append(filtered, view)
	}
	writeJSON(w, http.StatusOK, struct {
		Users      []adminUserView `json:"users"`
		Total      int             `json:"total"`
		TotalUsers int             `json:"totalUsers"`
		ServerTime string          `json:"serverTime"`
	}{
		Users:      filtered,
		Total:      len(filtered),
		TotalUsers: len(users),
		ServerTime: time.Now().UTC().Format(time.RFC3339),
	})
}

type adminAuditView struct {
	ID             int64  `json:"id"`
	AdminName      string `json:"adminName"`
	Action         string `json:"action"`
	TargetUserID   *int64 `json:"targetUserId"`
	TargetUsername string `json:"targetUsername"`
	Reason         string `json:"reason"`
	CreatedAt      string `json:"createdAt"`
}

func (a *App) handleAdminAudit(w http.ResponseWriter, r *http.Request) {
	limit := 50
	if raw := r.URL.Query().Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 200 {
			writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_limit", message: "limit 须为 1–200 的整数"})
			return
		}
		limit = n
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	rows, err := a.store.AdminAudit(ctx, limit)
	if err != nil {
		a.log.Error("admin audit query failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	items := make([]adminAuditView, 0, len(rows))
	for _, rec := range rows {
		var targetID *int64
		if rec.TargetUserID.Valid {
			id := rec.TargetUserID.Int64
			targetID = &id
		}
		items = append(items, adminAuditView{
			ID:             rec.ID,
			AdminName:      rec.AdminName,
			Action:         rec.Action,
			TargetUserID:   targetID,
			TargetUsername: rec.TargetUsername,
			Reason:         rec.Reason,
			CreatedAt:      formatUnixUTC(rec.CreatedAt),
		})
	}
	writeJSON(w, http.StatusOK, struct {
		Items      []adminAuditView `json:"items"`
		Count      int              `json:"count"`
		ServerTime string           `json:"serverTime"`
	}{Items: items, Count: len(items), ServerTime: time.Now().UTC().Format(time.RFC3339)})
}

// sanitizeReason strips control and format characters (including newlines and
// bidi overrides), trims whitespace and limits to 200 Unicode code points.
func sanitizeReason(raw string) (string, *apiError) {
	clean := strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.In(r, unicode.Cf) {
			return -1
		}
		return r
	}, raw)
	clean = strings.TrimSpace(clean)
	if utf8.RuneCountInString(clean) > adminMaxReasonRunes {
		return "", &apiError{status: http.StatusBadRequest, code: "reason_too_long", message: "原因最多 200 个字符"}
	}
	return clean, nil
}

// decodeOptionalAdminBody enforces JSON Content-Type and the 1 MiB cap. An empty
// body is allowed and treated as "no fields"; otherwise it must be exactly one
// object with only the optional string field "reason".
func decodeOptionalAdminBody(w http.ResponseWriter, r *http.Request) (*string, *apiError) {
	if e := requireJSONContentType(r); e != nil {
		return nil, e
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		return nil, decodeError(err)
	}
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return nil, nil
	}
	if trimmed[0] != '{' {
		return nil, errInvalidRequest()
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.DisallowUnknownFields()
	var req struct {
		Reason *string `json:"reason"`
	}
	if err := dec.Decode(&req); err != nil {
		return nil, decodeError(err)
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		return nil, decodeError(err)
	}
	return req.Reason, nil
}

func (a *App) handleAdminUserAction(w http.ResponseWriter, r *http.Request, sess adminSession, targetID int64, action string) {
	if !a.requireAdminMutationGuard(w, r) {
		return
	}
	reasonPtr, decErr := decodeOptionalAdminBody(w, r)
	if decErr != nil {
		writeAPIError(w, *decErr)
		return
	}
	rawReason := ""
	if reasonPtr != nil {
		rawReason = *reasonPtr
	}
	reason, reasonErr := sanitizeReason(rawReason)
	if reasonErr != nil {
		writeAPIError(w, *reasonErr)
		return
	}
	if action == "ban" && reason == "" {
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "reason_required", message: "封禁必须填写原因（最多 200 个字符）"})
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	now := time.Now()
	var (
		target       User
		revoked      int64
		closed       int
		err          error
		resultBanned bool
	)
	switch action {
	case "kick":
		target, revoked, err = a.store.AdminKickUser(ctx, targetID, sess.Username, reason, now)
		if err == nil {
			closed = a.hub.DisconnectUser(targetID, "kicked", "你已被管理员移出，请重新登录", "kicked", wsCloseKicked)
			resultBanned = target.BannedAt.Valid
		}
	case "ban":
		target, revoked, err = a.store.AdminBanUser(ctx, targetID, sess.Username, reason, now)
		if err == nil {
			closed = a.hub.DisconnectUser(targetID, "banned", "该账号已被封禁", "banned", wsCloseBanned)
			resultBanned = true
		}
	case "unban":
		target, err = a.store.AdminUnbanUser(ctx, targetID, sess.Username, reason, now)
		if err == nil {
			resultBanned = false
		}
	default:
		writeAPIError(w, apiError{status: http.StatusNotFound, code: "not_found", message: "接口不存在"})
		return
	}

	if err != nil {
		switch {
		case errors.Is(err, ErrNoUser):
			writeAPIError(w, apiError{status: http.StatusNotFound, code: "user_not_found", message: "用户不存在"})
		case errors.Is(err, ErrAlreadyBanned):
			writeAPIError(w, apiError{status: http.StatusConflict, code: "already_banned", message: "该账号已处于封禁状态"})
		case errors.Is(err, ErrNotBanned):
			writeAPIError(w, apiError{status: http.StatusConflict, code: "not_banned", message: "该账号未被封禁"})
		default:
			a.log.Error("admin action failed", "action", action, "target_user_id", targetID, "err", err)
			writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		}
		return
	}

	writeJSON(w, http.StatusOK, struct {
		OK                bool   `json:"ok"`
		Action            string `json:"action"`
		UserID            int64  `json:"userId"`
		Username          string `json:"username"`
		ClosedConnections int    `json:"closedConnections"`
		RevokedSessions   int64  `json:"revokedSessions"`
		Banned            bool   `json:"banned"`
		Reason            string `json:"reason"`
	}{
		OK:                true,
		Action:            action,
		UserID:            target.ID,
		Username:          target.Username,
		ClosedConnections: closed,
		RevokedSessions:   revoked,
		Banned:            resultBanned,
		Reason:            reason,
	})
}

const adminUIPolicy = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"

// handleAdminUI serves the embedded single-file dashboard for local/simple
// deployments. In production Caddy serves the same file from the static root
// /srv/sanya/www/admin/index.html; the backend route is never publicly needed.
func (a *App) handleAdminUI(w http.ResponseWriter, r *http.Request) {
	if !a.cfg.AdminEnabled {
		writeAPIError(w, apiError{status: http.StatusNotFound, code: "not_found", message: "接口不存在"})
		return
	}
	h := w.Header()
	h.Set("Content-Type", "text/html; charset=utf-8")
	h.Set("Cache-Control", "no-store")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Content-Security-Policy", adminUIPolicy)
	h.Set("Permissions-Policy", "camera=(), microphone=(), geolocation=(), payment=(), usb=()")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(adminui.IndexHTML)
}
