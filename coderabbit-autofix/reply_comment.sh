#!/bin/bash
# reply_comment.sh - Reply to a PR review thread with a commit hash
#
# Usage:
#   ./reply_comment.sh <pr_number> <thread_id> <commit_hash> [config_file]
#
# This posts a reply to the specified review thread indicating
# which commit addressed the comment.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PR_NUMBER="${1:?Usage: reply_comment.sh <pr_number> <thread_id> <commit_hash> [config_file]}"
THREAD_ID="${2:?Missing thread_id}"
COMMIT_HASH="${3:?Missing commit_hash}"
CONFIG_FILE="${4:-$SCRIPT_DIR/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "[ERROR] Config file not found: $CONFIG_FILE" >&2
  exit 1
fi
source "$CONFIG_FILE"

REPO="${REPO_OWNER}/${REPO_NAME}"

# Use GraphQL mutation to add a reply to the review thread
MUTATION='
mutation($threadId: ID!, $body: String!) {
  addPullRequestReviewThreadReply(input: {
    pullRequestReviewThreadId: $threadId,
    body: $body
  }) {
    comment {
      id
      body
    }
  }
}
'

BODY="Addressed in ${COMMIT_HASH}"

RESULT=$(gh api graphql \
  -F threadId="$THREAD_ID" \
  -F body="$BODY" \
  -f query="$MUTATION" 2>&1) || {
  echo "[WARN] Failed to reply to thread $THREAD_ID: $RESULT" >&2
  # Non-fatal: don't exit 1, the fix was already pushed
  exit 0
}

if echo "$RESULT" | jq -e '.errors' &>/dev/null; then
  echo "[WARN] GraphQL errors replying to thread:" >&2
  echo "$RESULT" | jq '.errors' >&2
  exit 0
fi

echo "[OK] Replied to thread $THREAD_ID with commit $COMMIT_HASH"
