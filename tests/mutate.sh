#!/usr/bin/env bash
# Mutation testing for marginalis.nvim — homegrown, no frameworks.
#
# For each mutation below: apply it to its target module, run the hermetic
# suite set (unit, arch, invariant, core), and EXPECT failure. A mutation that
# SURVIVES means no test pins the mutated behavior — a coverage hole (or a
# test that passes regardless).
#
# Mutation spec: name|description|old|new|nth-occurrence (default 1)|file
# `file` is optional and relative to the repo root (default: lua/marginalis/init.lua).
# Placeholders: %Q -> '   %D -> "
#
# Usage: tests/mutate.sh [mutation-name ...]   (default: all)
set -u
cd "$(dirname "$0")/.."

BACKUP_DIR="$(mktemp -d /tmp/marginalis_lua_backup.XXXXXX)"
cp -a lua/marginalis/. "$BACKUP_DIR/"
restore() { cp -a "$BACKUP_DIR/." lua/marginalis/; }
trap 'restore; rm -rf "$BACKUP_DIR"' EXIT

MUTATIONS=(
  'virt_lines_above|range text placed above the range end again|virt_lines_above = false|virt_lines_above = true|1|lua/marginalis/render.lua'
  'virt_lines_above_comment|comment text placed above the line again (comment extmark)|virt_lines_above = false|virt_lines_above = true|2|lua/marginalis/render.lua'
  'range_tint|range tint highlight dropped|end_row = end_line,|end_row = line - 1,|1|lua/marginalis/render.lua'
  'range_text|range note text moved from below the range end back to the anchor line|range_ns, end_line - 1, 0, {|range_ns, line - 1, 0, {|1|lua/marginalis/render.lua'
  'range_text_dropped|range note text extmark loses its content|virt_lines = build_virt_lines(text, line, end_line),|virt_lines = {},|1|lua/marginalis/render.lua'
  'range_signs|continuation signs dropped|sign_text = %Q│%Q|sign_text = %Q%Q|1|lua/marginalis/render.lua'
  'range_priority|range markers stop yielding (priority raised)|RANGE_PRIORITY = 1|RANGE_PRIORITY = 100|1|lua/marginalis/render.lua'
  'sign_hl|sign highlight group dropped|sign_hl_group = visible and %QMarginalisSign%Q or nil|sign_hl_group = nil|1|lua/marginalis/render.lua'
  'self_heal|live extmarks stop re-creating/updating missing store entries|if not e then|if false then|1|lua/marginalis/store.lua'
  'dup_refusal|one-note-per-line refusal removed|if m[2] == line - 1 then|if false then|1|lua/marginalis/comments.lua'
  'no_warn|clipboard warning never fires|if not has_provider then|if false then|1'
  'no_fallback|unnamed-register fallback write removed|vim.fn.setreg(%Q%D%Q, text)|do end|1|lua/marginalis/clipboard.lua'
  'anchor_fallback|anchor-miss fallback reports a match and overwrites the anchor|return wanted, false|return wanted, true|2|lua/marginalis/anchor.lua'
  'eof_clamp|EOF clamp removed|line = math.max(1, math.min(line, line_count))|line = line|1|lua/marginalis/comments.lua'
  'end_line_clamp|end_line < line clamp at load removed|local end_line = fmt.clamp_end_line(line, to_integer(e.end_line, line))|local end_line = to_integer(e.end_line, line)|1|lua/marginalis/store.lua'
  'uid_reassign|uid == 0 reassignment removed|if uid == 0 then|if false then|1|lua/marginalis/store.lua'
  'version_check|version validation removed|data.version ~= 1|false|1|lua/marginalis/store.lua'
  'unmap|stale mapping cleanup removed|pcall(vim.keymap.del, mk[1], mk[2])|do end|1'
  'edit_interrupt|edit_comment interrupt guard removed|if not ok or new_text == CANCEL|if new_text == CANCEL|1|lua/marginalis/comments.lua'
  'always_visible|hidden state ignored on restore|not state.hidden[e.uid]|true|1|lua/marginalis/comments.lua'
  'on_hover|on_hover autocmd branch removed|if type(cfg.preview) == %Qtable%Q and cfg.preview.on_hover then|if false then|1'
  'preview_cap|20-line preview content cap removed|math.min(#content, 20)|#content|1|lua/marginalis/preview.lua'
  'rb_guard|unsaved review edits guard removed|if vim.bo[rb].modified then|if false then|1|lua/marginalis/review.lua'
  'rb_copy|copy_review stops sending content|clipboard.copy(table.concat(ls, %Q\n%Q), true)|false|1|lua/marginalis/review.lua'
  'empty_dict|empty-store object encoding broken|vim.empty_dict()|{}|1|lua/marginalis/store.lua'
  'custom_provider|g:clipboard check removed|local configured = vim.g.clipboard|local configured = nil|1|lua/marginalis/clipboard.lua'
  'project_scope|collection no longer scoped to the project root|if paths.in_project(c.abspath, root) then|if true then|1|lua/marginalis/comments.lua'
  'clear_project_partial|project wipe deletes only the first live comment|render.delete_comment(bufnr, m[1])|if m == marks[1] then render.delete_comment(bufnr, m[1]) end|1|lua/marginalis/comments.lua'
  'clear_project_no_warn|wipe on an empty project no longer warns|if removed == 0 then|if false then|1|lua/marginalis/comments.lua'
  'anchor_window|anchor search limited back to +/-25 lines|for i = 1, #trimmed do|for i = math.max(1, wanted - 25), math.min(#trimmed, wanted + 25) do|1|lua/marginalis/anchor.lua'
  'context_score|anchor context score ignored in selection|score > best_score|false|1|lua/marginalis/anchor.lua'
  'context_save|add_comment stops storing anchor context|local before, after = anchor.context(bufnr, line)|local before, after = {}, {}|1|lua/marginalis/comments.lua'
  'load_context|stored anchor context dropped on store load|for _, s in ipairs(value) do|for _, s in ipairs({}) do|1|lua/marginalis/store.lua'
  'anchor_tie|nearest tie-break removed|or (score == best_score and dist < best_dist) then|or false then|1|lua/marginalis/anchor.lua'
  'blank_anchor|blank-line anchors treated as missing again|if anchor == nil then return wanted, false end|if not anchor or anchor == %Q%Q then return wanted, false end|1|lua/marginalis/anchor.lua'
  'unanchor_flag|failed-restore protection flag dropped|state.unanchored[e.uid] = true|state.unanchored[e.uid] = nil|1|lua/marginalis/comments.lua'
  'send_only_opencode|OpenCode-only candidate filter removed|program == OPENCODE_AGENT|program ~= nil|1|lua/marginalis/herdr.lua'
  'send_self_exclude|own terminal no longer excluded from candidates|t.address ~= self_id|t.address ~= nil|1|lua/marginalis/herdr.lua'
  'send_subagent|sub-agent exclusion (parent check) removed|local is_subagent = type(detail.parent) == %Qstring%Q and detail.parent ~= %Q%Q|local is_subagent = false|1|lua/marginalis/herdr.lua'
  'send_parent_nil|JSON-null parent treated as sub-agent|local is_subagent = type(detail.parent) == %Qstring%Q and detail.parent ~= %Q%Q|local is_subagent = detail.parent ~= nil|1|lua/marginalis/herdr.lua'
  'send_space_filter|same-space candidate check removed|if dspace == space then|if true then|1|lua/marginalis/herdr.lua'
  'send_tab_priority|same-tab preference ignored|local pool = #in_tab > 0 and in_tab or in_space|local pool = in_space|1|lua/marginalis/herdr.lua'
  'send_tab_split|tab candidates mixed into the space pool|local list = (dtab ~= nil and dtab == tab) and in_tab or in_space|local list = in_space|1|lua/marginalis/herdr.lua'
  'send_delete_success|successful send stops removing notes|pcall(on_sent, c)|pcall(function() end, c)|1|lua/marginalis/herdr.lua'
  'send_no_env|missing HC_TERMINAL_ID guard removed|if not self_id or self_id == %Q%Q then|if false then|1|lua/marginalis/herdr.lua'
  'send_result_check|send failure result treated as success|if not send_err then|if true then|1|lua/marginalis/herdr.lua'
  'migration_fallback|legacy store fallback removed|if st == nil and not stat_bad and legacy_json_path then|if false then|1|lua/marginalis/store.lua'
  'migration_new_wins|existing new store no longer wins over legacy|if st == nil and not stat_bad and legacy_json_path then|if legacy_json_path then|1|lua/marginalis/store.lua'
  'migration_mark|legacy store no longer marked .migrated|local migrated = legacy_json_path .. %Q.migrated%Q|local migrated = legacy_json_path|1|lua/marginalis/store.lua'
  'cursor_range_match|range notes no longer match cursor lines below the anchor|if line > anchor_line and line <= end_line|if line > anchor_line and false|1|lua/marginalis/comments.lua'
  'cursor_overlap_nearest|overlapping ranges pick the farthest anchor instead of the nearest|and (best_anchor == nil or anchor_line > best_anchor) then|and (best_anchor == nil or anchor_line < best_anchor) then|1|lua/marginalis/comments.lua'
  'cursor_edit_anchor|edit from a range line re-anchors the note at the cursor|render.render_extmark(bufnr, id, anchor_line, end_line, new_text, not state.hidden[id])|render.render_extmark(bufnr, id, cursor_line, end_line, new_text, not state.hidden[id])|1|lua/marginalis/comments.lua'
  'cursor_preview_range|preview header uses cursor line instead of anchor line|local range = fmt.range_label(anchor_line, end_line)|local range = fmt.range_label(line, end_line)|1|lua/marginalis/preview.lua'
  'cursor_send_range|send from a range line exports cursor line as note start|line = anchor_line,|line = line,|1|lua/marginalis/comments.lua'
  'add_comment_cursor_guard|add_comment duplicate refusal treats range lines as occupied|if find_comment_at_line(bufnr, line) then|if find_comment_for_cursor(bufnr, line) then|1|lua/marginalis/comments.lua'
  'store_encode_version|encoded store writes version 2|version = 1,|version = 2,|1|lua/marginalis/store.lua'
  'store_write_backup|.bak backup write dropped|if prev and #prev > 0 then|if false then|1|lua/marginalis/store.lua'
  'store_unreadable|unreadable store bytes no longer preserved|out:write(raw)|nil|1|lua/marginalis/store.lua'
  'store_load_reset|store load stops resetting in-memory files|state.files = {}|do end|1|lua/marginalis/store.lua'
  'store_merge_append|merge overwrites an existing path instead of appending|if state.files[path] == nil then|if true then|1|lua/marginalis/store.lua'
  'store_clean_keep_last|clean_context ignores keep_last|local first = keep_last and (#vals - anchor.CONTEXT + 1) or 1|local first = 1|1|lua/marginalis/store.lua'
  'format_range_label|range_label drops the end line|return end_line > line and (line .. %Q-%Q .. end_line) or tostring(line)|return tostring(line)|1|lua/marginalis/format.lua'
  'format_single_line|single_line stops collapsing newlines|return (text:gsub(%Q[\r\n]+%Q, %Q %Q))|return text|1|lua/marginalis/format.lua'
  'format_clamp|clamp_end_line stops clamping end_line up to line|return math.max(line, end_line)|return end_line|1|lua/marginalis/format.lua'
  'path_in_project_boundary|project prefix check loses separator boundary|return path == root or path:sub(1, #root + 1) == root .. %Q/%Q|return path == root or path:sub(1, #root) == root|1|lua/marginalis/path.lua'
  'path_normal_buftype|normal-buffer check ignores buftype|if vim.bo[bufnr].buftype ~= %Q%Q then return false end|if false then return false end|1|lua/marginalis/path.lua'
  'anchor_context_window|anchor context forgets lines before the anchor|local from = math.max(1, line - M.CONTEXT)|local from = line|1|lua/marginalis/anchor.lua'
  'export_context_implies_code|context_lines no longer includes code lines|local want_code = opts.include_code or context_lines > 0|local want_code = opts.include_code|1|lua/marginalis/export.lua'
  'herdr_first_string_empty|first_string accepts empty strings|if type(v) == %Qstring%Q and v ~= %Q%Q then return v end|if type(v) == %Qstring%Q then return v end|1|lua/marginalis/herdr.lua'
  'collection_sort_paths|collection sorting loses path comparison|if a.abspath ~= b.abspath then return a.abspath < b.abspath end|if false then return a.abspath < b.abspath end|1|lua/marginalis/comments.lua'
  'store_index_update|store index stops tracking newly added entries|by_uid[entry.uid] = entry|do end|1|lua/marginalis/store.lua'
  'batch_no_coalesce|persist batching no longer defers marks inside a batch|if persist_depth > 0 then|if false then|1|lua/marginalis/state.lua'
  'batch_lost_flush|persist batch end never schedules the coalesced write|if persist_depth == 0 and persist_dirty then|if false then|1|lua/marginalis/state.lua'
  'getter_skips_sync|public getter stops syncing live extmarks into the store|  sync_live_comments()|  do end|1|lua/marginalis/comments.lua'
  'buffer_delete_hidden_cleanup|bdelete stops clearing hidden state|if clear_hidden then M.hidden[uid] = nil end|if false then M.hidden[uid] = nil end|1|lua/marginalis/state.lua'
  'buffer_state_range_cleanup|buffer reset stops clearing range_marks|M.range_marks[bufnr] = nil|do end|1|lua/marginalis/state.lua'
  'reconcile_stale_comments|re-setup keeps stale payloads for removed comments|if not live_uids[uid] then M.comment_data[uid] = nil end|if false then M.comment_data[uid] = nil end|1|lua/marginalis/state.lua'
  'cancel_timer_skip|pending debounce timer is not stopped|pcall(vim.uv.timer_stop, persist_timer)|do end|2|lua/marginalis/state.lua'
  'setup_no_flush_old|re-setup stops flushing pending changes to the old store|if write_pending and had_pending then|if false then|1|lua/marginalis/state.lua'
  'setup_skip_teardown|re-setup skips persist/UI teardown|if re_setup then|if false then|1'
  'reconcile_no_prune_hidden|re-setup stops pruning stale hidden uids|if not allowed_hidden[uid] then M.hidden[uid] = nil end|if false then M.hidden[uid] = nil end|1|lua/marginalis/state.lua'
  'clipboard_invalid_table|invalid g:clipboard table counted as a provider|if not (has_plus_mapping(configured.copy) and has_plus_mapping(configured.paste)) then|if false then|1|lua/marginalis/clipboard.lua'
  'range_live_shift|range end stops following anchor moves|local delta = line - payload.line|local delta = 0|1|lua/marginalis/comments.lua'
  'uid_collision_remap|live/store uid collision remap removed|if store_uids[item.uid] ~= nil then|if false then|1|lua/marginalis/comments.lua'
  'store_bak_validate|corrupt current store overwrites valid .bak|local prev_files = prev_ok and M.extract_files(prev_data) or nil|local prev_files = true|1|lua/marginalis/store.lua'
  'review_unload_reuse|review buffer no longer reused after bunload|rb = find_review_buffer()|rb = nil|2|lua/marginalis/review.lua'
  'review_close_hidden|close_review stops finding hidden unloaded buffer|rb = find_review_buffer()|rb = nil|1|lua/marginalis/review.lua'
  'herdr_send_timeout|hc send loses its timeout|{ text = true, timeout = HC_TIMEOUT_MS },|{ text = true },|1|lua/marginalis/herdr.lua'
  'herdr_snapshot_guard|edited note deleted after async send|if payload ~= nil and payload.text ~= c.text then return end|if false then return end|1|lua/marginalis/comments.lua'
  'root_relative_normalize|relative project_root left unnormalized|local root = vim.fs.normalize(vim.fn.fnamemodify(raw_root, %Q:p%Q))|local root = raw_root|1|lua/marginalis/init.lua'
)

