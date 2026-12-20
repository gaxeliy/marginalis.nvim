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

-- 15b. a directory-shaped json_path is reported as an error by :checkhealth
local health_dir = DATA .. '/health_dir_store'
vim.fn.mkdir(health_dir, 'p')
mg.setup { persist = true, json_path = health_dir, project_root = DATA }
for i = #health_log, 1, -1 do health_log[i] = nil end
vim.health = {
  start = record('start'), ok = record('ok'), warn = record('warn'),
  error = record('error'), info = record('info'),
}
local ok15b, err15b = pcall(health_mod.check)
vim.health = saved_health
assert(ok15b, '15b: health.check() with directory store must not throw: ' .. tostring(err15b))
assert(health_has('error', 'store path is a directory'),
  '15b: directory-shaped json_path is a health error')
assert(health_has('error', health_dir),
  '15b: directory-shaped json_path error names the path')

