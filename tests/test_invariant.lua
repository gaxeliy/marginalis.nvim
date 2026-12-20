-- Headless invariant tests over the real plugin and real files on disk.
-- These pin the behavioral contract that refactors (including stage 3) must
-- preserve: store schema and sync, collection ordering/sync, project scope,
-- setup re-entry, buffer lifecycle and debounced persistence.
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
end

local function fake_clipboard()
  local buf = {}
  local function copy(lines) buf = lines end
  local function paste() return { buf, 'v' } end
  return {
    name = 'marginalis-invariant-clipboard',
    copy = { ['+'] = copy, ['*'] = copy },
    paste = { ['+'] = paste, ['*'] = paste },
    cache_enabled = false,
  }
end
vim.g.clipboard = fake_clipboard()

local plugin_dir = vim.fn.getcwd()
vim.opt.runtimepath:prepend(plugin_dir)
local DATA = '/tmp/opencode/mg_invariants_' .. vim.fn.getpid()
vim.fn.delete(DATA, 'rf')
vim.fn.mkdir(DATA, 'p')
vim.api.nvim_create_autocmd('VimLeavePre', {
  callback = function() vim.fn.delete(DATA, 'rf') end,
})
vim.fn.chdir(DATA)

local mg = require 'marginalis'
local store_mod = require 'marginalis.store'
local ns = vim.api.nvim_create_namespace 'marginalis_comments'
local range_ns = vim.api.nvim_create_namespace 'marginalis_range'

local function write_file(path, content)
  local fh = assert(io.open(path, 'w'))
  fh:write(content)
  fh:close()
end

local function read_raw(path)
  local fh = io.open(path, 'r')
  if not fh then return nil end
  local raw = fh:read '*a'
  fh:close()
  return raw
end

local function read_store(path)
  local raw = read_raw(path)
  if not raw then return nil end
  return vim.json.decode(raw)
end

local function close_buffers()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
  end
end

