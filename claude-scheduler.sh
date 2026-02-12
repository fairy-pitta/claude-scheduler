#!/bin/bash
# Claude Code Scheduler - Interactive Setup & Management
# Usage: claude-scheduler [setup|list|remove|run|edit]

set -euo pipefail

SCHEDULER_DIR="$HOME/.claude/scheduler"
PROMPTS_DIR="$SCHEDULER_DIR/prompts"
LOGS_DIR="$SCHEDULER_DIR/logs"
JOBS_DIR="$SCHEDULER_DIR/jobs"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"

mkdir -p "$PROMPTS_DIR" "$LOGS_DIR" "$JOBS_DIR" "$LAUNCH_AGENTS_DIR"

# ---- Colors ----
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ---- Helpers ----
info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[OK]${NC} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; }
header()  { echo -e "\n${BOLD}${CYAN}$1${NC}\n"; }

prompt_input() {
  local message="$1"
  local default="${2:-}"
  if [ -n "$default" ]; then
    echo -ne "${BOLD}$message${NC} [${default}]: "
  else
    echo -ne "${BOLD}$message${NC}: "
  fi
  read -r input
  echo "${input:-$default}"
}

prompt_confirm() {
  local message="$1"
  echo -ne "${BOLD}$message${NC} (y/n): "
  read -r yn
  [[ "$yn" =~ ^[Yy] ]]
}

# Find claude binary
find_claude() {
  local claude_path
  claude_path=$(which claude 2>/dev/null || true)
  if [ -z "$claude_path" ]; then
    for p in /usr/local/bin/claude /opt/homebrew/bin/claude "$HOME/.npm-global/bin/claude" "$HOME/.claude/local/claude"; do
      if [ -x "$p" ]; then
        claude_path="$p"
        break
      fi
    done
  fi
  echo "$claude_path"
}

# Generate a job ID
generate_job_id() {
  echo "claude-$(date +%Y%m%d%H%M%S)-$$"
}

