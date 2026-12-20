-- ===========================================================================
-- PHASE 7: colorscheme switch keeps the highlight groups alive
-- ===========================================================================
local ok_cs = pcall(vim.cmd, 'colorscheme default')
if not ok_cs then ok_cs = pcall(vim.cmd, 'colorscheme blue') end
if ok_cs then
  local hl = vim.api.nvim_get_hl(0, { name = 'MarginalisBanner' })
  assert(type(hl) == 'table' and hl.bg ~= nil,
    'MarginalisBanner survives a colorscheme switch (ColorScheme autocmd)')
  local hl2 = vim.api.nvim_get_hl(0, { name = 'MarginalisSign' })
  assert(type(hl2) == 'table' and hl2.fg ~= nil,
    'MarginalisSign survives a colorscheme switch')
else
  print('WARNING: no builtin colorscheme available — colorscheme test skipped')
end

-- ===========================================================================
-- PHASE 8: sign_text / preview border / selective keymaps / re-setup unmapping
-- ===========================================================================
mg.setup {
  persist = true, json_path = STORE,
  sign_text = '◆',
  preview = { border = 'double' },
  keymaps = { add = '<leader>Z', edit = false },
}
assert(vim.fn.maparg('<leader>Z', 'n') ~= '', 'custom add map registered')
assert(vim.fn.maparg('<leader>Ra', 'n') == '', 'replaced default add map is unmapped')
assert(vim.fn.maparg('<leader>Re', 'n') == '', 'keymaps.edit=false disables edit')
-- merge semantics: unspecified keys keep their defaults
assert(vim.fn.maparg('<leader>Rc', 'n') ~= '', 'unspecified keymaps keep defaults')

marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
local custom_sign_seen = false
for _, mm in ipairs(marks) do
  local st = mm[4].sign_text
  -- nvim pads single-cell signs to two cells
  if st and st:find('◆', 1, true) then custom_sign_seen = true end
end
assert(custom_sign_seen, 'custom sign_text is used by the renderer')

vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.preview_comment()
local cf = float_windows()[1]
assert(cf ~= nil, 'custom-config preview opened')
local border = vim.api.nvim_win_get_config(cf).border
-- the plugin's contract is FORWARDING cfg.preview.border; nvim may expand
-- a named border into its 8-piece table, so accept both shapes
assert(border == 'double' or (type(border) == 'table' and border[1] == '╔'),
  'custom preview border applied, got ' .. vim.inspect(border))
