-- Unit tests for extracted helper modules (path/format/anchor/store/export/herdr).
local plugin_dir = vim.fn.getcwd()
vim.opt.runtimepath:prepend(plugin_dir)

local anchor = require 'marginalis.anchor'
local export = require 'marginalis.export'
local fmt = require 'marginalis.format'
local herdr = require 'marginalis.herdr'
local paths = require 'marginalis.path'
local store = require 'marginalis.store'

-- path.in_project: separator boundary, trailing slash, root, empty inputs.
assert(paths.in_project('/proj/a.lua', '/proj'), 'path under root is in project')
assert(paths.in_project('/proj', '/proj'), 'root itself is in project')
assert(not paths.in_project('/proj-other/a.lua', '/proj'),
  'sibling with shared prefix is not in project')
assert(paths.in_project('/proj/a.lua', '/proj/'), 'trailing slash on root is normalized')
assert(not paths.in_project('/proj-other/a.lua', '/proj/'),
  'trailing slash keeps the separator boundary')
assert(paths.in_project('/tmp/a.lua', '/'), 'filesystem root contains absolute paths')
assert(not paths.in_project('tmp/a.lua', '/'), 'relative path is not under filesystem root')
assert(not paths.in_project('', '/proj'), 'empty path is not in project')
assert(not paths.in_project('/proj/a.lua', ''), 'empty root contains nothing')
assert(paths.to_relpath('/proj/sub/a.lua', '/proj') == 'sub/a.lua',
  'to_relpath computes a stable path relative to project_root')
assert(paths.to_relpath('/proj', '/proj') == '.', 'to_relpath root itself is dot')
assert(paths.to_relpath('/tmp/a\nb.lua', '/proj'):find('\n') == nil,
  'to_relpath neutralizes control characters')
assert(paths.to_relpath('/proj/sub/a.lua', '/proj/') == 'sub/a.lua',
  'to_relpath tolerates a trailing slash on root')

-- format helpers.
assert(fmt.range_label(42, 42) == '42', 'single-line range label')
assert(fmt.range_label(42, 45) == '42-45', 'multi-line range label')
assert(fmt.single_line('a\nb\r\nc') == 'a b c', 'newlines collapse to one line')
assert(fmt.clamp_end_line(5, 2) == 5, 'end_line below line is clamped')
assert(fmt.clamp_end_line(5, 9) == 9, 'end_line above line is kept')

-- anchor.context: up to 3 trimmed lines before/after, excluding the anchor.
local abuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(abuf, 0, -1, false, {
  ' l1 ', 'l2', ' l3 ', ' l4 ', 'l5', ' l6 ', 'l7', 'l8',
})
local before, after = anchor.context(abuf, 4)
assert(vim.deep_equal(before, { 'l1', 'l2', 'l3' }), 'anchor.context before lines')
assert(vim.deep_equal(after, { 'l5', 'l6', 'l7' }), 'anchor.context after lines')
vim.api.nvim_buf_delete(abuf, { force = true })

-- anchor.find_line: exact trimmed match, missing anchor fallback, context and
-- nearest-match tie-breaking, blank-line anchors.
local function find(trimmed, wanted, a, b, c)
  local line, matched = anchor.find_line(trimmed, wanted, a, b or {}, c or {})
  return line, matched
end
local l, m = find({ 'a', 'b', 'c' }, 1, nil)
assert(l == 1 and m == false, 'nil anchor keeps the stored line, unmatched')
l, m = find({ 'a', 'b', 'c' }, 1, 'b')
assert(l == 2 and m == true, 'unique anchor match')
l, m = find({ 'a', 'b', 'c' }, 2, 'zzz')
assert(l == 2 and m == false, 'missing anchor falls back to wanted line')
l, m = find({ 'x', '' , 'y' }, 3, '')
assert(l == 2 and m == true, 'blank line is a real anchor')
l, m = find({ 'end', 'a', 'end' }, 3, 'end')
assert(l == 3 and m == true, 'ties prefer the nearest match')
l, m = find({ 'end', 'x', 'end', 'y', 'end' }, 5, 'end', { 'x' })
assert(l == 3 and m == true, 'matching context outranks proximity')
-- Without the after-context the nearest match would be L1 (distance 0);
-- the matching after line makes L3 win (distance 2), so proximity cannot
-- mask a broken after-context score.
l, m = find({ 'fn', 'x', 'fn', 'return' }, 1, 'fn', nil, { 'return' })
assert(l == 3 and m == true, 'right context disambiguates duplicates')
l, m = find({ 'a' }, 1, ' a ')
assert(l == 1 and m == true, 'stored anchor is trimmed before matching')

