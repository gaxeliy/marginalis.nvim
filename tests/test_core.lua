-- Core suite loader: executes the phase files as one Lua chunk so they share
-- top-level locals and fixtures exactly like a monolithic suite. A manifest
-- pins the phase list, and runtime errors are mapped back to the phase file
-- and its local line number.
local EXPECTED = {
  '01_setup_basics.lua',
  '02_store_schema.lua',
  '03_crud_preview.lua',
  '04_restore_collection.lua',
  '05_config_ui.lua',
  '06_clipboard_review.lua',
  '07_range_markers.lua',
  '08_project_health.lua',
  '09_anchor_context.lua',
  '10_send_herdr.lua',
  '11_range_cursor.lua',
  '12_store_migration.lua',
}
local part_files = vim.fn.glob('tests/core/*.lua', false, true)
table.sort(part_files)
assert(#part_files == #EXPECTED,
  ('core suite manifest mismatch: expected %d phase files, found %d')
    :format(#EXPECTED, #part_files))
for i, expected in ipairs(EXPECTED) do
  assert(vim.fn.fnamemodify(part_files[i], ':t') == expected,
    ('core suite manifest mismatch at %d: expected %s, found %s')
      :format(i, expected, part_files[i]))
end

local chunks = {}
---@type table<integer, { first: integer, last: integer, file: string }>
local ranges = {}
local line_no = 1
for _, file in ipairs(part_files) do
  local lines = vim.fn.readfile(file)
  ranges[#ranges + 1] = { first = line_no, last = line_no + #lines - 1, file = file }
  chunks[#chunks + 1] = table.concat(lines, '\n')
  line_no = line_no + #lines
end
local source = table.concat(chunks, '\n')
local loader = loadstring or load
local chunk, err = loader(source, 'tests/core')
if not chunk then
  error('failed to load core suite parts: ' .. tostring(err), 0)
end

---@param message string
---@return string
local function map_location(message)
  local line_str = message:match('tests/core:(%d+):')
    or message:match('%[string "tests/core"%]:(%d+):')
  local n = line_str and tonumber(line_str)
  if not n then return message end
  for _, r in ipairs(ranges) do
    if n >= r.first and n <= r.last then
      local local_line = n - r.first + 1
      return (message:gsub(':' .. line_str .. ':', (':%s:%d:'):format(r.file, local_line), 1))
    end
  end
  return message
end

local ok, run_err = xpcall(chunk, function(e) return map_location(tostring(e)) end)
if not ok then error(run_err, 0) end
print('CORE TESTS PASSED')
vim.cmd('qa!')
