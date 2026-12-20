-- ===========================================================================
-- PHASE 11: clipboard provider detection (forced probes: machine-independent)
-- ===========================================================================
local real_exec = vim.fn['provider#clipboard#Executable']

-- 10a. provider present (stubbed) -> success notify, exact export written to
-- "+", unnamed register untouched (a user's yank must never be clobbered)
local export_mod = require 'marginalis.export'
vim.fn['provider#clipboard#Executable'] = function() return 'stub-exe' end
vim.g.clipboard = nil
mg.setup { persist = true, json_path = STORE, include_code = false }
vim.fn.setreg('+', '')
vim.fn.setreg('"', 'MY YANKED TEXT')
reset_warnings()
mg.export_to_clipboard()
local expected_export = export_mod.format(mg.get_all_comments(), mg._config())
assert(expected_export ~= '' and vim.fn.getreg('+') == expected_export,
  'export writes the exact formatted text to "+", got: ' .. vim.fn.getreg('+'))
assert(vim.fn.getreg('"') == 'MY YANKED TEXT',
  'with a provider, the unnamed register must be left untouched')
assert(reset_warnings() == 0, 'working provider export must not warn')

-- 10b. a valid user-defined g:clipboard counts as a provider even when the
-- built-in probe returns nothing. (Neovim caches the clipboard provider once
-- loaded, so assert provider detection + export success rather than swapping
-- in a new copy handler mid-session.)
vim.fn['provider#clipboard#Executable'] = function() return '' end
vim.g.clipboard = {
  name = 'stub-provider',
  copy = { ['+'] = function() end, ['*'] = function() end },
  paste = { ['+'] = function() return { {}, 'v' } end,
            ['*'] = function() return { {}, 'v' } end },
  cache_enabled = false,
}
assert(require('marginalis.clipboard').provider() == 'stub-provider',
  'valid g:clipboard is reported as the clipboard provider')
vim.fn.setreg('"', 'MY YANKED TEXT')
reset_warnings()
mg.export_to_clipboard()
assert(reset_warnings() == 0, 'valid g:clipboard export must not warn')
assert(vim.fn.getreg('"') == 'MY YANKED TEXT', 'g:clipboard counts as a provider')

-- 10b2. invalid g:clipboard shapes are NOT providers (and an unknown string
-- disables the built-in fallback, matching Neovim's provider semantics)
local clipboard_mod = require 'marginalis.clipboard'
vim.g.clipboard = { name = 'broken', copy = {}, paste = {} }
assert(clipboard_mod.provider() == nil, 'invalid g:clipboard table is not a provider')
vim.g.clipboard = { name = 'broken' }
assert(clipboard_mod.provider() == nil, 'g:clipboard without copy/paste is invalid')
vim.g.clipboard = 'definitely-not-a-provider'
vim.fn['provider#clipboard#Executable'] = function() return 'stub-builtin' end
assert(clipboard_mod.provider() == nil, 'unknown g:clipboard string disables built-ins')
vim.g.clipboard = false
vim.fn['provider#clipboard#Executable'] = function() return 'stub-builtin' end
assert(clipboard_mod.provider() == 'stub-builtin',
  'g:clipboard=false opts into built-in provider detection')
vim.g.clipboard = true
assert(clipboard_mod.provider() == nil, 'g:clipboard=true is invalid')

-- 10c. no provider at all: warn + unnamed-register fallback
vim.g.clipboard = nil
vim.fn['provider#clipboard#Executable'] = function() return '' end
reset_warnings()
vim.fn.setreg('"', '')
vim.fn.setreg('+', '')
mg.export_to_clipboard()
assert(#WARNINGS == 1 and WARNINGS[1]:find('unnamed register', 1, true),
  'missing-provider warning names the unnamed fallback: ' .. vim.inspect(WARNINGS))
assert(reset_warnings() == 1, 'missing provider must warn')
assert(vim.fn.getreg('"'):find('demo.lua:2', 1, true),
  'without a provider the text lands in the unnamed register as a fallback')
vim.fn['provider#clipboard#Executable'] = real_exec
vim.g.clipboard = fake_clipboard()

-- ===========================================================================
-- PHASE 12: review buffer — all notes in one editable draft buffer.
-- NO two-way sync: edits live only in the review copy; the canonical notes
-- stay in the store. The user tweaks text there, copies it, sends it away.
-- ===========================================================================
mg.open_review()
local rb = find_review_buf()
assert(rb ~= nil and vim.api.nvim_buf_is_valid(rb), 'review buffer created')
assert(vim.bo[rb].buftype == '', 'review buffer is a plain editable buffer')
local review_win
for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  if vim.api.nvim_win_get_buf(w) == rb then review_win = w end
end
assert(review_win ~= nil, 'review buffer is displayed')

-- content: sections sorted by path then line (get_all_comments order), one
-- header per note, bodies inline, blank line between sections — the expected
-- rows are built here independently from the module's formatter
local expected = {}
for _, c in ipairs(mg.get_all_comments()) do
  expected[#expected + 1] = ('=== %s:%d%s ==='):format(c.relpath, c.line,
    c.end_line > c.line and ('-' .. c.end_line) or '')
  for _, l in ipairs(vim.split(c.text, '\n', { plain = true })) do
    expected[#expected + 1] = l
  end
  expected[#expected + 1] = ''
end
local got = vim.api.nvim_buf_get_lines(rb, 0, -1, false)
assert(#got == #expected, ('review buffer rows %d ~= expected %d'):format(#got, #expected))
for i = 1, #expected do
  assert(got[i] == expected[i], ('review row %d mismatch:\nexpected %q\ngot      %q')
    :format(i, expected[i], got[i]))
end

-- 12a. edits in the review buffer belong to the user: a re-open with
-- unsaved edits focuses the buffer and must NOT clobber them
vim.api.nvim_buf_set_lines(rb, 0, -1, false, { 'my edited line' })
assert(vim.bo[rb].modified, 'precondition: edited review buffer')
reset_warnings()
mg.open_review()
assert(reset_warnings() == 1, 're-open with unsaved edits must warn')
got = vim.api.nvim_buf_get_lines(rb, 0, -1, false)
assert(#got == 1 and got[1] == 'my edited line', 'the edited copy must survive re-open')

-- 12a2. the buffer-local copy key sends the EDITED content to "+":
-- full equality — the review copy is exactly what gets sent
vim.fn.setreg('+', '')
vim.api.nvim_buf_call(rb, function() mg.copy_review() end)
assert(vim.fn.getreg('+') == 'my edited line',
  'buffer-local copy sends the edited review content to "+"')

-- 12a3. the buffer-local keymaps carry which-key descriptions. which-key
-- renders the keymap `desc` field next to each key; with a nil desc the
-- popup shows the key with an EMPTY label (what "g" looked broken).
local rkmaps = vim.api.nvim_buf_get_keymap(rb, 'n')
local rdesc = {}
for _, mk in ipairs(rkmaps) do rdesc[mk.lhs] = mk.desc or '' end
assert(rdesc['gy'] ~= nil and rdesc['gy'] ~= '',
  'review gy keymap must carry a which-key desc, got: ' .. tostring(rdesc['gy']))
assert(rdesc['q'] ~= nil and rdesc['q'] ~= '',
  'review q keymap must carry a which-key desc, got: ' .. tostring(rdesc['q']))
assert(rdesc['<CR>'] ~= nil and rdesc['<CR>'] ~= '',
  'review <CR> keymap must carry a which-key desc, got: ' .. tostring(rdesc['<CR>']))

-- 12b. an unmodified re-open re-renders the canonical list exactly
vim.bo[rb].modified = false
mg.open_review()
got = vim.api.nvim_buf_get_lines(rb, 0, -1, false)
assert(#got == #expected, ('unmodified re-open row count %d ~= %d'):format(#got, #expected))
for i = 1, #expected do
  assert(got[i] == expected[i], ('unmodified re-open row %d mismatch:\nexpected %q\ngot      %q')
    :format(i, expected[i], got[i]))
end
assert(vim.bo[rb].modified == false, 'the refreshed buffer is clean')

-- 12b2. the review buffer must not leak into get_all_comments
local n_before = #mg.get_all_comments()
mg.open_review() -- unmodified -> refresh
assert(#mg.get_all_comments() == n_before,
  'the review buffer must not appear in the notes collection')

-- 12c. close_review wipes the review buffer
mg.close_review()
assert(find_review_buf() == nil, 'close_review removes the review buffer')

-- 12d. a closed review buffer is recreated from the store on re-open
mg.open_review()
rb = find_review_buf()
assert(rb ~= nil and #vim.api.nvim_buf_get_lines(rb, 0, -1, false) == #expected,
  'a closed review buffer is recreated on open')
mg.close_review()

-- 12e. <CR> on a header jumps to that note's file/line; q closes the review
mg.open_review()
rb = find_review_buf()
assert(rb ~= nil, '12e: review buffer reopened')
vim.api.nvim_set_current_buf(rb)
local cr_map = vim.fn.maparg('<CR>', 'n', false, true)
assert(type(cr_map) == 'table' and type(cr_map.callback) == 'function',
  '12e: review <CR> callback exists')
local first_header_line, first_header
local rb_lines = vim.api.nvim_buf_get_lines(rb, 0, -1, false)
for i, l in ipairs(rb_lines) do
  if l:match('^=== ') then first_header_line = i first_header = l break end
end
assert(first_header_line ~= nil, '12e: review has a header line')
local first_note = mg.get_all_comments()[1]
assert(first_header == ('=== %s:%d%s ==='):format(first_note.relpath, first_note.line,
    first_note.end_line > first_note.line and ('-' .. first_note.end_line) or ''),
  '12e: first header matches first sorted note')
vim.api.nvim_buf_call(rb, function()
  vim.api.nvim_win_set_cursor(0, { first_header_line, 0 })
  local ok_cr, err_cr = pcall(cr_map.callback)
  assert(ok_cr, '12e: <CR> callback must not error: ' .. tostring(err_cr))
end)
assert(vim.fs.normalize(vim.api.nvim_buf_get_name(0)) == vim.fs.normalize(first_note.abspath),
  '12e: <CR> jumps to the source file, got ' .. vim.api.nvim_buf_get_name(0))
assert(vim.fn.line '.' == first_note.line,
  '12e: <CR> jumps to the note line, got ' .. vim.fn.line '.')
mg.open_review()
rb = find_review_buf()
assert(rb ~= nil, '12e: review buffer reopened for q')
vim.api.nvim_set_current_buf(rb)
local q_map = vim.fn.maparg('q', 'n', false, true)
assert(type(q_map) == 'table' and type(q_map.callback) == 'function',
  '12e: review q callback exists')
local ok_q, err_q = pcall(q_map.callback)
assert(ok_q, '12e: q callback must not error: ' .. tostring(err_q))
assert(#vim.fn.win_findbuf(rb) == 0 and vim.api.nvim_get_current_buf() ~= rb,
  '12e: q closes the review window')
mg.close_review()
assert(find_review_buf() == nil, '12e: close_review removes the hidden review buffer')