# ---- Setup (Interactive) ----
cmd_setup() {
  header "Claude Code Scheduler - Setup"
  echo -e "スケジュール実行するタスクを設定します\n"

  # 1. Job name
  local job_name
  job_name=$(prompt_input "タスク名 (例: morning-tests, daily-review)" "")
  if [ -z "$job_name" ]; then
    error "タスク名は必須です"
    exit 1
  fi
  # sanitize
  job_name=$(echo "$job_name" | tr ' ' '-' | tr -cd 'a-zA-Z0-9-_')

  # Check duplicate
  if [ -f "$JOBS_DIR/$job_name.json" ]; then
    if ! prompt_confirm "タスク '$job_name' は既に存在します。上書きしますか？"; then
      exit 0
    fi
  fi

  # 2. Project directory
  echo ""
  local project_dir
  project_dir=$(prompt_input "プロジェクトディレクトリ (フルパス)" "$(pwd)")
  if [ ! -d "$project_dir" ]; then
    error "ディレクトリが存在しません: $project_dir"
    exit 1
  fi
  # Expand to absolute path
  project_dir=$(cd "$project_dir" && pwd)

  # 3. Schedule
  echo ""
  header "実行スケジュール"
  echo "  1) 毎日 指定時刻"
  echo "  2) 特定の曜日 指定時刻"
  echo "  3) 一定間隔 (N時間ごと)"
  echo ""
  local schedule_type
  schedule_type=$(prompt_input "選択 (1-3)" "1")

  local hour minute weekday interval_seconds
  local cron_schedule="" plist_interval=""

  case "$schedule_type" in
    1)
      local time_str
      time_str=$(prompt_input "実行時刻 (HH:MM 24時間形式)" "05:00")
      hour=$(echo "$time_str" | cut -d: -f1 | sed 's/^0//')
      minute=$(echo "$time_str" | cut -d: -f2 | sed 's/^0//')
      cron_schedule="$minute $hour * * *"
      plist_interval="calendar"
      ;;
    2)
      echo ""
      echo "  0=日 1=月 2=火 3=水 4=木 5=金 6=土"
      weekday=$(prompt_input "曜日 (0-6, カンマ区切りで複数可)" "1,2,3,4,5")
      local time_str
      time_str=$(prompt_input "実行時刻 (HH:MM)" "05:00")
      hour=$(echo "$time_str" | cut -d: -f1 | sed 's/^0//')
      minute=$(echo "$time_str" | cut -d: -f2 | sed 's/^0//')
      cron_schedule="$minute $hour * * $weekday"
      plist_interval="calendar_weekday"
      ;;
    3)
      local interval_hours
      interval_hours=$(prompt_input "間隔 (時間)" "4")
      interval_seconds=$((interval_hours * 3600))
      plist_interval="interval"
      ;;
  esac

  # 4. Prompt
  echo ""
  header "実行するプロンプト"
  echo "  1) 今ここで入力"
  echo "  2) ファイルから読み込み (毎回ファイルの内容を読む)"
  echo "  3) 後で設定 (プロンプトファイルを編集)"
  echo ""
  local prompt_type
  prompt_type=$(prompt_input "選択 (1-3)" "1")

  local prompt_file="$PROMPTS_DIR/$job_name.md"
  local prompt_source="file"

  case "$prompt_type" in
    1)
      echo ""
      echo -e "${BOLD}プロンプトを入力してください (空行2つで終了):${NC}"
      local prompt_text=""
      local empty_count=0
      while true; do
        read -r line || true
        if [ -z "$line" ]; then
          empty_count=$((empty_count + 1))
          if [ "$empty_count" -ge 2 ]; then
            break
          fi
          prompt_text="${prompt_text}\n"
        else
          empty_count=0
          prompt_text="${prompt_text}${line}\n"
        fi
      done
      echo -e "$prompt_text" > "$prompt_file"
      ;;
    2)
      local src_file
      src_file=$(prompt_input "プロンプトファイルのパス" "")
      if [ -f "$src_file" ]; then
        cp "$src_file" "$prompt_file"
      else
        error "ファイルが見つかりません: $src_file"
        exit 1
      fi
      ;;
    3)
      echo "# $job_name のプロンプト" > "$prompt_file"
      echo "# このファイルを編集してください" >> "$prompt_file"
      echo "" >> "$prompt_file"
      echo "テストを実行し、失敗があれば修正してください。" >> "$prompt_file"
      warn "プロンプトファイルを編集してください: $prompt_file"
      ;;
  esac

  # 5. Allowed tools
  echo ""
  header "ツール権限"
  echo "  1) 安全モード (Read, Glob, Grep のみ - 読み取り専用)"
  echo "  2) 標準モード (Read, Write, Edit, Glob, Grep, Bash)"
  echo "  3) フルモード (全ツール許可 --dangerously-skip-permissions)"
  echo ""
  local permission_mode
  permission_mode=$(prompt_input "選択 (1-3)" "2")

  local claude_flags=""
  case "$permission_mode" in
    1) claude_flags='--allowedTools "Read,Glob,Grep"' ;;
    2) claude_flags='--allowedTools "Bash,Read,Write,Edit,Glob,Grep"' ;;
    3) claude_flags='--dangerously-skip-permissions' ;;
  esac

  # 6. Notification
  echo ""
  local notify=false
  if prompt_confirm "完了時にmacOS通知を送りますか？"; then
    notify=true
  fi

  # 7. Max turns
  echo ""
  local max_turns
  max_turns=$(prompt_input "最大ターン数 (claude の --max-turns)" "10")

  # ---- Generate runner script ----
  local claude_bin
  claude_bin=$(find_claude)
  if [ -z "$claude_bin" ]; then
    error "claude コマンドが見つかりません。PATH を確認してください。"
    exit 1
  fi

  local runner_script="$JOBS_DIR/$job_name.sh"
  cat > "$runner_script" << 'RUNNER_HEADER'
#!/bin/bash
set -euo pipefail
RUNNER_HEADER

  cat >> "$runner_script" << RUNNER_BODY
# Auto-generated by claude-scheduler
# Job: $job_name

PROMPT_FILE="$prompt_file"
PROJECT_DIR="$project_dir"
LOG_DIR="$LOGS_DIR"
LOGFILE="\$LOG_DIR/${job_name}-\$(date +%Y%m%d-%H%M%S).log"

# Ensure PATH includes common locations
export PATH="/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin:\$HOME/.npm-global/bin:\$PATH"

echo "===== Claude Scheduler: $job_name =====" >> "\$LOGFILE"
echo "Start: \$(date)" >> "\$LOGFILE"
echo "Project: \$PROJECT_DIR" >> "\$LOGFILE"
echo "" >> "\$LOGFILE"

