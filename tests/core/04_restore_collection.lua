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

-- 5c.2 a partial Telescope installation (finders loads, actions fails) must
-- also fall back to quickfix instead of leaking a require error.
package.loaded['telescope.pickers'] = {
  new = function() error('picker should not be reached when a require fails') end,
}
package.loaded['telescope.finders'] = { new_table = function() return {} end }
package.loaded['telescope.actions'] = nil
package.loaded['telescope.actions.state'] = nil
package.loaded['telescope.config'] = nil
local saved_actions_preload = package.preload['telescope.actions']
package.preload['telescope.actions'] = function()
  error('telescope.actions is not installed')
end
vim.fn.setqflist({}, 'r')
reset_warnings()
mg.pick_comments()
assert(reset_warnings() == 1, 'partial telescope install must warn')
assert(vim.fn.getqflist({ title = 0 }).title == 'Marginalis: review comments',
  'partial telescope failure falls back to the titled quickfix')
vim.cmd('cclose')
package.preload['telescope.actions'] = saved_actions_preload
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

-- 5e. export with a store entry whose file no longer exists: no crash,
-- even with include_code = true (readfile failure must be tolerated and
-- yield header-only output). Use an isolated project root so only the ghost
-- entry is in scope (other demo notes would legitimately contribute code).
local ghost_dir = DATA .. '/ghost_proj'
vim.fn.mkdir(ghost_dir, 'p')
local ghost_file = ghost_dir .. '/ghost_file_that_does_not_exist.lua'
write_file(DATA .. '/store_ghost.json',
  ('{"version":1,"files":{"%s":[{"line":1,"text":"ghost note","end_line":1,"uid":66}]}}')
    :format(ghost_file))
mg.setup { persist = true, json_path = DATA .. '/store_ghost.json',
  project_root = ghost_dir, include_code = true }
vim.fn.setreg('+', '')
mg.export_to_clipboard()
reg = vim.fn.getreg('+')
assert(reg == 'ghost_file_that_does_not_exist.lua:1 ghost note',
  'ghost export header-only, readfile failure tolerated: ' .. reg)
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

