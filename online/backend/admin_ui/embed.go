// Package adminui embeds the single-file admin dashboard so the relay can
// serve /admin/ locally. Production Caddy serves the same admin_ui/index.html
// from /srv/sanya/www/admin/index.html.
package adminui

import _ "embed"

//go:embed index.html
var IndexHTML []byte