if [ ! -f "\$PROMPT_FILE" ]; then
  echo "ERROR: Prompt file not found: \$PROMPT_FILE" >> "\$LOGFILE"
  exit 1
fi

PROMPT=\$(cat "\$PROMPT_FILE")

cd "\$PROJECT_DIR"

$claude_bin -p "\$PROMPT" $claude_flags --max-turns $max_turns >> "\$LOGFILE" 2>&1 || true

echo "" >> "\$LOGFILE"
echo "End: \$(date)" >> "\$LOGFILE"
RUNNER_BODY

  if [ "$notify" = true ]; then
    cat >> "$runner_script" << 'NOTIFY_BLOCK'

# macOS notification
osascript -e "display notification \"タスク完了: $(basename "$0" .sh)\" with title \"Claude Scheduler\"" 2>/dev/null || true
NOTIFY_BLOCK
  fi

  # Clean up old logs (keep 30 days)
  cat >> "$runner_script" << 'CLEANUP'

# Cleanup logs older than 30 days
find "$LOG_DIR" -name "*.log" -mtime +30 -delete 2>/dev/null || true
CLEANUP

  chmod +x "$runner_script"

  # ---- Register with launchd ----
  local plist_label="com.claude.scheduler.$job_name"
  local plist_file="$LAUNCH_AGENTS_DIR/$plist_label.plist"

  # Unload existing if any
  launchctl unload "$plist_file" 2>/dev/null || true

  cat > "$plist_file" << PLIST_HEADER
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$plist_label</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$runner_script</string>
    </array>
PLIST_HEADER

  case "$plist_interval" in
    calendar)
      cat >> "$plist_file" << PLIST_CAL
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>$hour</integer>
        <key>Minute</key>
        <integer>$minute</integer>
    </dict>
PLIST_CAL
      ;;
    calendar_weekday)
      # Multiple weekdays: create array of dicts
      echo "    <key>StartCalendarInterval</key>" >> "$plist_file"
      echo "    <array>" >> "$plist_file"
      IFS=',' read -ra DAYS <<< "$weekday"
      for day in "${DAYS[@]}"; do
        day=$(echo "$day" | tr -d ' ')
        cat >> "$plist_file" << PLIST_DAY
        <dict>
            <key>Weekday</key>
            <integer>$day</integer>
            <key>Hour</key>
            <integer>$hour</integer>
            <key>Minute</key>
            <integer>$minute</integer>
        </dict>
PLIST_DAY
      done
      echo "    </array>" >> "$plist_file"
      ;;
    interval)
      cat >> "$plist_file" << PLIST_INT
    <key>StartInterval</key>
    <integer>$interval_seconds</integer>
PLIST_INT
      ;;
  esac

  cat >> "$plist_file" << PLIST_FOOTER
    <key>StandardOutPath</key>
    <string>$LOGS_DIR/$job_name-launchd.log</string>
    <key>StandardErrorPath</key>
    <string>$LOGS_DIR/$job_name-launchd-err.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin:$HOME/.npm-global/bin</string>
        <key>HOME</key>
        <string>$HOME</string>
    </dict>
    <key>RunAtLoad</key>
    <false/>
</dict>
</plist>
PLIST_FOOTER

  launchctl load "$plist_file"
  success "launchd に登録しました"

  # ---- Save job config ----
  cat > "$JOBS_DIR/$job_name.json" << JOBCONF
{
  "name": "$job_name",
  "project_dir": "$project_dir",
  "prompt_file": "$prompt_file",
  "schedule_type": "$schedule_type",
  "cron_schedule": "$cron_schedule",
  "permission_mode": "$permission_mode",
  "max_turns": $max_turns,
  "notify": $notify,
  "plist_label": "$plist_label",
  "runner_script": "$runner_script",
  "created_at": "$(date -Iseconds)"
}
JOBCONF

  # ---- Summary ----
  echo ""
  header "Setup Complete!"
  echo -e "  ${BOLD}タスク名:${NC}      $job_name"
  echo -e "  ${BOLD}プロジェクト:${NC}  $project_dir"
  case "$schedule_type" in
    1) echo -e "  ${BOLD}スケジュール:${NC}  毎日 $(printf '%02d:%02d' "$hour" "$minute")" ;;
    2) echo -e "  ${BOLD}スケジュール:${NC}  曜日=$weekday $(printf '%02d:%02d' "$hour" "$minute")" ;;
    3) echo -e "  ${BOLD}スケジュール:${NC}  ${interval_hours}時間ごと" ;;
  esac
  echo -e "  ${BOLD}プロンプト:${NC}    $prompt_file"
  echo -e "  ${BOLD}ログ:${NC}          $LOGS_DIR/"
  echo ""
  echo -e "  ${CYAN}便利なコマンド:${NC}"
  echo -e "    claude-scheduler list       # タスク一覧"
  echo -e "    claude-scheduler run $job_name   # 今すぐ実行"
  echo -e "    claude-scheduler edit $job_name  # プロンプト編集"
  echo -e "    claude-scheduler logs $job_name  # ログ確認"
  echo -e "    claude-scheduler remove $job_name # 削除"
  echo ""
}