local function float_windows()
  local out = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(w).relative ~= '' then out[#out + 1] = w end
  end
  return out
end

local function find_review_buf()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == 'marginalis://review' then return b end
  end
  return nil
end

local function open_file(name, lines)
  local path = DATA .. '/' .. name
  write_file(path, table.concat(lines, '\n') .. '\n')
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  return path, vim.api.nvim_get_current_buf()
end

local function add_note(text, line)
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  vim.ui.input = function(_, cb) cb(text) end
  mg.add_comment()
end

local function live_marks(bufnr)
  return vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
end

local function extmark_lines_by_uid(bufnr)
  local out = {}
  for _, m in ipairs(live_marks(bufnr)) do out[m[1]] = m[2] + 1 end
  return out
end

local function assert_store_shape(decoded, label)
  assert(decoded.version == 1, label .. ': version must be 1')
  assert(type(decoded.files) == 'table', label .. ': files must be a table')
  local uids = {}
  for path, entries in pairs(decoded.files) do
    assert(type(path) == 'string' and path ~= '', label .. ': file path key')
    assert(type(entries) == 'table', label .. ': entries list for ' .. path)
    for _, e in ipairs(entries) do
      assert(e.ts == nil, label .. ': ts must not be stored')
      assert(type(e.text) == 'string' and e.text ~= '', label .. ': text string')
      assert(type(e.line) == 'number' and e.line % 1 == 0 and e.line >= 1,
        label .. ': positive integer line')
      assert(type(e.end_line) == 'number' and e.end_line % 1 == 0 and e.end_line >= e.line,
        label .. ': end_line >= line')
      assert(type(e.uid) == 'number' and e.uid % 1 == 0 and e.uid >= 1,
        label .. ': positive integer uid')
      assert(not uids[e.uid], label .. ': duplicate uid in store')
      uids[e.uid] = true
      if e.anchor ~= nil then assert(type(e.anchor) == 'string', label .. ': anchor string') end
      for _, field in ipairs({ 'before', 'after' }) do
        local list = e[field]
        if list ~= nil then
          assert(type(list) == 'table' and #list <= 3, label .. ': ' .. field .. ' cap 3')
          for _, s in ipairs(list) do
            assert(type(s) == 'string' and s == vim.trim(s),
              label .. ': ' .. field .. ' lines trimmed')
          end
        end
      end
    end
  end
  return uids
end

local function assert_collection_matches_store(comments, decoded, label)
  local from_store = {}
  for path, entries in pairs(decoded.files) do
    for _, e in ipairs(entries) do
      from_store[#from_store + 1] = {
        abspath = path, line = e.line, end_line = e.end_line, text = e.text, uid = e.uid,
      }
    end
  end
  table.sort(from_store, function(a, b)
    if a.abspath ~= b.abspath then return a.abspath < b.abspath end
    return a.line < b.line
  end)
  assert(#comments == #from_store, label .. ': collection/store size')
  for i, c in ipairs(comments) do
    local s = from_store[i]
    assert(c.abspath == s.abspath and c.line == s.line and c.end_line == s.end_line
      and c.text == s.text and c.uid == s.uid,
      label .. ': collection entry ' .. i .. ' matches store')
  end
  for i = 2, #comments do
    local a, b = comments[i - 1], comments[i]
    assert(a.abspath < b.abspath or (a.abspath == b.abspath and a.line <= b.line),
      label .. ': collection sorted by path, line')
  end
end

-- ===========================================================================
-- A. Debounced persistence, synchronous flush and re-setup timer safety.
-- Runs first so no earlier pending timer can interfere with write counting.
-- ===========================================================================
do
  local store_a = DATA .. '/timer_a.json'
  local store_b = DATA .. '/timer_b.json'
  mg.setup { persist = true, json_path = store_a, project_root = DATA }
  local path, bufnr = open_file('timer.lua', { 'l1', 'l2', 'l3', 'l4', 'l5' })
  local orig_write = store_mod.write
  local writes = 0
  store_mod.write = function(cfg, state)
    writes = writes + 1
    return orig_write(cfg, state)
  end
  add_note('one', 1)
  add_note('two', 2)
  add_note('three', 3)
  local landed = vim.wait(2000, function() return writes > 0 end, 20)
  assert(landed, 'A: debounced write lands on disk')
  assert(writes == 1, 'A: a burst of edits coalesces into one scheduled write, got ' .. writes)
  local decoded_a = assert(read_store(store_a), 'A: store written after debounce')
  assert_store_shape(decoded_a, 'A/debounce')

  -- flush_store is synchronous and cancels the pending debounce timer.
  add_note('four', 4) -- schedules the timer
  mg.flush_store()
  assert(writes == 2, 'A: flush writes synchronously, got ' .. writes)
  local raw_a = assert(read_raw(store_a), 'A: flush wrote store')
  assert(raw_a:find('four', 1, true) ~= nil, 'A: flush is synchronous')
  local extra_write = vim.wait(400, function() return writes > 2 end, 20)
  assert(not extra_write and writes == 2,
    'A: flush cancels pending debounce (no later duplicate write)')

  -- Re-setup flushes pending changes to the old store and cancels its timer;
  -- the new store is never touched by the old timer.
  add_note('five', 5) -- schedules the timer against store_a
  local before_switch = writes
  mg.setup { persist = true, json_path = store_b, project_root = DATA }
  assert(writes == before_switch + 1,
    'A: setup flushes pending changes to the old store before switching')
  local raw_a5 = assert(read_raw(store_a), 'A: old store present after flush')
  assert(raw_a5:find('five', 1, true) ~= nil, 'A: pending change landed in the old store')
  local stale_write = vim.wait(400, function()
    return read_raw(store_b) ~= nil or writes > before_switch + 1
  end, 20)
  store_mod.write = orig_write
  assert(not stale_write, 'A: old timer was cancelled at setup (new store untouched)')
  assert(read_raw(store_b) == nil, 'A: new store not created by stale timer')
  assert(read_raw(store_a) == raw_a5, 'A: old store path untouched after switch')
  assert(#live_marks(bufnr) == 5,
    'A: live notes absent from the new store stay rendered, got ' .. #live_marks(bufnr))
  close_buffers()
end

-- ===========================================================================
-- B. Store schema, live extmark correspondence, sorting and deletion.
-- ===========================================================================
do
  close_buffers()
  local store_path = DATA .. '/store_schema.json'
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  local path_a, buf_a = open_file('a.lua', {
    'local a = 1', 'local b = 2', 'local c = 3', 'local d = 4', 'local e = 5', 'local f = 6',
  })
  add_note('single note', 2)
  vim.api.nvim_set_current_buf(buf_a)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd('normal! 3GV2j')
  vim.ui.input = function(_, cb) cb('range note') end
  mg.add_comment()

  local path_b, buf_b = open_file('b.lua', { 'bee 1', 'bee 2', 'bee 3' })
  add_note('b note', 1)
  local path_c, buf_c = open_file('c.lua', { 'see 1', 'see 2' })
  add_note('c note', 2)

  -- Edit from the last line of the range: anchor/range stay unchanged.
  vim.api.nvim_set_current_buf(buf_a)
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  local real_input = vim.fn.input
  vim.fn.input = function() return 'range edited' end
  mg.edit_comment()
  vim.fn.input = real_input

  mg.flush_store()
  local decoded = assert(read_store(store_path), 'B: store file exists')
  assert_store_shape(decoded, 'B')
  assert(decoded.files[path_a] and #decoded.files[path_a] == 2, 'B: a.lua has 2 notes')
  assert(decoded.files[path_b] and #decoded.files[path_b] == 1, 'B: b.lua has 1 note')
  assert(decoded.files[path_c] and #decoded.files[path_c] == 1, 'B: c.lua has 1 note')

  local comments = mg.get_all_comments()
  assert_collection_matches_store(comments, decoded, 'B')
  assert(#comments == 4, 'B: collection count 4, got ' .. #comments)
  -- Path sorting means b.lua before c.lua; a.lua before both.
  local order = {}
  for _, c in ipairs(comments) do order[#order + 1] = vim.fn.fnamemodify(c.abspath, ':t') .. ':' .. c.line end
  assert(table.concat(order, ',') == 'a.lua:2,a.lua:3,b.lua:1,c.lua:2',
    'B: collection sorted order: ' .. table.concat(order, ','))

  -- Live extmarks <-> comments correspondence.
  for _, pair in ipairs({ { buf_a, path_a }, { buf_b, path_b }, { buf_c, path_c } }) do
    local bufnr, path = pair[1], pair[2]
    local by_uid = extmark_lines_by_uid(bufnr)
    local expected = {}
    for _, e in ipairs(decoded.files[path]) do expected[e.uid] = e.line end
    for uid, line in pairs(expected) do
      assert(by_uid[uid] == line, 'B: live extmark position matches store for uid ' .. uid)
    end
    for uid in pairs(by_uid) do
      assert(expected[uid] ~= nil, 'B: no orphan extmark uid ' .. uid)
    end
  end

  -- The range note stayed anchored at line 3 and ends at line 5 after edit.
  local edited
  for _, c in ipairs(comments) do if c.text == 'range edited' then edited = c end end
  assert(edited and edited.line == 3 and edited.end_line == 5,
    'B: range edit preserves anchor/range')

  -- Deleting one comment removes it from live extmarks and store, others stay.
  mg.delete_comment(comments[1])
  mg.flush_store()
  decoded = assert(read_store(store_path), 'B: store after delete')
  assert_store_shape(decoded, 'B/after-delete')
  local after = mg.get_all_comments()
  assert(#after == 3, 'B: delete removes exactly one comment')
  assert_collection_matches_store(after, decoded, 'B/after-delete')
  -- All stored uids unique across files.
  local all_uids = {}
  for _, c in ipairs(after) do
    assert(not all_uids[c.uid], 'B: duplicate live uid')
    all_uids[c.uid] = true
  end
  close_buffers()
end

-- ===========================================================================
-- C. Project scope: scoped collection and clear-all keep foreign notes intact,
-- including the sibling-prefix boundary.
-- ===========================================================================
do
  close_buffers()
  local PROJ = DATA .. '/proj'
  local SIBLING = DATA .. '/proj-other'
  vim.fn.mkdir(PROJ, 'p')
  vim.fn.mkdir(SIBLING, 'p')
  local store_path = DATA .. '/scope.json'
  mg.setup { persist = true, json_path = store_path, project_root = PROJ }

  local p1 = PROJ .. '/one.lua'
  write_file(p1, 'p1 line1\np1 line2\n')
  vim.cmd('edit ' .. vim.fn.fnameescape(p1))
  add_note('project note one', 1)
  add_note('project note two', 2)

  local foreign = SIBLING .. '/two.lua'
  write_file(foreign, 'foreign line1\n')
  vim.cmd('edit ' .. vim.fn.fnameescape(foreign))
  add_note('foreign note', 1)
  local foreign_buf = vim.api.nvim_get_current_buf()
  mg.flush_store()

  local scoped = mg.get_all_comments()
  assert(#scoped == 2 and scoped[1].abspath == p1 and scoped[2].abspath == p1,
    'C: collection is scoped to project root (sibling prefix excluded)')
  -- A project wipe touching several notes schedules one persist write.
  local real_defer = vim.defer_fn
  local scheduled = 0
  vim.defer_fn = function(fn, ms)
    scheduled = scheduled + 1
    return real_defer(fn, ms)
  end
  mg.clear_project_comments()
  vim.defer_fn = real_defer
  assert(scheduled == 1, 'C: clear_project schedules one persist write, got ' .. scheduled)
  mg.flush_store()
  assert(#mg.get_all_comments() == 0, 'C: scoped collection empty after wipe')
  local decoded = assert(read_store(store_path), 'C: store after wipe')
  assert(decoded.files[p1] == nil, 'C: project path removed from store')
  assert(decoded.files[foreign] and #decoded.files[foreign] == 1,
    'C: foreign sibling store entry untouched')
  assert(decoded.files[foreign][1].text == 'foreign note', 'C: foreign text preserved')
  assert(#live_marks(foreign_buf) == 1, 'C: foreign live extmark untouched')
  close_buffers()
end

-- ===========================================================================
-- D. Collection sync: extmark position changes are reflected in the store;
-- unanchored fallback keeps the stored anchor; hidden notes still collected.
-- ===========================================================================
do
  close_buffers()
  local store_path = DATA .. '/sync.json'
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  local path, bufnr = open_file('sync.lua', { 'l1', 'l2', 'l3', 'l4', 'l5' })
  add_note('moves', 2)
  add_note('hidden note', 4)
  mg.flush_store()

  -- Insert a line above the anchor: the extmark moves, get_all_comments syncs.
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { '-- inserted top' })
  local comments = mg.get_all_comments()
  local moved
  for _, c in ipairs(comments) do if c.text == 'moves' then moved = c end end
  assert(moved and moved.line == 3, 'D: collection reports live extmark line')
  mg.flush_store()
  local decoded = assert(read_store(store_path), 'D: sync store')
  local entry
  for _, e in ipairs(decoded.files[path] or {}) do if e.text == 'moves' then entry = e end end
  assert(entry and entry.line == 3, 'D: store synced to moved line')
  assert(entry.anchor == 'l2', 'D: stored anchor refreshed to the anchor line text')

  -- Hidden comments still belong to the collection and store.
  vim.api.nvim_set_current_buf(bufnr)
  mg.toggle_comments()
  local hidden_comments = mg.get_all_comments()
  assert(#hidden_comments == 2, 'D: hidden comments still collected')
  mg.toggle_comments()

  -- A collection pass that syncs several moved notes schedules one write.
  close_buffers()
  local batch_store = DATA .. '/batch_sync.json'
  mg.setup { persist = true, json_path = batch_store, project_root = DATA }
  local batch_path, batch_buf = open_file('batch_sync.lua', { 'b1', 'b2', 'b3', 'b4', 'b5' })
  add_note('n1', 1)
  add_note('n2', 2)
  add_note('n3', 3)
  mg.flush_store()
  vim.api.nvim_buf_set_lines(batch_buf, 0, 0, false, { '-- top shift' })
  local real_defer = vim.defer_fn
  local scheduled = 0
  vim.defer_fn = function(fn, ms)
    scheduled = scheduled + 1
    return real_defer(fn, ms)
  end
  local synced = mg.get_all_comments()
  vim.defer_fn = real_defer
  assert(#synced == 3, 'D/batch: all moved notes collected')
  assert(scheduled == 1, 'D/batch: collection sync schedules one persist write, got ' .. scheduled)
  mg.flush_store()
  assert(read_store(batch_store) ~= nil, 'D/batch: store persisted')
  assert(batch_path ~= nil)
  close_buffers()

  -- Unanchored restore fallback must not overwrite the stored anchor.
  local clamp_path = DATA .. '/clamp.lua'
  write_file(clamp_path, 'x\ny\nz\n')
  local clamp_store = DATA .. '/clamp_store.json'
  write_file(clamp_store, vim.json.encode {
    version = 1,
    files = {
      [clamp_path] = {
        { line = 9, end_line = 9, text = 'beyond eof', anchor = 'gamma', uid = 55 },
      },
    },
  })
  close_buffers()
  mg.setup { persist = true, json_path = clamp_store, project_root = DATA }
  vim.cmd('edit ' .. vim.fn.fnameescape(clamp_path))
  local collected = mg.get_all_comments()
  assert(#collected == 1 and collected[1].line == 3,
    'D: fallback line clamped to EOF')
  mg.flush_store()
  decoded = assert(read_store(clamp_store), 'D: clamp store')
  entry = decoded.files[clamp_path][1]
  assert(entry.line == 3 and entry.anchor == 'gamma',
    'D: unanchored fallback preserves stored anchor')
  close_buffers()
end

-- ===========================================================================
-- D2. Read/sync split: pure collection has no store side effects; explicit
-- sync heals with one batch schedule; public getter still syncs.
-- ===========================================================================
do
  close_buffers()
  local store_path = DATA .. '/split.json'
  local source = DATA .. '/split_source.lua'
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  write_file(source, 's1\ns2\ns3\n')
  vim.cmd('edit ' .. vim.fn.fnameescape(source))
  add_note('split note', 2)
  mg.flush_store()

  -- Reload with an empty store while the live extmark remains.
  write_file(store_path, vim.json.encode { version = 1, files = {} })
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  local collected = mg._collect_comments()
  assert(#collected == 1 and collected[1].text == 'split note',
    'D2: pure collection sees live comments')
  mg.flush_store()
  local decoded = assert(read_store(store_path), 'D2: store after pure collect flush')
  assert(decoded.files[source] == nil, 'D2: pure collection does not mutate/heal store')

  local real_defer = vim.defer_fn
  local scheduled = 0
  vim.defer_fn = function(fn, ms)
    scheduled = scheduled + 1
    return real_defer(fn, ms)
  end
  mg._sync_live_comments()
  vim.defer_fn = real_defer
  assert(scheduled == 1, 'D2: explicit sync schedules one write, got ' .. scheduled)
  mg.flush_store()
  decoded = assert(read_store(store_path), 'D2: store after explicit sync')
  assert(decoded.files[source] and #decoded.files[source] == 1,
    'D2: explicit sync heals the store')

  -- Public getter keeps the old self-healing contract.
  write_file(store_path, vim.json.encode { version = 1, files = {} })
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  local via_getter = mg.get_all_comments()
  assert(#via_getter == 1 and via_getter[1].text == 'split note',
    'D2: getter still collects live comments')
  mg.flush_store()
  decoded = assert(read_store(store_path), 'D2: store after getter')
  assert(decoded.files[source] and #decoded.files[source] == 1,
    'D2: getter still heals the store')
  close_buffers()
end

-- ===========================================================================
-- E. Setup re-entry: idempotent reload, config switch, keymaps, buffer
-- lifecycle (bdelete keeps store; reopening restores exactly once).
-- ===========================================================================
do
  close_buffers()
  local store_path = DATA .. '/setup.json'
  local path, bufnr = open_file('setup.lua', { 'alpha', 'beta', 'gamma' })
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  add_note('idempotent', 2)
  mg.flush_store()

  local before = mg.get_all_comments()
  local before_marks = #live_marks(bufnr)
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  local after = mg.get_all_comments()
  assert(#after == #before and #live_marks(bufnr) == before_marks,
    'E: re-setup same store does not duplicate notes')
  assert(after[1].uid == before[1].uid and after[1].line == before[1].line
    and after[1].text == before[1].text, 'E: re-setup same store preserves note identity')

  -- keymaps=false clears mappings; default setup restores them.
  mg.setup { persist = true, json_path = store_path, project_root = DATA, keymaps = false }
  assert(vim.fn.maparg('<leader>Ra', 'n') == '', 'E: keymaps=false removes mappings')
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  assert(vim.fn.maparg('<leader>Ra', 'n') ~= '', 'E: default setup restores mappings')

  -- Buffer deletion keeps the store entry; reopening restores it once.
  vim.cmd('bdelete!')
  local decoded = assert(read_store(store_path), 'E: store survives bdelete')
  assert(decoded.files[path] and #decoded.files[path] == 1,
    'E: bdelete does not delete persisted note')
  local from_store = mg.get_all_comments()
  assert(#from_store == 1 and from_store[1].text == 'idempotent',
    'E: unloaded comment still collected from store')
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  local reopened = vim.api.nvim_get_current_buf()
  assert(#live_marks(reopened) == 1, 'E: reopen restores exactly one extmark')
  local restored = mg.get_all_comments()
  assert(#restored == 1 and restored[1].text == 'idempotent' and restored[1].line == 2,
    'E: reopen restores note once at stored line')
  mg.open_review()
  assert(#mg.get_all_comments() == 1, 'E: review buffer is not a comment target')
  mg.close_review()

  -- Re-setup closes runtime preview/review UI and reloads cleanly.
  vim.api.nvim_set_current_buf(reopened)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  mg.preview_comment()
  assert(#float_windows() == 1, 'E: preview opened before re-setup')
  mg.open_review()
  assert(find_review_buf() ~= nil, 'E: review buffer opened before re-setup')
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  assert(#float_windows() == 0, 'E: re-setup closes floating preview')
  assert(find_review_buf() == nil, 'E: re-setup closes review buffer')
  local after_reload = mg.get_all_comments()
  assert(#after_reload == 1 and after_reload[1].text == 'idempotent',
    'E: re-setup reloads persisted notes after closing preview/review UI')

  -- Switching to another store replaces the rendered notes for the buffer.
  local store2 = DATA .. '/setup2.json'
  write_file(store2, vim.json.encode {
    version = 1,
    files = {
      [path] = {
        { line = 1, end_line = 1, text = 'other store', anchor = 'alpha', uid = 900 },
      },
    },
  })
  mg.setup { persist = true, json_path = store2, project_root = DATA }
  local switched = mg.get_all_comments()
  assert(#switched == 1 and switched[1].text == 'other store' and switched[1].uid == 900,
    'E: switching stores re-renders the loaded buffer from the new store')
  assert(#live_marks(reopened) == 1, 'E: switching stores leaves no duplicate extmark')
  local switched_counts = mg._runtime_state_counts()
  assert(switched_counts.comments == 1 and switched_counts.buffer_uids == 1
    and switched_counts.hidden == 0 and switched_counts.unanchored == 0,
    'E: switching stores drops stale runtime sidecar entries')
  close_buffers()
end

-- ===========================================================================
-- F. Buffer lifecycle: runtime sidecar cleanup on bdelete/bunload, hidden
-- visibility and range marks, and repeated open/close without ghost state.
-- ===========================================================================
do
  close_buffers()
  local store_path = DATA .. '/lifecycle.json'
  local path, bufnr = open_file('lifecycle.lua', { 'a', 'b', 'c', 'd', 'e' })
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  add_note('single', 1)
  vim.api.nvim_set_current_buf(bufnr)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd('normal! 3GV2j')
  vim.ui.input = function(_, cb) cb('range') end
  mg.add_comment()
  mg.flush_store()

  local function any_visible(buf)
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if (m[4].sign_text or '') ~= '' then return true end
    end
    return false
  end

  local counts = mg._runtime_state_counts()
  assert(counts.comments == 2 and counts.buffer_uids == 1 and counts.range_marks == 1,
    'F: range note populates runtime sidecar state')

  -- Delete with visible range marks: all runtime state must be dropped.
  vim.cmd('bdelete!')
  assert(not vim.api.nvim_buf_is_loaded(bufnr), 'F: bdelete unloads buffer')
  counts = mg._runtime_state_counts()
  assert(counts.comments == 0 and counts.hidden == 0 and counts.unanchored == 0
    and counts.range_marks == 0 and counts.buffer_uids == 0,
    'F: bdelete clears runtime sidecar state including range_marks')
  local from_store = mg.get_all_comments()
  assert(#from_store == 2, 'F: bdelete keeps persisted notes in store')

  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  local reopened = vim.api.nvim_get_current_buf()
  assert(#live_marks(reopened) == 2, 'F: reopen restores both notes once')
  assert(any_visible(reopened), 'F: reopened notes visible')
  assert(#vim.api.nvim_buf_get_extmarks(reopened, range_ns, 0, -1, {}) == 2,
    'F: range markers restored once (tint + text)')
  counts = mg._runtime_state_counts()
  assert(counts.comments == 2 and counts.buffer_uids == 1 and counts.range_marks == 1,
    'F: reopen repopulates clean runtime state')

  -- Deleting while hidden clears hidden state too.
  mg.toggle_comments()
  assert(not any_visible(reopened), 'F: notes hidden before delete')
  assert(mg._runtime_state_counts().hidden == 2, 'F: hidden state recorded')
  vim.cmd('bdelete!')
  counts = mg._runtime_state_counts()
  assert(counts.hidden == 0 and counts.comments == 0 and counts.range_marks == 0
    and counts.buffer_uids == 0, 'F: second bdelete clears all runtime state')
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  local reopened2 = vim.api.nvim_get_current_buf()
  assert(#live_marks(reopened2) == 2, 'F: second reopen restores both notes once')
  assert(any_visible(reopened2), 'F: hidden state not leaked into reopened buffer')

  -- Unload (not delete) keeps the visibility preference across a reload.
  mg.toggle_comments()
  assert(not any_visible(reopened2), 'F: notes hidden before unload')
  vim.cmd('bunload!')
  assert(not vim.api.nvim_buf_is_loaded(reopened2), 'F: bunload unloads buffer')
  counts = mg._runtime_state_counts()
  assert(counts.comments == 0 and counts.unanchored == 0 and counts.range_marks == 0,
    'F: bunload drops payload/range runtime state')
  assert(counts.hidden == 2 and counts.buffer_uids == 1,
    'F: bunload keeps hidden preference keyed by buffer uids')
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  local reloaded = vim.api.nvim_get_current_buf()
  assert(not any_visible(reloaded), 'F: hidden preference survives unload/reload')
  assert(#live_marks(reloaded) == 2, 'F: unload/reload restores both notes once')
  mg.toggle_comments()

  -- Two windows on the same file share one buffer and one runtime state.
  vim.cmd('split')
  assert(#vim.fn.win_findbuf(reloaded) == 2, 'F: same buffer shown in two windows')
  assert(#live_marks(reloaded) == 2, 'F: second window adds no duplicate extmarks')
  vim.cmd('close')
  close_buffers()
end

-- ===========================================================================
-- G. Re-setup reconciliation: stale hidden state is pruned when switching to
-- a store without that uid; live notes absent from the new store survive and
-- are healed on the next collection.
-- ===========================================================================
do
  close_buffers()
  local store1 = DATA .. '/reconcile1.json'
  local store2 = DATA .. '/reconcile2.json'
  write_file(store1, '{"version":1,"files":{}}')
  local path, bufnr = open_file('reconcile.lua', { 'r1', 'r2' })
  mg.setup { persist = true, json_path = store1, project_root = DATA }
  add_note('reconcile note', 1)
  mg.flush_store()
  mg.toggle_comments()
  local dummy = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(dummy)
  vim.cmd('bunload! ' .. bufnr)
  local counts = mg._runtime_state_counts()
  assert(counts.hidden == 1 and counts.comments == 0,
    'G: hidden preference kept after unload before re-setup')
  assert(path ~= nil and bufnr ~= nil)
  mg.setup { persist = true, json_path = store2, project_root = DATA }
  counts = mg._runtime_state_counts()
  assert(counts.hidden == 0, 'G: re-setup prunes hidden state for absent uids')
  assert(counts.comments == 0 and counts.unanchored == 0 and counts.range_marks == 0,
    'G: re-setup prunes stale runtime payload/range state')
  -- Explicitly injected stale sidecar entries (no live owner) are pruned too.
  local state_mod = require 'marginalis.state'
  state_mod.comment_data[424242] = { text = 'stale', line = 1, end_line = 1 }
  state_mod.unanchored[424242] = true
  mg.setup { persist = true, json_path = store2, project_root = DATA }
  counts = mg._runtime_state_counts()
  assert(counts.comments == 0 and counts.unanchored == 0,
    'G: re-setup prunes stale payloads without a live owner: ' .. vim.inspect(counts))
  if vim.api.nvim_buf_is_valid(bufnr) then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end

  close_buffers()
  local live_path, live_buf = open_file('live_keep.lua', { 'k1', 'k2' })
  mg.setup { persist = true, json_path = store1, project_root = DATA }
  add_note('live note', 2)
  mg.flush_store()
  mg.setup { persist = true, json_path = store2, project_root = DATA }
  assert(#live_marks(live_buf) == 1, 'G: live note preserved when new store has no entry')
  local collected = mg.get_all_comments()
  assert(#collected == 1 and collected[1].text == 'live note',
    'G: live note collected and healed into the new store: ' .. vim.inspect(collected))
  mg.flush_store()
  local decoded = assert(read_store(store2), 'G: new store written after heal')
  assert(decoded.files[live_path] and #decoded.files[live_path] == 1,
    'G: healed live note persisted in new store')
  close_buffers()
end

-- ===========================================================================
-- H. Post-review fixes: live range tracking, uid collision remap, store
-- validation, unanchored self-heal, persist=false reload, preview/review
-- lifecycle, clipboard fallbacks, sidecar cleanup and config validation.
-- ===========================================================================
do
  close_buffers()
  local store_path = DATA .. '/range_live.json'
  mg.setup { persist = true, json_path = store_path, project_root = DATA }
  local path, buf = open_file('range_live.lua', { 'l1', 'l2', 'l3', 'l4', 'l5', 'l6', 'l7' })
  vim.api.nvim_set_current_buf(buf)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd 'normal! 3GV2j'
  vim.ui.input = function(_, cb) cb('live range') end
  mg.add_comment()
  mg.flush_store()

  -- Insert two lines above the range: anchor 3->5, end 5->7.
  vim.api.nvim_buf_set_lines(buf, 0, 0, false, { '-- top1', '-- top2' })
  local cs = mg.get_all_comments()
  assert(#cs == 1 and cs[1].line == 5 and cs[1].end_line == 7,
    'H: live range shifts with its anchor, got ' .. vim.inspect(cs))
  mg.flush_store()
  local decoded = assert(read_store(store_path), 'H: range store')
  local entry = decoded.files[path][1]
  assert(entry.line == 5 and entry.end_line == 7, 'H: shifted range synced to store')
  mg.toggle_comments()
  mg.toggle_comments()
  assert(#vim.api.nvim_buf_get_extmarks(buf, range_ns, 0, -1, {}) == 2,
    'H: toggle after live shift keeps range markers')

  -- Shrink below the range: end_line clamps to EOF and toggle does not crash.
  close_buffers()
  local shrink_store = DATA .. '/range_shrink.json'
  local shrink_path, shrink_buf = open_file('range_shrink.lua',
    { 's1', 's2', 's3', 's4', 's5', 's6' })
  mg.setup { persist = true, json_path = shrink_store, project_root = DATA }
  vim.api.nvim_set_current_buf(shrink_buf)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd 'normal! 3GV2j'
  vim.ui.input = function(_, cb) cb('shrinking range') end
  mg.add_comment()
  mg.flush_store()
  vim.api.nvim_buf_set_lines(shrink_buf, 3, -1, false, {})
  local shrunk = mg.get_all_comments()
  assert(#shrunk == 1 and shrunk[1].line == 3 and shrunk[1].end_line == 3,
    'H: range end clamps to EOF, got ' .. vim.inspect(shrunk))
  local toggle_ok, toggle_err = pcall(function()
    mg.toggle_comments()
    mg.toggle_comments()
  end)
  assert(toggle_ok, 'H: toggle after shrink must not error: ' .. tostring(toggle_err))
  mg.flush_store()
  decoded = assert(read_store(shrink_store), 'H: shrink store')
  entry = decoded.files[shrink_path][1]
  assert(entry.line == 3 and entry.end_line == 3, 'H: clamped range synced to store')

  -- UID collision between a live note and a newly loaded store is remapped.
  close_buffers()
  local store_a = DATA .. '/uid_live_a.json'
  local store_b = DATA .. '/uid_live_b.json'
  local path_a, buf_a = open_file('live_a.lua', { 'a1', 'a2' })
  mg.setup { persist = true, json_path = store_a, project_root = DATA }
  add_note('live A', 1)
  mg.flush_store()
  local live_uid = mg.get_all_comments()[1].uid
  local path_b = DATA .. '/store_b.lua'
  write_file(path_b, 'b1\nb2\n')
  write_file(store_b, vim.json.encode {
    version = 1,
    files = {
      [path_b] = {
        { line = 2, end_line = 2, text = 'store B', anchor = 'b2', uid = live_uid },
      },
    },
  })
  mg.setup { persist = true, json_path = store_b, project_root = DATA }
  local both = mg.get_all_comments()
  assert(#both == 2, 'H: live + store notes both collected: ' .. vim.inspect(both))
  local by_text = {}
  for _, c in ipairs(both) do by_text[c.text] = c end
  assert(by_text['live A'] and by_text['store B'], 'H: both notes intact')
  assert(by_text['live A'].uid ~= by_text['store B'].uid,
    'H: colliding live uid was remapped')
  assert(by_text['store B'].uid == live_uid, 'H: store uid preserved')
  local marks_a = vim.api.nvim_buf_get_extmarks(buf_a, ns, 0, -1, {})
  assert(#marks_a == 1 and marks_a[1][1] == by_text['live A'].uid,
    'H: remapped live extmark id updated')
  mg.flush_store()
  decoded = assert(read_store(store_b), 'H: collision store')
  local uids = {}
  for _, entries in pairs(decoded.files) do
    for _, e in ipairs(entries) do
      assert(e.uid > 0 and not uids[e.uid], 'H: unique positive uids after collision')
      uids[e.uid] = true
    end
  end

  -- Malicious store values are sanitized: negative/duplicate/inf uid/line.
  close_buffers()
  local bad_path = DATA .. '/bad_store.lua'
  write_file(bad_path, 'x1\nx2\n')
  local bad_store = DATA .. '/bad_store.json'
  write_file(bad_store, ('{"version":1,"files":{"%s":['
    .. '{"line":1,"end_line":1,"text":"neg","uid":-1},'
    .. '{"line":1e999,"end_line":1e999,"text":"inf","uid":5},'
    .. '{"line":1,"end_line":1,"text":"negdup","uid":-1},'
    .. '{"line":2,"end_line":2,"text":"ok","uid":7},'
    .. '{"line":2,"end_line":2,"text":"dup","uid":7},'
    .. '{"line":2,"end_line":2,"text":"","uid":8}'
    .. ']}}'):format(bad_path))
  mg.setup { persist = true, json_path = bad_store, project_root = DATA }
  vim.cmd('edit ' .. vim.fn.fnameescape(bad_path))
  local bad_ok, bad_comments = pcall(function()
    return mg.get_all_comments()
  end)
  assert(bad_ok, 'H: hostile store must not crash: ' .. tostring(bad_comments))
  local seen_bad = {}
  for _, c in ipairs(bad_comments) do
    assert(c.uid > 0 and not seen_bad[c.uid], 'H: sanitized unique positive uid')
    assert(c.text ~= '', 'H: empty text skipped')
    seen_bad[c.uid] = true
  end
  assert(#bad_comments == 5, 'H: valid/hostile entries sanitized count')
  vim.cmd('bdelete!')

  -- Unanchored note whose store entry disappears re-heals with live anchor.
  close_buffers()
  local unanch1 = DATA .. '/unanch1.json'
  local unanch2 = DATA .. '/unanch2.json'
  local upath = DATA .. '/unanch.lua'
  write_file(upath, 'u1\nu2\nu3\n')
  write_file(unanch1, vim.json.encode {
    version = 1,
    files = {
      [upath] = { { line = 2, end_line = 2, text = 'fallback', anchor = 'missing', uid = 42 } },
    },
  })
  mg.setup { persist = true, json_path = unanch1, project_root = DATA }
  vim.cmd('edit ' .. vim.fn.fnameescape(upath))
  assert(#mg.get_all_comments() == 1, 'H: unanchored note loaded')
  mg.setup { persist = true, json_path = unanch2, project_root = DATA }
  local healed = mg.get_all_comments()
  assert(#healed == 1 and healed[1].text == 'fallback', 'H: unanchored note stays live')
  mg.flush_store()
  decoded = assert(read_store(unanch2), 'H: unanchor heal store')
  entry = decoded.files[upath][1]
  assert(entry.anchor == 'u2', 'H: self-healed entry captures live anchor')
  assert(entry.before ~= nil and entry.after ~= nil, 'H: self-healed entry captures context')
  assert(mg._runtime_state_counts().unanchored == 0,
    'H: unanchored flag cleared after self-heal')
  close_buffers()

  -- persist=false: session notes survive bdelete/reopen via in-memory store.
  local np_path, np_buf = open_file('nopersist.lua', { 'p1', 'p2' })
  mg.setup { persist = false, json_path = DATA .. '/nopersist.json', project_root = DATA }
  add_note('session note', 1)
  assert(#mg.get_all_comments() == 1, 'H: persist=false note created')
  vim.cmd('bdelete!')
  vim.cmd('edit ' .. vim.fn.fnameescape(np_path))
  local np_comments = mg.get_all_comments()
  assert(#np_comments == 1 and np_comments[1].text == 'session note',
    'H: persist=false note survives reopen: ' .. vim.inspect(np_comments))
  assert(np_buf ~= nil)
  close_buffers()

  -- Preview: dedicated namespace, non-focusable.
  local prev_path, prev_buf = open_file('prev.lua', { 'v1', 'v2' })
  mg.setup { persist = false, json_path = DATA .. '/prev.json', project_root = DATA }
  add_note('preview note', 1)
  vim.api.nvim_set_current_buf(prev_buf)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  mg.preview_comment()
  local floats = float_windows()
  assert(#floats == 1, 'H: preview opened')
  local p_conf = vim.api.nvim_win_get_config(floats[1])
  assert(p_conf.focusable == false, 'H: preview window not focusable')
  local pb = vim.api.nvim_win_get_buf(floats[1])
  assert(#vim.api.nvim_buf_get_extmarks(pb, ns, 0, -1, {}) == 0,
    'H: preview does not use comment namespace')
  vim.cmd('doautocmd CursorMoved')
  assert(#float_windows() == 0, 'H: preview closed')
  close_buffers()

  -- Review lifecycle: header jump, bunload/reopen, last-window close, copy
  -- fallback without clipboard provider.
  local r_path, r_buf = open_file('review_life.lua', { 'r1', 'r2' })
  local r_store = DATA .. '/review_life.json'
  mg.setup { persist = true, json_path = r_store, project_root = DATA }
  add_note('review note', 1)
  mg.flush_store()
  mg.open_review()
  local rb = find_review_buf()
  assert(rb ~= nil, 'H: review buffer created')
  local rlines = vim.api.nvim_buf_get_lines(rb, 0, -1, false)
  local hdr_i
  for i, l in ipairs(rlines) do
    if l:match('^=== ') then hdr_i = i break end
  end
  assert(hdr_i ~= nil, 'H: review header present')
  local cr_map = vim.fn.maparg('<CR>', 'n', false, true)
  assert(type(cr_map) == 'table' and type(cr_map.callback) == 'function',
    'H: review CR callback exists')
  vim.api.nvim_buf_call(rb, function()
    vim.api.nvim_win_set_cursor(0, { hdr_i, 0 })
    cr_map.callback()
  end)
  assert(vim.api.nvim_get_current_buf() == r_buf and vim.fn.line '.' == 1,
    ('H: review CR jumps to note anchor (buf %s want %s, line %s, wins %s, warns %s)'):format(
      tostring(vim.api.nvim_get_current_buf()), tostring(r_buf), tostring(vim.fn.line '.'),
      vim.inspect(vim.api.nvim_tabpage_list_wins(0)), vim.inspect(WARNINGS)))

  mg.open_review()
  rb = find_review_buf()
  assert(rb ~= nil, 'H: review reopened')
  local dummy2 = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(dummy2)
  vim.cmd('bunload! ' .. rb)
  local reopen_ok, reopen_err = pcall(mg.open_review)
  assert(reopen_ok, 'H: review reopens after bunload: ' .. tostring(reopen_err))
  rb = find_review_buf()
  assert(rb ~= nil, 'H: review buffer valid after bunload/reopen')
  assert(vim.api.nvim_buf_is_loaded(rb), 'H: reopened review buffer is loaded')
  local review_buf_count = 0
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b) == 'marginalis://review' then
      review_buf_count = review_buf_count + 1
    end
  end
  assert(review_buf_count == 1,
    'H: bunload/reopen reuses the single review buffer, got ' .. review_buf_count)
  -- close_review must also find and remove a hidden unloaded review buffer.
  mg.open_review()
  rb = find_review_buf()
  local dummy2b = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(dummy2b)
  vim.cmd('bunload! ' .. rb)
  mg.close_review()
  assert(find_review_buf() == nil,
    'H: close_review removes a hidden unloaded review buffer')
  mg.open_review()
  rb = find_review_buf()
  assert(rb ~= nil and vim.api.nvim_buf_is_loaded(rb),
    'H: review reopens after close of unloaded buffer')
  -- Even if the cached id was cleared by a BufUnload callback while the
  -- buffer is still loaded/hidden, open_review must find and reuse it
  -- instead of trying to create another buffer with the same name (E95).
  vim.api.nvim_exec_autocmds('BufUnload', { buffer = rb })
  local reuse_ok, reuse_err = pcall(mg.open_review)
  assert(reuse_ok, 'H: open_review reuses loaded review buffer: ' .. tostring(reuse_err))
  assert(find_review_buf() == rb,
    'H: loaded review buffer identity preserved after cached id cleared')

  local saved_provider = vim.fn['provider#clipboard#Executable']
  vim.g.clipboard = nil
  vim.fn['provider#clipboard#Executable'] = function() return '' end
  vim.fn.setreg('"', '')
  reset_warnings()
  mg.copy_review()
  assert(reset_warnings() == 1, 'H: copy_review warns without provider')
  assert(vim.fn.getreg('"') == table.concat(
    vim.api.nvim_buf_get_lines(rb, 0, -1, false), '\n'),
    'H: copy_review falls back to unnamed register')
  vim.fn['provider#clipboard#Executable'] = saved_provider
  vim.g.clipboard = fake_clipboard()

  -- g:clipboard = false is not a user provider; built-in detection is used.
  local clipboard = require 'marginalis.clipboard'
  vim.g.clipboard = false
  vim.fn['provider#clipboard#Executable'] = function() return 'stub-builtin' end
  assert(clipboard.provider() == 'stub-builtin', 'H: g:clipboard=false uses builtins')
  vim.fn['provider#clipboard#Executable'] = function() return '' end
  assert(clipboard.provider() == nil, 'H: g:clipboard=false respects missing builtin')
  vim.fn['provider#clipboard#Executable'] = saved_provider
  vim.g.clipboard = fake_clipboard()

  -- q in the only window closes the review buffer without E444.
  rb = find_review_buf()
  if rb then
    vim.api.nvim_set_current_buf(rb)
    vim.cmd('only!')
    local q_map = vim.fn.maparg('q', 'n', false, true)
    assert(type(q_map) == 'table' and type(q_map.callback) == 'function',
      'H: review q callback exists')
    local q_ok, q_err = pcall(q_map.callback)
    assert(q_ok, 'H: review q in last window must not error: ' .. tostring(q_err))
    assert(find_review_buf() == nil, 'H: review q closes review buffer')
  end
  close_buffers()
  assert(r_path ~= nil)

  -- clear_project drops store-only entries and their runtime sidecar state.
  local side_store = DATA .. '/sidecar_clear.json'
  local side_path, side_buf = open_file('sidecar.lua', { 's1', 's2' })
  mg.setup { persist = true, json_path = side_store, project_root = DATA }
  add_note('sidecar note', 1)
  mg.flush_store()
  mg.toggle_comments()
  local dummy3 = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(dummy3)
  vim.cmd('bunload! ' .. side_buf)
  assert(mg._runtime_state_counts().hidden == 1, 'H: hidden survives unload')
  mg.clear_project_comments()
  local side_counts = mg._runtime_state_counts()
  assert(side_counts.hidden == 0 and side_counts.buffer_uids == 0,
    'H: clear_project drops store-only sidecar state: ' .. vim.inspect(side_counts))
  mg.flush_store()
  decoded = assert(read_store(side_store), 'H: sidecar clear store')
  assert(decoded.files[side_path] == nil, 'H: store-only project path removed')
  close_buffers()

  -- Config validation and relative project_root normalization.
  reset_warnings()
  mg.setup {
    persist = true, json_path = DATA .. '/cfg_val.json', project_root = DATA,
    context_lines = '2', sign_text = 'TOO WIDE',
  }
  assert(reset_warnings() >= 2, 'H: invalid config warns')
  local active = mg._config()
  assert(active.context_lines == 0 and active.sign_text == '⚑',
    'H: invalid config falls back to safe defaults')
  vim.fn.mkdir(DATA .. '/relproj', 'p')
  write_file(DATA .. '/relproj/rel.lua', 'rr1\nrr2\n')
  vim.fn.chdir(DATA)
  mg.setup { persist = true, json_path = DATA .. '/cfg_val.json', project_root = 'relproj' }
  assert(mg._config().project_root == vim.fs.normalize(DATA .. '/relproj'),
    'H: relative project_root is normalized to absolute')
  vim.cmd('edit ' .. vim.fn.fnameescape(DATA .. '/relproj/rel.lua'))
  add_note('relative root note', 1)
  local rel_comments = mg.get_all_comments()
  assert(#rel_comments == 1 and rel_comments[1].relpath == 'rel.lua',
    'H: relative project_root scopes note with stable relpath')
  vim.fn.chdir(DATA)
  close_buffers()

  -- Live/store uid collision when the store's file is ALSO open: the live
  -- buffer's payload must be remapped before restore overwrites the global
  -- uid sidecar with the stored note.
  local coll_store_a = DATA .. '/coll_a.json'
  local coll_store_b = DATA .. '/coll_b.json'
  local coll_a_path, coll_a_buf = open_file('coll_live.lua', { 'a1', 'a2' })
  mg.setup { persist = true, json_path = coll_store_a, project_root = DATA }
  add_note('live colliding note', 1)
  mg.flush_store()
  local live_coll_uid = mg.get_all_comments()[1].uid
  local coll_b_path, coll_b_buf = open_file('coll_store.lua', { 'b1', 'b2' })
  write_file(coll_store_b, vim.json.encode {
    version = 1,
    files = {
      [coll_b_path] = {
        { line = 2, end_line = 2, text = 'store colliding note', anchor = 'b2',
          uid = live_coll_uid },
      },
    },
  })
  mg.setup { persist = true, json_path = coll_store_b, project_root = DATA }
  local coll_comments = mg.get_all_comments()
  assert(#coll_comments == 2, 'H: both colliding notes collected: ' .. vim.inspect(coll_comments))
  local coll_by_text = {}
  for _, c in ipairs(coll_comments) do coll_by_text[c.text] = c end
  assert(coll_by_text['live colliding note']
      and coll_by_text['live colliding note'].line == 1
      and coll_by_text['live colliding note'].abspath == coll_a_path,
    'H: live note keeps its own payload after store load: ' .. vim.inspect(coll_by_text))
  assert(coll_by_text['store colliding note']
      and coll_by_text['store colliding note'].line == 2
      and coll_by_text['store colliding note'].uid == live_coll_uid
      and coll_by_text['store colliding note'].abspath == coll_b_path,
    'H: stored note in loaded buffer keeps its payload/uid')
  assert(coll_by_text['live colliding note'].uid ~= live_coll_uid,
    'H: live note uid remapped away from live/store collision')
  assert(#live_marks(coll_a_buf) == 1 and #live_marks(coll_b_buf) == 1,
    'H: both colliding buffers render exactly one note')
  close_buffers()

  -- Async ui.input callback revalidates buffer/line before adding.
  local async_path, async_buf = open_file('async_input.lua', { 'q1', 'q2', 'q3' })
  mg.setup { persist = false, json_path = DATA .. '/async_input.json', project_root = DATA }
  vim.api.nvim_set_current_buf(async_buf)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local captured_cb
  vim.ui.input = function(_, cb) captured_cb = cb end
  mg.add_comment()
  assert(captured_cb ~= nil, 'H: add_comment captured async callback')
  vim.cmd('bdelete! ' .. async_buf)
  local late_ok, late_err = pcall(captured_cb, 'late after delete')
  assert(late_ok, 'H: callback after buffer delete must not error: ' .. tostring(late_err))
  assert(#mg.get_all_comments() == 0, 'H: callback after buffer delete adds nothing')

  local async2_path, async2_buf = open_file('async_input2.lua', { 'r1', 'r2', 'r3' })
  vim.api.nvim_set_current_buf(async2_buf)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  captured_cb = nil
  vim.ui.input = function(_, cb) captured_cb = cb end
  mg.add_comment()
  assert(captured_cb ~= nil, 'H: add_comment captured second async callback')
  vim.api.nvim_buf_set_lines(async2_buf, 1, -1, false, {})
  reset_warnings()
  local late2_ok, late2_err = pcall(captured_cb, 'late after shrink')
  assert(late2_ok, 'H: callback after buffer shrink must not error: ' .. tostring(late2_err))
  assert(reset_warnings() == 1, 'H: callback after buffer shrink warns')
  assert(#live_marks(async2_buf) == 0 and #mg.get_all_comments() == 0,
    'H: callback after buffer shrink adds nothing')
  close_buffers()

  -- Store IO safety: unreadable store blocks writes; empty/corrupt store is
  -- not copied to .unreadable; corrupt current store never clobbers a valid
  -- .bak; per-process tmp file does not collide with a foreign .tmp path.
  local ro_store = DATA .. '/readonly_store.json'
  local ro_payload = '{"version":1,"files":{}}'
  write_file(ro_store, ro_payload)
  assert(vim.uv.fs_chmod(ro_store, 0), 'H: chmod unreadable store')
  reset_warnings()
  mg.setup { persist = true, json_path = ro_store, project_root = DATA }
  local ro_warns = WARNINGS
  assert(#ro_warns >= 1 and table.concat(ro_warns, ' '):find('cannot read store', 1, true),
    'H: unreadable store warns: ' .. vim.inspect(ro_warns))
  reset_errors()
  mg.flush_store()
  assert(reset_errors() == 1, 'H: unreadable store refuses later writes')
  assert(not vim.uv.fs_stat(ro_store .. '.unreadable'),
    'H: io read failure does not create .unreadable')
  vim.uv.fs_chmod(ro_store, 420)
  assert(read_raw(ro_store) == ro_payload, 'H: unreadable store bytes untouched')

  local empty_store = DATA .. '/empty_corrupt.json'
  write_file(empty_store, '')
  mg.setup { persist = true, json_path = empty_store, project_root = DATA }
  assert(not vim.uv.fs_stat(empty_store .. '.unreadable'),
    'H: empty corrupt store is not preserved as .unreadable')

  close_buffers()
  local bak_store = DATA .. '/bak_valid.json'
  for _, suffix in ipairs({ '', '.bak', '.unreadable' }) do
    pcall(os.remove, bak_store .. suffix)
  end
  write_file(bak_store, vim.json.encode { version = 1, files = {} })
  local bak_path, bak_buf = open_file('bak_src.lua', { 'bk1', 'bk2' })
  mg.setup { persist = true, json_path = bak_store, project_root = DATA }
  add_note('backup note', 1)
  mg.flush_store()
  local good_bak = assert(read_raw(bak_store .. '.bak'), 'H: first valid backup written')
  write_file(bak_store, '{"version":1,"files":')
  mg.flush_store()
  assert(read_raw(bak_store .. '.bak') == good_bak,
    'H: corrupt current store does not overwrite valid .bak')
  local bak_after = assert(read_store(bak_store), 'H: store rewritten after corrupt current')
  assert(bak_after.files[bak_path] and #bak_after.files[bak_path] == 1,
    'H: rewritten store keeps live note')
  close_buffers()

  local tmp_store = DATA .. '/tmp_collision.json'
  for _, suffix in ipairs({ '', '.bak', '.unreadable' }) do
    pcall(os.remove, tmp_store .. suffix)
  end
  write_file(tmp_store .. '.tmp', 'FOREIGN TMP SENTINEL')
  mg.setup { persist = true, json_path = tmp_store, project_root = DATA }
  mg.flush_store()
  assert(read_raw(tmp_store) ~= nil and read_store(tmp_store).version == 1,
    'H: store written despite foreign .tmp file')
  assert(read_raw(tmp_store .. '.tmp') == 'FOREIGN TMP SENTINEL',
    'H: foreign .tmp file is not used or removed')
  assert(not vim.uv.fs_stat(tmp_store .. '.tmp.' .. vim.fn.getpid()),
    'H: per-process tmp file is cleaned up by rename')
  pcall(os.remove, tmp_store .. '.tmp')

  -- Review <CR> in the LAST window: closing the buffer must not error and
  -- must still jump to the target file.
  close_buffers()
  local lw_path, lw_buf = open_file('lastwin_review.lua', { 'lw1', 'lw2' })
  local lw_store = DATA .. '/lastwin_review.json'
  mg.setup { persist = true, json_path = lw_store, project_root = DATA }
  add_note('lastwin note', 1)
  mg.flush_store()
  mg.open_review()
  local lw_rb = find_review_buf()
  assert(lw_rb ~= nil, 'H: lastwin review buffer opened')
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) ~= lw_rb then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  assert(#vim.api.nvim_tabpage_list_wins(0) == 1
      and vim.api.nvim_get_current_buf() == lw_rb,
    'H: review buffer is the only window')
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local lw_cr = vim.fn.maparg('<CR>', 'n', false, true)
  assert(type(lw_cr) == 'table' and type(lw_cr.callback) == 'function',
    'H: lastwin CR callback exists')
  local lw_ok, lw_err = pcall(lw_cr.callback)
  assert(lw_ok, 'H: CR in last-window review must not error: ' .. tostring(lw_err))
  assert(vim.fs.normalize(vim.api.nvim_buf_get_name(0)) == vim.fs.normalize(lw_path)
      and vim.fn.line '.' == 1,
    'H: last-window CR jumps to target, got buf=' .. vim.api.nvim_buf_get_name(0)
      .. ' line=' .. vim.fn.line '.')
  close_buffers()

  -- Config validation: json_path=false is ignored (uses default path without
  -- touching disk when persist=false); negative context and control chars.
  reset_warnings()
  mg.setup {
    persist = false, json_path = false, project_root = DATA,
    context_lines = -1, sign_text = 'a\nb',
  }
  assert(reset_warnings() >= 2, 'H: more invalid config warns')
  local cfg2 = mg._config()
  assert(cfg2.context_lines == 0 and cfg2.sign_text == '⚑'
      and cfg2.json_path:find('marginalis.json', 1, true) ~= nil,
    'H: invalid json_path falls back to default path; context/sign validated')
  reset_warnings()
  mg.setup { persist = false, json_path = DATA .. '/broad.json', project_root = '/' }
  assert(#WARNINGS >= 1 and WARNINGS[1]:find('very broad', 1, true),
    'H: broad project_root warns: ' .. vim.inspect(WARNINGS))
  close_buffers()
end

print('INVARIANT TESTS PASSED')
vim.cmd('qa!')
