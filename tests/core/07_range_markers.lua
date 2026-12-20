-- ===========================================================================
-- PHASE 13: comment placement below the line + range marker options
-- (range_marker = 'tint' (default) | 'signs' | 'both'). The tint is a
-- full-range highlight in the text area; 'signs' draws a '│' continuator in
-- the signcolumn at LOW priority so gitsigns/LSP always win a contested line
-- (a sign column shows one sign per line — the highest priority wins).
-- The range note's TEXT hangs below the range END (row end_line-1) in the
-- range namespace — the review-thread convention: the tinted block stays
-- contiguous and the note reads after it. (range_ns + helpers hoisted above.)
-- ===========================================================================

-- 13a. placement policy: a note on LINE 1 must render BELOW the line — the
-- regression pin for "a comment on line 1 was invisible" (virt_lines above a
-- line-1 anchor land outside the window's renderable range)
write_file(DATA .. '/demo13.lua',
  'local p = 1\nlocal q = 2\nlocal r = 3\nlocal s = 4\nlocal t = 5\nlocal u = 6\n')
mg.setup { persist = true, json_path = DATA .. '/p13.json', range_marker = 'tint' }
assert(vim.fn.hlexists('MarginalisRange') > 0, '13a: MarginalisRange highlight defined')
vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/demo13.lua'))
local b13 = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb) cb('first line note') end
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.add_comment()
local l1 = vim.api.nvim_buf_get_extmarks(b13, ns, 0, -1, { details = true })
assert(#l1 == 1, '13a: one note on line 1, got ' .. #l1)
assert(l1[1][2] == 0, '13a: anchored to row 0 (line 1)')
assert(l1[1][4].virt_lines_above == false,
  '13a: line-1 note renders BELOW the line (virt_lines_above == false)')
assert(l1[1][4].sign_text ~= nil and l1[1][4].sign_text ~= '',
  '13a: line-1 note keeps its sign')

-- 13b. default 'tint': a range note L3-L5 gets exactly ONE tint extmark
-- over rows 2..4 (end_row=5 with end_col=0 ends at the start of row 5,
-- covering rows 2..4, so L5 is tinted too) plus ONE range-text extmark at
-- row 4 (below L5 — the range END), and no continuation signs
vim.ui.input = function(opts, cb) cb('range note tint') end
vim.cmd('normal! 3GV2j')
mg.add_comment()
local raw13 = range_extmarks(b13)
assert(#raw13 == 2, '13b: tint default -> tint + range text, got ' .. #raw13)
local tint13, txt13 = nil, nil
for _, m in ipairs(raw13) do
  local d = range_details(b13, m[1])
  if d.hl_group == 'MarginalisRange' then tint13 = { row = m[2], d = d }
  elseif d.virt_lines then txt13 = { row = m[2], d = d } end
end
assert(tint13 ~= nil and tint13.row == 2, '13b: tint starts at row 2 (line 3), got '
  .. tostring(tint13 and tint13.row))
assert(tint13.d.end_row == 5,
  ('13b: tint covers rows 2..4 (L3-L5), got end_row %d')
    :format(tint13.d.end_row or -1))
assert(tint13.d.hl_group == 'MarginalisRange', '13b: tint uses MarginalisRange')
assert(tint13.d.hl_eol == true, '13b: tint fills to end of line (hl_eol)')
-- hl_mode='combine' (tint sits UNDER the syntax highlighting) is not
-- exposed back through the API — verifying that stays on the manual pass.
assert(tint13.d.priority == 1, '13b: tint stays under syntax/LSP (priority 1)')
assert(tint13.d.sign_text == nil or tint13.d.sign_text == '',
  '13b: tint mode must not place continuation signs')
assert(txt13 ~= nil and txt13.row == 4,
  '13b: range text hangs below the range END (row 4 = L5), got row '
    .. tostring(txt13 and txt13.row))
assert(txt13.d.virt_lines_above == false,
  '13b: range text renders BELOW the range end')
assert(#(txt13.d.virt_lines or {}) == 1, '13b: one text line -> one virt row')
-- the range note's COMMENT extmark (ns) carries NO text — only the sign;
-- all its text lives in range_ns. (Otherwise text would render twice.)
local ns13 = vim.api.nvim_buf_get_extmarks(b13, ns, 0, -1, { details = true })
local rc13
for _, cm in ipairs(ns13) do
  if cm[2] == 2 then rc13 = cm end -- L3-L5 range note's comment extmark
end
assert(rc13 ~= nil and #(rc13[4].virt_lines or {}) == 0,
  '13b: range note comment extmark carries NO text (range_ns only)')

-- 13b2. a range note anchored on LINE 1: the text still hangs at the range
-- END (row end_line-1), so the line-1 invisibility trap cannot bite — unlike
-- an above-the-line note, this placement is never at the buffer top. Its own
-- buffer+store: line 1 already hosts 13a's note, and the anchor line is
-- one-note-per-line. p13.json is flushed BEFORE the path switch and restored
-- after, so the 13c re-setup still re-renders b13 from its own store.
mg.flush_store() -- p13.json ('first line note', 'range note tint') lands
mg.setup { persist = true, json_path = DATA .. '/p13b2.json', range_marker = 'tint' }
write_file(DATA .. '/demo13b2.lua', 'local p2 = 1\nlocal q2 = 2\nlocal r2 = 3\nlocal s2 = 4\n')
vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/demo13b2.lua'))
local b13b2 = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb) cb('top range') end
vim.cmd('normal! 1GV2j') -- L1-L3
mg.add_comment()
local raw13b2 = range_extmarks(b13b2)
assert(#raw13b2 == 2, '13b2: line-1 range -> tint + range text, got ' .. #raw13b2)
local t13b2, x13b2 = nil, nil
for _, m in ipairs(raw13b2) do
  local d = range_details(b13b2, m[1])
  if d.hl_group == 'MarginalisRange' then t13b2 = { row = m[2], d = d }
  elseif d.virt_lines then x13b2 = { row = m[2], d = d } end
end
assert(t13b2 ~= nil and t13b2.row == 0 and t13b2.d.end_row == 3,
  '13b2: line-1 tint covers rows 0..2 (L1-L3), got row '
    .. tostring(t13b2 and t13b2.row) .. ' end_row ' .. tostring(t13b2 and t13b2.d.end_row))
assert(x13b2 ~= nil and x13b2.row == 2 and x13b2.d.virt_lines_above == false,
  '13b2: line-1 range text hangs below L3 (range end, row 2), got row '
    .. tostring(x13b2 and x13b2.row))
mg.flush_store() -- p13b2.json lands; switch back so 13c re-renders b13's notes
mg.setup { persist = true, json_path = DATA .. '/p13.json', range_marker = 'tint' }
-- Return to demo13.lua (b13) — all subsequent phases toggle/edit on this buffer
vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/demo13.lua'))

-- 13c. 'signs': a '│' continuator on every non-anchor range line (rows 3..4
-- for L4-L5), low priority, shared sign highlight; no tint extmark; the
-- range-TEXT extmark still hangs at the range end (it is not a sign)
mg.flush_store() -- debounced write lands so the re-setup restore re-renders
mg.setup { persist = true, json_path = DATA .. '/p13.json', range_marker = 'signs' }
raw13 = range_extmarks(b13)
assert(#raw13 == 3, '13c: signs mode -> two signs + range text, got ' .. #raw13)
local rows13 = {}
for _, m in ipairs(raw13) do rows13[m[2]] = true end
assert(rows13[3] and rows13[4],
  '13c: continuators sit on rows 3 and 4 (lines 4..5), got rows '
  .. table.concat(rows13 and vim.tbl_keys(rows13) or {}, ','))
local sign13, txt13c = 0, nil
for _, m in ipairs(raw13) do
  local d = range_details(b13, m[1])
  if d.virt_lines then
    -- the range text extmark: a virt-lined extmark, NOT a sign
    txt13c = { row = m[2], d = d }
    assert(m[2] == 4, '13c: range text still sits at the range end (row 4)')
    assert(d.virt_lines_above == false, '13c: range text below the range end')
  else
    sign13 = sign13 + 1
    -- nvim pads single-cell signs to two cells ("│ "), so compare the glyph
    assert((d.sign_text or ''):find('│', 1, true),
      '13c: continuation sign glyph is the box-draw bar')
    assert(d.sign_hl_group == 'MarginalisSign', '13c: continuation sign highlight')
    assert(d.priority == 1,
      '13c: continuation signs yield to gitsigns/LSP (priority 1)')
    assert(d.hl_group == nil or d.hl_group == '', '13c: signs mode adds no tint')
  end
end
assert(sign13 == 2, '13c: exactly two continuator signs, got ' .. sign13)
assert(txt13c ~= nil, '13c: range text extmark present in signs mode')

-- 13d. 'both': the tint over rows 2..4 AND the two continuators AND the
-- range text at row 4 = 4 extmarks total
mg.flush_store()
mg.setup { persist = true, json_path = DATA .. '/p13.json', range_marker = 'both' }
raw13 = range_extmarks(b13)
assert(#raw13 == 4, '13d: both -> tint + two signs + range text, got ' .. #raw13)
local tint13, sig13, txt13d = nil, 0, nil
for _, m in ipairs(raw13) do
  local d = range_details(b13, m[1])
  if d.hl_group == 'MarginalisRange' then
    tint13 = { row = m[2], d = d }
  elseif (d.sign_text or ''):find('│', 1, true) then
    sig13 = sig13 + 1
  elseif d.virt_lines then
    txt13d = { row = m[2], d = d }
  end
end
assert(tint13 ~= nil and tint13.row == 2 and tint13.d.end_row == 5,
  '13d: exactly one tint over rows 2..4 (end_row=5, end_col=0)')
assert(sig13 == 2, '13d: both continuators present, got ' .. sig13)
assert(txt13d ~= nil and txt13d.row == 4,
  '13d: range text at the range end (row 4), got row ' .. tostring(txt13d and txt13d.row))

-- 13e. toggle off blanks the range marks; toggle on rebuilds them
-- exactly (no duplicates, no leftovers)
mg.toggle_comments()
assert(#range_extmarks(b13) == 0, '13e: hidden -> range marks blanked')
mg.toggle_comments()
assert(#range_extmarks(b13) == 4, '13e: shown -> range marks rebuilt, got '
  .. #range_extmarks(b13))

-- 13f. deleting the range comment removes its range marks (tint + signs)
vim.api.nvim_win_set_cursor(0, { 3, 0 })
mg.clear_current_comment()
assert(#range_extmarks(b13) == 0, '13f: delete -> range marks gone')
local after_del = vim.api.nvim_buf_get_extmarks(b13, ns, 0, -1, {})
assert(#after_del == 1, '13f: only the line-1 note remains, got ' .. #after_del)

-- 13g. unknown range_marker -> warn (naming the option) and fall back to
-- the tint, so an invalid value never crashes and never disables the range
reset_warnings()
mg.setup { persist = true, json_path = DATA .. '/p13h.json', range_marker = 'explode' }
assert(#WARNINGS == 1 and WARNINGS[1]:find('range_marker', 1, true) ~= nil,
  '13g: unknown range_marker must warn and name the option, got: '
  .. table.concat(WARNINGS, '; '))
reset_warnings()
write_file(DATA .. '/demo13h.lua', 'local h1 = 1\nlocal h2 = 2\nlocal h3 = 3\nlocal h4 = 4\n')
vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/demo13h.lua'))
local bh = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb) cb('fallback tint note') end
vim.cmd('normal! 2GV1j')
mg.add_comment()
raw13 = range_extmarks(bh)
assert(#raw13 == 2, '13g: invalid option falls back to tint + range text, got ' .. #raw13)
local fallback_tint = false
for _, m in ipairs(raw13) do
  if range_details(bh, m[1]).hl_group == 'MarginalisRange' then
    fallback_tint = true
  end
end
assert(fallback_tint, '13g: invalid option falls back to the tint')

-- 13h. coexistence with foreign signs (gitsigns/LSP draw on the same rows):
-- our operations must never touch other namespaces. A "gitsigns-like" sign
-- (high priority, foreign namespace) shares a row with our continuator:
-- both survive add/toggle/delete — neither side destroys the other. Which
-- one NVIM displays on a contested row is nvim's priority decision; our
-- contract is priority 1 + clean coexistence, and only the latter is
-- observable headlessly.
write_file(DATA .. '/demo13g.lua',
  'local g1 = 1\nlocal g2 = 2\nlocal g3 = 3\nlocal g4 = 4\nlocal g5 = 5\n')
mg.setup { persist = true, json_path = DATA .. '/p13.json', range_marker = 'both' }
vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/demo13g.lua'))
local bg_ = vim.api.nvim_get_current_buf()
local foreign_ns = vim.api.nvim_create_namespace 'marginalis_test_foreign'
vim.api.nvim_buf_set_extmark(bg_, foreign_ns, 2, 0, { sign_text = 'F', priority = 100 })
vim.api.nvim_buf_set_extmark(bg_, foreign_ns, 3, 0, { sign_text = 'F', priority = 100 })
vim.ui.input = function(opts, cb) cb('coexist note') end
vim.cmd('normal! 1GV2j') -- range L1-L3 -> our continuators on rows 1..2
mg.add_comment()
local function rows_of(buf, nsp)
  local set, list = {}, vim.api.nvim_buf_get_extmarks(buf, nsp, 0, -1, {})
  for _, m in ipairs(list) do set[m[2]] = true end
  return set
end
local our13h = rows_of(bg_, range_ns)
local foreign13h = rows_of(bg_, foreign_ns)
assert(our13h[2] and foreign13h[2],
  '13h: contested row 2 carries BOTH our continuator and the foreign sign')
assert(foreign13h[2] and foreign13h[3], '13h: foreign signs untouched by add')
mg.toggle_comments()
assert(#range_extmarks(bg_) == 0, '13h: toggle off blanks only OUR range marks')
foreign13h = rows_of(bg_, foreign_ns)
assert(foreign13h[2] and foreign13h[3],
  '13h: foreign signs survive toggle off')
mg.toggle_comments()
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.clear_current_comment()
assert(#range_extmarks(bg_) == 0, '13h: delete clears only our range marks')
foreign13h = rows_of(bg_, foreign_ns)
assert(foreign13h[2] and foreign13h[3],
  '13h: foreign signs survive comment deletion')

