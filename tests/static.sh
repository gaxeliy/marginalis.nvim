#!/usr/bin/env bash
# Static analysis (LuaLS) over the plugin modules.
#
# Requires lua-language-server in PATH (or set LUA_LS to its executable) and
# Neovim (its runtime Lua definitions are used for the `vim` API types).
# A missing lua-language-server is an error (not a silent green skip); install
# it or point LUA_LS at it before running this check.
set -u
cd "$(dirname "$0")/.."

LUA_LS="${LUA_LS:-lua-language-server}"
if [ ! -x "$LUA_LS" ] && ! command -v "$LUA_LS" >/dev/null 2>&1; then
  echo "ERROR: lua-language-server not found — install it or set LUA_LS" >&2
  exit 1
fi

if [ -z "${VIMRUNTIME:-}" ] && command -v nvim >/dev/null 2>&1; then
  VIMRUNTIME="$(nvim --headless -u NONE -n -c 'lua io.stdout:write(vim.env.VIMRUNTIME or "")' -c 'qa!' 2>/dev/null || true)"
fi
export VIMRUNTIME

LOG_DIR="$(mktemp -d /tmp/marginalis_luals.XXXXXX)"
trap 'rm -rf "$LOG_DIR"' EXIT

"$LUA_LS" \
  --configpath="$PWD/.luarc.json" \
  --check="$PWD/lua" \
  --checklevel=Warning \
  --logpath="$LOG_DIR" \
  --check_format=pretty
