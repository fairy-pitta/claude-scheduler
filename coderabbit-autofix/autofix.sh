#!/bin/bash
# autofix.sh - Main loop: fetch CodeRabbit comments, fix with Claude, push, repeat
#
# Usage:
#   ./autofix.sh <pr_number> [branch_name] [config_file]
#
# Example:
#   ./autofix.sh 42 feature/my-feature
#   ./autofix.sh 42 feature/my-feature ./config.env

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PR_NUMBER="${1:?Usage: autofix.sh <pr_number> [branch_name] [config_file]}"
BRANCH="${2:-}"
CONFIG_FILE="${3:-$SCRIPT_DIR/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "[ERROR] Config file not found: $CONFIG_FILE" >&2
  echo "  cp config.env.example config.env  # then fill in your values" >&2
  exit 1
fi
source "$CONFIG_FILE"

# ---- Verify dependencies ----
for cmd in gh jq claude git curl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "[ERROR] Required command not found: $cmd" >&2
    exit 1
  fi
done

REPO="${REPO_OWNER}/${REPO_NAME}"
LOCKFILE="/tmp/coderabbit-autofix-${REPO_OWNER}-${REPO_NAME}-${PR_NUMBER}.lock"
PROCESSED_FILE="/tmp/coderabbit-autofix-processed-${PR_NUMBER}.txt"

# ---- Lockfile: prevent concurrent runs ----
# macOS doesn't have flock, use mkdir-based lock (atomic on all filesystems)
if ! mkdir "$LOCKFILE.d" 2>/dev/null; then
  # Check if the process that created the lock is still running
  if [[ -f "$LOCKFILE.d/pid" ]]; then
    OLD_PID=$(cat "$LOCKFILE.d/pid" 2>/dev/null || echo "")
    if [[ -n "$OLD_PID" ]] && kill -0 "$OLD_PID" 2>/dev/null; then
      echo "[ERROR] Another instance is already running for PR #$PR_NUMBER (PID: $OLD_PID)" >&2
      exit 1
    fi
    # Stale lock, remove and retry
    rm -rf "$LOCKFILE.d"
    mkdir "$LOCKFILE.d" 2>/dev/null || { echo "[ERROR] Cannot acquire lock" >&2; exit 1; }
  fi
fi
echo $$ > "$LOCKFILE.d/pid"
trap 'rm -rf "$LOCKFILE.d" "$PROCESSED_FILE" /tmp/coderabbit-current-threads-$$.txt' EXIT

# ---- Initialize ----
cd "$REPO_DIR"

# Auto-detect branch from PR if not specified
if [[ -z "$BRANCH" ]]; then
  BRANCH=$(gh pr view "$PR_NUMBER" -R "$REPO" --json headRefName -q '.headRefName')
  echo "[INFO] Auto-detected branch: $BRANCH"
fi