run_suite() { # suite marker
  local out status
  out="$(timeout 30 nvim --headless -u NONE -n \
    -c "luafile tests/test_$1.lua" -c 'qa!' 2>&1)"
  status=$?
  if printf '%s' "$out" | grep -qF "$2"; then return 0; fi
  if [ "$status" -eq 124 ]; then
    echo "TIMEOUT tests/test_$1.lua" >&2
    return 2
  fi
  if printf '%s' "$out" | grep -qE 'E5113|FAILED|CRASH|INVARIANT VIOLATION|Lua chunk'; then
    return 1
  fi
  echo "INFRA tests/test_$1.lua failed (status $status):" >&2
  printf '%s\n' "$out" | tail -5 >&2
  return 2
}

run_core() {
  local specs=(
    'unit|UNIT TESTS PASSED'
    'arch|ARCH TESTS PASSED'
    'invariant|INVARIANT TESTS PASSED'
    'core|CORE TESTS PASSED'
  )
  local spec suite marker rc
  for spec in "${specs[@]}"; do
    IFS='|' read -r suite marker <<< "$spec"
    run_suite "$suite" "$marker"
    rc=$?
    if [ "$rc" -eq 1 ]; then return 1; fi
    if [ "$rc" -eq 2 ]; then return 2; fi
  done
  return 0
}

