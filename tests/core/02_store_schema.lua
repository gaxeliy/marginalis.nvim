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
  ['flat_map.json'] = '{"' .. DATA .. '/other.lua":[{"line":3,"text":"old note"}]}',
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

