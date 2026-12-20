-- ===========================================================================
-- PHASE 16: anchored notes survive code shifts — context around the anchor
-- (3 lines before + 3 after) is stored; restore searches the WHOLE buffer,
-- scores context matches, and breaks ties by proximity to the stored line.
-- ===========================================================================
local function test_anchor_context()
local anchor_dir = DATA .. '/p16'
vim.fn.delete(anchor_dir, 'rf')
vim.fn.chdir(DATA)
vim.fn.mkdir(anchor_dir, 'p')
local anchor_store_path = DATA .. '/p16.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(anchor_store_path .. suffix)
end
local anchor_file = anchor_dir .. '/shift.lua'
write_file(anchor_file, table.concat({
  'local function f()',
  '  return 1',
  'end',
  'local function g()',
  '  return 1',
  'end',
  'local tail = 7',
  'local endtail = 8',
}, '\n') .. '\n')
mg.setup { persist = true, json_path = anchor_store_path, project_root = anchor_dir }
vim.cmd('edit ' .. vim.fn.fnameescape(anchor_file))
local anchor_buf = vim.api.nvim_get_current_buf()
vim.ui.input = function(_, cb) cb('context note') end
vim.api.nvim_win_set_cursor(0, { 5, 0 })
mg.add_comment()
mg.flush_store()
local anchor_store_data = read_store(anchor_store_path)
local anchor_entry = anchor_store_data and anchor_store_data.files[anchor_file] and anchor_store_data.files[anchor_file][1]
assert(anchor_entry, '16: store entry created')
assert(anchor_entry.anchor == '  return 1', '16: anchor stored, got ' .. tostring(anchor_entry.anchor))
assert(anchor_entry.before and table.concat(anchor_entry.before, '|') == 'return 1|end|local function g()',
  '16: before-context stored, got ' .. vim.inspect(anchor_entry.before))
assert(anchor_entry.after and table.concat(anchor_entry.after, '|') == 'end|local tail = 7|local endtail = 8',
  '16: after-context stored, got ' .. vim.inspect(anchor_entry.after))

