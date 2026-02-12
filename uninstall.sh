#!/bin/bash
set -euo pipefail

# Claude Scheduler Uninstaller

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
NC='\033[0m'

info()    { echo -e "${BOLD}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[OK]${NC} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; }

prompt_confirm() {
  echo -ne "${BOLD}$1${NC} (y/n): "
  read -r yn
  [[ "$yn" =~ ^[Yy] ]]
}

INSTALL_DIR="$HOME/.claude/scheduler"
BIN_LINK="$HOME/bin/claude-scheduler"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"

echo ""
echo -e "${BOLD}Claude Scheduler Uninstaller${NC}"
echo ""

# 1. Remove symlink
if [ -L "$BIN_LINK" ] || [ -f "$BIN_LINK" ]; then
  rm -f "$BIN_LINK"
  success "シンボリックリンク削除: $BIN_LINK"
else
  info "シンボリックリンクが見つかりません (スキップ)"
fi

# 2. Unload all launchd jobs
info "launchd ジョブを停止..."
for plist in "$LAUNCH_AGENTS_DIR"/com.claude.scheduler.*.plist; do
  [ -f "$plist" ] || continue
  launchctl unload "$plist" 2>/dev/null || true
  rm -f "$plist"
  success "削除: $(basename "$plist")"
done

# 3. Remove scheduler directory
echo ""
if [ -d "$INSTALL_DIR" ]; then
  echo -e "${YELLOW}以下のディレクトリを削除します:${NC}"
  echo "  $INSTALL_DIR"
  echo ""
  if [ -d "$INSTALL_DIR/logs" ]; then
    local_log_count=$(find "$INSTALL_DIR/logs" -name "*.log" 2>/dev/null | wc -l | tr -d ' ')
    [ "$local_log_count" -gt 0 ] && warn "ログファイルが ${local_log_count} 件あります"
  fi
  if [ -d "$INSTALL_DIR/prompts" ]; then
    local_prompt_count=$(find "$INSTALL_DIR/prompts" -name "*.md" 2>/dev/null | wc -l | tr -d ' ')
    [ "$local_prompt_count" -gt 0 ] && warn "プロンプトファイルが ${local_prompt_count} 件あります"
  fi
  echo ""
  if prompt_confirm "本当に削除しますか？"; then
    rm -rf "$INSTALL_DIR"
    success "削除完了: $INSTALL_DIR"
  else
    info "削除をスキップしました"
  fi
else
  info "インストールディレクトリが見つかりません (スキップ)"
fi

echo ""
success "アンインストール完了"
echo ""
