#!/usr/bin/env bash
# Copy results/ onto the `results` branch. Never force-pushes.
set -euo pipefail
[ -d results ] || { echo "no results"; exit 0; }
git config user.name "OpenBot"
git config user.email "335604065+openbotgit[bot]@users.noreply.github.com"
wt=$(mktemp -d)/wt
if git fetch -q origin results 2>/dev/null; then
  git worktree add -q "$wt" FETCH_HEAD
else
  git worktree add -q --detach "$wt"
  git -C "$wt" checkout -q --orphan results
  git -C "$wt" rm -rqf . || true
fi
mkdir -p "$wt/runs"
cp -r results/. "$wt/runs/"
git -C "$wt" add runs
git -C "$wt" commit -qm "gate results ${GITHUB_RUN_ID:-local}

Co-authored-by: OpenBot <335604065+openbotgit[bot]@users.noreply.github.com>"
git -C "$wt" push -q origin HEAD:results
