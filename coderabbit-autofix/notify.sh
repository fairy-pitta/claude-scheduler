#!/bin/bash
# notify.sh - Send notifications via Telegram Bot API
#
# Usage:
#   ./notify.sh "message text"
#   ./notify.sh "message text" /path/to/config.env
#
# Supports Markdown formatting (Telegram MarkdownV2).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG_FILE="${2:-$SCRIPT_DIR/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "[ERROR] Config file not found: $CONFIG_FILE" >&2
  exit 1
fi
source "$CONFIG_FILE"

MESSAGE="${1:?Usage: notify.sh <message> [config_file]}"

if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
  echo "[WARN] Telegram not configured, skipping notification" >&2
  exit 0
fi

# Escape special characters for MarkdownV2
escape_markdown() {
  local text="$1"
  # MarkdownV2 requires escaping: _ * [ ] ( ) ~ ` > # + - = | { } . !
  echo "$text" | sed -e 's/[_*\[\]()~`>#+=|{}.!\\-]/\\&/g'
}

ESCAPED_MESSAGE=$(escape_markdown "$MESSAGE")

RESPONSE=$(curl -s -w "\n%{http_code}" \
  "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
  -d chat_id="$TELEGRAM_CHAT_ID" \
  -d text="$ESCAPED_MESSAGE" \
  -d parse_mode="MarkdownV2" 2>&1)

HTTP_CODE=$(echo "$RESPONSE" | tail -1)
BODY=$(echo "$RESPONSE" | head -n -1)

if [[ "$HTTP_CODE" != "200" ]]; then
  echo "[WARN] Telegram API returned HTTP $HTTP_CODE" >&2
  echo "$BODY" >&2
  # Retry without markdown formatting
  curl -s "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    -d chat_id="$TELEGRAM_CHAT_ID" \
    -d text="$MESSAGE" > /dev/null 2>&1 || true
fi