# Ensure we're on the right branch
CURRENT_BRANCH=$(git branch --show-current)
if [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
  git checkout "$BRANCH" 2>/dev/null || git checkout -b "$BRANCH" "origin/$BRANCH"
fi

# Initialize processed threads file
touch "$PROCESSED_FILE"

notify() {
  "$SCRIPT_DIR/notify.sh" "$1" "$CONFIG_FILE" 2>/dev/null || true
}

# ---- Check if CodeRabbit has approved ----
is_approved_by_coderabbit() {
  local result
  result=$("$SCRIPT_DIR/get_unresolved.sh" "$PR_NUMBER" "$CONFIG_FILE" 2>/dev/null) || return 1

  # Get review status via gh
  local reviews
  reviews=$(gh api graphql \
    -F owner="$REPO_OWNER" \
    -F repo="$REPO_NAME" \
    -F prNum="$PR_NUMBER" \
    -f query='
      query($owner: String!, $repo: String!, $prNum: Int!) {
        repository(owner: $owner, name: $repo) {
          pullRequest(number: $prNum) {
            reviews(last: 20) {
              nodes {
                author { login }
                state
              }
            }
          }
        }
      }
    ' 2>/dev/null) || return 1

  # Check if the latest CodeRabbit review is APPROVED
  local latest_state
  latest_state=$(echo "$reviews" | jq -r '
    [
      .data.repository.pullRequest.reviews.nodes[]
      | select(.author.login == "coderabbitai[bot]" or .author.login == "coderabbitai")
    ] | last | .state // "NONE"
  ')

  [[ "$latest_state" == "APPROVED" ]]
}

# ---- Has CodeRabbit finished reviewing? ----
# Check if the latest CodeRabbit comment/review is recent enough to consider "done"
has_coderabbit_reviewed_latest_push() {
  local latest_push_time
  latest_push_time=$(git log -1 --format='%cI' 2>/dev/null) || return 1

  local reviews
  reviews=$(gh api "repos/$REPO/pulls/$PR_NUMBER/reviews" --paginate 2>/dev/null) || return 1

  local latest_review_time
  latest_review_time=$(echo "$reviews" | jq -r '
    [
      .[]
      | select(.user.login == "coderabbitai[bot]" or .user.login == "coderabbitai")
      | .submitted_at
    ] | last // ""
  ')

  if [[ -z "$latest_review_time" ]]; then
    return 1
  fi

  # Compare: review should be after the latest push
  local push_epoch review_epoch
  push_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S" "${latest_push_time%%+*}" "+%s" 2>/dev/null) || \
    push_epoch=$(date -d "$latest_push_time" "+%s" 2>/dev/null) || return 1
  review_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S" "${latest_review_time%%Z*}" "+%s" 2>/dev/null) || \
    review_epoch=$(date -d "$latest_review_time" "+%s" 2>/dev/null) || return 1

  [[ "$review_epoch" -ge "$push_epoch" ]]
}

# ---- Main Loop ----
retry=0
prev_comment_count=0

echo "======================================"
echo " CodeRabbit Auto-Fix"
echo " PR: ${REPO}#${PR_NUMBER}"
echo " Branch: ${BRANCH}"
echo " Max retries: ${MAX_RETRIES}"
echo " Interval: ${INTERVAL}s"
echo "======================================"
echo ""

notify "CodeRabbit Auto-Fix started for ${REPO}#${PR_NUMBER} on branch ${BRANCH}"

while [[ $retry -lt $MAX_RETRIES ]]; do
  echo "[$(date '+%H:%M:%S')] === Iteration $((retry + 1))/$MAX_RETRIES ==="

  # Pull latest changes (with conflict detection)
  echo "[INFO] Pulling latest changes..."
  if ! git pull origin "$BRANCH" --no-edit 2>&1; then
    # Check for merge conflict
    if git diff --name-only --diff-filter=U | grep -q .; then
      echo "[ERROR] Merge conflict detected. Aborting auto-fix." >&2
      notify "CONFLICT: Auto-fix stopped for ${REPO}#${PR_NUMBER}. Merge conflict detected, manual resolution required."
      git merge --abort 2>/dev/null || true
      exit 1
    fi
    echo "[WARN] git pull failed, continuing with local state"
  fi

  # 1. Check if CodeRabbit has approved
  if is_approved_by_coderabbit; then
    echo "[OK] CodeRabbit has approved the PR!"
    notify "CodeRabbit APPROVED ${REPO}#${PR_NUMBER}! Auto-fix complete."
    exit 0
  fi

  # 2. Get unresolved comments
  echo "[INFO] Fetching unresolved CodeRabbit comments..."
  COMMENTS=$("$SCRIPT_DIR/get_unresolved.sh" "$PR_NUMBER" "$CONFIG_FILE" 2>/dev/null) || {
    echo "[WARN] Failed to fetch comments, retrying next iteration"
    retry=$((retry + 1))
    sleep "$INTERVAL"
    continue
  }

  COUNT=$(echo "$COMMENTS" | jq 'length')
  echo "[INFO] Found $COUNT unresolved comment(s)"

  # 3. No unresolved comments
  if [[ "$COUNT" -eq 0 ]]; then
    if [[ "$prev_comment_count" -eq 0 ]] && has_coderabbit_reviewed_latest_push; then
      # CodeRabbit has reviewed and found nothing - request full review to confirm
      echo "[INFO] No comments after review, requesting full review..."
      gh pr comment "$PR_NUMBER" -R "$REPO" -b "@coderabbitai full review"
    else
      echo "[INFO] Waiting for CodeRabbit to finish reviewing..."
    fi
    prev_comment_count=0
    retry=$((retry + 1))
    sleep "$INTERVAL"
    continue
  fi

  # 4. Process each comment
  # Use process substitution to avoid subshell (pipe creates subshell where variable changes are lost)
  CURRENT_THREADS_FILE="/tmp/coderabbit-current-threads-$$.txt"
  rm -f "$CURRENT_THREADS_FILE"

  while IFS= read -r comment; do
    THREAD_ID=$(echo "$comment" | jq -r '.threadId')
    FILE_PATH=$(echo "$comment" | jq -r '.path')
    LINE=$(echo "$comment" | jq -r '.line')
    BODY=$(echo "$comment" | jq -r '.body')

    # Skip if already processed in a previous iteration
    if grep -qF "$THREAD_ID" "$PROCESSED_FILE" 2>/dev/null; then
      echo "[SKIP] Thread $THREAD_ID already attempted, notifying human"
      notify "NEEDS HUMAN REVIEW (retry failed): ${FILE_PATH}:${LINE} in ${REPO}#${PR_NUMBER}

Comment: ${BODY:0:500}"
      continue
    fi

    echo ""
    echo "[FIX] Processing: $FILE_PATH (L$LINE)"
    echo "  Comment: ${BODY:0:200}..."

    # Run Claude Code to fix the issue
    CLAUDE_RESULT=$(claude -p "You are fixing a CodeRabbit review comment on a pull request.

File: $FILE_PATH (line $LINE)
Review comment:
$BODY

Instructions:
- Read the file and understand the context around line $LINE
- Apply the fix suggested by the review comment
- Only modify what is necessary to address this specific comment
- If you cannot confidently fix this issue, output exactly: NEED_HUMAN_REVIEW
- Do not modify unrelated code" \
      --allowedTools "Bash(git:*),Edit,Read,Glob,Grep" \
      --max-turns "$CLAUDE_MAX_TURNS" 2>&1) || true

    # Check if Claude flagged for human review
    if echo "$CLAUDE_RESULT" | grep -qF "NEED_HUMAN_REVIEW"; then
      echo "[HUMAN] Claude needs human review for $FILE_PATH:$LINE"
      notify "NEEDS HUMAN REVIEW: ${FILE_PATH}:${LINE} in ${REPO}#${PR_NUMBER}

Comment: ${BODY:0:500}"
    fi

    # Record this thread as processed
    echo "$THREAD_ID" >> "$PROCESSED_FILE"
    echo "$THREAD_ID" >> "$CURRENT_THREADS_FILE"

  done < <(echo "$COMMENTS" | jq -c '.[]')

  # 5. Check if any files were modified
  CHANGED_FILES=$(git diff --name-only 2>/dev/null || true)

  if [[ -z "$CHANGED_FILES" ]]; then
    echo "[INFO] No file changes after processing comments"
    prev_comment_count=$COUNT
    retry=$((retry + 1))
    sleep "$INTERVAL"
    continue
  fi

  echo ""
  echo "[INFO] Modified files:"
  echo "$CHANGED_FILES" | while read -r f; do echo "  - $f"; done

  # 6. Stage only modified files (not git add -A)
  echo "$CHANGED_FILES" | xargs git add

  # Also add any new files that Claude may have created (but not hidden/config files)
  git diff --cached --name-only --diff-filter=A 2>/dev/null | while read -r f; do
    echo "  + $f (new)"
  done

  # Commit
  COMMIT_MSG="fix: address CodeRabbit review comments

Auto-fixed by coderabbit-autofix for PR #${PR_NUMBER}
Iteration: $((retry + 1))/$MAX_RETRIES"

  if git diff --cached --quiet; then
    echo "[INFO] Nothing staged to commit"
  else
    git commit -m "$COMMIT_MSG"
    COMMIT_HASH=$(git rev-parse --short HEAD)
    echo "[OK] Committed: $COMMIT_HASH"

    # Push
    if ! git push origin "$BRANCH" 2>&1; then
      echo "[WARN] Push failed, retrying..."
      sleep 2
      git pull origin "$BRANCH" --rebase --no-edit 2>/dev/null || true
      git push origin "$BRANCH" 2>&1 || {
        echo "[ERROR] Push failed after retry" >&2
        notify "Push failed for ${REPO}#${PR_NUMBER}. Manual intervention needed."
        exit 1
      }
    fi

    echo "[OK] Pushed to $BRANCH"

    # 7. Reply to each processed thread with commit hash
    if [[ -f "$CURRENT_THREADS_FILE" ]]; then
      while IFS= read -r tid; do
        "$SCRIPT_DIR/reply_comment.sh" "$PR_NUMBER" "$tid" "$COMMIT_HASH" "$CONFIG_FILE" || true
      done < "$CURRENT_THREADS_FILE"
      rm -f "$CURRENT_THREADS_FILE"
    fi

    notify "Pushed fix ($COMMIT_HASH) for ${REPO}#${PR_NUMBER}. Waiting for CodeRabbit re-review..."
  fi

  prev_comment_count=$COUNT
  retry=$((retry + 1))

  if [[ $retry -lt $MAX_RETRIES ]]; then
    echo "[INFO] Waiting ${INTERVAL}s for CodeRabbit to re-review..."
    sleep "$INTERVAL"
  fi
done

echo ""
echo "[WARN] Max retries ($MAX_RETRIES) reached."
notify "AUTO-FIX TIMEOUT: ${REPO}#${PR_NUMBER} reached max retries ($MAX_RETRIES). Manual review needed.

PR: https://github.com/${REPO}/pull/${PR_NUMBER}"
exit 1