-- store parsing/encoding helpers.
local state = store.new_state()
assert(next(state.files) == nil and next(state.index) == nil and state.next_uid == 1,
  'fresh store state')
assert(store.extract_files({ version = 1, files = { a = {} } }) ~= nil, 'version 1 accepted')
assert(store.extract_files({ version = 2, files = {} }) == nil, 'future version ignored')
assert(store.extract_files({ version = 1, files = 'x' }) == nil, 'foreign files ignored')
assert(store.extract_files('nope') == nil, 'non-table ignored')
assert(vim.deep_equal(store.clean_context({ ' a ', ' b ' }, false), { 'a', 'b' }),
  'context lines trimmed')
assert(store.clean_context(nil, false) == nil, 'non-table context dropped')
assert(vim.deep_equal(store.clean_context({ '1', '2', '3', '4', '5' }, false),
  { '1', '2', '3' }), 'context keeps first 3 for "after" (nearest the anchor)')
assert(vim.deep_equal(store.clean_context({ '1', '2', '3', '4', '5' }, true),
  { '3', '4', '5' }), 'context keeps last 3 for "before" (nearest the anchor)')
assert(vim.deep_equal(store.clean_context({ 'x', 2, 'y' }, false), { 'x' }),
  'context stops at first non-string')
assert(store.same_list(nil, nil) and store.same_list({ '1', '2' }, { '1', '2' }),
  'same_list equal cases')
assert(not store.same_list({ '1' }, { '1', '2' }) and not store.same_list({ '1' }, nil)
  and not store.same_list(nil, { '1' }), 'same_list unequal cases')

