-- Anchor matching for persisted comments: context capture and whole-buffer search.
local M = {}

-- Stored anchor lines around each note: N trimmed lines before/after. On
-- restore the anchor line is searched in the WHOLE buffer; context makes
-- duplicate anchors (``end``, ``}``, blank lines) unambiguous and the
-- nearest match to the stored line breaks ties.
M.CONTEXT = 3

-- Trimmed lines around `line` (not including it), stored with every note so
-- restore can tell duplicate anchors apart and verify a shifted match.
---@param bufnr integer
---@param line integer
---@return string[] before
---@return string[] after
function M.context(bufnr, line)
  local total = vim.api.nvim_buf_line_count(bufnr)
  local from = math.max(1, line - M.CONTEXT)
  local to = math.min(total, line + M.CONTEXT)
  local raw = vim.api.nvim_buf_get_lines(bufnr, from - 1, to, false)
  local before, after = {}, {}
  for i, l in ipairs(raw) do
    local row = from + i - 1
    if row < line then before[#before + 1] = vim.trim(l)
    elseif row > line then after[#after + 1] = vim.trim(l) end
  end
  return before, after
end

-- Look for the anchor line in the WHOLE buffer. Exact (trimmed) anchor text
-- is required (an empty string is a real anchor for a blank line; `nil`
-- means the entry has no anchor); candidates are ranked by how many stored
-- context lines match, and a tie picks the closest one to the stored line
-- number. Returns line, matched — the caller must not refresh the stored
-- anchor unless `matched`, or a fallback move would bake in the wrong anchor.
---@param trimmed string[]
---@param wanted integer
---@param anchor string?
---@param before string[]
---@param after string[]
---@return integer line
---@return boolean matched
function M.find_line(trimmed, wanted, anchor, before, after)
  if anchor == nil then return wanted, false end
  local needle = vim.trim(anchor)
  local best_line, best_score, best_dist
  for i = 1, #trimmed do
    if trimmed[i] == needle then
      local score = 0
      for j = 1, #before do
        local idx = i - (#before - j + 1)
        if idx >= 1 and trimmed[idx] == before[j] then score = score + 1 end
      end
      for j = 1, #after do
        local idx = i + j
        if idx <= #trimmed and trimmed[idx] == after[j] then score = score + 1 end
      end
      local dist = math.abs(i - wanted)
      if best_line == nil or score > best_score
        or (score == best_score and dist < best_dist) then
        best_line, best_score, best_dist = i, score, dist
      end
    end
  end
  if best_line then return best_line, true end
  return wanted, false
end

return M
