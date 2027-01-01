#!/usr/bin/env bash
# 一遍云端检查为什么红：红了的各段在 GitHub 上的错误标注。测试段的是红的用例与原因（test_summary.py 写的），别的是那一步自己报的（如断网）。
# 各家 Agent 的最新版没过测试（agents.yml）时，合完列给人看（land.py）。
# 用法：red_cases.sh <run>
set -euo pipefail
gh api "repos/{owner}/{repo}/actions/runs/$1/jobs" --jq '.jobs[] | select(.conclusion == "failure") | .id' | while read -r job; do
  gh api "repos/{owner}/{repo}/check-runs/$job/annotations" \
    --jq '.[] | select(.annotation_level == "failure" and (.message | startswith("Process completed with exit code") | not)) | .message[:2000]'
done
