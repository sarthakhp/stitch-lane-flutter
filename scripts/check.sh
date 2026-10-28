#!/usr/bin/env bash
#
# check.sh — the one command that must pass before code is committed or pushed.
#
#   scripts/check.sh            everything (about a minute)
#   scripts/check.sh --changed  only the parts with uncommitted changes
#                               (what the Claude commit hook runs)
#
# App: static analysis + the whole test suite (unit, widget, integration on a
# real SQLite database, the AI agent with a scripted model). Worker: type
# check + pricing/allowance tests. No network, no keys, no phone needed.
#
# The real-model evals are deliberately NOT part of this (they cost money and
# need a key): see test/genie/live and CLAUDE.md.

set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

run_app=1
run_worker=1
if [[ "${1:-}" == "--changed" ]]; then
  changed="$(git status --porcelain | awk '{print $NF}')"
  run_app=0
  run_worker=0
  grep -q '^app/' <<<"$changed" && run_app=1
  grep -q '^backend/wallet-worker/' <<<"$changed" && run_worker=1
  if [[ $run_app -eq 0 && $run_worker -eq 0 ]]; then
    echo "check: no app or worker changes, nothing to check"
    exit 0
  fi
fi

failed=()
step() {
  local name="$1"; shift
  echo "── $name"
  if "$@"; then echo "   ok"; else echo "   FAILED: $name"; failed+=("$name"); fi
}

if [[ $run_app -eq 1 ]]; then
  step "flutter analyze" bash -c 'cd app && flutter analyze --no-fatal-infos'
  # The ~300 MB memory test (--tags heavy) is left to CI and manual runs.
  step "flutter test"    bash -c 'cd app && flutter test -x heavy'
fi

if [[ $run_worker -eq 1 ]]; then
  [[ -d backend/wallet-worker/node_modules ]] || (cd backend/wallet-worker && npm ci --silent)
  step "worker typecheck" bash -c 'cd backend/wallet-worker && npm run --silent typecheck'
  step "worker tests"     bash -c 'cd backend/wallet-worker && npm test --silent'
fi

if (( ${#failed[@]} )); then
  echo
  echo "check FAILED: ${failed[*]}"
  exit 1
fi
echo
echo "check passed"
