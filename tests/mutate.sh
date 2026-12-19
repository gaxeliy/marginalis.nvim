#!/usr/bin/env bash
# Mutation testing for marginalis.nvim — homegrown, no frameworks.
#
# For each mutation below: apply it to lua/marginalis/init.lua, run the core
# suite, and EXPECT failure. A mutation that SURVIVES means no test pins the
# mutated behavior — a coverage hole (or a test that passes regardless).
#
# Mutation spec: name|description|old|new|nth-occurrence (default 1)
# Placeholders: %Q -> '   %D -> "
#
# Usage: tests/mutate.sh [mutation-name ...]   (default: all)
set -u
cd "$(dirname "$0")/.."

BACKUP="$(mktemp /tmp/marginalis_init_backup.XXXXXX)"
cp lua/marginalis/init.lua "$BACKUP"
restore() { cp "$BACKUP" lua/marginalis/init.lua; }
trap restore EXIT

MUTATIONS=(
  'virt_lines_above|range text placed above the range end again|virt_lines_above = false|virt_lines_above = true|1'
  'virt_lines_above_comment|comment text placed above the line again (comment extmark)|virt_lines_above = false|virt_lines_above = true|2'
  'range_tint|range tint highlight dropped|end_row = end_line|end_row = line - 1|1'
  'range_text|range note text moved from below the range end back to the anchor line|range_ns, end_line - 1, 0, {|range_ns, line - 1, 0, {|1'
  'range_text_dropped|range note text extmark loses its content|virt_lines = build_virt_lines(text, line, end_line),|virt_lines = {},|1'
  'range_signs|continuation signs dropped|sign_text = %Q│%Q|sign_text = %Q%Q|1'
  'range_priority|range markers stop yielding (priority raised)|RANGE_PRIORITY = 1|RANGE_PRIORITY = 100|1'
  'sign_hl|sign highlight group dropped|sign_hl_group = visible and %QMarginalisSign%Q or nil|sign_hl_group = nil|1'
  'self_heal|live extmarks stop re-creating/updating missing store entries|if not e then|if false then|2'
  'dup_refusal|one-note-per-line refusal removed|if find_comment_at_line(bufnr, line) then|if false then|1'
  'no_warn|clipboard warning never fires|if not clipboard_available() then|if false then|1'
  'no_fallback|unnamed-register fallback write removed|vim.fn.setreg(%Q%D%Q, text) -- fallback|do end|1'
  'anchor_fallback|anchor-miss fallback reports a match and overwrites the anchor|return wanted, false|return wanted, true|2'
  'eof_clamp|EOF clamp removed|line = math.max(1, math.min(line, line_count))|line = line|1'
  'end_line_clamp|end_line < line clamp at load removed|math.max(line, tonumber(e.end_line) or line)|tonumber(e.end_line) or line|1'
  'uid_reassign|uid == 0 reassignment removed|if uid == 0 then|if false then|1'
  'version_check|version validation removed|data.version ~= 1|false|1'
  'unmap|stale mapping cleanup removed|pcall(vim.keymap.del, mk[1], mk[2])|do end|1'
  'edit_interrupt|edit_comment interrupt guard removed|if not ok or new_text == CANCEL|if new_text == CANCEL|1'
  'always_visible|hidden state ignored on restore|not hidden[e.uid]|true|1'
  'on_hover|on_hover autocmd branch removed|if cfg.preview and cfg.preview.on_hover then|if false then|1'
  'preview_cap|20-line preview content cap removed|math.min(#content, 20)|#content|1'
  'rb_guard|unsaved review edits guard removed|if vim.bo[review_buf].modified then|if false then|1'
  'rb_copy|copy_review stops sending content|vim.fn.setreg(%Q+%Q, table.concat(ls, %Q\n%Q))|do end|2'
  'empty_dict|empty-store object encoding broken|vim.empty_dict()|{}|1'
  'custom_provider|g:clipboard check removed|if vim.g.clipboard ~= nil then return true end|if false then return true end|1'
  'project_scope|collection no longer scoped to the project root|if in_project(c.abspath, root) then|if true then|1'
  'clear_project_partial|project wipe deletes only the first comment|for _, m in ipairs(marks) do|for _, m in ipairs({ marks[1] }) do|2'
  'clear_project_no_warn|wipe on an empty project no longer warns|if removed == 0 then|if false then|1'
  'anchor_window|anchor search limited back to +/-25 lines|for i = 1, #trimmed do|for i = math.max(1, wanted - 25), math.min(#trimmed, wanted + 25) do|1'
  'context_score|anchor context score ignored in selection|score > best_score|false|1'
  'context_save|add_comment stops storing anchor context|local before, after = anchor_context(bufnr, line)|local before, after = {}, {}|1'
  'load_context|stored anchor context dropped on store load|for _, s in ipairs(value) do|for _, s in ipairs({}) do|1'
  'anchor_tie|nearest tie-break removed|or (score == best_score and dist < best_dist) then|or false then|1'
  'blank_anchor|blank-line anchors treated as missing again|if anchor == nil then return wanted, false end|if not anchor or anchor == %Q%Q then return wanted, false end|1'
  'unanchor_flag|failed-restore protection flag dropped|unanchored[e.uid] = true|unanchored[e.uid] = nil|1'
  'send_only_opencode|OpenCode-only candidate filter removed|program == OPENCODE_AGENT|program ~= nil|1'
  'send_self_exclude|own terminal no longer excluded from candidates|t.address ~= self_id|t.address ~= nil|1'
  'send_subagent|sub-agent exclusion (parent check) removed|local is_subagent = type(detail.parent) == %Qstring%Q and detail.parent ~= %Q%Q|local is_subagent = false|1'
  'send_parent_nil|JSON-null parent treated as sub-agent|local is_subagent = type(detail.parent) == %Qstring%Q and detail.parent ~= %Q%Q|local is_subagent = detail.parent ~= nil|1'
  'send_space_filter|same-space candidate check removed|if dspace == space then|if true then|1'
  'send_tab_priority|same-tab preference ignored|local pool = #in_tab > 0 and in_tab or in_space|local pool = in_space|1'
  'send_tab_split|tab candidates mixed into the space pool|local list = (dtab ~= nil and dtab == tab) and in_tab or in_space|local list = in_space|1'
  'send_delete_success|successful send stops removing notes|pcall(delete_comment_object, c)|pcall(function() end, c)|1'
  'send_no_env|missing HC_TERMINAL_ID guard removed|if not self_id or self_id == %Q%Q then|if false then|1'
  'send_result_check|send failure exit code treated as success|if res.code == 0 then|if true then|1'
  'migration_fallback|legacy store fallback removed|if not vim.uv.fs_stat(cfg.json_path) and legacy_json_path then|if false then|1'
  'migration_new_wins|existing new store no longer wins over legacy|if not vim.uv.fs_stat(cfg.json_path) and legacy_json_path then|if legacy_json_path then|1'
  'migration_mark|legacy store no longer marked .migrated|local migrated = legacy_json_path .. %Q.migrated%Q|local migrated = legacy_json_path|1'
  'cursor_range_match|range notes no longer match cursor lines below the anchor|if line > anchor and line <= end_line|if line > anchor and false|1'
  'cursor_overlap_nearest|overlapping ranges pick the farthest anchor instead of the nearest|and (best_anchor == nil or anchor > best_anchor) then|and (best_anchor == nil or anchor < best_anchor) then|1'
  'cursor_edit_anchor|edit from a range line re-anchors the note at the cursor|render_extmark(bufnr, id, anchor_line, end_line, new_text, not hidden[id])|render_extmark(bufnr, id, cursor_line, end_line, new_text, not hidden[id])|1'
  'cursor_preview_range|preview header uses cursor line instead of anchor line|local range = end_line > anchor_line and (anchor_line .. %Q-%Q .. end_line) or tostring(anchor_line)|local range = end_line > anchor_line and (line .. %Q-%Q .. end_line) or tostring(anchor_line)|1'
  'cursor_send_range|send from a range line exports cursor line as note start|line = anchor_line,|line = line,|1'
  'add_comment_cursor_guard|add_comment duplicate refusal treats range lines as occupied|if find_comment_at_line(bufnr, line) then|if find_comment_for_cursor(bufnr, line) then|1'
)

run_core() {
  # second -c guarantees exit even when the mutated suite errors mid-way
  nvim --headless -u NONE -n -c "luafile tests/test_core.lua" -c "qa!" 2>&1 | grep -q "CORE TESTS PASSED"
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

filter="${*:-}"
survivors=0
for spec in "${MUTATIONS[@]}"; do
  IFS='|' read -r name desc old new nth <<< "$spec"
  if [ -n "${filter:-}" ] && [ "$filter" != "$name" ]; then continue; fi
  SQ="'"
  DQ='"'
  old="${old//%Q/$SQ}"; old="${old//%D/$DQ}"
  new="${new//%Q/$SQ}"; new="${new//%D/$DQ}"
  restore
  if ! apply lua/marginalis/init.lua "$old" "$new" "${nth:-1}"; then
    echo "ERROR mutation $name: pattern not found (occurrence $nth)"
    survivors=$((survivors + 1))
    continue
  fi
  if run_core; then
    echo "SURVIVED  $name  ($desc)  <- no test pins this behavior"
    survivors=$((survivors + 1))
  else
    echo "killed    $name"
  fi
done
restore
echo "----"
echo "$survivors surviving mutation(s)"
if [ "$survivors" -gt 0 ]; then exit 1; fi
exit 0
