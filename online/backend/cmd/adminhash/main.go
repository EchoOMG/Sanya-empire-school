// Command adminhash generates an Argon2id PHC hash for the admin panel.
// It never writes to logs or files; output is meant to be copied into the
// root-readable /etc/sanya-relay/env file (mode 0640).
package main

import (
	"crypto/rand"
	"encoding/base64"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"sanya-relay/internal/relay"
)

func main() {
	stdin := flag.Bool("stdin", false, "read an existing admin password (12-256 bytes) from stdin instead of generating one")
	username := flag.String("username", "admin", "admin username to include in the printed env lines")
	flag.Parse()

	var password string
	generated := false
	if *stdin {
		data, err := io.ReadAll(io.LimitReader(os.Stdin, 1025))
		if err != nil {
			fmt.Fprintln(os.Stderr, "adminhash: read stdin:", err)
			os.Exit(1)
		}
		password = strings.TrimRight(string(data), "\r\n")
		if len(password) < 12 || len(password) > 256 || strings.ContainsAny(password, "\r\n\x00") {
			fmt.Fprintln(os.Stderr, "adminhash: password from stdin must be 12-256 bytes on one line without NUL")
			os.Exit(1)
		}
	} else {
		buf := make([]byte, 24)
		if _, err := rand.Read(buf); err != nil {
			fmt.Fprintln(os.Stderr, "adminhash: random password:", err)
			os.Exit(1)
		}
		password = base64.RawURLEncoding.EncodeToString(buf)
		generated = true
	}

	cfg := relay.DefaultConfig()
	hash, err := relay.HashPassword(password, cfg.Argon)
	if err != nil {
		fmt.Fprintln(os.Stderr, "adminhash: hash password:", err)
		os.Exit(1)
	}
	b64 := base64.StdEncoding.EncodeToString([]byte(hash))

	if generated {
		fmt.Println("Generated random admin password (shown once; store in a password manager):")
		fmt.Println(password)
		fmt.Println()
	}
	fmt.Println("# Add these lines to /etc/sanya-relay/env (chown root:sanya-relay, chmod 0640):")
	fmt.Printf("ADMIN_USERNAME=%s\n", *username)
	fmt.Printf("ADMIN_PASSWORD_HASH_B64=%s\n", b64)
	if generated {
		fmt.Println("# Keep the plaintext password out of /etc/sanya-relay/env and shell history.")
	}
}
