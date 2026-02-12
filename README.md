# Claude Scheduler

macOS の launchd を使って [Claude Code](https://docs.anthropic.com/en/docs/claude-code) をスケジュール実行するツール。

A tool to schedule [Claude Code](https://docs.anthropic.com/en/docs/claude-code) tasks on macOS using launchd.

## Features

- 対話式セットアップでタスクを簡単に登録
- launchd による定期実行（毎日 / 曜日指定 / N時間ごと）
- ツール権限を3段階で設定（読み取り専用 / 標準 / フル）
- macOS 通知サポート
- ログ管理（自動ローテーション 30日）

## Requirements

- macOS
- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code) (`claude` command)
- Python 3 (macOS 標準搭載)

## Install

```bash
git clone https://github.com/fairy-pitta/claude-scheduler.git
cd claude-scheduler
./install.sh
```

`~/.claude/scheduler/` にスクリプトをコピーし、`~/bin/claude-scheduler` にシンボリックリンクを作成します。

## Usage

### Create a task / タスク作成

```bash
claude-scheduler setup
```

対話式で以下を設定します:

1. タスク名
2. プロジェクトディレクトリ
3. スケジュール（毎日・曜日指定・間隔）
4. 実行するプロンプト
5. ツール権限
6. 通知の有無
7. 最大ターン数

### Commands / コマンド一覧

| Command                             | Description                      |
| ----------------------------------- | -------------------------------- |
| `claude-scheduler setup`            | 対話式でタスクを新規作成         |
| `claude-scheduler list`             | 登録タスク一覧                   |
| `claude-scheduler run <name>`       | 今すぐ手動実行                   |
| `claude-scheduler edit <name>`      | プロンプトを編集                 |
| `claude-scheduler logs <name> [-f]` | ログを確認 (`-f` でリアルタイム) |
| `claude-scheduler enable <name>`    | スケジュールを有効化             |
| `claude-scheduler disable <name>`   | スケジュールを一時無効化         |
| `claude-scheduler remove <name>`    | タスクを削除                     |
| `claude-scheduler help`             | ヘルプを表示                     |

### Example / 使用例

```bash
# 毎朝5時にテストを実行
claude-scheduler setup
# -> タスク名: morning-tests
# -> プロジェクト: /path/to/project
# -> スケジュール: 毎日 05:00
# -> プロンプト: "テストを実行し、失敗があれば修正してください。"

# ログを確認
claude-scheduler logs morning-tests

# リアルタイムでログを追跡
claude-scheduler logs morning-tests -f
```

## How It Works

1. `setup` で対話式にタスクを設定
2. プロンプトファイル (`~/.claude/scheduler/prompts/<name>.md`) を生成
3. 実行スクリプト (`~/.claude/scheduler/jobs/<name>.sh`) を生成
4. macOS launchd の plist を作成・登録
5. スケジュール時刻に `claude -p "<prompt>"` を自動実行
6. 結果は `~/.claude/scheduler/logs/` に保存

## Uninstall

```bash
cd claude-scheduler
./uninstall.sh
```

## License

MIT
