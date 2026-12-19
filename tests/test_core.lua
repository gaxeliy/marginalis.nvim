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
local DATA = '/tmp/opencode/mg_data'
-- Bootstrap: wipe DATA and its store-write siblings (.bak/.tmp/.unreadable
-- live NEXT to the path, so leftover siblings from previous runs would
-- otherwise poison failure-path tests).
vim.fn.delete(DATA, 'rf')
vim.fn.delete(DATA .. '.bak', 'rf')
vim.fn.delete(DATA .. '.tmp', 'rf')
vim.fn.delete(DATA .. '.unreadable', 'rf')
vim.fn.mkdir(DATA, 'p')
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

-- 1a. nofile buffer refused: warn + no extmark
local nofile_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_option_value('buftype', 'nofile', { buf = nofile_buf })
vim.api.nvim_set_current_buf(nofile_buf)
reset_warnings()
mg.add_comment()
assert(reset_warnings() == 1, 'add in nofile buffer must warn')
assert(#vim.api.nvim_buf_get_extmarks(nofile_buf, ns, 0, -1, {}) == 0,
  'no extmark in nofile buffer')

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
local rel = vim.fn.fnamemodify(path, ':~:.') -- the plugin's relpath rule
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

-- 2g. the debounced write lands on its own (no flush_store) before any
-- setup() switches json_path away — this also drains the pending timer so
-- later phases observe only their own schedules
local drained = vim.wait(2000, function()
  local raw = read_raw(STORE)
  return raw ~= nil and raw:find('range note', 1, true) ~= nil
end, 25)
assert(drained, 'the debounced write lands on disk without flush_store')

-- ===========================================================================
-- PHASE 3: store schema, atomicity, foreign shapes, EOF clamp, write errors.
-- NOTE: the production default json_path (stdpath('data')/marginalis.json)
-- is deliberately never touched — every store lives under DATA.
-- ===========================================================================
mg.setup { persist = true, json_path = STORE, context_lines = 0 }
mg.get_all_comments() -- heal the store from live extmarks after the reload
mg.flush_store()
local decoded = read_store(STORE)
assert(decoded ~= nil, 'store file written after flush')
assert(decoded.version == 1, 'version field: ' .. tostring(decoded.version))
assert(type(decoded.files) == 'table' and decoded.files[path] ~= nil,
  'files contains the path key')