-- Agent prepends 40 lines: shift beyond the old +/-25 window and two anchors
-- with the same text ("return 1"); context must pick the second one (L45),
-- while a proximity-only tiebreak would pick the first (L42).
local anchor_original_lines = vim.fn.readfile(anchor_file)
local anchor_moved_lines = {}
for i = 1, 40 do anchor_moved_lines[#anchor_moved_lines + 1] = ('local filler_%d = %d'):format(i, i) end
for _, l in ipairs(anchor_original_lines) do anchor_moved_lines[#anchor_moved_lines + 1] = l end
write_file(anchor_file, table.concat(anchor_moved_lines, '\n') .. '\n')
vim.cmd('bdelete! ' .. anchor_buf)
vim.cmd('edit ' .. vim.fn.fnameescape(anchor_file))
local anchor_buf_shifted = vim.api.nvim_get_current_buf()
local anchor_marks = vim.api.nvim_buf_get_extmarks(anchor_buf_shifted, ns, 0, -1, {})
assert(#anchor_marks == 1, '16: restored note after shift, got ' .. #anchor_marks)
assert(anchor_marks[1][2] + 1 == 45,
  '16: duplicate anchor resolved by context at L45, got L' .. tostring(anchor_marks[1][2] + 1))
mg.flush_store()
local anchor_store_shifted = read_store(anchor_store_path)
local anchor_entry_shifted = anchor_store_shifted and anchor_store_shifted.files[anchor_file] and anchor_store_shifted.files[anchor_file][1]
assert(anchor_entry_shifted and anchor_entry_shifted.line == 45,
  '16: store line synced to L45, got ' .. tostring(anchor_entry_shifted and anchor_entry_shifted.line))
assert(anchor_entry_shifted.anchor == '  return 1', '16: anchor preserved after context match')

-- Cold restore from disk: setup reloads the stored context, the file is
-- shifted by 10 more lines. Context loaded from JSON must pick the second
-- duplicate (L55); a proximity-only match would pick the first (L52).
vim.cmd('bdelete! ' .. anchor_buf_shifted)
local anchor_cold_lines = {}
for i = 1, 10 do anchor_cold_lines[#anchor_cold_lines + 1] = ('local extra_%d = %d'):format(i, i) end
for _, l in ipairs(vim.fn.readfile(anchor_file)) do anchor_cold_lines[#anchor_cold_lines + 1] = l end
write_file(anchor_file, table.concat(anchor_cold_lines, '\n') .. '\n')
mg.setup { persist = true, json_path = anchor_store_path, project_root = anchor_dir }
vim.cmd('edit ' .. vim.fn.fnameescape(anchor_file))
local anchor_buf_cold = vim.api.nvim_get_current_buf()
local anchor_marks_cold = vim.api.nvim_buf_get_extmarks(anchor_buf_cold, ns, 0, -1, {})
assert(#anchor_marks_cold == 1, '16: cold restore kept the note, got ' .. #anchor_marks_cold)
assert(anchor_marks_cold[1][2] + 1 == 55,
  '16: context loaded from JSON picks L55, got L' .. tostring(anchor_marks_cold[1][2] + 1))

-- Blank-line notes: '' is a real anchor, not "no anchor". The note moves
-- with its context when lines are prepended above.
local blank_file = anchor_dir .. '/blank.lua'
write_file(blank_file, 'local function a()\nend\n\nlocal function b()\nend\n')
vim.cmd('edit ' .. vim.fn.fnameescape(blank_file))
local blank_buf = vim.api.nvim_get_current_buf()
vim.ui.input = function(_, cb) cb('blank note') end
vim.api.nvim_win_set_cursor(0, { 3, 0 })
mg.add_comment()
mg.flush_store()
local blank_store = read_store(anchor_store_path)
local blank_entry = blank_store and blank_store.files[blank_file] and blank_store.files[blank_file][1]
assert(blank_entry and blank_entry.anchor == '',
  '16: blank-line note stores the empty anchor string, got ' .. vim.inspect(blank_entry and blank_entry.anchor))
assert(blank_entry.before and table.concat(blank_entry.before, '|') == 'local function a()|end',
  '16: blank-line note stores before context, got ' .. vim.inspect(blank_entry.before))
local blank_shifted = {}
for i = 1, 30 do blank_shifted[#blank_shifted + 1] = ('local bfill_%d = %d'):format(i, i) end
for _, l in ipairs(vim.fn.readfile(blank_file)) do blank_shifted[#blank_shifted + 1] = l end
write_file(blank_file, table.concat(blank_shifted, '\n') .. '\n')
vim.cmd('bdelete! ' .. blank_buf)
vim.cmd('edit ' .. vim.fn.fnameescape(blank_file))
local blank_buf_shifted = vim.api.nvim_get_current_buf()
local blank_marks = vim.api.nvim_buf_get_extmarks(blank_buf_shifted, ns, 0, -1, {})
assert(#blank_marks == 1, '16: blank-line note restored after shift, got ' .. #blank_marks)
assert(blank_marks[1][2] + 1 == 33,
  '16: blank-line anchor moved with context to L33, got L' .. tostring(blank_marks[1][2] + 1))

-- Multi-line range moved downward: the range end shifts by the same delta
-- instead of collapsing to a single line.
local range_file = anchor_dir .. '/range.lua'
write_file(range_file, 'local r1 = 1\nlocal r2 = 2\nlocal r3 = 3\nlocal r4 = 4\nlocal r5 = 5\n')
vim.cmd('edit ' .. vim.fn.fnameescape(range_file))
local range_buf = vim.api.nvim_get_current_buf()
vim.ui.input = function(_, cb) cb('range note') end
vim.cmd('normal! 2GV2j')
mg.add_comment()
mg.flush_store()
local range_shifted = {}
for i = 1, 40 do range_shifted[#range_shifted + 1] = ('local rfill_%d = %d'):format(i, i) end
for _, l in ipairs(vim.fn.readfile(range_file)) do range_shifted[#range_shifted + 1] = l end
write_file(range_file, table.concat(range_shifted, '\n') .. '\n')
vim.cmd('bdelete! ' .. range_buf)
vim.cmd('edit ' .. vim.fn.fnameescape(range_file))
local range_buf_shifted = vim.api.nvim_get_current_buf()
local range_marks = vim.api.nvim_buf_get_extmarks(range_buf_shifted, ns, 0, -1, {})
assert(#range_marks == 1 and range_marks[1][2] + 1 == 42,
  '16: range anchor moved to L42, got ' .. vim.inspect(range_marks))
mg.flush_store()
local range_store = read_store(anchor_store_path)
local range_entry = range_store and range_store.files[range_file] and range_store.files[range_file][1]
assert(range_entry and range_entry.line == 42 and range_entry.end_line == 44,
  '16: range moved to L42-L44, got ' .. vim.inspect(range_entry and
    { range_entry.line, range_entry.end_line }))

-- Close phase-16 buffers so stale extmarks cannot collide with legacy uids.
vim.cmd('bdelete! ' .. anchor_buf_cold)
vim.cmd('bdelete! ' .. blank_buf_shifted)
vim.cmd('bdelete! ' .. range_buf_shifted)

-- Legacy entries without context (old store) still search the whole file:
-- the unique anchor 40 lines down is found (the old +/-25 search missed it).
local legacy_file = anchor_dir .. '/legacy.lua'
local tie_file = anchor_dir .. '/tie.lua'
local lost_file = anchor_dir .. '/lost.lua'
write_file(tie_file, table.concat({
  'local same = 1',
  'local a = 1',
  'local b = 2',
  'local c = 3',
  'local same = 1',
}, '\n') .. '\n')
write_file(lost_file, 'local alpha = 1\nlocal BETA = 2\nlocal gamma = 3\n')
local legacy_store_path = DATA .. '/p16_legacy.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(legacy_store_path .. suffix)
end
local legacy_store_json = vim.json.encode {
  version = 1,
  files = {
    [legacy_file] = { { line = 2, end_line = 2, text = 'legacy note', anchor = 'local uniq = 99', uid = 1 } },
    [tie_file] = { { line = 4, end_line = 4, text = 'tie note', anchor = 'local same = 1', uid = 2 } },
    [lost_file] = { {
      line = 2, end_line = 2, text = 'lost note', anchor = 'local beta = 2', uid = 3,
      before = { 'local alpha = 1' }, after = { 'local gamma = 3' },
    } },
  },
}
write_file(legacy_store_path, legacy_store_json)
local shifted_l = {}
for i = 1, 40 do shifted_l[#shifted_l + 1] = ('local pre_%d = %d'):format(i, i) end
write_file(legacy_file, table.concat(shifted_l, '\n') .. '\nlocal head = 1\nlocal uniq = 99\nlocal tail = 2\n')
mg.setup { persist = true, json_path = legacy_store_path, project_root = anchor_dir }
vim.cmd('edit ' .. vim.fn.fnameescape(legacy_file))
local legacy_buf = vim.api.nvim_get_current_buf()
local legacy_marks = vim.api.nvim_buf_get_extmarks(legacy_buf, ns, 0, -1, {})
assert(#legacy_marks == 1, '16: legacy note restored after shift, got ' .. #legacy_marks)
assert(legacy_marks[1][2] + 1 == 42,
  '16: legacy anchor found beyond +/-25 at L42, got L' .. tostring(legacy_marks[1][2] + 1))

-- Equal context scores: the tie-break picks the candidate nearest the
-- stored line (wanted L4; duplicate anchors at L1 and L5 -> L5).
vim.cmd('edit ' .. vim.fn.fnameescape(tie_file))
local tie_buf = vim.api.nvim_get_current_buf()
local tie_marks = vim.api.nvim_buf_get_extmarks(tie_buf, ns, 0, -1, {})
assert(#tie_marks == 1 and tie_marks[1][2] + 1 == 5,
  '16: tie-break picks nearest duplicate at L5, got ' .. vim.inspect(tie_marks))

-- Failed restore: the original anchor/context must survive a later
-- get_all_comments() sync (it must not bake in the fallback line).
vim.cmd('edit ' .. vim.fn.fnameescape(lost_file))
local lost_buf = vim.api.nvim_get_current_buf()
local lost_marks = vim.api.nvim_buf_get_extmarks(lost_buf, ns, 0, -1, {})
assert(#lost_marks == 1 and lost_marks[1][2] + 1 == 2,
  '16: unmatched anchor falls back to stored line 2')
mg.get_all_comments()
mg.flush_store()
local lost_store = read_store(legacy_store_path)
local lost_entry = lost_store and lost_store.files[lost_file] and lost_store.files[lost_file][1]
assert(lost_entry and lost_entry.anchor == 'local beta = 2',
  '16: unmatched anchor preserved across get_all_comments, got ' .. vim.inspect(lost_entry and lost_entry.anchor))
assert(lost_entry.before and table.concat(lost_entry.before, '|') == 'local alpha = 1',
  '16: original context preserved after fallback sync')
end
test_anchor_context()

