#!/bin/bash
# get_unresolved.sh - Fetch unresolved CodeRabbit review comments via GitHub GraphQL API
#
# Usage:
#   ./get_unresolved.sh <pr_number> [config_file]
#
# Output: JSON array of unresolved comments to stdout
# Format:
#   [
#     {
#       "threadId": "PRT_xxx",
#       "path": "src/foo.ts",
#       "line": 42,
#       "body": "Consider using...",
#       "author": "coderabbitai[bot]"
#     },
#     ...
#   ]
#
# Exit codes:
#   0 - Success (outputs JSON, may be empty array)
#   1 - Error (missing deps, API failure)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PR_NUMBER="${1:?Usage: get_unresolved.sh <pr_number> [config_file]}"
CONFIG_FILE="${2:-$SCRIPT_DIR/config.env}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "[ERROR] Config file not found: $CONFIG_FILE" >&2
  exit 1
fi
source "$CONFIG_FILE"

# Verify dependencies
for cmd in gh jq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "[ERROR] Required command not found: $cmd" >&2
    exit 1
  fi
done

REPO="${REPO_OWNER}/${REPO_NAME}"

# GraphQL query to fetch review threads and latest review status
QUERY='
query($owner: String!, $repo: String!, $prNum: Int!) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $prNum) {
      reviewThreads(first: 100) {
        nodes {
          isResolved
          id
          comments(first: 10) {
            nodes {
              author { login }
              body
              path
              line
              originalLine
            }
          }
        }
      }
      reviews(last: 20) {
        nodes {
          author { login }
          state
          submittedAt
        }
      }
    }
  }
}
'

# Execute GraphQL query via gh CLI
RESULT=$(gh api graphql \
  -F owner="$REPO_OWNER" \
  -F repo="$REPO_NAME" \
  -F prNum="$PR_NUMBER" \
  -f query="$QUERY" 2>&1) || {
  echo "[ERROR] GraphQL query failed: $RESULT" >&2
  exit 1
}

# Check for GraphQL errors
if echo "$RESULT" | jq -e '.errors' &>/dev/null; then
  echo "[ERROR] GraphQL errors:" >&2
  echo "$RESULT" | jq '.errors' >&2
  exit 1
fi

# Extract unresolved threads authored by CodeRabbit
# Filter: isResolved=false AND at least one comment by coderabbitai (with or without [bot] suffix)
echo "$RESULT" | jq '
  [
    .data.repository.pullRequest.reviewThreads.nodes[]
    | select(.isResolved == false)
    | . as $thread
    | .comments.nodes[]
    | select(.author.login == "coderabbitai[bot]" or .author.login == "coderabbitai")
    | {
        threadId: $thread.id,
        path: .path,
        line: (.line // .originalLine // 0),
        body: .body,
        author: .author.login
      }
  ]
  | unique_by(.threadId)
'
