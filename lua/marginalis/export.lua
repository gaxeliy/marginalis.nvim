-- Export formatting: path:line[-end] text with optional code/context lines.
local fmt = require 'marginalis.format'

local M = {}

-- Commented range lines + context_lines of surrounding context.
---@param c MarginalisComment
---@param context_lines integer
---@param cache? table<string, string[]>
---@return MarginalisCodeContext?
function M.code_context(c, context_lines, cache)
  local key = c.bufnr and ('b:' .. c.bufnr) or ('f:' .. c.abspath)
  local lines = cache and cache[key]
  if not lines then
    if c.bufnr and vim.api.nvim_buf_is_valid(c.bufnr) and vim.api.nvim_buf_is_loaded(c.bufnr) then
      lines = vim.api.nvim_buf_get_lines(c.bufnr, 0, -1, false)
    else
      local ok, read = pcall(vim.fn.readfile, c.abspath)
      if not ok then return nil end
      lines = read
    end
    if cache then cache[key] = lines end
  end
  local n = context_lines
  local total = #lines
  local line = math.max(1, math.min(c.line, total))
  local end_line = math.max(line, math.min(c.end_line, total))
  local before = {}
  for i = math.max(1, line - n), line - 1 do
    before[#before + 1] = lines[i]
  end
  local code = {}
  for i = line, end_line do
    code[#code + 1] = lines[i]
  end
  local after = {}
  for i = end_line + 1, math.min(total, end_line + n) do
    after[#after + 1] = lines[i]
  end
  return { before = before, code = code, after = after }
end

--- Format comments as export text. `opts` carries include_code and
--- context_lines (the active config table).
---@param comments MarginalisComment[]
---@param opts MarginalisExportOptions|MarginalisConfig
---@return string
function M.format(comments, opts)
  local context_lines = opts.context_lines or 0
  local want_code = opts.include_code or context_lines > 0
  local out = {}
  ---@type table<string, string[]>
  local cache = {}
  for _, c in ipairs(comments) do
    out[#out + 1] = ('%s:%s %s'):format(c.relpath,
      fmt.range_label(c.line, c.end_line), fmt.single_line(c.text))
    if want_code then
      local ctx = M.code_context(c, context_lines, cache)
      if ctx then
        for _, l in ipairs(ctx.before) do out[#out + 1] = '  ~ ' .. l end
        for _, l in ipairs(ctx.code) do out[#out + 1] = '  > ' .. l end
        for _, l in ipairs(ctx.after) do out[#out + 1] = '  ~ ' .. l end
      end
    end
  end
  return table.concat(out, '\n')
end

return M
