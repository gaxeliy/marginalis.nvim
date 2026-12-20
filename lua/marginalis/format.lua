-- Small pure formatting helpers shared across render/export/picker/review.
local M = {}

--- Render a line range as "42" or "42-45".
---@param line integer
---@param end_line integer
---@return string
function M.range_label(line, end_line)
  return end_line > line and (line .. '-' .. end_line) or tostring(line)
end

--- Collapse line breaks so note text fits a single export/quickfix row.
---@param text string
---@return string
function M.single_line(text)
  return (text:gsub('[\r\n]+', ' '))
end

--- Guard against stale/foreign payloads where end_line < line.
---@param line integer
---@param end_line integer
---@return integer
function M.clamp_end_line(line, end_line)
  return math.max(line, end_line)
end

return M
