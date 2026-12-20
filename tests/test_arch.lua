-- Headless architectural checks over the real plugin sources.
-- Verifies module boundaries, public API, full LuaCATS annotations and the
-- absence of type-check escape hatches (any/unknown/cast/|nil).
local plugin_dir = vim.fn.getcwd()
vim.opt.runtimepath:prepend(plugin_dir)

local function fail(fmt, ...)
  error(('ARCH FAIL: ' .. fmt):format(...), 0)
end

local files = vim.fn.glob('lua/marginalis/*.lua', false, true)
table.sort(files)
assert(#files > 0, 'ARCH FAIL: no plugin sources found')

---@type table<string, string[]>
local lines_by_mod = {}
---@type table<string, string>
local source_by_mod = {}
---@type table<string, string>
local path_by_mod = {}
for _, file in ipairs(files) do
  local name = vim.fn.fnamemodify(file, ':t:r')
  local lines = vim.fn.readfile(file)
  lines_by_mod[name] = lines
  source_by_mod[name] = table.concat(lines, '\n')
  path_by_mod[name] = file
end

-- 1. Every module compiles and loads headlessly; types.lua is annotations-only.
for name, file in pairs(path_by_mod) do
  local chunk, err = loadfile(file)
  assert(chunk ~= nil, ('ARCH FAIL: %s does not compile: %s'):format(name, tostring(err)))
  local ok, mod = pcall(require, 'marginalis.' .. name)
  assert(ok and mod ~= nil, ('ARCH FAIL: %s does not load: %s'):format(name, tostring(mod)))
end
for _, line in ipairs(lines_by_mod.types or {}) do
  if line:match '%S' and not line:match '^%s*%-%-' then
    fail('types.lua must contain comments only, got: %s', line)
  end
end

-- 2. Public API surface stays intact.
local mg = require 'marginalis'
local PUBLIC_API = {
  'add_comment', 'edit_comment', 'clear_current_comment', 'clear_project_comments',
  'toggle_comments', 'preview_comment', 'next_comment', 'prev_comment',
  'pick_comments', 'export_to_clipboard', 'open_review', 'copy_review',
  'close_review', 'send_current_comment', 'send_all_comments', 'delete_comment',
  'get_all_comments', 'flush_store', 'setup',
}
for _, fn in ipairs(PUBLIC_API) do
  assert(type(mg[fn]) == 'function', ('ARCH FAIL: public API missing %s'):format(fn))
end
assert(type(mg._config) == 'function', 'ARCH FAIL: internal _config hook missing')
for key, value in pairs(mg) do
  assert(type(value) == 'function', ('ARCH FAIL: non-function export %s'):format(key))
end

-- 3. Module dependency graph: explicit allowlist, existing targets, acyclic.
local ALLOWED_DEPS = {
  anchor = {},
  clipboard = {},
  comments = {
    anchor = true, export = true, format = true, herdr = true,
    path = true, render = true, state = true,
  },
  config = {},
  export = { format = true },
  format = {},
  health = { clipboard = true },
  herdr = {},
  init = {
    clipboard = true, comments = true, config = true, export = true,
    path = true, picker = true, preview = true, render = true,
    review = true, state = true,
  },
  path = {},
  picker = { comments = true, format = true, state = true },
  preview = { comments = true, format = true, path = true, state = true },
  render = { format = true, state = true },
  review = { clipboard = true, comments = true, format = true },
  state = { config = true, store = true },
  store = { format = true, anchor = true },
  types = {},
}
---@type table<string, table<string, boolean>>
local deps = {}
for name, src in pairs(source_by_mod) do
  assert(ALLOWED_DEPS[name] ~= nil, ('ARCH FAIL: module %s not in plugin map'):format(name))
  local found = {}
  for line in src:gmatch '[^\n]+' do
    if not line:match '^%s*%-%-' and line:find('require', 1, true) then
      for dep in line:gmatch "require[^'\"]*['\"]marginalis%.([%w_]+)['\"]" do
        found[dep] = true
        assert(ALLOWED_DEPS[name][dep], ('ARCH FAIL: forbidden dependency %s -> %s'):format(name, dep))
        assert(path_by_mod[dep] ~= nil, ('ARCH FAIL: missing module %s required by %s'):format(dep, name))
      end
      for _ in line:gmatch "require[^'\"]*['\"]marginalis['\"]" do
        assert(name == 'health', ('ARCH FAIL: %s requires root marginalis'):format(name))
      end
    end
  end
  deps[name] = found
end
do
  local state = {}
  local function visit(name)
    if state[name] == 1 then fail('dependency cycle at %s', name) end
    if state[name] == 2 then return end
    state[name] = 1
    for dep in pairs(deps[name] or {}) do visit(dep) end
    state[name] = 2
  end
  for name in pairs(ALLOWED_DEPS) do visit(name) end
end

-- Top-level requires must be internal marginalis modules only.
for name, lines in pairs(lines_by_mod) do
  for _, line in ipairs(lines) do
    if line:match "^local%s+[%w_]+%s*=%s*require%s*['\"]" then
      assert(line:find("require%s*['\"]marginalis[%.'\"]") ~= nil,
        ('ARCH FAIL: top-level external require in %s: %s'):format(name, line))
    end
  end
end

-- 4. Ownership boundaries: persistence/clipboard/herdr/formatting stay in their modules.
local OWNED = {
  store = { 'vim.fn.writefile', 'os.rename', 'vim.json.encode', 'io.open' },
  clipboard = { 'vim.fn.setreg', 'provider#clipboard#Executable' },
  herdr = { 'vim.system' },
}
for owner, needles in pairs(OWNED) do
  for _, needle in ipairs(needles) do
    for name, src in pairs(source_by_mod) do
      if name ~= owner then
        assert(not src:find(needle, 1, true),
          ('ARCH FAIL: %s contains %s-owned %s'):format(name, owner, needle))
      end
    end
  end
end
for name, src in pairs(source_by_mod) do
  if name ~= 'format' then
    assert(not src:find("gsub('[\r\n]+'", 1, true),
      ('ARCH FAIL: %s duplicates single-line formatting'):format(name))
    assert(not src:find('function M.range_label', 1, true),
      ('ARCH FAIL: %s defines a duplicate range_label'):format(name))
  end
end
-- Store state mutations (files/index/next_uid) belong to store.lua; init.lua
-- may only read files for collection/restore.
for _, line in ipairs(lines_by_mod.init or {}) do
  assert(not line:match 'store%.files%[[^%]]+%]%s*=', 'ARCH FAIL: init mutates store.files directly')
  assert(not line:match 'store%.index', 'ARCH FAIL: init touches store.index directly')
  assert(not line:match 'store%.next_uid', 'ARCH FAIL: init touches store.next_uid directly')
end

-- 5. Every named function has a complete LuaCATS block, and no type escape
-- hatches (any / unknown / |nil / @cast / @diagnostic) exist in annotations.
for name, lines in pairs(lines_by_mod) do
  for idx, line in ipairs(lines) do
    if line:match '^%s*%-%-%-@' then
      assert(not line:find('%f[%w]any%f[%W]'), ('ARCH FAIL: "any" annotation in %s:%d: %s'):format(name, idx, line))
      assert(not line:find('%f[%w]unknown%f[%W]'), ('ARCH FAIL: "unknown" annotation in %s:%d: %s'):format(name, idx, line))
      assert(not line:find('|nil', 1, true), ('ARCH FAIL: "|nil" annotation in %s:%d: %s'):format(name, idx, line))
      assert(not line:find('%-%-%-@cast'), ('ARCH FAIL: @cast escape hatch in %s:%d'):format(name, idx))
      assert(not line:find('%-%-%-@diagnostic'), ('ARCH FAIL: @diagnostic escape hatch in %s:%d'):format(name, idx))
    end
  end

  for idx, line in ipairs(lines) do
    local params_str = line:match '^%s*local%s+function%s+[A-Za-z_][%w_]*%s*%(([^)]*)%)'
      or line:match '^%s*function%s+[A-Za-z_][%w_.]*%s*%(([^)]*)%)'
      or line:match '^%s*M%.[A-Za-z_][%w_.]*%s*=%s*function%s*%(([^)]*)%)'
    if params_str then
      -- Collect the contiguous comment block directly above the function.
      local block = {}
      local j = idx - 1
      while j >= 1 and lines[j]:match '^%s*%-%-' do
        table.insert(block, 1, lines[j])
        j = j - 1
      end
      local annotated_params = {}
      local return_annotations = 0
      for _, comment in ipairs(block) do
        local pname = comment:match '^%s*%-%-%-@param%s+([%w_%.]+)'
        if pname then annotated_params[pname] = true end
        if comment:match '^%s*%-%-%-@return' then return_annotations = return_annotations + 1 end
      end
      if params_str ~= '' then
        for raw_param in params_str:gmatch '[^,]+' do
          local pname = vim.trim(raw_param)
          assert(annotated_params[pname],
            ('ARCH FAIL: %s:%d missing @param %s'):format(name, idx, pname))
        end
      end
      assert(return_annotations > 0,
        ('ARCH FAIL: %s:%d missing @return annotation'):format(name, idx))
    end
  end
end
-- 6. Every declared LuaCATS class is referenced by some annotation, so dead
-- type declarations do not linger after refactors.
local declared_classes = {}
for name, lines in pairs(lines_by_mod) do
  for _, line in ipairs(lines) do
    local cls = line:match '^%s*%-%-%-@class%s+([%w_]+)'
    if cls then declared_classes[cls] = name end
  end
end
assert(next(declared_classes) ~= nil, 'ARCH FAIL: no LuaCATS classes found')
for cls, owner in pairs(declared_classes) do
  local used = false
  for _, lines in pairs(lines_by_mod) do
    for _, line in ipairs(lines) do
      if line:match '^%s*%-%-%-@' then
        local decl = line:match '^%s*%-%-%-@class%s+'
        if not decl and line:match('%f[%w_]' .. cls .. '%f[%W_]') then
          used = true
          break
        end
      end
    end
    if used then break end
  end
  assert(used, ('ARCH FAIL: dead LuaCATS class %s declared in %s'):format(cls, owner))
end
print('ARCH TESTS PASSED')
vim.cmd('qa!')