# ---- List Jobs ----
cmd_list() {
  header "Registered Tasks"

  local found=false
  for job_file in "$JOBS_DIR"/*.json; do
    [ -f "$job_file" ] || continue
    found=true

    local name project schedule plist_label
    name=$(python3 -c "import json;d=json.load(open('$job_file'));print(d['name'])")
    project=$(python3 -c "import json;d=json.load(open('$job_file'));print(d['project_dir'])")
    schedule=$(python3 -c "import json;d=json.load(open('$job_file'));print(d.get('cron_schedule','interval'))")
    plist_label=$(python3 -c "import json;d=json.load(open('$job_file'));print(d['plist_label'])")

    # Check if loaded
    local status_icon
    if launchctl list "$plist_label" &>/dev/null; then
      status_icon="${GREEN}●${NC}"
    else
      status_icon="${RED}○${NC}"
    fi

    echo -e "  $status_icon ${BOLD}$name${NC}"
    echo -e "    Dir:      $project"
    echo -e "    Schedule: $schedule"

    # Latest log
    local latest_log
    latest_log=$(ls -t "$LOGS_DIR"/${name}-2*.log 2>/dev/null | head -1 || true)
    if [ -n "$latest_log" ]; then
      echo -e "    Last run: $(stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$latest_log" 2>/dev/null || echo 'unknown')"
    fi
    echo ""
  done

  if [ "$found" = false ]; then
    echo "  登録されたタスクはありません"
    echo "  claude-scheduler setup で新規作成"
  fi
}

# ---- Remove Job ----
cmd_remove() {
  local job_name="$1"
  local job_file="$JOBS_DIR/$job_name.json"

  if [ ! -f "$job_file" ]; then
    error "タスクが見つかりません: $job_name"
    exit 1
  fi

  local plist_label
  plist_label=$(python3 -c "import json;d=json.load(open('$job_file'));print(d['plist_label'])")
  local plist_file="$LAUNCH_AGENTS_DIR/$plist_label.plist"

  if prompt_confirm "タスク '$job_name' を削除しますか？"; then
    launchctl unload "$plist_file" 2>/dev/null || true
    rm -f "$plist_file"
    rm -f "$JOBS_DIR/$job_name.sh"
    rm -f "$JOBS_DIR/$job_name.json"
    success "タスク '$job_name' を削除しました"

    if prompt_confirm "プロンプトファイルも削除しますか？"; then
      rm -f "$PROMPTS_DIR/$job_name.md"
      success "プロンプトファイルも削除しました"
    fi
  fi
}

# ---- Run Now ----
cmd_run() {
  local job_name="$1"
  local runner="$JOBS_DIR/$job_name.sh"

  if [ ! -f "$runner" ]; then
    error "タスクが見つかりません: $job_name"
    exit 1
  fi

  info "タスク '$job_name' を実行中..."
  bash "$runner" &
  local pid=$!
  info "バックグラウンドで実行中 (PID: $pid)"
  echo ""
  echo "ログを確認:"
  echo "  claude-scheduler logs $job_name"
  echo ""
  echo "リアルタイムで確認:"
  echo "  claude-scheduler logs $job_name --follow"
}

# ---- Edit Prompt ----
cmd_edit() {
  local job_name="$1"
  local prompt_file="$PROMPTS_DIR/$job_name.md"

  if [ ! -f "$prompt_file" ]; then
    error "プロンプトファイルが見つかりません: $prompt_file"
    exit 1
  fi

  local editor="${EDITOR:-vim}"
  "$editor" "$prompt_file"
  success "プロンプトを更新しました"
}

# ---- View Logs ----
cmd_logs() {
  local job_name="$1"
  local follow="${2:-}"

  local latest_log
  latest_log=$(ls -t "$LOGS_DIR"/${job_name}-2*.log 2>/dev/null | head -1 || true)

  if [ -z "$latest_log" ]; then
    warn "ログが見つかりません (まだ実行されていない可能性があります)"
    return
  fi

  if [ "$follow" = "--follow" ] || [ "$follow" = "-f" ]; then
    info "Watching: $latest_log (Ctrl+C で終了)"
    tail -f "$latest_log"
  else
    header "Latest log: $(basename "$latest_log")"
    cat "$latest_log"

    echo ""
    echo -e "${CYAN}全ログ一覧:${NC}"
    ls -lt "$LOGS_DIR"/${job_name}-2*.log 2>/dev/null | head -5 | while read -r line; do
      echo "  $line"
    done
  fi
}

# ---- Enable/Disable ----
cmd_enable() {
  local job_name="$1"
  local job_file="$JOBS_DIR/$job_name.json"
  [ -f "$job_file" ] || { error "タスクが見つかりません: $job_name"; exit 1; }
  local plist_label
  plist_label=$(python3 -c "import json;d=json.load(open('$job_file'));print(d['plist_label'])")
  launchctl load "$LAUNCH_AGENTS_DIR/$plist_label.plist"
  success "タスク '$job_name' を有効にしました"
}

cmd_disable() {
  local job_name="$1"
  local job_file="$JOBS_DIR/$job_name.json"
  [ -f "$job_file" ] || { error "タスクが見つかりません: $job_name"; exit 1; }
  local plist_label
  plist_label=$(python3 -c "import json;d=json.load(open('$job_file'));print(d['plist_label'])")
  launchctl unload "$LAUNCH_AGENTS_DIR/$plist_label.plist"
  success "タスク '$job_name' を無効にしました"
}

# ---- Main ----
cmd="${1:-}"
shift || true

case "$cmd" in
  setup|new|add)
    cmd_setup
    ;;
  list|ls)
    cmd_list
    ;;
  remove|rm|delete)
    [ -z "${1:-}" ] && { error "使い方: claude-scheduler remove <タスク名>"; exit 1; }
    cmd_remove "$1"
    ;;
  run|exec)
    [ -z "${1:-}" ] && { error "使い方: claude-scheduler run <タスク名>"; exit 1; }
    cmd_run "$1"
    ;;
  edit)
    [ -z "${1:-}" ] && { error "使い方: claude-scheduler edit <タスク名>"; exit 1; }
    cmd_edit "$1"
    ;;
  logs|log)
    [ -z "${1:-}" ] && { error "使い方: claude-scheduler logs <タスク名>"; exit 1; }
    cmd_logs "$1" "${2:-}"
    ;;
  enable)
    [ -z "${1:-}" ] && { error "使い方: claude-scheduler enable <タスク名>"; exit 1; }
    cmd_enable "$1"
    ;;
  disable)
    [ -z "${1:-}" ] && { error "使い方: claude-scheduler disable <タスク名>"; exit 1; }
    cmd_disable "$1"
    ;;
  help|--help|-h|"")
    header "Claude Code Scheduler"
    echo "  スケジュール実行で Claude Code の5時間ウィンドウを最大活用"
    echo ""
    echo -e "  ${BOLD}使い方:${NC} claude-scheduler <command> [args]"
    echo ""
    echo -e "  ${BOLD}コマンド:${NC}"
    echo "    setup              対話式でタスクを新規作成"
    echo "    list               登録タスク一覧"
    echo "    run <name>         今すぐ手動実行"
    echo "    edit <name>        プロンプトを編集"
    echo "    logs <name> [-f]   ログを確認 (-f でリアルタイム)"
    echo "    enable <name>      スケジュールを有効化"
    echo "    disable <name>     スケジュールを一時無効化"
    echo "    remove <name>      タスクを削除"
    echo "    help               このヘルプを表示"
    echo ""
    ;;
  *)
    error "不明なコマンド: $cmd"
    echo "claude-scheduler help でヘルプを表示"
    exit 1
    ;;
esac
