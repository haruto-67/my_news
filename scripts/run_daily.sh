#!/usr/bin/env bash
# 毎朝cronから起動される一連の処理:
#   collect + collect_x(grok) -> curate(claude -p) -> fetch_images -> data/*.json -> git push -> Discord通知
#
# 失敗時はその場で終了する（set -e）。リトライは行わない
# （未確定事項: cron実行失敗時のリトライ/通知は将来の改善課題）。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# .env（CLAUDE_CODE_OAUTH_TOKEN等）をcurate.py等のサブプロセスにも
# 継承させるため、ここで環境変数として読み込んでおく（.envはgit管理外）。
if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  source .env
  set +a
fi

VENV_PYTHON="$ROOT_DIR/.venv/bin/python"
DATE="$(date +%F)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

ARTICLES_JSON="$WORK_DIR/articles.json"
X_POSTS_JSON="$WORK_DIR/x_posts.json"
DIGEST_JSON="$ROOT_DIR/data/$DATE.json"

echo "[run_daily] === $DATE 開始 ==="

echo "[run_daily] git pull (feeds.yml等の設定変更を反映)..."
git pull --ff-only origin main

echo "[run_daily] collect..."
"$VENV_PYTHON" scripts/collect.py --hours 24 --out "$ARTICLES_JSON"

echo "[run_daily] collect_x (grokでXを検索)..."
# Xが調べられなくても配信は続ける
"$VENV_PYTHON" scripts/collect_x.py --out "$X_POSTS_JSON" || echo "[run_daily] WARN: collect_x failed"

echo "[run_daily] curate (claude -p)..."
"$VENV_PYTHON" scripts/curate.py --in "$ARTICLES_JSON" --x "$X_POSTS_JSON" --date "$DATE" --out "$DIGEST_JSON"

echo "[run_daily] fetch_images (元記事のOGP画像)..."
# 写真が取れなくても配信は続ける
"$VENV_PYTHON" scripts/fetch_images.py "$DIGEST_JSON" || echo "[run_daily] WARN: fetch_images failed"

echo "[run_daily] update data/index.json..."
"$VENV_PYTHON" scripts/build_index.py

echo "[run_daily] git commit & push..."
git add "data/$DATE.json" data/index.json data/state/seen.json
if git diff --cached --quiet; then
  echo "[run_daily] no changes to commit"
else
  git commit -m "Add digest for $DATE"
  git push origin main
fi

echo "[run_daily] Discord通知..."
"$VENV_PYTHON" scripts/notify_discord.py "$DIGEST_JSON"

echo "[run_daily] === $DATE 完了 ==="