apply() { # file old new nth — replaces the nth (1-based) occurrence
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys
path, old, new, nth = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
src = open(path).read()
idx = -1
for _ in range(nth):
    idx = src.find(old, idx + 1)
    if idx == -1:
        sys.exit(1)
open(path, 'w').write(src[:idx] + new + src[idx + len(old):])
PYEOF
}

compile_ok() { # file
  timeout 10 env MUT_FILE="$1" nvim --headless -u NONE -n \
    -c "lua local f,e=loadfile(vim.env.MUT_FILE); if not f then io.stderr:write(tostring(e)); vim.cmd('cquit 1') end" \
    -c 'qa!' >/dev/null 2>&1
}

filters=("$@")
selected=0
errors=0
survivors=0

# Validate explicit filters before doing any work (unknown names are errors,
# not a silent zero-selection success).
if [ ${#filters[@]} -gt 0 ]; then
  for f in "${filters[@]}"; do
    found=0
    for spec in "${MUTATIONS[@]}"; do
      IFS='|' read -r name _ <<< "$spec"
      if [ "$name" = "$f" ]; then found=1; break; fi
    done
    if [ "$found" = 0 ]; then
      echo "ERROR unknown mutation: $f" >&2
      exit 1
    fi
  done
fi

# Baseline: the unmutated tree must pass the hermetic suite set, otherwise
# every mutation would be falsely reported as killed.
if ! run_core; then
  echo "ERROR baseline test suite fails before any mutation; aborting" >&2
  exit 1
fi

for spec in "${MUTATIONS[@]}"; do
  IFS='|' read -r name desc old new nth file <<< "$spec"
  if [ ${#filters[@]} -gt 0 ]; then
    want=0
    for f in "${filters[@]}"; do
      if [ "$f" = "$name" ]; then want=1; break; fi
    done
    if [ "$want" = 0 ]; then continue; fi
  fi
  selected=$((selected + 1))
  file="${file:-lua/marginalis/init.lua}"
  SQ="'"
  DQ='"'
  old="${old//%Q/$SQ}"; old="${old//%D/$DQ}"
  new="${new//%Q/$SQ}"; new="${new//%D/$DQ}"
  restore
  if ! apply "$file" "$old" "$new" "${nth:-1}"; then
    echo "ERROR mutation $name: pattern not found in $file (occurrence $nth)" >&2
    errors=$((errors + 1))
    continue
  fi
  if ! compile_ok "$file"; then
    echo "ERROR mutation $name: resulting $file does not compile" >&2
    errors=$((errors + 1))
    continue
  fi
  run_core
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "SURVIVED  $name  ($desc)  <- no test pins this behavior"
    survivors=$((survivors + 1))
  elif [ "$rc" -eq 1 ]; then
    echo "killed    $name"
  else
    echo "ERROR mutation $name: timeout or test infrastructure failure (not counted as killed)" >&2
    errors=$((errors + 1))
  fi
done
restore
echo "----"
echo "$survivors surviving mutation(s), $errors error(s), $selected selected"
if [ "$survivors" -gt 0 ] || [ "$errors" -gt 0 ]; then exit 1; fi
if [ ${#filters[@]} -gt 0 ] && [ "$selected" -eq 0 ]; then
  echo "ERROR no mutations selected" >&2
  exit 1
fi
exit 0
