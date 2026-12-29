#!/usr/bin/env bash
# 一遍云端检查为什么红：红了的各段在 GitHub 上的错误标注。测试段的是红的用例与原因（test_summary.py 写的），别的是那一步自己报的（如断网）。
# 合完说主干红着时列给人看（land.py），主干红了记进偶发红台账 #187（.github/workflows/red.yml）。
# 用法：red_cases.sh <run> [第几遍]
set -euo pipefail
gh api "repos/{owner}/{repo}/actions/runs/$1/${2:+attempts/$2/}jobs" --jq '.jobs[] | select(.conclusion == "failure") | .id' | while read -r job; do
  gh api "repos/{owner}/{repo}/check-runs/$job/annotations" \
    --jq '.[] | select(.annotation_level == "failure" and (.message | startswith("Process completed with exit code") | not)) | .message[:2000]'
done