store.merge_entries(state, '/tmp/a.lua', {
  { line = 5, end_line = 2, text = ' note ', uid = 0, anchor = 'x',
    before = { ' a ' }, after = { ' b ' } },
  { line = 'bad', text = 42 },
  'not-a-table',
  { line = 2, end_line = 4, text = 'second', uid = 7 },
  { line = 3, text = 'no end_line' },
})
assert(#state.files['/tmp/a.lua'] == 3, 'invalid store entries are skipped')
local e1, e2, e3 = state.files['/tmp/a.lua'][1], state.files['/tmp/a.lua'][2], state.files['/tmp/a.lua'][3]
assert(e1.line == 5 and e1.end_line == 5 and e1.uid == 1 and e1.anchor == 'x'
  and vim.deep_equal(e1.before, { 'a' }) and vim.deep_equal(e1.after, { 'b' }),
  'store entry sanitized and uid 0 reassigned')
assert(e2.uid == 7 and e2.line == 2 and e2.end_line == 4, 'existing uid preserved')
assert(e3.line == 3 and e3.end_line == 3 and e3.uid == 8,
  'missing end_line falls back to line')
assert(state.next_uid == 9, 'next_uid tracks highest loaded uid')
store.merge_entries(state, '/tmp/a.lua', { { line = 1, text = 'fourth' } })
assert(#state.files['/tmp/a.lua'] == 4 and state.files['/tmp/a.lua'][4].uid == 9,
  'merging into an existing path appends and allocates fresh uids')

-- Hostile uid values: negative/fractional/NaN/inf/huge and duplicates across
-- paths are rejected or remapped; global state.uids tracks every entry.
local hostile = store.new_state()
store.merge_entries(hostile, '/tmp/x.lua', {
  { line = 1, text = 'neg', uid = -5 },
  { line = 1, text = 'frac', uid = 2.5 },
  { line = 1, text = 'inf', uid = math.huge },
  { line = 1, text = 'huge', uid = 9007199254740993 },
  { line = 1, text = 'kept', uid = 4 },
})
store.merge_entries(hostile, '/tmp/y.lua', {
  { line = 1, text = 'dup-cross-path', uid = 4 },
})
assert(#hostile.files['/tmp/x.lua'] == 5 and #hostile.files['/tmp/y.lua'] == 1,
  'hostile entries keep valid text and remap bad uids')
local seen = {}
for path, entries in pairs(hostile.files) do
  for _, entry in ipairs(entries) do
    assert(entry.uid >= 1 and entry.uid <= 2147483647 and not seen[entry.uid],
      'uid must be unique positive bounded integer, got ' .. tostring(entry.uid))
    assert(hostile.uids[entry.uid] == entry, 'global uid index tracks ' .. path)
    seen[entry.uid] = true
  end
end
assert(hostile.files['/tmp/y.lua'][1].uid ~= 4,
  'duplicate uid across paths is remapped to a fresh uid')
assert(hostile.files['/tmp/y.lua'][1].text == 'dup-cross-path',
  'remapped duplicate keeps its text')

-- Store CRUD and uid index invariants.
local idx = state.index['/tmp/a.lua']
assert(idx ~= nil, 'index populated for the path')
for _, entry in ipairs(state.files['/tmp/a.lua']) do
  assert(idx[entry.uid] == entry, 'index entry matches files entry for uid ' .. entry.uid)
  assert(store.find_entry(state, '/tmp/a.lua', entry.uid) == entry,
    'find_entry returns the indexed entry')
end
assert(store.find_entry(state, '/tmp/a.lua', 999999) == nil, 'find_entry miss is nil')
assert(store.find_entry(state, '/no/such/path', 1) == nil, 'find_entry unknown path is nil')

local allocated = store.alloc_uid(state)
assert(allocated == 10 and state.next_uid == 11, 'alloc_uid increments next_uid')
local extra = { line = 2, end_line = 2, text = 'extra', uid = allocated }
store.add_entry(state, '/tmp/a.lua', extra)
assert(state.files['/tmp/a.lua'][5] == extra and state.index['/tmp/a.lua'][allocated] == extra,
  'add_entry updates files and index')
assert(store.update_text(state, '/tmp/a.lua', allocated, 'updated') == true
  and extra.text == 'updated', 'update_text changes text and reports change')
assert(store.update_text(state, '/tmp/a.lua', allocated, 'updated') == false,
  'update_text reports no-op')
assert(store.update_text(state, '/tmp/a.lua', 999999, 'nope') == false,
  'update_text missing entry is false')
assert(store.remove_entry(state, '/tmp/a.lua', allocated) == true,
  'remove_entry removes existing entry')
assert(#state.files['/tmp/a.lua'] == 4 and state.index['/tmp/a.lua'][allocated] == nil,
  'remove_entry updates files and index')
assert(store.remove_entry(state, '/tmp/a.lua', allocated) == false,
  'remove_entry missing entry is false')
assert(store.remove_path(state, '/tmp/a.lua') == true, 'remove_path existing path')
assert(state.files['/tmp/a.lua'] == nil and state.index['/tmp/a.lua'] == nil,
  'remove_path drops files and index')
assert(store.remove_path(state, '/tmp/a.lua') == false, 'remove_path missing path is false')
local raw_empty = store.encode(store.new_state())
assert(raw_empty:find('"files":{}', 1, true) ~= nil, 'empty store encodes files as object')
assert(vim.json.decode(raw_empty).version == 1, 'encoded store has version 1')

-- export.format / export.code_context.
local o1 = export.format({
  { relpath = 'a.lua', line = 2, end_line = 2, text = 'one\ntwo', abspath = '/nope' },
  { relpath = 'b.lua', line = 3, end_line = 5, text = 'three', abspath = '/nope' },
}, { include_code = false, context_lines = 0 })
assert(o1 == 'a.lua:2 one two\nb.lua:3-5 three', 'export.format basic output: ' .. o1)

local ebuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(ebuf, 0, -1, false, { 'l1', 'l2', 'l3', 'l4', 'l5' })
local ctx = export.code_context({ bufnr = ebuf, line = 2, end_line = 3 }, 1)
assert(vim.deep_equal(ctx.before, { 'l1' }) and vim.deep_equal(ctx.code, { 'l2', 'l3' })
  and vim.deep_equal(ctx.after, { 'l4' }), 'export.code_context slices buffer lines')
local o2 = export.format({
  { relpath = 'x.lua', line = 2, end_line = 3, text = 't', bufnr = ebuf, abspath = '' },
}, { include_code = false, context_lines = 1 })
assert(o2 == 'x.lua:2-3 t\n  ~ l1\n  > l2\n  > l3\n  ~ l4',
  'context_lines implies code lines: ' .. o2)
vim.api.nvim_buf_delete(ebuf, { force = true })
local gone = '/tmp/opencode/marginalis-no-such-file-unit.lua'
local o3 = export.format({
  { relpath = 'gone.lua', line = 1, end_line = 1, text = 'x', abspath = gone },
}, { include_code = true })
assert(o3 == 'gone.lua:1 x', 'unreadable file exports header only: ' .. o3)

-- export.format reads each file at most once per call (line cache).
local read_calls = 0
local saved_readfile = vim.fn.readfile
vim.fn.readfile = function()
  read_calls = read_calls + 1
  return { 'l1', 'l2', 'l3' }
end
local o4 = export.format({
  { relpath = 'cached.lua', line = 1, end_line = 1, text = 'a', abspath = '/tmp/cached.lua' },
  { relpath = 'cached.lua', line = 2, end_line = 2, text = 'b', abspath = '/tmp/cached.lua' },
}, { include_code = true })
vim.fn.readfile = saved_readfile
assert(read_calls == 1, 'export caches file lines across notes, got calls=' .. read_calls)
assert(o4:find('  > l1', 1, true) and o4:find('  > l2', 1, true),
  'cached export includes code lines for both notes: ' .. o4)

-- herdr pure helpers.
assert(herdr.first_string(nil, '', 'a', 'b') == 'a', 'first_string skips empties')
assert(herdr.first_string(nil, '', 5) == nil, 'first_string ignores non-strings')
assert(herdr.json_nil(nil) and herdr.json_nil(vim.NIL), 'json_nil treats nil and vim.NIL')
assert(not herdr.json_nil(false) and not herdr.json_nil('live'), 'json_nil false for values')
assert(herdr.is_terminal_candidate({ address = 't2', agent = 'opencode', state = 'live' }, 't1'),
  'live OpenCode terminal is a candidate')
assert(herdr.is_terminal_candidate({ address = 't2', app = 'opencode' }, 't1'),
  'missing state and app fallback are accepted')
assert(herdr.is_terminal_candidate({ address = 't2', agent = 'opencode', state = vim.NIL }, 't1'),
  'JSON-null state counts as live')
assert(not herdr.is_terminal_candidate({ address = 't1', agent = 'opencode' }, 't1'),
  'own terminal is excluded')
assert(not herdr.is_terminal_candidate({ address = 't2', agent = 'claude' }, 't1'),
  'non-OpenCode program is excluded')
assert(not herdr.is_terminal_candidate({ address = 't2', agent = 'opencode', state = 'dead' }, 't1'),
  'dead terminal is excluded')
assert(not herdr.is_terminal_candidate({ address = '', agent = 'opencode' }, 't1'),
  'empty address is excluded')
assert(not herdr.is_terminal_candidate('t2', 't1'), 'non-table terminal is excluded')
local saved_terminal = vim.env.HC_TERMINAL_ID
vim.env.HC_TERMINAL_ID = nil
local targets, err = herdr.resolve_targets()
vim.env.HC_TERMINAL_ID = saved_terminal
assert(targets == nil and err:find('not inside Herdr', 1, true) ~= nil,
  'resolve_targets rejects missing HC_TERMINAL_ID')

print('UNIT TESTS PASSED')
vim.cmd('qa!')
