#!/usr/bin/env bash
#
# Claude Code PreToolUse hook (see .claude/settings.json): when a Claude session
# is about to run `git commit`, run the checks first and block the commit if
# they fail, so a broken change is never committed by accident. Quiet on
# success; prints the failing output on failure. Other commands pass through.
#
# (A plain .git/hooks file would not run here: git is configured with a
# company-managed global hooks directory.)

set -uo pipefail
input="$(cat)"
cmd="$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' <<<"$input" 2>/dev/null)"

# Only `git commit` (also inside `a && git commit ...`); not `git commit-tree` etc.
grep -Eq '(^|[;&|[:space:]])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+commit([[:space:]]|$)' <<<"$cmd" || exit 0

root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[[ -x "$root/scripts/check.sh" ]] || exit 0

out="$("$root/scripts/check.sh" --changed 2>&1)"
status=$?
if [[ $status -ne 0 ]]; then
  {
    echo "Commit blocked: scripts/check.sh failed. Fix the failures, then commit again."
    echo
    echo "$out" | tail -60
  } >&2
  exit 2
fi
exit 0
