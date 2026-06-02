#!/usr/bin/env bash
# =============================================================
# check_website.sh — Monitor www.XXXXXXX.com for changes
# =============================================================
# Usage:
#   chmod +x check_website.sh
#   ./check_website.sh [interval_seconds]
#
# Default interval: 300 seconds (5 minutes)
# The script compares a hash of the page content each cycle.
# When a change is detected it prints a timestamped alert,
# saves a copy of the new content to ./snapshots/, and sends    
# an alert email via SMTP.
#
# Setup: fill in the SMTP config block below with your email
# provider's settings, then run:
#   chmod +x check_website.sh && ./check_website.sh
# =============================================================

set -euo pipefail

URL="XXXXXXXXXXXXXXX"
INTERVAL="${1:-300}"          # seconds between checks (default 5 min)
SNAPSHOT_DIR="./snapshots"
HASH_FILE="$SNAPSHOT_DIR/.last_hash"
LOG_FILE="./website_changes.log"


SMTP_HOST="XXXXXXXX"        # your SMTP server hostname
SMTP_PORT="XXXX"                     # 587 (STARTTLS) or 465 (SMTPS)
SMTP_USER="XXXXXXXXX"         # SMTP login username
SMTP_PASSWORD="XXXXXXXX"        # SMTP login password
MAIL_FROM="XXXXXXXXXX"         # From address
ALERT_TO="XXXXXXXX"          # recipient address
#

log() {
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    echo "[$ts] $*" | tee -a "$LOG_FILE"
}

require_cmd() {
    command -v "$1" &>/dev/null || {
        echo "Error: '$1' is required but not found. Please install it." >&2
        exit 1
    }
}

send_email() {
    local subject="$1"
    local body="$2"

    local tmp_mail
    tmp_mail="$(mktemp)"
    cat > "$tmp_mail" <<EOF
From: Site Monitor <${MAIL_FROM}>
To: ${ALERT_TO}
Subject: ${subject}
Date: $(date -R)
Content-Type: text/plain; charset=utf-8

${body}
EOF

    # Use SMTPS (implicit TLS) for port 465, STARTTLS for everything else
    local protocol="smtp"
    local tls_flag="--starttls smtp"
    if [[ "$SMTP_PORT" == "465" ]]; then
        protocol="smtps"
        tls_flag="--ssl-reqd"
    fi

    curl --silent --show-error \
         --url "${protocol}://${SMTP_HOST}:${SMTP_PORT}" \
         $tls_flag \
         --mail-from "$MAIL_FROM" \
         --mail-rcpt "$ALERT_TO" \
         --user "${SMTP_USER}:${SMTP_PASSWORD}" \
         --upload-file "$tmp_mail" && \
        log "Alert email sent to $ALERT_TO" || \
        log "WARNING: email send failed — check SMTP_HOST / SMTP_USER / SMTP_PASSWORD"

    rm -f "$tmp_mail"
}

require_cmd curl
require_cmd md5sum   # swap for 'md5' on macOS if needed

# Warn if credentials look like placeholders
if [[ "$SMTP_HOST" == "smtp.example.com" || "$SMTP_PASSWORD" == "yourpassword" ]]; then
    echo "⚠️  WARNING: SMTP credentials are not configured."
    echo "   Edit this script and fill in SMTP_HOST, SMTP_USER, SMTP_PASSWORD, etc."
    echo ""
fi

mkdir -p "$SNAPSHOT_DIR"

fetch_hash() {
    # Strip dynamic tokens that change every request (e.g. CSRF, nonces)
    # and normalise whitespace so cosmetic re-renders don't trigger alerts.
    curl --silent --max-time 30 --compressed \
         -A "Mozilla/5.0 (compatible; site-monitor/1.0)" \
         "$URL" \
    | sed 's/nonce="[^"]*"//g' \
    | sed 's/csrfToken[^"]*"[^"]*"//g' \
    | tr -s '[:space:]' ' ' \
    | md5sum \
    | awk '{print $1}'
}

save_snapshot() {
    local file="$SNAPSHOT_DIR/snapshot_$(date '+%Y%m%d_%H%M%S').html"
    curl --silent --max-time 30 --compressed \
         -A "Mozilla/5.0 (compatible; site-monitor/1.0)" \
         "$URL" -o "$file"
    echo "$file"
}

log "Starting monitor for $URL  (check every ${INTERVAL}s)"
log "Snapshots → $SNAPSHOT_DIR   Log → $LOG_FILE"
echo "Press Ctrl+C to stop."
echo "-----------------------------------------------------------"

# Seed the initial hash on first run
if [[ ! -f "$HASH_FILE" ]]; then
    log "Taking initial snapshot…"
    initial_hash="$(fetch_hash)"
    echo "$initial_hash" > "$HASH_FILE"
    save_snapshot > /dev/null
    log "Baseline hash: $initial_hash"
fi

while true; do
    sleep "$INTERVAL"

    log "Checking $URL…"

    current_hash="$(fetch_hash 2>/dev/null)" || {
        log "WARNING: fetch failed — skipping this cycle"
        continue
    }

    last_hash="$(cat "$HASH_FILE")"

    if [[ "$current_hash" != "$last_hash" ]]; then
        log "🚨 CHANGE DETECTED!  (old: $last_hash  →  new: $current_hash)"
        snapshot="$(save_snapshot)"
        log "Snapshot saved: $snapshot"
        echo "$current_hash" > "$HASH_FILE"

        send_email \
            "🚨 Change detected on $URL" \
            "A change was detected on $URL at $(date '+%Y-%m-%d %H:%M:%S').

Old hash : $last_hash
New hash : $current_hash

A snapshot of the new page has been saved to:
  $snapshot

Check the site: $URL"
        
        if command -v osascript &>/dev/null; then
            osascript -e "display notification \"Change detected on $URL\" with title \"Website Monitor\""
        elif command -v notify-send &>/dev/null; then
            notify-send "Website Monitor" "Change detected on $URL"
        fi
        
    else
        log "No change."
    fi
done
