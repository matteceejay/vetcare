#!/usr/bin/env bash
# Writes your GitHub repo (GITHUB_REPO in config.env) into the few files that need it.
# Run once after cloning, before your first push.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(grep -E '^GITHUB_REPO=' "$ROOT/config.env" | cut -d= -f2 | awk '{print $1}')"
[[ -z "$REPO" || "$REPO" == your-github-user/* ]] && { echo "Set GITHUB_REPO in config.env first"; exit 1; }
cd "$ROOT"
files=$(grep -rl --exclude-dir=.git --exclude-dir=.terraform --exclude=set-repo.sh --exclude=config.env 'your-github-user/vetcare' . || true)
OWNER="${REPO%%/*}"; NAME="${REPO##*/}"
files="$files $(grep -rl --exclude-dir=.git --exclude-dir=.terraform --exclude=set-repo.sh 'owner=your-github-user&repo=vetcare' . || true)"
for f in $(echo "$files" | tr ' ' '\n' | sort -u); do
  sed -i.bak -e "s#your-github-user/vetcare#$REPO#g" -e "s#owner=your-github-user\&repo=vetcare#owner=$OWNER\&repo=$NAME#g" "$f" && rm -f "$f.bak"
  echo "updated $f"
done