vim.cmd('doautocmd CursorMoved')
assert(#float_windows() == 0, 'custom-config preview closed')

-- ===========================================================================
-- PHASE 9: on_hover preview + the debounce itself + persist=false no-load
-- ===========================================================================
mg.setup { persist = true, json_path = STORE, preview = { on_hover = true } }
vim.api.nvim_win_set_cursor(0, { 2, 0 }) -- 'edited note' line
vim.cmd('doautocmd CursorHold')
assert(#float_windows() == 1, 'on_hover opens the preview on a commented line')
vim.cmd('doautocmd CursorMoved') -- dismisses via the once-autocmd
vim.api.nvim_win_set_cursor(0, { 3, 0 }) -- no comment on L3
vim.cmd('doautocmd CursorHold')
assert(#float_windows() == 0, 'on_hover shows nothing on comment-less lines')

mg.setup { persist = true, json_path = DATA .. '/debounced.json' }
write_file(DATA .. '/debounced_target.lua', 'a\nb\nc\n')
vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/debounced_target.lua'))
vim.ui.input = function(opts, cb) cb('debounced note') end
vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.add_comment() -- schedules the 300ms write; nothing calls flush_store
local debounced_ok = vim.wait(2000, function()
  local raw = read_raw(DATA .. '/debounced.json')
  return raw ~= nil and raw:find('debounced note', 1, true) ~= nil
end, 25)
assert(debounced_ok, 'the debounced write lands on disk without flush_store')

-- persist=false vs persist=true on the same populated store file: false
-- must ignore it (no cross-session load), true must load it
vim.cmd('bdelete!') -- unload the debounced buffer: its notes would come from the store
local target = DATA .. '/debounced_target.lua'
mg.setup { persist = false, json_path = DATA .. '/debounced.json' }
local loaded_with_false = false
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == target then loaded_with_false = true end
end
assert(not loaded_with_false, 'persist=false loads no cross-session state')
mg.setup { persist = true, json_path = DATA .. '/debounced.json' }
local loaded_with_true = false
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == target then loaded_with_true = true end
end
assert(loaded_with_true, 'persist=true loads cross-session state')

-- ===========================================================================
-- PHASE 10: text robustness — Unicode (CJK, emoji, combining marks, RTL),
-- extreme lengths. Invariants to pin: JSON store round-trip is byte-exact
-- for arbitrary text; virt_lines rows == text lines regardless of content;
-- preview/export/navigation never crash on any of it. NOT tested: pixel
-- width of glyphs (nvim's strdisplaywidth domain).
-- ===========================================================================
mg.setup { persist = true, json_path = STORE }
local uni = DATA .. '/unicode.lua'
write_file(uni, 'ascii\n中文注释\nemoji 🚀🔥🎨\ncombining áé\nrtl مر حبا\nlong ' ..
  string.rep('я', 5000) .. '\n')
vim.cmd('edit ' .. vim.fn.fnameescape(uni))
local ub = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb)
  cb('примечание ✓ 日本語 🎌 — 中文 — 🚀')
end
vim.api.nvim_win_set_cursor(0, { 2, 0 }) -- '中文注释'
mg.add_comment()
marks = vim.api.nvim_buf_get_extmarks(ub, ns, 0, -1, { details = true })
assert(#marks == 1, 'unicode note added, got ' .. #marks)
assert(#marks[1][4].virt_lines == 1, 'one text line -> one virt row regardless of glyph width')
assert(marks[1][4].virt_lines[1][2][1]:find('日本語', 1, true),
  'CJK survives into the virt line')
mg.flush_store()
local uni_entry
for _, e in ipairs(read_store(STORE).files[uni]) do
  if e.text:find('примечание', 1, true) then uni_entry = e end
end
assert(uni_entry ~= nil and uni_entry.text == 'примечание ✓ 日本語 🎌 — 中文 — 🚀',
  'CJK/emoji comment survives the JSON round-trip byte-exact, got: '
    .. tostring(uni_entry and uni_entry.text))
-- extreme lengths: 200-line note (inline rows uncapped) + 10k-char single line
vim.ui.input = function(opts, cb)
  local many = {}
  for i = 1, 200 do many[i] = 'строка ' .. i end
  cb(table.concat(many, '\n'))
end
vim.api.nvim_win_set_cursor(0, { 3, 0 })
mg.add_comment()
marks = vim.api.nvim_buf_get_extmarks(ub, ns, 0, -1, { details = true })
local long_note
for _, mm in ipairs(marks) do
  if mm[2] == 2 then long_note = mm end
end
assert(long_note ~= nil and #long_note[4].virt_lines == 200,
  'a 200-line note renders 200 virt rows, got ' .. #(long_note[4].virt_lines or {}))
vim.ui.input = function(opts, cb)
  cb(string.rep('𝕌𝕟𝕚𝕔𝕠𝕕𝕖 ', 1000)) -- ~10k chars, astral-plane per word
end
vim.api.nvim_win_set_cursor(0, { 5, 0 })
mg.add_comment()
all = mg.get_all_comments()
local astral
for _, c in ipairs(all) do
  if c.text:find('𝕌𝕟𝕚𝕔𝕠𝕕𝕖', 1, true) then astral = c end
end
assert(astral ~= nil and #astral.text > 9000, 'a ~10k astral-plane note round-trips')
-- restore through the whole pipeline: reload -> anchor -> text intact
mg.flush_store()
vim.cmd('bdelete!')
vim.cmd('edit ' .. vim.fn.fnameescape(uni))
marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_get_current_buf(), ns, 0, -1, {})
assert(#marks == 3, 'all unicode/length notes restored, got ' .. #marks)
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg:find('unicode%.lua:2 примечание ✓ 日本語'), 'export keeps CJK/emoji text: ' .. reg)

