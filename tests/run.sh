#!/usr/bin/env bash
# Run all marginalis.nvim test suites headlessly.
#
#   unit       — always runs (pure helper modules only)
#   arch       — always runs (headless checks over real plugin sources)
#   invariant  — always runs (behavioral contract over real plugin/files)
#   core       — always runs (plugin only)
#   fuzz       — always runs (plugin only)
#   telescope  — runs when telescope.nvim+plenary are installed, else WARNING + skip
#   diffview   — runs when diffview.nvim is installed, else WARNING + skip
#
# Optional suites may be skipped only when their plugins are absent. Set
# REQUIRE_INTEGRATIONS=1 (as CI's integration job does) to turn a skip into a
# failure. Every suite PASSes only when its output contains "<NAME> TESTS PASSED".
set -u
cd "$(dirname "$0")/.."

REQUIRE_INTEGRATIONS="${REQUIRE_INTEGRATIONS:-0}"
fail=0
for suite in unit arch invariant core fuzz telescope diffview; do
  optional=0
  case "$suite" in
    telescope|diffview) optional=1 ;;
  esac
  cmd=(nvim --headless -u NONE -n -c "luafile tests/test_${suite}.lua")
  if [ "$optional" = 0 ]; then
    # Sync suites call qa! at the end, but an assertion error would otherwise
    # leave headless Neovim waiting until the timeout; run qa! after the chunk.
    cmd+=(-c 'qa!')
  fi
  out="$(timeout 120 "${cmd[@]}" 2>&1)"
  status=$?
  suite_up="$(printf '%s' "$suite" | tr '[:lower:]' '[:upper:]')"
  if printf '%s' "$out" | grep -qF "${suite_up} TESTS PASSED"; then
    echo "PASS  $suite"
  elif printf '%s' "$out" | grep -q "WARNING.*skipping"; then
    if [ "$optional" = 1 ] && [ "$REQUIRE_INTEGRATIONS" != 1 ]; then
      echo "SKIP  $suite  ($(printf '%s' "$out" | grep WARNING | head -1))"
    else
      echo "FAIL  $suite  (skip not allowed: optional=$optional REQUIRE_INTEGRATIONS=$REQUIRE_INTEGRATIONS)"
      printf '%s\n' "$out" | grep WARNING | head -2 | sed 's/^/  /'
      fail=1
    fi
  else
    echo "FAIL  $suite"
    if [ "$status" -eq 124 ]; then
      echo "  timeout after 120s"
    else
      diag="$(printf '%s\n' "$out" \
        | grep -E 'FAILED|E5113|E475|[Ee]rror|CRASH|VIOLATION|FAIL' | head -8)"
      if [ -z "$diag" ]; then
        diag="$(printf '%s\n' "$out" | tail -10)"
      fi
      printf '%s\n' "$diag" | sed 's/^/  /'
    fi
    fail=1
  fi
done
exit "$fail"
