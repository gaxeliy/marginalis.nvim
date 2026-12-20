-- ===========================================================================
-- PHASE 4: toggle / preview / edit / clear / delete (STORE state again)
-- ===========================================================================
mg.setup { persist = true, json_path = STORE }
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
assert(#marks == 3, 're-setup must not duplicate extmarks, got ' .. #marks)

-- 4a. hide all, then add a fresh note while hidden; navigation must SKIP
-- the hidden ones (not merely find nothing navigable)
local orig_uids = {}
for _, mm in ipairs(marks) do
  orig_uids[#orig_uids + 1] = mm[1]
end
mg.toggle_comments()
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
for _, mm in ipairs(marks) do
  if contains(orig_uids, mm[1]) then
    assert(#(mm[4].virt_lines or {}) == 0, 'virt_lines blanked when hidden')
    local st = mm[4].sign_text
    assert(st == '' or st == nil, 'sign cleared when hidden, got ' .. tostring(st))
  end
end
-- the range note's marks (tint + text in range_ns) are gone too when hidden
assert(#range_extmarks(bufnr) == 0, 'range markers blanked when hidden')
assert(#mg.get_all_comments() == 3, 'hidden comments still collected')
mg.export_to_clipboard()
assert(vim.fn.getreg('+'):find('demo%.lua:2'), 'hidden comments still exported')
-- a note added while hidden is visible immediately
vim.ui.input = function(opts, cb) cb('added while hidden') end
vim.api.nvim_win_set_cursor(0, { 5, 0 })
mg.add_comment()
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
local fresh_note
for _, mm in ipairs(marks) do
  if not contains(orig_uids, mm[1]) then fresh_note = mm end
end
assert(fresh_note ~= nil and fresh_note[2] == 4, 'the hidden-time note anchors to L5')
assert(#(fresh_note[4].virt_lines or {}) > 0, 'a note added while hidden is visible')
-- navigation from L1 must land on L5 (visible), skipping hidden L2/L3/L4
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.next_comment()
assert(vim.fn.line '.' == 5, 'next skips hidden comments and lands on L5, got '
  .. vim.fn.line('.'))

-- 4b. toggle show: everything restored. The L3-5 range note's TEXT lives in
-- range_ns below the range END (review-thread convention); its comment
-- extmark carries only the sign. Single-line notes carry virt_lines as before.
mg.toggle_comments()
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
local range_uids = {}
for _, c in ipairs(mg.get_all_comments()) do
  if c.end_line > c.line then range_uids[c.uid] = true end
end
for _, mm in ipairs(marks) do
  assert(mm[4].sign_hl_group == 'MarginalisSign', 'sign restored on show')
  if not range_uids[mm[1]] then
    assert(#(mm[4].virt_lines or {}) > 0, 'virt_lines restored on show')
  end
end
-- the range note's text extmark sits at row 4 (below L5, the range END)
local rn_shown = vim.api.nvim_buf_get_extmarks(bufnr, range_ns, 0, -1, { details = true })
local rn_text
for _, rn in ipairs(rn_shown) do
  if rn[4].virt_lines and #rn[4].virt_lines > 0 then rn_text = rn end
end
assert(rn_text ~= nil and rn_text[2] == 4,
  'range text hangs below the range END (row 4 = below L5), got row '
    .. tostring(rn_text and rn_text[2]))
local rn_text_det = rn_text and vim.api.nvim_buf_get_extmark_by_id(bufnr, range_ns,
  rn_text[1], { details = true })
assert(rn_text_det ~= nil and rn_text_det[3].virt_lines_above == false,
  'range text renders BELOW the range end')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.next_comment()
assert(vim.fn.line '.' == 2, 'next works again after show, got ' .. vim.fn.line('.'))

-- 4c. floating preview: geometry, content, dismiss
vim.api.nvim_win_set_cursor(0, { 4, 0 }) -- multiline comment (fits above)
mg.preview_comment()
local floats = float_windows()
assert(#floats == 1, 'preview window open, got ' .. #floats)
local pconfig = vim.api.nvim_win_get_config(floats[1])
-- "above the cursor" in absolute screen rows: the float's bottom edge
-- (anchor='SW' -> win_screenpos returns the bottom-left corner) must be
-- strictly above the cursor's screen line. winline() already accounts for
-- the virt_lines rows above the cursor line.
local base = vim.fn.win_screenpos(0)
local cursor_abs = base[1] + vim.fn.winline() - 1
local fpos = vim.fn.win_screenpos(floats[1])
assert(fpos[1] < cursor_abs, 'preview floats above the cursor line: '
  .. fpos[1] .. ' !< ' .. cursor_abs)
assert(pconfig.relative ~= '', 'preview is a floating window')
assert(pconfig.anchor == 'SW', 'preview anchored bottom-above: ' .. tostring(pconfig.anchor))
assert(pconfig.width >= 20, 'preview width clamp (>= 20), got ' .. tostring(pconfig.width))
local plines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(floats[1]), 0, -1, false)
assert(plines[1]:find('demo%.lua:4'), 'preview header shows path:line: ' .. tostring(plines[1]))
assert(plines[3] == 'multi' and plines[4] == 'line note', 'preview body shows comment text')
vim.cmd('doautocmd CursorMoved')
assert(#float_windows() == 0, 'preview closed on CursorMoved')

-- 4c2. 30-line note: inline rendering shows all rows, preview clamps to 20
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.ui.input = function(opts, cb)
  local big = {}
  for i = 1, 30 do big[i] = 'big line ' .. i end
  cb(table.concat(big, '\n'))
end
mg.add_comment()
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
local big_mark
for _, mm in ipairs(marks) do
  if mm[2] == 0 then big_mark = mm end
end
assert(big_mark ~= nil, '30-line note added on L1')
assert(#big_mark[4].virt_lines == 30, 'inline rendering shows all 30 rows, got '
  .. #big_mark[4].virt_lines)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.preview_comment()
local big_float = float_windows()[1]
assert(big_float ~= nil, 'preview for the 30-line note opened')
-- the cap is module-side: the float BUFFER must hold exactly 20 lines
local big_buf = vim.api.nvim_win_get_buf(big_float)
assert(vim.api.nvim_buf_line_count(big_buf) == 20,
  'preview content clamped to 20 lines, got ' .. vim.api.nvim_buf_line_count(big_buf))
vim.cmd('doautocmd CursorMoved')
assert(#float_windows() == 0, '30-line preview closed')

-- 4d. edit_comment rewrites payload + store
local real_input = vim.fn.input
vim.fn.input = function(o) return 'edited note' end
vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.edit_comment()
vim.fn.input = real_input
local edited
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'edited note' then edited = c end
end
assert(edited ~= nil and edited.line == 2, 'edit_comment rewrote payload in place')
mg.flush_store()
local found_in_store = false
for _, e in ipairs(read_store(STORE).files[path]) do
  if e.text == 'edited note' then found_in_store = true end
end
assert(found_in_store, 'edited text persisted')

-- 4d2. cancel leaves the note untouched
vim.fn.input = function(o) return '\27' end
mg.edit_comment()
vim.fn.input = real_input
local still_there
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'edited note' then still_there = c end
end
assert(still_there ~= nil, 'cancelled edit must not change the note text')

-- 4d3. interrupted edit (<C-c>) does not crash and keeps the note
vim.fn.input = function(o) error('Interrupted') end
mg.edit_comment()
vim.fn.input = real_input
local survived
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'edited note' then survived = c end
end
assert(survived ~= nil, 'interrupted edit must not crash and keep the note')

-- 4d4. editing a range note keeps the anchor and end_line (the cursor line
-- must not replace the anchor); core 11 also edits from an inside range line
local range_pre
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'range note' then range_pre = c end
end
assert(range_pre ~= nil and range_pre.line == 3 and range_pre.end_line == 5,
  'range note pre-state: ' .. vim.inspect(range_pre))
vim.api.nvim_win_set_cursor(0, { 3, 0 }) -- anchor line of the L3-L5 range
vim.fn.input = function(o) return 'range note v2' end
mg.edit_comment()
vim.fn.input = real_input
local v2_found = false
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'range note v2' then
    v2_found = true
    assert(c.line == 3 and c.end_line == 5,
      'editing from a range line keeps anchor/end_line, got L' .. c.line .. '-L' .. c.end_line)
  end
end
assert(v2_found, 'the range note was actually re-edited (v2 present)')

-- 4e. clear_current_comment removes extmark + store entry
-- (demo has 4 comments at this point: L1 big, L2 edited, L3-5 range, L4 v2)
vim.api.nvim_win_set_cursor(0, { 3, 0 }) -- range comment anchor
mg.clear_current_comment()
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
assert(#marks == 4, 'one comment removed (5 -> 4), got ' .. #marks)
mg.flush_store()
local entries = read_store(STORE).files[path]
assert(#entries == 4, 'store entry removed, got ' .. #entries)
for _, e in ipairs(entries) do
  assert(e.text ~= 'range note' and e.text ~= 'range note v2',
    'cleared range entry gone from store')
end

-- 4f. M.delete_comment API (the unit backing the picker "d" action)
all = mg.get_all_comments()
mg.delete_comment(all[1]) -- sorted first = L1 big note
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
assert(#marks == 3, 'delete_comment removed extmark (4 -> 3), got ' .. #marks)
mg.flush_store()
entries = read_store(STORE).files[path]
assert(#entries == 3, 'delete_comment removed store entry, got ' .. #entries)