assert(type(decoded.files[path][1]) == 'table', 'entries are tables (a real map)')
assert(#decoded.files[path] == 3, '3 entries stored, got ' .. #(decoded.files[path] or {}))
local anchor_checked
for _, e in ipairs(decoded.files[path]) do
  if e.text == 'fix this' then anchor_checked = e end
end
assert(anchor_checked ~= nil, 'L2 entry stored')
assert(anchor_checked.anchor == 'local b = 2', 'anchor is the commented line')
assert(anchor_checked.line == 2 and anchor_checked.end_line == 2, 'range stored')
assert(raw_empty and read_raw(STORE):find('"ts"', 1, true) == nil,
  'ts field dropped from the store schema')
assert(io.open(STORE .. '.tmp', 'r') == nil, 'atomic write leaves no tmp file')

-- 3a. foreign store shapes are ignored, never crash, never inject comments
-- (the collection is captured before and must be IDENTICAL after: any
-- injected comment — under any name — fails this)
local foreign_shapes = {
  ['array_empty.json'] = '[]',
  ['array_items.json'] = '[{"line":1,"text":"orphan note"}]',
  ['flat_map.json'] = '{"/tmp/opencode/mg_data/other.lua":[{"line":3,"text":"old note"}]}',
  -- infected notes live at IN-PROJECT absolute paths so a wrongly accepted
  -- shape would surface in the (project-scoped) collection and be caught
  ['wrong_version.json'] =
    '{"version":2,"files":{"' .. DATA .. '/future_file.lua":[{"line":1,"text":"future note"}]}}',
  ['missing_version.json'] =
    '{"files":{"' .. DATA .. '/no_version_file.lua":[{"line":1,"text":"no version note"}]}}',
  ['corrupt2.json'] = '{"version": 1, "files":',
}
local pre_uids = {}
for _, c in ipairs(mg.get_all_comments()) do
  pre_uids[#pre_uids + 1] = c.uid
end
for fname, content in pairs(foreign_shapes) do
  local fpath = DATA .. '/' .. fname
  write_file(fpath, content)
  local okf, errf = pcall(mg.setup, { persist = true, json_path = fpath })
  assert(okf, 'foreign shape "' .. fname .. '" loads without crash: ' .. tostring(errf))
  local post_uids = {}
  for _, c in ipairs(mg.get_all_comments()) do
    post_uids[#post_uids + 1] = c.uid
    assert(c.text ~= 'orphan note' and c.text ~= 'old note'
      and c.text ~= 'future note' and c.text ~= 'no version note',
      'foreign shape "' .. fname .. '" must not inject comments')
  end
  table.sort(pre_uids)
  table.sort(post_uids)
  assert(#pre_uids == #post_uids, 'foreign shape "' .. fname .. '" changed the collection size')
  for j = 1, #pre_uids do
    assert(pre_uids[j] == post_uids[j], 'foreign shape "' .. fname
      .. '" changed the collection')
  end
  os.remove(fpath)
end

-- 3b. unreadable-but-existing store is preserved byte-for-byte before any
-- later write can replace it
local CORRUPT = '{"version": 1, "files": {"oops'
write_file(STORE, CORRUPT)
mg.setup { persist = true, json_path = STORE }
assert(read_raw(STORE .. '.unreadable') == CORRUPT,
  'unreadable store preserved as .unreadable (byte-exact)')
mg.get_all_comments() -- store is empty now; heal brings the live notes back
mg.flush_store()
assert(read_raw(STORE .. '.unreadable') == CORRUPT,
  '.unreadable survives the first successful write')
decoded = read_store(STORE)
assert(decoded.version == 1 and decoded.files[path] ~= nil,
  'the store recovers to a valid format after a failed load')

-- 3c. store write failures surface as errors, not silence.
-- json_path inside a nonexistent directory -> writefile itself fails.
mg.setup { persist = true, json_path = DATA .. '/no_such_dir/store.json' }
vim.ui.input = function(opts, cb) cb('write failure note') end
vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.add_comment()
reset_errors()
mg.flush_store()
assert(reset_errors() == 1, 'failed store write must notify an error')

-- 3c1. a directory-shaped json_path must never be renamed or replaced:
-- the write fails with an error and the directory survives untouched
vim.fn.mkdir(DATA .. '/as_dir', 'p')
mg.setup { persist = true, json_path = DATA .. '/as_dir' }
vim.ui.input = function(opts, cb) cb('dir victim') end
vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.add_comment()
reset_errors()
mg.flush_store()
assert(reset_errors() == 1, 'directory-shaped json_path must notify an error')
assert(vim.fn.isdirectory(DATA .. '/as_dir') == 1,
  'the directory must survive a failed store write untouched')

-- 3c2. merge edge cases at LOAD time: uid == 0 reassigned, end_line < line
-- clamped (pure store semantics — restore clamping is 3d's job)
local path_edge = DATA .. '/edge.lua'
write_file(path_edge, 'e1\ne2\n')
write_file(DATA .. '/store_edge.json',
  ('{"version":1,"files":{"%s":[{"line":5,"end_line":2,"text":"edge note","uid":0}]}}'):format(path_edge))
mg.setup { persist = true, json_path = DATA .. '/store_edge.json' }
local edge_entry
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == path_edge then edge_entry = c end
end
assert(edge_entry ~= nil, 'edge-case store entry loaded')
assert(edge_entry.line == 5 and edge_entry.end_line == 5,
  'end_line < line clamped to line at load, got L' .. edge_entry.line .. '-L' .. edge_entry.end_line)
assert(edge_entry.uid > 0, 'uid 0 reassigned to a fresh positive uid')

-- 3d. restore clamps a line beyond EOF to the last line — with an anchor:
-- the clamped fallback must NOT overwrite the stored anchor (the anchor can
-- still match after further edits)
local clamp_path = DATA .. '/clamp_demo.lua'
write_file(clamp_path, 'x\ny\nz\n')
write_file(DATA .. '/store_clamp.json',
  ('{"version":1,"files":{"%s":[{"line":9,"text":"beyond eof","end_line":9,"anchor":"gamma","uid":55}]}}'):format(clamp_path))
mg.setup { persist = true, json_path = DATA .. '/store_clamp.json' }
vim.cmd('edit ' .. vim.fn.fnameescape(clamp_path))
local buf3 = vim.api.nvim_get_current_buf()
marks = vim.api.nvim_buf_get_extmarks(buf3, ns, 0, -1, { details = true })
assert(#marks == 1, 'clamp: comment restored, got ' .. #marks)
assert(marks[1][2] == 2, 'clamp: line 9 -> last line 3 (row 2), got row ' .. marks[1][2])
-- the extmark row alone can't fail (the API errors on out-of-range rows);
-- the PLUGIN-side clamp is proven by the store sync-back after a flush
mg.flush_store()
local clamp_entry
for _, e in ipairs(read_store(DATA .. '/store_clamp.json').files[clamp_path]) do
  if e.text == 'beyond eof' then clamp_entry = e end
end
assert(clamp_entry ~= nil and clamp_entry.line == 3,
  'clamp: store entry synced to the clamped line, got ' .. tostring(clamp_entry and clamp_entry.line))
assert(clamp_entry.anchor == 'gamma',
  'clamp+fallback must not overwrite the stored anchor, got '
    .. tostring(clamp_entry.anchor))
vim.cmd('bdelete!')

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

-- 4d4. editing a multiline note keeps its range (end_line)
local multi_line_c
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'multi\nline note' then multi_line_c = c end
end
assert(multi_line_c ~= nil and multi_line_c.end_line == 4, 'multiline note pre-state')
vim.api.nvim_win_set_cursor(0, { 4, 0 })
vim.fn.input = function(o) return 'multi\nline note v2' end
mg.edit_comment()
vim.fn.input = real_input
local v2_found = false
for _, c in ipairs(mg.get_all_comments()) do
  if c.text:find('v2', 1, true) then
    v2_found = true
    assert(c.line == 4 and c.end_line == 4,
      'edit keeps the stored range, got L' .. c.line .. '-L' .. c.end_line)
  end
end
assert(v2_found, 'the multiline note was actually re-edited (v2 present)')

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
  assert(e.text ~= 'range note', 'cleared entry gone from store')
end

-- 4f. M.delete_comment API (the unit backing the picker "d" action)
all = mg.get_all_comments()
mg.delete_comment(all[1]) -- sorted first = L1 big note
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
assert(#marks == 3, 'delete_comment removed extmark (4 -> 3), got ' .. #marks)
mg.flush_store()
entries = read_store(STORE).files[path]
assert(#entries == 3, 'delete_comment removed store entry, got ' .. #entries)

-- ===========================================================================
-- PHASE 5: anchor relocation on restore + unloaded-buffer collection
-- ===========================================================================
local path2 = DATA .. '/demo2.lua'
write_file(path2, 'alpha\nbeta\ngamma\ndelta\nepsilon\nzeta\n')
vim.cmd('edit ' .. vim.fn.fnameescape(path2))
local buf2 = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb) cb('anchor me') end
vim.api.nvim_win_set_cursor(0, { 3, 0 }) -- 'gamma'
mg.add_comment()
local demo2_entry
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == path2 then demo2_entry = c end
end
assert(demo2_entry ~= nil and demo2_entry.text == 'anchor me', 'comment added to demo2')
assert(demo2_entry.line == 3, 'demo2 comment at L3')
mg.flush_store()

-- session A -> B: file edited on disk (line inserted on top, gamma now L4);
-- the comment moves via anchor search, not via the stale line number
write_file(path2, 'zero\nalpha\nbeta\ngamma\ndelta\nepsilon\n')
vim.cmd('bdelete!')
vim.cmd('edit ' .. vim.fn.fnameescape(path2))
buf2 = vim.api.nvim_get_current_buf()
marks = vim.api.nvim_buf_get_extmarks(buf2, ns, 0, -1, { details = true })
assert(#marks == 1, 'comment restored after reload, got ' .. #marks)
assert(marks[1][2] == 3, 'anchor search moved comment to L4 (row 3), got row ' .. marks[1][2])
mg.flush_store()

-- anchor text gone entirely: restore falls back to the stored line (L4)
-- and must NOT overwrite the original anchor with the fallback line's text
write_file(path2, 'one\ntwo\nthree\nfour\nfive\nsix\n')
vim.cmd('bdelete!')
vim.cmd('edit ' .. vim.fn.fnameescape(path2))
buf2 = vim.api.nvim_get_current_buf()
marks = vim.api.nvim_buf_get_extmarks(buf2, ns, 0, -1, { details = true })
assert(#marks == 1, 'fallback restore after content rewrite, got ' .. #marks)
assert(marks[1][2] == 3, 'fallback keeps stored line (row 3), got row ' .. marks[1][2])
mg.flush_store()
local fallback_entry
for _, e in ipairs(read_store(STORE).files[path2] or {}) do
  if e.text == 'anchor me' then fallback_entry = e end
end
assert(fallback_entry ~= nil, 'fallback entry present in store')
assert(fallback_entry.anchor == 'gamma',
  'fallback restore must NOT overwrite the original anchor, got '
    .. tostring(fallback_entry.anchor))

-- unloaded buffer: collection comes from the store
vim.cmd('bdelete! ' .. buf2)
local from_store
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == path2 then from_store = c end
end
assert(from_store ~= nil, 'unloaded buffer comment collected from store')
assert(from_store.bufnr == nil, 'unloaded entry has no live bufnr')
assert(from_store.line == 4, 'store synced to anchor-adjusted line, got ' .. from_store.line)

-- export from an unloaded file exercises the readfile branch
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg:find('demo2%.lua:4 anchor me'), 'unloaded file export: ' .. reg)

-- 5b. include_code from an unloaded file: code comes from disk, not a buffer
mg.setup { persist = true, json_path = STORE, include_code = true }
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg:find('demo2%.lua:4 anchor me'), 'unloaded anchor entry: ' .. reg)
assert(reg:find('  > four', 1, true), 'unloaded file code line (readfile): ' .. reg)
mg.setup { persist = true, json_path = STORE, include_code = false }

-- 5c. quickfix fallback WITH comments: telescope is absent in this headless
-- run, so pick_comments must open a titled quickfix with the right item
vim.cmd('edit ' .. vim.fn.fnameescape(path2))
local buf2b = vim.api.nvim_get_current_buf()
vim.fn.setqflist({}, 'r')
reset_warnings()
mg.pick_comments()
assert(reset_warnings() == 1, 'missing telescope must warn')
assert(vim.fn.getqflist({ title = 0 }).title == 'Marginalis: review comments',
  'quickfix title set, got: ' .. tostring(vim.fn.getqflist({ title = 0 }).title))
local qf_items = vim.fn.getqflist()
assert(#qf_items > 0, 'quickfix holds the comments')
local qf_demo2
for _, item in ipairs(qf_items) do
  if item.bufnr == buf2b and item.lnum == 4 then qf_demo2 = item end
end
assert(qf_demo2 ~= nil, 'quickfix item points at demo2.lua:4')

-- 5c.1 telescope loads but its picker crashes (e.g. telescope.nvim requires
-- a newer Neovim than the one running): pick_comments must warn and fall
-- back to the quickfix list instead of propagating the error.
local telescope_modules = { 'telescope.pickers', 'telescope.finders',
  'telescope.actions', 'telescope.actions.state', 'telescope.config' }
local saved_modules = {}
for _, mod in ipairs(telescope_modules) do
  saved_modules[mod] = package.loaded[mod]
end
package.loaded['telescope.pickers'] = {
  new = function() return { find = function() error('telescope exploded') end } end,
}
package.loaded['telescope.finders'] = { new_table = function() return {} end }
package.loaded['telescope.actions'] = { close = function() end }
package.loaded['telescope.actions.state'] = { get_selected_entry = function() end }
package.loaded['telescope.config'] = { values = {
  generic_sorter = function() return {} end,
  grep_previewer = function() return {} end,
} }
vim.fn.setqflist({}, 'r')
reset_warnings()
mg.pick_comments()
assert(reset_warnings() == 1, 'broken telescope must warn')
assert(vim.fn.getqflist({ title = 0 }).title == 'Marginalis: review comments',
  'broken telescope falls back to the titled quickfix')
vim.cmd('cclose')
for _, mod in ipairs(telescope_modules) do
  package.loaded[mod] = saved_modules[mod]
end

-- 5d. hidden state survives a buffer reload (hide -> setup restore)
vim.cmd('cclose') -- the quickfix from 5c is the active window; leave it
vim.cmd('edit ' .. vim.fn.fnameescape(path2)) -- current buffer = demo2
mg.toggle_comments() -- hide demo2's note
local demo2_marks = vim.api.nvim_buf_get_extmarks(buf2b, ns, 0, -1, { details = true })
for _, mm in ipairs(demo2_marks) do
  local st = mm[4].sign_text
  assert(st == '' or st == nil, 'demo2 note hidden before the reload')
end
mg.setup { persist = true, json_path = STORE } -- setup re-restores loaded buffers
local demo2_marks2 = vim.api.nvim_buf_get_extmarks(buf2b, ns, 0, -1, { details = true })
assert(#demo2_marks2 == 1, 'demo2 note restored after the reload, got ' .. #demo2_marks2)
local st2 = demo2_marks2[1][4].sign_text
assert(st2 == '' or st2 == nil, 'restored note stays hidden across the reload')
mg.toggle_comments() -- show again for the remaining phases

-- 5e. export with a store entry whose file no longer exists: no crash
write_file(DATA .. '/store_ghost.json',
  ('{"version":1,"files":{"%s":[{"line":1,"text":"ghost note","end_line":1,"uid":66}]}}')
    :format(DATA .. '/ghost_file_that_does_not_exist.lua'))
mg.setup { persist = true, json_path = DATA .. '/store_ghost.json' }
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg:find('ghost_file_that_does_not_exist%.lua:1 ghost'),
  'export includes comments from deleted files (readfile failure tolerated): ' .. reg)
-- back to the main store for the remaining phases
mg.setup { persist = true, json_path = STORE }

-- ===========================================================================
-- PHASE 6: collection ordering + duplicate refusal + wraps + store-only delete
-- ===========================================================================

-- 6a. collection is sorted by path, then line (demo.lua before demo2.lua)
all = mg.get_all_comments()
assert(all[1].abspath == path, 'collection sorted by path (demo.lua first)')
for i = 2, #all do
  if all[i].abspath == all[i - 1].abspath then
    assert(all[i].line >= all[i - 1].line, 'collection sorted by line within a path')
  end
end

-- 6b. one note per anchor line: a second add on an anchored line is refused
-- (edit/clear/preview address the single comment anchored to a line)
vim.cmd('edit ' .. vim.fn.fnameescape(path))
vim.api.nvim_win_set_cursor(0, { 5, 0 }) -- the 'added while hidden' note's line
reset_warnings()
vim.ui.input = function(opts, cb) cb('duplicate attempt') end
mg.add_comment()
assert(reset_warnings() == 1, 'duplicate note on an anchored line must warn')
local duplicates = 0
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'duplicate attempt' then duplicates = duplicates + 1 end
end
assert(duplicates == 0, 'duplicate note must not be created')

-- 6c. wraps: prev from the first comment line wraps to the last one,
-- next from the last wraps back to the first
marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
local first_line, last_line = math.huge, 0
for _, mm in ipairs(marks) do
  first_line = math.min(first_line, mm[2] + 1)
  last_line = math.max(last_line, mm[2] + 1)
end
vim.api.nvim_win_set_cursor(0, { first_line, 0 })
mg.prev_comment()
assert(vim.fn.line '.' == last_line, 'prev wraps from first to last comment line, got '
  .. vim.fn.line('.') .. ', expected ' .. last_line)
mg.next_comment()
assert(vim.fn.line '.' == first_line, 'next wraps from last to first comment line, got '
  .. vim.fn.line('.') .. ', expected ' .. first_line)

-- 6d. delete_comment on a store-only (unloaded) comment; the hidden/
-- comment_data cleanup here is load-bearing: the live extmark is already
-- gone, but session payload state may still exist for the uid.
vim.cmd('bdelete! ' .. buf2b) -- unload demo2
local store_only
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == path2 then store_only = c end
end
assert(store_only ~= nil and store_only.bufnr == nil, 'precondition: store-only comment')
mg.delete_comment(store_only)
local gone = true
for _, c in ipairs(mg.get_all_comments()) do
  if c.abspath == path2 then gone = false end
end
assert(gone, 'store-only comment removed by delete_comment')
mg.flush_store()
assert(read_store(STORE).files[path2] == nil, 'store-only deletion persisted')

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

-- ===========================================================================
-- PHASE 11: clipboard provider detection (forced probes: machine-independent)
-- ===========================================================================
local real_exec = vim.fn['provider#clipboard#Executable']

-- 10a. provider present (stubbed) -> success notify, unnamed register
-- untouched (a user's yank must never be clobbered by an export)
vim.fn['provider#clipboard#Executable'] = function() return 'stub-exe' end
vim.g.clipboard = nil
mg.setup { persist = true, json_path = STORE, include_code = false }
vim.fn.setreg('+', '')
vim.fn.setreg('"', 'MY YANKED TEXT')
mg.export_to_clipboard()
assert(vim.fn.getreg('+') ~= 'MY YANKED TEXT', 'export writes "+"')
assert(vim.fn.getreg('"') == 'MY YANKED TEXT',
  'with a provider, the unnamed register must be left untouched')

-- 10b. a user-defined g:clipboard counts as a provider even when no tool is found
vim.fn['provider#clipboard#Executable'] = function() return '' end
vim.g.clipboard = { name = 'stub-provider', copy = {}, paste = {} }
vim.fn.setreg('"', 'MY YANKED TEXT')
mg.export_to_clipboard()
assert(vim.fn.getreg('"') == 'MY YANKED TEXT', 'g:clipboard counts as a provider')

-- 10c. no provider at all: warn + unnamed-register fallback
vim.g.clipboard = nil
vim.fn['provider#clipboard#Executable'] = function() return '' end
reset_warnings()
vim.fn.setreg('"', '')
mg.export_to_clipboard()
assert(reset_warnings() == 1, 'missing provider must warn')
assert(vim.fn.getreg('"'):find('demo.lua:2', 1, true),
  'without a provider the text lands in the unnamed register as a fallback')
vim.fn['provider#clipboard#Executable'] = real_exec
vim.g.clipboard = fake_clipboard()

-- ===========================================================================
-- PHASE 12: review buffer — all notes in one editable scratch buffer.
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

-- 12b. an unmodified re-open re-renders the canonical list
vim.bo[rb].modified = false
mg.open_review()
got = vim.api.nvim_buf_get_lines(rb, 0, -1, false)
assert(#got == #expected and got[#got] == expected[#expected],
  'an unmodified re-open re-renders the canonical list')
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
-- over rows 2..4 (end_row EXCLUSIVE = 5, so L5 is tinted too) plus ONE
-- range-text extmark at row 4 (below L5 — the range END), and no
-- continuation signs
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
  ('13b: tint spans rows 2..4 INCLUSIVE (L3-L5), got end_row %d (exclusive)')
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
  '13d: exactly one tint over rows 2..4 inclusive (end_row exclusive = 5)')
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

-- ===========================================================================
-- PHASE 14: project-scoped bulk delete — clear_project_comments wipes every
-- comment in the current PROJECT (files under cfg.project_root, the
-- directory nvim was opened in) in one call. Comments belonging to other
-- projects (files outside the root) are untouched.
-- ===========================================================================
local PROJ = DATA .. '/proj14'
vim.fn.mkdir(PROJ, 'p')
local FOREIGN14 = DATA .. '/proj14f.lua'
write_file(PROJ .. '/demo14.lua', 'local a = 1\nlocal b = 2\nlocal c = 3\nlocal d = 4\n')
write_file(FOREIGN14, 'local x1 = 1\nlocal x2 = 2\nlocal x3 = 3\nlocal x4 = 4\n')
mg.flush_store()
mg.setup { persist = true, json_path = DATA .. '/p14.json', project_root = PROJ }

-- project file: three notes — L1 single, L3 single, L2-L3 range
vim.cmd('edit ' .. vim.fn.fnameescape(PROJ .. '/demo14.lua'))
local b14 = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb) cb('fourteen a') end
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.add_comment()
vim.ui.input = function(opts, cb) cb('fourteen b') end
vim.api.nvim_win_set_cursor(0, { 3, 0 })
mg.add_comment()
vim.ui.input = function(opts, cb) cb('fourteen range') end
vim.cmd('normal! 2GV1j') -- L2-L3 (anchor L2, range to L3)
mg.add_comment()
local proj_marks = vim.api.nvim_buf_get_extmarks(b14, ns, 0, -1, {})
assert(#proj_marks == 3, '14: project file has 3 comments, got ' .. #proj_marks)
assert(#range_extmarks(b14) == 2,
  '14: project range note has tint + text range marks, got ' .. #range_extmarks(b14))

-- foreign file: two notes (outside project_root) — must survive the wipe
vim.cmd('edit ' .. vim.fn.fnameescape(FOREIGN14))
local b14f = vim.api.nvim_get_current_buf()
vim.ui.input = function(opts, cb) cb('foreign one') end
vim.api.nvim_win_set_cursor(0, { 1, 0 })
mg.add_comment()
vim.ui.input = function(opts, cb) cb('foreign two') end
vim.api.nvim_win_set_cursor(0, { 3, 0 })
mg.add_comment()
local foreign_marks = vim.api.nvim_buf_get_extmarks(b14f, ns, 0, -1, {})
assert(#foreign_marks == 2, '14: foreign file has 2 comments, got ' .. #foreign_marks)

mg.flush_store()
local p14_pre = read_store(DATA .. '/p14.json')
assert(#(p14_pre.files[PROJ .. '/demo14.lua'] or {}) == 3
    and #(p14_pre.files[FOREIGN14] or {}) == 2,
  '14: store holds 5 entries before the wipe (3 project + 2 foreign)')
local scoped_coll = mg.get_all_comments()
assert(#scoped_coll == 3,
  '14: collection is scoped to the project (foreign excluded), got ' .. #scoped_coll)
assert(vim.fn.maparg('<leader>RC', 'n') ~= '', '14: clear_project keymap registered')

-- the button: wipe every comment whose file is under the project root
mg.clear_project_comments()

-- project file: extmarks gone, range marks gone, store entry nil
proj_marks = vim.api.nvim_buf_get_extmarks(b14, ns, 0, -1, {})
assert(#proj_marks == 0, '14: project extmarks wiped, got ' .. #proj_marks)
assert(#range_extmarks(b14) == 0, '14: project range marks wiped too')

-- foreign file: untouched (both extmarks and store)
foreign_marks = vim.api.nvim_buf_get_extmarks(b14f, ns, 0, -1, {})
assert(#foreign_marks == 2, '14: foreign extmarks untouched, got ' .. #foreign_marks)
mg.flush_store()
local p14 = read_store(DATA .. '/p14.json')
assert(p14.files[FOREIGN14] ~= nil and #p14.files[FOREIGN14] == 2,
  '14: store retains only the foreign path with 2 entries')
assert(p14.files[PROJ .. '/demo14.lua'] == nil,
  '14: project path removed from store')
assert(#mg.get_all_comments() == 0,
  '14: scoped collection empty after the wipe (foreign lives, but out of scope)')

-- a second call warns (project is now clean)
reset_warnings()
mg.clear_project_comments()
assert(reset_warnings() == 1, '14: clear_project on clean project must warn')

-- clean up
vim.cmd('bdelete! ' .. b14)
vim.cmd('bdelete! ' .. b14f)
vim.fn.delete(PROJ, 'rf')
vim.fn.delete(FOREIGN14)

-- ===========================================================================
-- PHASE 15: :checkhealth marginalis — the health module loads, reports the
-- environment and never throws. vim.health is stubbed: the suite pins the
-- MESSAGES, not Neovim's rendering.
-- ===========================================================================
local health_mod = require('marginalis.health')
local saved_health = vim.health
local health_log = {}
local function record(kind)
  return function(msg) health_log[#health_log + 1] = { kind, msg } end
end
vim.health = {
  start = record('start'), ok = record('ok'), warn = record('warn'),
  error = record('error'), info = record('info'),
}
local ok15, err15 = pcall(health_mod.check)
vim.health = saved_health
assert(ok15, '15: health.check() must not throw: ' .. tostring(err15))
assert(health_log[1] and health_log[1][1] == 'start'
    and health_log[1][2] == 'marginalis',
  '15: the check starts the marginalis report')
local function health_has(kind, needle)
  for _, e in ipairs(health_log) do
    if e[1] == kind and e[2]:find(needle, 1, true) then return true end
  end
  return false
end
local errors15 = 0
for _, e in ipairs(health_log) do
  if e[1] == 'error' then errors15 = errors15 + 1 end
end
assert(errors15 == 0, '15: healthy environment must report no errors')
assert(health_has('ok', 'Neovim >= 0.10'), '15: version check reports ok on this Nvim')
assert(health_has('ok', 'setup() called'), '15: setup() state is reported')
assert(health_has('ok', 'store:'), '15: persistence store path is reported')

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

-- ===========================================================================
-- PHASE 17: send notes to OpenCode via Herdr (hc CLI)
-- ===========================================================================
local function test_send_to_opencode()
local send_dir = DATA .. '/p17'
vim.fn.delete(send_dir, 'rf')
vim.fn.chdir(DATA)
vim.fn.mkdir(send_dir, 'p')
local send_file = send_dir .. '/demo.lua'
write_file(send_file, 'local a = 1\nlocal b = 2\nlocal c = 3\nlocal d = 4\n')
local send_store_path = DATA .. '/p17.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(send_store_path .. suffix)
end
mg.setup { persist = true, json_path = send_store_path, project_root = send_dir,
  include_code = false, context_lines = 0 }
vim.cmd('edit ' .. vim.fn.fnameescape(send_file))
local send_buf = vim.api.nvim_get_current_buf()

-- Re-create both fixture notes (line 2 and line 4). Sending removes the sent
-- notes, so every subtest starts from a full fixture.
local function seed_notes()
  vim.api.nvim_set_current_buf(send_buf)
  for _, c in ipairs(mg.get_all_comments()) do
    mg.delete_comment(c)
  end
  vim.ui.input = function(_, cb) cb('first note') end
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  mg.add_comment()
  vim.ui.input = function(_, cb) cb('second note') end
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  mg.add_comment()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  mg.flush_store()
end
seed_notes()
local send_relpath = vim.fn.fnamemodify(send_file, ':~:.')
local current_note_export = send_relpath .. ':2 first note'
local all_notes_export = send_relpath .. ':2 first note\n' .. send_relpath .. ':4 second note'
assert(vim.fn.maparg('<leader>Rs', 'n') ~= '', '17: send keymap registered')
assert(vim.fn.maparg('<leader>RS', 'n') ~= '', '17: send-all keymap registered')

local saved_terminal_env = vim.env.HC_TERMINAL_ID
local saved_system = vim.system
local saved_select = vim.ui.select
local saved_schedule = vim.schedule
local hc_calls, send_calls = {}, {}

local function stub_hc(own, terminals, details)
  hc_calls, send_calls = {}, {}
  vim.system = function(cmd, _opts, on_exit)
    hc_calls[#hc_calls + 1] = cmd
    local sub = cmd[2]
    local res
    if sub == 'get' and cmd[3] == 't2f' then
      res = { code = 0, stdout = vim.json.encode(own), stderr = '' }
    elseif sub == 'ls' then
      res = { code = 0, stdout = vim.json.encode { terminals = terminals }, stderr = '' }
    elseif sub == 'get' then
      local d = details[cmd[3]]
      if d then
        res = { code = 0, stdout = vim.json.encode(d), stderr = '' }
      else
        res = { code = 1, stdout = '', stderr = 'unknown terminal' }
      end
    elseif sub == 'send' then
      send_calls[#send_calls + 1] = { address = cmd[3], text = cmd[4] }
      res = { code = 0, stdout = '', stderr = '' }
    else
      res = { code = 1, stdout = '', stderr = 'unexpected hc ' .. tostring(sub) }
    end
    if on_exit then on_exit(res) end
    return { wait = function() return res end }
  end
  vim.schedule = function(fn) fn() end
end

local function fake_terminal(address, agent, where, extra)
  local t = { address = address, agent = agent, state = 'live', where = where or address, cwd = send_dir }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

local function fake_detail(address, space, tab, extra)
  local d = {
    address = address,
    state = 'live',
    -- Real `hc get --json` emits "parent": null for root terminals, which
    -- vim.json.decode turns into vim.NIL (truthy userdata), not nil.
    parent = vim.NIL,
    labels = { ['herdr.space'] = space, ['herdr.tab'] = tab },
    foreground = { cwd = send_dir, name = 'opencode' },
    status = { app = 'opencode', state = 'idle' },
  }
  for k, v in pairs(extra or {}) do d[k] = v end
  return d
end

local function forbid_chooser()
  vim.ui.select = function()
    error('unexpected chooser in an unambiguous send test')
  end
end

local own_terminal = {
  address = 't2f',
  state = 'live',
  labels = { ['herdr.space'] = 'spA', ['herdr.tab'] = 'tb1' },
  foreground = { cwd = send_dir, name = 'nvim' },
}
forbid_chooser()

-- 17a. current line has no note: warn before touching Herdr
seed_notes()
vim.env.HC_TERMINAL_ID = 't2f'
stub_hc(own_terminal, {}, {})
vim.api.nvim_win_set_cursor(0, { 3, 0 })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no comment on line 3', 1, true),
  '17a: send current without a note warns, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#hc_calls == 0 and #send_calls == 0, '17a: no hc call without a note')

-- 17b. not inside Herdr: warn, no child process
seed_notes()
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.env.HC_TERMINAL_ID = nil
stub_hc(own_terminal, {}, {})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('not inside Herdr', 1, true),
  '17b: missing HC_TERMINAL_ID warns, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#hc_calls == 0 and #send_calls == 0, '17b: no hc call outside Herdr')

-- 17c. single OpenCode in the same tab receives the current note export.
-- Own terminal, shell, Claude, sub-agent and another-space OpenCode are
-- present in the fixture and must all be skipped.
seed_notes()
vim.env.HC_TERMINAL_ID = 't2f'
local fake_terminals = {
  fake_terminal('t2f', 'opencode', 'self tab'),
  fake_terminal('tZ', 'zsh', 'shell tab'),
  fake_terminal('tB', 'claude', 'claude tab'),
  fake_terminal('tA', 'opencode', 'demo tab'),
  fake_terminal('tSub', 'opencode', 'sub tab'),
  fake_terminal('tOther', 'opencode', 'other tab'),
}
local fake_details = {
  tA = fake_detail('tA', 'spA', 'tb1'),
  tSub = fake_detail('tSub', 'spA', 'tb1', { parent = 'tA' }),
  tOther = fake_detail('tOther', 'spB', 'tb1'),
}
stub_hc(own_terminal, fake_terminals, fake_details)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17c: same-tab OpenCode sends silently, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1, '17c: one send, got ' .. #send_calls)
assert(send_calls[1].address == 'tA', '17c: target is tA, got ' .. tostring(send_calls[1].address))
assert(send_calls[1].text == current_note_export,
  '17c: current note export sent, got ' .. vim.inspect(send_calls[1].text))
local saw_ls_label = false
for _, cmd in ipairs(hc_calls) do
  if cmd[2] == 'ls' and cmd[3] == '--json' and cmd[4] == '--label'
    and cmd[5] == 'herdr.space=spA' then
    saw_ls_label = true
  end
end
assert(saw_ls_label, '17c: hc ls filtered by herdr.space label')
-- The sent note is removed; the other note stays in buffer and store.
local marks_after_current = vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {})
assert(#marks_after_current == 1 and marks_after_current[1][2] + 1 == 4,
  '17c: only the unsent note remains in the buffer, got ' .. vim.inspect(marks_after_current))
mg.flush_store()
local store_after_current = read_store(send_store_path)
local entries_after_current = store_after_current and store_after_current.files[send_file] or {}
assert(#entries_after_current == 1 and entries_after_current[1].line == 4,
  '17c: only the unsent note remains in the store, got ' .. vim.inspect(entries_after_current))

-- 17d. send-all sends every project note in the export format and removes all
seed_notes()
mg.export_to_clipboard()
local clipboard_text = vim.fn.getreg('+')
assert(clipboard_text == all_notes_export, '17d: clipboard export matches expected notes')
stub_hc(own_terminal, fake_terminals, fake_details)
reset_warnings()
mg.send_all_comments()
assert(#WARNINGS == 0, '17d: send-all sends silently, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1 and send_calls[1].address == 'tA', '17d: all notes sent to tA')
assert(send_calls[1].text == clipboard_text,
  '17d: all notes export sent, got ' .. vim.inspect(send_calls[1].text))
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 0,
  '17d: all sent notes removed from the buffer')
mg.flush_store()
local store_after_all = read_store(send_store_path)
local entries_after_all = store_after_all and store_after_all.files[send_file] or {}
assert(#entries_after_all == 0, '17d: all sent notes removed from the store')
send_calls = {}
reset_warnings()
mg.send_all_comments()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no comments to send', 1, true),
  '17d: send-all with no notes warns, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17d: send-all with no notes sends nothing')

-- 17e. own terminal appears as OpenCode: never targeted
seed_notes()
stub_hc(own_terminal, { fake_terminal('t2f', 'opencode', 'self tab') }, {})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no OpenCode agent in this tab or space', 1, true),
  '17e: own terminal skipped, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17e: nothing sent to self')

-- 17f. sub-agents (parent ~= nil) are not auto-targets
seed_notes()
stub_hc(own_terminal, { fake_terminal('tSub', 'opencode', 'sub tab') },
  { tSub = fake_detail('tSub', 'spA', 'tb1', { parent = 'tA' }) })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no OpenCode agent in this tab or space', 1, true),
  '17f: sub-agent skipped, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17f: nothing sent to a sub-agent')

-- 17g. Claude in the same tab and OpenCode in another space are ignored
seed_notes()
stub_hc(own_terminal, {
  fake_terminal('tB', 'claude', 'claude tab'),
  fake_terminal('tOther', 'opencode', 'other tab'),
}, {
  tB = fake_detail('tB', 'spA', 'tb1', { foreground = { cwd = send_dir, name = 'claude' } }),
  tOther = fake_detail('tOther', 'spB', 'tb1'),
})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no OpenCode agent in this tab or space', 1, true),
  '17g: wrong space / non-OpenCode ignored, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17g: nothing sent across spaces or to Claude')

-- 17h. no OpenCode in this tab, one in another tab of the same space: use it
seed_notes()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'space tab') },
  { tA = fake_detail('tA', 'spA', 'tb2') })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17h: same-space other-tab agent accepted, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1 and send_calls[1].address == 'tA',
  '17h: other tab of same space targeted')
assert(send_calls[1].text == current_note_export, '17h: current note export sent')

-- 17h2. both a current-tab and another-tab OpenCode exist: current tab wins
seed_notes()
stub_hc(own_terminal, {
  fake_terminal('tT', 'opencode', 'current tab'),
  fake_terminal('tO', 'opencode', 'other tab'),
}, {
  tT = fake_detail('tT', 'spA', 'tb1'),
  tO = fake_detail('tO', 'spA', 'tb2'),
})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17h2: same-tab preference sends silently, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1 and send_calls[1].address == 'tT',
  '17h2: current-tab candidate wins over other tab, got ' .. tostring(send_calls[1] and send_calls[1].address))

-- 17i. two OpenCode agents in the same tab: chooser selects; cancel sends none
seed_notes()
local chooser_capture = {}
stub_hc(own_terminal, {
  fake_terminal('tE', 'opencode', 'tab E'),
  fake_terminal('tF', 'opencode', 'tab F'),
}, {
  tE = fake_detail('tE', 'spA', 'tb1'),
  tF = fake_detail('tF', 'spA', 'tb1'),
})
vim.ui.select = function(items, opts, on_choice)
  chooser_capture.items = items
  chooser_capture.opts = opts
  chooser_capture.formatted = {}
  for _, item in ipairs(items) do
    chooser_capture.formatted[#chooser_capture.formatted + 1] = opts.format_item(item)
  end
  on_choice(items[2])
end
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17i: chooser selection sends silently, got ' .. vim.inspect(WARNINGS))
assert(chooser_capture.items and #chooser_capture.items == 2, '17i: chooser lists both candidates')
assert(chooser_capture.opts and chooser_capture.opts.prompt == 'Send to OpenCode:',
  '17i: chooser prompt set')
assert(chooser_capture.formatted[1]:find('tE', 1, true) and chooser_capture.formatted[2]:find('tF', 1, true),
  '17i: chooser labels include terminal addresses')
assert(#send_calls == 1 and send_calls[1].address == 'tF',
  '17i: selected candidate receives the note, got ' .. tostring(send_calls[1] and send_calls[1].address))
seed_notes()
send_calls = {}
local chooser_cancelled = false
vim.ui.select = function(_, _, on_choice)
  chooser_cancelled = true
  on_choice(nil)
end
reset_warnings()
mg.send_current_comment()
assert(chooser_cancelled and #send_calls == 0 and #WARNINGS == 0,
  '17i: cancelling the chooser sends nothing')
reset_warnings()
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 2,
  '17i: cancelling the chooser keeps both notes in the buffer')
mg.flush_store()
local store_after_cancel = read_store(send_store_path)
local entries_after_cancel = store_after_cancel and store_after_cancel.files[send_file] or {}
assert(#entries_after_cancel == 2, '17i: cancelling the chooser keeps both notes in the store')
forbid_chooser()

-- 17j. hc failure surfaces as a warning, sends nothing and keeps the notes
seed_notes()
vim.system = function(cmd, _opts, on_exit)
  hc_calls[#hc_calls + 1] = cmd
  local res = { code = 1, stdout = '', stderr = 'boom' }
  if on_exit then on_exit(res) end
  return { wait = function() return res end }
end
vim.schedule = function(fn) fn() end
send_calls = {}
hc_calls = {}
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('cannot query Herdr', 1, true)
    and WARNINGS[1]:find('boom', 1, true),
  '17j: hc failure warns with detail, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17j: nothing sent after hc failure')
local saw_send_call = false
for _, cmd in ipairs(hc_calls) do
  if cmd[2] == 'send' then saw_send_call = true end
end
assert(not saw_send_call, '17j: hc send was not invoked after query failure')
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 2,
  '17j: failed query keeps both notes')
mg.flush_store()
local store_after_query_fail = read_store(send_store_path)
local entries_after_query_fail = store_after_query_fail and store_after_query_fail.files[send_file] or {}
assert(#entries_after_query_fail == 2, '17j: failed query keeps both store entries')

-- 17k. hc send failure (e.g. blocked agent) warns with stderr detail and
-- keeps the notes (nothing is removed unless delivery succeeded)
seed_notes()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
local base_system = vim.system
vim.system = function(cmd, opts, on_exit)
  if cmd[2] == 'send' then
    send_calls[#send_calls + 1] = { address = cmd[3], text = cmd[4] }
    local res = { code = 1, stdout = '', stderr = 'blocked: resolve the dialog first' }
    if on_exit then on_exit(res) end
    return { wait = function() return res end }
  end
  return base_system(cmd, opts, on_exit)
end
reset_warnings()
mg.send_current_comment()
assert(#send_calls == 1, '17k: send attempted')
assert(#WARNINGS == 1 and WARNINGS[1]:find('failed to send to OpenCode', 1, true)
    and WARNINGS[1]:find('blocked', 1, true),
  '17k: send failure warns with stderr, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 2,
  '17k: failed send keeps both notes in the buffer')
mg.flush_store()
local store_after_failed_send = read_store(send_store_path)
local entries_after_failed_send = store_after_failed_send and store_after_failed_send.files[send_file] or {}
assert(#entries_after_failed_send == 2, '17k: failed send keeps both notes in the store')

-- 17l. send text respects include_code (same export formatter as clipboard)
seed_notes()
mg.setup { persist = true, json_path = send_store_path, project_root = send_dir,
  include_code = true, context_lines = 0 }
seed_notes()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0 and #send_calls == 1, '17l: include_code send succeeds')
assert(send_calls[1].text:find('  > local b = 2', 1, true),
  '17l: sent note includes commented code line, got ' .. vim.inspect(send_calls[1].text))

-- 17m. range note addressed from its last line exports the full anchor
-- range and removes the note after successful delivery
local range_send_store = DATA .. '/send_range_store.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(range_send_store .. suffix)
end
local range_send_file = send_dir .. '/range_send.lua'
write_file(range_send_file,
  'local s1 = 1\nlocal s2 = 2\nlocal s3 = 3\nlocal s4 = 4\nlocal s5 = 5\n')
mg.setup { persist = true, json_path = range_send_store, project_root = send_dir,
  include_code = false, context_lines = 0 }
vim.cmd('edit ' .. vim.fn.fnameescape(range_send_file))
local range_send_buf = vim.api.nvim_get_current_buf()
vim.ui.input = function(_, cb) cb('range send note') end
vim.cmd('normal! 2GV2j')
mg.add_comment()
mg.flush_store()
vim.api.nvim_win_set_cursor(0, { 4, 0 })
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
reset_warnings()
mg.send_current_comment()
local range_send_rel = vim.fn.fnamemodify(range_send_file, ':~:.')
assert(#WARNINGS == 0 and #send_calls == 1, '17m: range send succeeds')
assert(send_calls[1].text == range_send_rel .. ':2-4 range send note',
  '17m: full anchor range exported from last line, got ' .. vim.inspect(send_calls[1].text))
assert(#vim.api.nvim_buf_get_extmarks(range_send_buf, ns, 0, -1, {}) == 0,
  '17m: sent range note removed')
mg.flush_store()
local store_after_range = read_store(range_send_store)
local entries_after_range = store_after_range and store_after_range.files[range_send_file] or {}
assert(#entries_after_range == 0, '17m: sent range note removed from store')

vim.system = saved_system
vim.ui.select = saved_select
vim.schedule = saved_schedule
vim.env.HC_TERMINAL_ID = saved_terminal_env
end
test_send_to_opencode()

-- ===========================================================================
-- Range notes are addressable from every line of their range (including the
-- last line where the note text hangs): edit/clear/send/preview use the note's
-- anchor line, while add_comment duplicate refusal stays anchor-only.
-- ===========================================================================
local function test_range_cursor_interactions()
  vim.fn.chdir(DATA)
  local range_dir = DATA .. '/range_cursor'
  vim.fn.delete(range_dir, 'rf')
  vim.fn.mkdir(range_dir, 'p')
  local range_store = DATA .. '/range_cursor_store.json'
  for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
    vim.fn.delete(range_store .. suffix)
  end
  local range_file = range_dir .. '/demo.lua'
  write_file(range_file, table.concat({
    'local l1 = 1',
    'local l2 = 2',
    'local l3 = 3',
    'local l4 = 4',
    'local l5 = 5',
    'local l6 = 6',
  }, '\n') .. '\n')
  mg.setup { persist = true, json_path = range_store, project_root = range_dir }
  vim.cmd('edit ' .. vim.fn.fnameescape(range_file))
  local range_buf = vim.api.nvim_get_current_buf()
  local range_rel = vim.fn.fnamemodify(range_file, ':~:.')

  local function add_note(text, first, last)
    vim.ui.input = function(_, cb) cb(text) end
    vim.api.nvim_win_set_cursor(0, { first, 0 })
    if last > first then
      vim.cmd(('normal! %dGV%dj'):format(first, last - first))
    end
    mg.add_comment()
  end
  local function marks_at()
    return #vim.api.nvim_buf_get_extmarks(range_buf, ns, 0, -1, {})
  end
  local function comments_by_text()
    local out = {}
    for _, c in ipairs(mg.get_all_comments()) do out[c.text] = c end
    return out
  end
  local function store_entries()
    mg.flush_store()
    local s = read_store(range_store)
    return s and s.files[range_file] or {}
  end
  local function preview_text_at(line)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    mg.preview_comment()
    local floats = float_windows()
    assert(#floats == 1, 'range cursor: preview opens at line ' .. line)
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(floats[1]), 0, -1, false)
    vim.cmd('doautocmd CursorMoved')
    assert(#float_windows() == 0, 'range cursor: preview closes on move')
    return table.concat(lines, '\n')
  end

  add_note('range body', 2, 4)
  assert(marks_at() == 1, 'range cursor: initial range note')

  -- add_comment duplicate guard remains anchor-only: a note can still be
  -- created on a line inside an existing range
  add_note('line4 note', 4, 4)
  local cs = comments_by_text()
  assert(marks_at() == 2 and cs['range body'] and cs['line4 note'],
    'range cursor: add inside an existing range still allowed')
  -- exact anchor note on line 4 wins over the covering range note
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  mg.clear_current_comment()
  cs = comments_by_text()
  assert(marks_at() == 1 and cs['range body'] and not cs['line4 note'],
    'range cursor: exact anchor note cleared at line 4, range untouched')

  -- edit from the last line keeps the original anchor and end_line
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  local real_input = vim.fn.input
  vim.fn.input = function() return 'range body edited' end
  mg.edit_comment()
  vim.fn.input = real_input
  cs = comments_by_text()
  local edited = cs['range body edited']
  assert(edited and edited.line == 2 and edited.end_line == 4,
    'range cursor: edit from last line keeps anchor/range, got ' .. vim.inspect(edited))
  local em = vim.api.nvim_buf_get_extmarks(range_buf, ns, 0, -1, {})
  assert(#em == 1 and em[1][2] + 1 == 2,
    'range cursor: anchor extmark stays at line 2 after edit, got ' .. vim.inspect(em))
  local se = store_entries()
  assert(#se == 1 and se[1].line == 2 and se[1].end_line == 4
      and se[1].text == 'range body edited',
    'range cursor: store keeps anchor/range after edit, got ' .. vim.inspect(se))

  -- preview from last and middle lines uses the anchor range in the header
  local prev_last = preview_text_at(4)
  assert(prev_last:find(range_rel .. ':2-4', 1, true),
    'range cursor: preview from last line uses anchor range, got ' .. prev_last)
  assert(prev_last:find('range body edited', 1, true),
    'range cursor: preview from last line shows note text')
  local prev_mid = preview_text_at(3)
  assert(prev_mid:find(range_rel .. ':2-4', 1, true),
    'range cursor: preview from middle line uses anchor range, got ' .. prev_mid)

  -- clear from the last line removes the range note and its store entry
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  mg.clear_current_comment()
  assert(marks_at() == 0, 'range cursor: clear from last line removes range note')
  assert(#store_entries() == 0, 'range cursor: cleared range note removed from store')

  -- overlapping ranges: nearest anchor above the cursor wins, boundaries
  -- inclusive, exact anchor notes still win
  add_note('outer note', 1, 5)
  add_note('inner note', 3, 6)
  local prev1 = preview_text_at(1)
  assert(prev1:find(range_rel .. ':1-5', 1, true) and prev1:find('outer note', 1, true),
    'range cursor: line 1 targets outer anchor, got ' .. prev1)
  local prev2 = preview_text_at(2)
  assert(prev2:find(range_rel .. ':1-5', 1, true) and prev2:find('outer note', 1, true),
    'range cursor: line 2 targets covering outer range, got ' .. prev2)
  local prev4 = preview_text_at(4)
  assert(prev4:find(range_rel .. ':3-6', 1, true) and prev4:find('inner note', 1, true),
    'range cursor: overlapping line 4 picks nearest anchor above, got ' .. prev4)
  local prev5 = preview_text_at(5)
  assert(prev5:find(range_rel .. ':3-6', 1, true) and prev5:find('inner note', 1, true),
    'range cursor: overlapping last line 5 picks inner range, got ' .. prev5)
  local prev6 = preview_text_at(6)
  assert(prev6:find(range_rel .. ':3-6', 1, true) and prev6:find('inner note', 1, true),
    'range cursor: inclusive end line 6 targets inner range, got ' .. prev6)
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  mg.clear_current_comment()
  cs = comments_by_text()
  assert(cs['outer note'] and not cs['inner note'],
    'range cursor: clear on overlapping line removes nearest anchor note')
end
test_range_cursor_interactions()

-- ===========================================================================
-- Store rename migration: default marginalis.json falls back to legacy
-- marginalia.json once, writes the new store, then renames the old file to
-- marginalia.json.migrated. Explicit json_path / existing new store / corrupt
-- legacy / persist=false never migrate.
-- ===========================================================================
local function test_store_migration()
  vim.fn.chdir(DATA)
  local saved_xdg = vim.env.XDG_DATA_HOME

  -- 1. legacy-only default path: migrate, write new store, rename old
  local migration_root = DATA .. '/xdg_migration'
  vim.fn.delete(migration_root, 'rf')
  local migration_nvim_dir = migration_root .. '/nvim'
  local migration_proj = migration_root .. '/proj'
  vim.fn.mkdir(migration_nvim_dir, 'p')
  vim.fn.mkdir(migration_proj, 'p')
  vim.env.XDG_DATA_HOME = migration_root
  local migration_file = migration_proj .. '/demo.lua'
  write_file(migration_file, 'local a = 1\nlocal b = 2\n')
  local legacy_path = migration_nvim_dir .. '/marginalia.json'
  local new_path = migration_nvim_dir .. '/marginalis.json'
  local legacy_payload = vim.json.encode {
    version = 1,
    files = {
      [migration_file] = { { line = 2, end_line = 2, text = 'migrated note', anchor = 'local b = 2', uid = 7 } },
    },
  }
  write_file(legacy_path, legacy_payload)
  mg.setup { persist = true, project_root = migration_proj }
  assert(mg._config().json_path == new_path,
    'migration: default json_path is marginalis.json, got ' .. tostring(mg._config().json_path))
  assert(vim.fn.filereadable(new_path) == 1, 'migration: new store written')
  assert(vim.fn.filereadable(legacy_path) == 0, 'migration: old store renamed away')
  assert(vim.fn.filereadable(legacy_path .. '.migrated') == 1,
    'migration: old store marked .migrated')
  assert(read_raw(legacy_path .. '.migrated') == legacy_payload,
    'migration: .migrated preserves old bytes')
  local migrated_store = read_store(new_path)
  local migrated_entries = migrated_store and migrated_store.files[migration_file] or {}
  assert(#migrated_entries == 1 and migrated_entries[1].text == 'migrated note',
    'migration: entries copied to new store, got ' .. vim.inspect(migrated_entries))
  local migrated_collected = mg.get_all_comments()
  assert(#migrated_collected == 1 and migrated_collected[1].text == 'migrated note',
    'migration: migrated notes are visible')

  -- 2. new store already exists: legacy is ignored and untouched
  local existing_root = DATA .. '/xdg_migration_existing'
  vim.fn.delete(existing_root, 'rf')
  local existing_nvim = existing_root .. '/nvim'
  local existing_proj = existing_root .. '/proj'
  vim.fn.mkdir(existing_nvim, 'p')
  vim.fn.mkdir(existing_proj, 'p')
  vim.env.XDG_DATA_HOME = existing_root
  local existing_file = existing_proj .. '/demo.lua'
  write_file(existing_file, 'local x = 1\n')
  local existing_legacy = existing_nvim .. '/marginalia.json'
  local existing_new = existing_nvim .. '/marginalis.json'
  local existing_legacy_payload = vim.json.encode {
    version = 1,
    files = { [existing_file] = { { line = 1, end_line = 1, text = 'legacy note', anchor = 'local x = 1', uid = 1 } } },
  }
  local existing_new_payload = vim.json.encode {
    version = 1,
    files = { [existing_file] = { { line = 1, end_line = 1, text = 'new note', anchor = 'local x = 1', uid = 2 } } },
  }
  write_file(existing_legacy, existing_legacy_payload)
  write_file(existing_new, existing_new_payload)
  mg.setup { persist = true, project_root = existing_proj }
  local existing_collected = mg.get_all_comments()
  assert(#existing_collected == 1 and existing_collected[1].text == 'new note',
    'migration: existing new store wins over legacy, got ' .. vim.inspect(existing_collected))
  assert(vim.fn.filereadable(existing_legacy) == 1
      and read_raw(existing_legacy) == existing_legacy_payload,
    'migration: legacy untouched when new store exists')
  assert(vim.fn.filereadable(existing_legacy .. '.migrated') == 0,
    'migration: existing new store does not rename legacy')
  assert(read_raw(existing_new) == existing_new_payload,
    'migration: existing new store not rewritten')

  -- 3. explicit json_path: no fallback to the legacy default path
  local explicit_root = DATA .. '/xdg_migration_explicit'
  vim.fn.delete(explicit_root, 'rf')
  local explicit_nvim = explicit_root .. '/nvim'
  local explicit_proj = explicit_root .. '/proj'
  vim.fn.mkdir(explicit_nvim, 'p')
  vim.fn.mkdir(explicit_proj, 'p')
  vim.env.XDG_DATA_HOME = explicit_root
  local explicit_legacy = explicit_nvim .. '/marginalia.json'
  local explicit_json = explicit_root .. '/custom.json'
  write_file(explicit_legacy, vim.json.encode {
    version = 1,
    files = { [explicit_proj .. '/demo.lua'] = { { line = 1, end_line = 1, text = 'legacy note', anchor = 'local x = 1', uid = 1 } } },
  })
  mg.setup { persist = true, json_path = explicit_json, project_root = explicit_proj }
  assert(mg._config().json_path == explicit_json, 'migration: explicit json_path kept')
  assert(vim.fn.filereadable(explicit_json) == 0, 'migration: explicit path not populated')
  assert(vim.fn.filereadable(explicit_legacy) == 1
      and vim.fn.filereadable(explicit_legacy .. '.migrated') == 0,
    'migration: explicit path does not touch legacy default store')
  assert(#mg.get_all_comments() == 0, 'migration: explicit path does not read legacy store')

  -- 4. corrupt legacy: preserve bytes as .unreadable, do not create new store
  local corrupt_root = DATA .. '/xdg_migration_corrupt'
  vim.fn.delete(corrupt_root, 'rf')
  local corrupt_nvim = corrupt_root .. '/nvim'
  local corrupt_proj = corrupt_root .. '/proj'
  vim.fn.mkdir(corrupt_nvim, 'p')
  vim.fn.mkdir(corrupt_proj, 'p')
  vim.env.XDG_DATA_HOME = corrupt_root
  local corrupt_legacy = corrupt_nvim .. '/marginalia.json'
  local corrupt_new = corrupt_nvim .. '/marginalis.json'
  local corrupt_raw = '{ not valid json'
  write_file(corrupt_legacy, corrupt_raw)
  mg.setup { persist = true, project_root = corrupt_proj }
  assert(vim.fn.filereadable(corrupt_new) == 0, 'migration: corrupt legacy does not create new store')
  assert(vim.fn.filereadable(corrupt_legacy) == 1 and read_raw(corrupt_legacy) == corrupt_raw,
    'migration: corrupt legacy left in place')
  assert(vim.fn.filereadable(corrupt_legacy .. '.unreadable') == 1
      and read_raw(corrupt_legacy .. '.unreadable') == corrupt_raw,
    'migration: corrupt legacy bytes preserved as .unreadable')
  assert(#mg.get_all_comments() == 0, 'migration: corrupt legacy loads empty store')

  -- 5. persist=false: no cross-session state, no migration
  local nopersist_root = DATA .. '/xdg_migration_nopersist'
  vim.fn.delete(nopersist_root, 'rf')
  local nopersist_nvim = nopersist_root .. '/nvim'
  local nopersist_proj = nopersist_root .. '/proj'
  vim.fn.mkdir(nopersist_nvim, 'p')
  vim.fn.mkdir(nopersist_proj, 'p')
  vim.env.XDG_DATA_HOME = nopersist_root
  local nopersist_legacy = nopersist_nvim .. '/marginalia.json'
  local nopersist_new = nopersist_nvim .. '/marginalis.json'
  write_file(nopersist_legacy, vim.json.encode {
    version = 1,
    files = { [nopersist_proj .. '/demo.lua'] = { { line = 1, end_line = 1, text = 'persisted', anchor = 'x', uid = 1 } } },
  })
  mg.setup { persist = false, project_root = nopersist_proj }
  assert(vim.fn.filereadable(nopersist_new) == 0, 'migration: persist=false writes nothing')
  assert(vim.fn.filereadable(nopersist_legacy) == 1
      and vim.fn.filereadable(nopersist_legacy .. '.migrated') == 0,
    'migration: persist=false does not touch legacy store')
  assert(#mg.get_all_comments() == 0, 'migration: persist=false has no store entries')

  -- Clean break: old module path is gone
  assert(not pcall(require, 'marginalia'), 'rename: old require("marginalia") is removed')

  vim.env.XDG_DATA_HOME = saved_xdg
end
test_store_migration()

print('CORE TESTS PASSED')
vim.cmd('qa!')
