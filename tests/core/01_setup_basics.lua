-- marginalis.nvim core test suite — fully synchronous, headless.
-- No time dependency for state assertions: debounced writes are bypassed via
-- M.flush_store(); the ONE async behavior (the debounce landing on disk) is
-- asserted through a vim.wait predicate whose pass condition is the file
-- itself. Every assertion verifies exactly what its message names.
local WARNINGS, ERRORS = {}, {}
local function reset_warnings()
  local n = #WARNINGS
  WARNINGS = {}
  return n
end
local function reset_errors()
  local n = #ERRORS
  ERRORS = {}
  return n
end
vim.notify = function(msg, lvl)
  if lvl == vim.log.levels.WARN then WARNINGS[#WARNINGS + 1] = msg end
  if lvl == vim.log.levels.ERROR then ERRORS[#ERRORS + 1] = msg end
  print(('[NOTIFY %s] %s'):format(tostring(lvl), msg))
end

-- Hermetic clipboard: CI runners have no clipboard provider, so writes to
-- "+" would be silently dropped and every export assertion would fail.
-- A Lua-function g:clipboard round-trips exactly on every machine.
-- Phase 11 overrides it to exercise provider detection and restores a
-- fresh instance afterwards.
local function fake_clipboard()
  local store = {}
  local function copy(lines) store = lines end
  local function paste() return { store, 'v' } end
  return {
    name = 'marginalis-test-clipboard',
    copy = { ['+'] = copy, ['*'] = copy },
    paste = { ['+'] = paste, ['*'] = paste },
    cache_enabled = false,
  }
end
vim.g.clipboard = fake_clipboard()

local plugin_dir = vim.fn.getcwd()
vim.opt.runtimepath:prepend(plugin_dir)
local DATA = '/tmp/opencode/mg_data_' .. vim.fn.getpid()
-- Bootstrap: wipe DATA and its store-write siblings (.bak/.tmp/.unreadable
-- live NEXT to the path, so leftover siblings from previous runs would
-- otherwise poison failure-path tests).
vim.fn.delete(DATA, 'rf')
vim.fn.delete(DATA .. '.bak', 'rf')
vim.fn.delete(DATA .. '.tmp', 'rf')
vim.fn.delete(DATA .. '.unreadable', 'rf')
vim.fn.mkdir(DATA, 'p')
vim.api.nvim_create_autocmd('VimLeavePre', {
  callback = function() vim.fn.delete(DATA, 'rf') end,
})
-- Scope: project_root defaults to the cwd at setup, and get_all_comments /
-- clear_project_comments / export / review / pick all honor it. The suite
-- plays the role of "nvim opened in the fixture directory".
vim.fn.chdir(DATA)

local mg = require('marginalis')
local ns = vim.api.nvim_create_namespace('marginalis_comments')
-- Hoisted: range namespace + helpers usable by both Phase 4 and Phase 13.
local range_ns = vim.api.nvim_create_namespace 'marginalis_range'
local function range_extmarks(buf)
  return vim.api.nvim_buf_get_extmarks(buf, range_ns, 0, -1, {})
end
local function range_details(buf, id)
  local res = vim.api.nvim_buf_get_extmark_by_id(buf, range_ns, id, { details = true })
  return res and res[3] or {}
end

local function write_file(path, content)
  local fh = io.open(path, 'w')
  fh:write(content)
  fh:close()
end

local function read_store(json_path)
  local fh = io.open(json_path, 'r')
  if not fh then return nil end
  local decoded = vim.json.decode(fh:read '*a')
  fh:close()
  return decoded
end

local function read_raw(path)
  local fh = io.open(path, 'r')
  if not fh then return nil end
  local raw = fh:read '*a'
  fh:close()
  return raw
end

local function float_windows()
  local out = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(w).relative ~= '' then
      out[#out + 1] = w
    end
  end
  return out
end

local function contains(list, value)
  for _, v in ipairs(list) do
    if v == value then return true end
  end
  return false
end

local function find_review_buf()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == 'marginalis://review' then return b end
  end
  return nil
end

-- ===========================================================================
-- PHASE 0: setup option guards ({field = false} never crashes) + the empty
-- store must encode "files":{} (an OBJECT) — the first-release encode bug
-- ===========================================================================
local ok0, err0 = pcall(mg.setup,
  { persist = false, keymaps = false, telescope = false, preview = false,
    json_path = DATA .. '/guards.json' })
assert(ok0, 'setup with boolean keymaps/telescope/preview must not crash: ' .. tostring(err0))

mg.setup { persist = true, json_path = DATA .. '/empty_store.json' }
mg.flush_store()
local raw_empty = read_raw(DATA .. '/empty_store.json')
assert(raw_empty:find('"files":{}', 1, true),
  'empty store must encode files as an object, raw: ' .. raw_empty)
assert(not raw_empty:find('"files":%[%]', 1, false),
  'empty store must not encode files as an array, raw: ' .. raw_empty)
-- .bak contract on a controlled sequence: the first write has nothing
-- previous -> no .bak; the next write backs up the previous content
assert(io.open(DATA .. '/empty_store.json.bak', 'r') == nil,
  'first write: no .bak yet (nothing previous to back up)')
mg.flush_store()
assert(read_raw(DATA .. '/empty_store.json.bak') == raw_empty,
  'the second write backs up the previous store byte-for-byte')

-- ===========================================================================
-- PHASE 1: identity + guards/refusals (nothing loaded, store empty,
-- persist=false so no cross-session state is involved at all)
-- ===========================================================================
mg.setup { persist = false, keymaps = false, json_path = DATA .. '/p1.json' }
assert(vim.api.nvim_get_namespaces()['marginalis_comments'] ~= nil, 'namespace name')
assert(vim.fn.hlexists('MarginalisBanner') > 0, 'MarginalisBanner hl')
assert(vim.fn.hlexists('MarginalisSign') > 0, 'MarginalisSign hl')
assert(#mg.get_all_comments() == 0, 'fresh store must be empty')

local path = DATA .. '/demo.lua'
write_file(path, 'local a = 1\nlocal b = 2\nlocal c = 3\nlocal d = 4\nlocal e = 5\n')
vim.cmd('edit ' .. vim.fn.fnameescape(path))
local bufnr = vim.api.nvim_get_current_buf()

-- 1a. nofile buffer refused: warn + no extmark. Give it a real file-like
-- name so the buftype guard (not just the empty-name guard) is exercised.
local nofile_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_option_value('buftype', 'nofile', { buf = nofile_buf })
vim.api.nvim_buf_set_name(nofile_buf, DATA .. '/nofile_named.lua')
vim.api.nvim_set_current_buf(nofile_buf)
local saved_ui_input = vim.ui.input
vim.ui.input = function(_, cb) cb('nofile probe should never be added') end
reset_warnings()
mg.add_comment()
vim.ui.input = saved_ui_input
assert(reset_warnings() == 1, 'add in named nofile buffer must warn')
assert(#vim.api.nvim_buf_get_extmarks(nofile_buf, ns, 0, -1, {}) == 0,
  'no extmark in nofile buffer')
for _, fn in ipairs({ mg.edit_comment, mg.clear_current_comment,
  mg.toggle_comments, mg.preview_comment }) do
  reset_warnings()
  fn()
  assert(reset_warnings() == 1, 'nofile buffer action must warn')
end
assert(#float_windows() == 0, 'preview refused in nofile buffer')

-- 1b. unnamed buffer refused
local unnamed = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(unnamed)
reset_warnings()
mg.add_comment()
assert(reset_warnings() == 1, 'add in unnamed buffer must warn')
assert(#vim.api.nvim_buf_get_extmarks(unnamed, ns, 0, -1, {}) == 0,
  'no extmark in unnamed buffer')
vim.api.nvim_buf_delete(unnamed, { force = true })

-- 1c. URI-like name refused
local uri_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(uri_buf, 'fugitive://repo/x.lua')
vim.api.nvim_set_current_buf(uri_buf)
reset_warnings()
mg.add_comment()
assert(reset_warnings() == 1, 'add in URI-scheme buffer must warn')
vim.api.nvim_buf_delete(uri_buf, { force = true })

-- 1d. zero-comment actions: warn, no crash, no side effects
reset_warnings()
mg.clear_current_comment()
assert(reset_warnings() == 1, 'clear with no comment must warn')
mg.edit_comment()
assert(reset_warnings() == 1, 'edit with no comment must warn')
mg.next_comment()
assert(reset_warnings() == 1, 'next with no comments must warn')
mg.prev_comment()
assert(reset_warnings() == 1, 'prev with no comments must warn')
mg.toggle_comments()
assert(reset_warnings() == 1, 'toggle with no comments must warn')
mg.export_to_clipboard()
assert(reset_warnings() == 1, 'export with no comments must warn')
mg.preview_comment()
assert(reset_warnings() == 1, 'preview with no comment must warn')
assert(#float_windows() == 0, 'preview with no comment must not open a window')
vim.fn.setqflist({}, 'r')
mg.pick_comments()
assert(reset_warnings() == 1, 'pick with no comments must warn')
assert(#vim.fn.getqflist() == 0, 'pick with no comments must not open quickfix')
mg.open_review()
assert(reset_warnings() == 1, 'review buffer with no notes must warn')

-- 1e. add_comment with cancelled (empty) input: no extmark, no side effects
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.ui.input = function(opts, cb) cb('') end
mg.add_comment()
assert(#vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {}) == 0,
  'cancelled input must not create an extmark')

-- ===========================================================================
-- PHASE 2: happy paths
-- ===========================================================================
local STORE = DATA .. '/store1.json'
mg.setup { persist = true, json_path = STORE } -- default keymaps on
assert(vim.fn.maparg('<leader>Ra', 'n') ~= '', 'add map')
assert(vim.fn.maparg('<leader>Re', 'n') ~= '', 'edit map')
assert(vim.fn.maparg('<leader>Rc', 'n') ~= '', 'clear map')
assert(vim.fn.maparg('<leader>Rx', 'n') ~= '', 'export map')
assert(vim.fn.maparg('<leader>Rp', 'n') ~= '', 'pick map')
assert(vim.fn.maparg('<leader>Rt', 'n') ~= '', 'toggle map')
assert(vim.fn.maparg('<leader>Rv', 'n') ~= '', 'preview map')
assert(vim.fn.maparg(']R', 'n') ~= '', 'next map')
assert(vim.fn.maparg('[R', 'n') ~= '', 'prev map')

-- 2a. single-line comment on L2: full extmark anatomy
vim.ui.input = function(opts, cb) cb('fix this') end
vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.add_comment()
local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
assert(#marks == 1, 'one comment expected, got ' .. #marks)
local m = marks[1]
assert(m[2] == 1, 'anchored to row 1 (line 2), got row ' .. m[2])
assert(m[4].virt_lines and #m[4].virt_lines == 1, 'virt_lines rows: ' .. #(m[4].virt_lines or {}))
assert(m[4].virt_lines[1][1][1]:find('⚑', 1, true), 'sign glyph in virt line')
assert(m[4].virt_lines[1][1][2] == 'MarginalisSign', 'sign hl on the glyph chunk')
assert(m[4].virt_lines[1][2][1]:find('[L2]', 1, true), 'header contains [L2]: '
  .. tostring(m[4].virt_lines[1][2][1]))
assert(m[4].virt_lines[1][2][2] == 'MarginalisBanner', 'banner hl in virt line')
assert(m[4].virt_lines_above == false,
  'comment text renders BELOW its line (virt_lines_above == false)')
assert(m[4].sign_text ~= nil and m[4].sign_text ~= '', 'sign_text present')
assert(m[4].sign_hl_group == 'MarginalisSign', 'sign_hl_group')

-- 2b. multiline comment on L4: one virt row per text line
vim.ui.input = function(opts, cb) cb('multi\nline note') end
vim.api.nvim_win_set_cursor(0, { 4, 0 })
mg.add_comment()
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
assert(#marks == 2, 'two comments expected, got ' .. #marks)
local multi = marks[2]
assert(multi[2] == 3, 'second comment anchored to row 3 (line 4), got ' .. multi[2])
assert(#multi[4].virt_lines == 2, 'multiline -> 2 virt rows, got ' .. #multi[4].virt_lines)

-- 2c. visual range over lines 3..5
vim.ui.input = function(opts, cb) cb('range note') end
vim.cmd('normal! 3GV2j')
mg.add_comment()
local all = mg.get_all_comments()
local range_c
for _, c in ipairs(all) do
  if c.text == 'range note' then range_c = c end
end
assert(range_c ~= nil, 'range comment collected')
assert(range_c.line == 3 and range_c.end_line == 5,
  ('range must be L3-L5, got L%d-L%d'):format(range_c.line, range_c.end_line))

-- 2c.1 visual add returns to normal mode: the range is captured and visual
-- mode is left BEFORE the prompt (vim.ui.input restores the invoking mode,
-- so exiting only after the callback would be undone).
vim.ui.input = function(opts, cb) cb('visual exit note') end
vim.cmd('normal! 1GV1j')
assert(vim.fn.mode() == 'V', '2c.1: precondition — visual line mode active')
mg.add_comment()
assert(vim.fn.mode() == 'n', '2c.1: normal mode after a visual add, got ' .. vim.fn.mode())
local visual_marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
assert(#visual_marks == 4, '2c.1: note added from the visual range, got ' .. #visual_marks)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.clear_current_comment()
assert(#vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {}) == 3,
  '2c.1: cleanup leaves the three phase-2 notes')

-- 2d. export text: entries + multiline joined, no code/context
vim.fn.setreg('+', '') -- the OS clipboard is shared across runs: start clean
mg.export_to_clipboard()
local rel = 'demo.lua' -- relpath is computed relative to project_root
local reg = vim.fn.getreg('+')
assert(reg == rel .. ':2 fix this\n' .. rel .. ':3-5 range note\n'
  .. rel .. ':4 multi line note',
  'export matches the documented format exactly, got:\n' .. reg)
assert(not reg:find('  > ', 1, true), 'no code without include_code/context')
assert(not reg:find('  ~ ', 1, true), 'no context without context_lines')

-- 2e. include_code = true
mg.setup { persist = true, json_path = STORE, include_code = true }
vim.fn.setreg('+', '')
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg:find('  > local b = 2', 1, true), 'code line of L2: ' .. reg)
assert(reg:find('  > local d = 4', 1, true), 'code line of L4: ' .. reg)

-- 2f. context_lines = 1
mg.setup { persist = true, json_path = STORE, context_lines = 1 }
vim.fn.setreg('+', '')
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg:find('  ~ local a = 1', 1, true), 'context before L2: ' .. reg)
assert(reg:find('  ~ local c = 3', 1, true), 'context after L2: ' .. reg)

-- 2g. the debounced write lands on its own (no flush_store). The earlier
-- setup() calls flushed the pre-existing notes, so add a fresh probe note
-- after the last setup and wait for THAT to appear; then clear it again (the
-- next setup flushes the deletion before the phase-3 reload).
vim.ui.input = function(opts, cb) cb('debounce probe') end
vim.api.nvim_win_set_cursor(0, { 5, 0 })
mg.add_comment()
local drained = vim.wait(2000, function()
  local raw = read_raw(STORE)
  return raw ~= nil and raw:find('debounce probe', 1, true) ~= nil
end, 25)
assert(drained, 'the debounced write lands on disk without flush_store')
assert(read_raw(STORE):find('range note', 1, true) ~= nil,
  'debounced write contains the whole store, not only the probe')
vim.api.nvim_win_set_cursor(0, { 5, 0 })
mg.clear_current_comment()

