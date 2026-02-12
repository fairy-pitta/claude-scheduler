#!/bin/bash
set -euo pipefail

# Claude Scheduler Installer

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
NC='\033[0m'

info()    { echo -e "${BOLD}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[OK]${NC} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="$HOME/.claude/scheduler"
BIN_DIR="$HOME/bin"
BIN_LINK="$BIN_DIR/claude-scheduler"

echo ""
echo -e "${BOLD}Claude Scheduler Installer${NC}"
echo ""

# 1. Create directories
info "ディレクトリを作成..."
mkdir -p "$INSTALL_DIR/prompts" "$INSTALL_DIR/logs" "$INSTALL_DIR/jobs"
mkdir -p "$BIN_DIR"

# 2. Copy main script
info "スクリプトをインストール..."
cp "$SCRIPT_DIR/claude-scheduler.sh" "$INSTALL_DIR/claude-scheduler.sh"
chmod +x "$INSTALL_DIR/claude-scheduler.sh"

# 3. Create symlink
if [ -L "$BIN_LINK" ] || [ -f "$BIN_LINK" ]; then
  rm -f "$BIN_LINK"
fi
ln -s "$INSTALL_DIR/claude-scheduler.sh" "$BIN_LINK"
success "シンボリックリンク作成: $BIN_LINK -> $INSTALL_DIR/claude-scheduler.sh"

# 4. Ensure ~/bin is in PATH
add_to_path() {
  local rc_file="$1"
  if [ -f "$rc_file" ]; then
    if ! grep -q 'export PATH="$HOME/bin:$PATH"' "$rc_file" 2>/dev/null && \
       ! grep -q 'export PATH="\$HOME/bin:\$PATH"' "$rc_file" 2>/dev/null && \
       ! grep -q 'PATH="$HOME/bin' "$rc_file" 2>/dev/null; then
      echo '' >> "$rc_file"
      echo '# Added by claude-scheduler installer' >> "$rc_file"
      echo 'export PATH="$HOME/bin:$PATH"' >> "$rc_file"
      success "PATH に ~/bin を追加: $rc_file"
      return 0
    fi
  fi
  return 1
}

if ! echo "$PATH" | tr ':' '\n' | grep -q "^$HOME/bin$"; then
  SHELL_NAME="$(basename "$SHELL")"
  case "$SHELL_NAME" in
    zsh)  add_to_path "$HOME/.zshrc" || true ;;
    bash) add_to_path "$HOME/.bashrc" || add_to_path "$HOME/.bash_profile" || true ;;
    *)    add_to_path "$HOME/.profile" || true ;;
  esac
  export PATH="$HOME/bin:$PATH"
  warn "PATH を反映するにはシェルを再起動するか source ~/.zshrc を実行してください"
fi

# 5. Verify
echo ""
if command -v claude-scheduler &>/dev/null || [ -x "$BIN_LINK" ]; then
  success "インストール完了!"
  echo ""
  echo -e "  ${BOLD}使い方:${NC}"
  echo "    claude-scheduler help     # ヘルプを表示"
  echo "    claude-scheduler setup    # 新しいタスクを作成"
  echo "    claude-scheduler list     # タスク一覧"
  echo ""
else
  error "インストールに問題がある可能性があります。"
  echo "手動で確認してください: ls -la $BIN_LINK"
fi
