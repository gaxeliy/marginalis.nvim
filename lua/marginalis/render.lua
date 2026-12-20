-- Highlights and extmark rendering (comment banners, signs, range markers).
local fmt = require 'marginalis.format'
local state = require 'marginalis.state'

local M = {}

-- ---------------------------------------------------------------------------
-- Highlights
-- ---------------------------------------------------------------------------

---@return nil
function M.define_highlights()
  -- Bright banner: vivid background + contrasting dark text.
  vim.api.nvim_set_hl(0, 'MarginalisBanner', {
    default = true, bg = '#ffcc66', fg = '#111111', bold = true,
  })
  -- Sidebar sign: bright glyph, no background (blends into signcolumn).
  vim.api.nvim_set_hl(0, 'MarginalisSign', {
    default = true, fg = '#ffcc66', bold = true,
  })
  -- Range tint for multi-line notes: a muted warm plaque under the code.
  vim.api.nvim_set_hl(0, 'MarginalisRange', {
    default = true, bg = '#3a352b',
  })
end

-- ---------------------------------------------------------------------------
-- Extmark rendering
-- ---------------------------------------------------------------------------

---@param text string
---@param line integer
---@param end_line integer
---@return string[][][]
local function build_virt_lines(text, line, end_line)
  local parts = vim.split(text, '\n', { plain = true })
  while #parts > 1 and parts[#parts] == '' do
    table.remove(parts)
  end
  local header = (' [L%s] '):format(fmt.range_label(line, end_line))
  local vlines = {}
  for i, content in ipairs(parts) do
    vlines[i] = {
      { state.cfg.sign_text .. ' ', 'MarginalisSign' },
      { i == 1 and header .. content or content, 'MarginalisBanner' },
    }
  end
  return vlines
end

-- uid doubles as the extmark id, so extmark <-> payload <-> store lookups
-- are all the same integer. `visible = false` keeps the extmark (and its
-- live position tracking) but blanks the virt_lines and the sign.
--
-- Range markers visualize the span of a multi-line note (end_line > line).
-- The tint is a low-priority 'combine' highlight over the whole range; the
-- continuators are '│' signs on every non-anchor row. Both are optional via
-- cfg.range_marker and both are deliberately LOW priority: the signcolumn
-- shows ONE sign per line (highest priority wins), so our markers must
-- always yield to gitsigns/LSP rather than hide them.
local RANGE_PRIORITY = 1

---@param bufnr integer
---@param uid integer
---@return nil
local function clear_range_marks(bufnr, uid)
  local buf_marks = state.range_marks[bufnr]
  local marks = buf_marks and buf_marks[uid]
  if not marks then return end
  for _, id in pairs(marks) do
    pcall(vim.api.nvim_buf_del_extmark, bufnr, state.range_ns, id)
  end
  buf_marks[uid] = nil
  if not next(buf_marks) then state.range_marks[bufnr] = nil end
end

-- The range note TEXT hangs below the range END (row end_line-1): the
-- review-thread convention — the tinted block stays contiguous and the note
-- reads after it. Single-line notes keep their text on the comment extmark;
-- range notes carry it here (range_ns), so clear/hide/toggle manage it
-- together with the other range markers.
---@param bufnr integer
---@param uid integer
---@param line integer
---@param end_line integer
---@param visible boolean
---@param text string
---@return nil
local function setup_range_marks(bufnr, uid, line, end_line, visible, text)
  clear_range_marks(bufnr, uid)
  if not visible or end_line <= line then return end
  local mode = state.cfg.range_marker or 'tint'
  ---@type table<string|integer, integer>
  local marks = {
    text = vim.api.nvim_buf_set_extmark(bufnr, state.range_ns, end_line - 1, 0, {
      virt_lines = build_virt_lines(text, line, end_line),
      virt_lines_above = false,
    }),
  }
  if mode == 'tint' or mode == 'both' then
    marks[line - 1] = vim.api.nvim_buf_set_extmark(bufnr, state.range_ns, line - 1, 0, {
      -- API end_row is inclusive; end_col defaults to 0, so the range ends at
      -- the start of row `end_line` and covers full rows line-1..end_line-1.
      -- end_row = end_line - 1 would therefore drop the last range line.
      end_row = end_line,
      hl_eol = true,
      hl_group = 'MarginalisRange',
      hl_mode = 'combine',
      priority = RANGE_PRIORITY,
    })
  end
  if mode == 'signs' or mode == 'both' then
    for row = line, end_line - 1 do
      marks[row] = vim.api.nvim_buf_set_extmark(bufnr, state.range_ns, row, 0, {
        sign_text = '│',
        sign_hl_group = 'MarginalisSign',
        priority = RANGE_PRIORITY,
      })
    end
  end
  state.range_marks[bufnr] = state.range_marks[bufnr] or {}
  state.range_marks[bufnr][uid] = marks
end

---@param bufnr integer
---@param uid integer
---@param line integer
---@param end_line integer
---@param text string
---@param visible boolean
---@return integer
function M.render_extmark(bufnr, uid, line, end_line, text, visible)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  line = math.max(1, math.min(line, line_count))
  end_line = math.max(line, math.min(end_line, line_count))
  local buids = state.buffer_uids[bufnr]
  if not buids then
    buids = {}
    state.buffer_uids[bufnr] = buids
  end
  buids[uid] = true
  state.comment_data[uid] = { text = text, line = line, end_line = end_line }
  -- Range notes render their text in range_ns below the range END
  -- (setup_range_marks); only single-line notes keep it here, below the line.
  local virt = visible and end_line == line and build_virt_lines(text, line, end_line) or {}
  local id = vim.api.nvim_buf_set_extmark(bufnr, state.ns, line - 1, 0, {
    id = uid,
    virt_lines = virt,
    -- BELOW the line (the review-tool convention): a note on line 1 would
    -- land outside the renderable window area when placed above it.
    virt_lines_above = false,
    sign_text = visible and state.cfg.sign_text or '',
    sign_hl_group = visible and 'MarginalisSign' or nil,
  })
  setup_range_marks(bufnr, uid, line, end_line, visible, text)
  return id
end

---@param bufnr integer
---@param uid integer
---@return nil
function M.delete_comment(bufnr, uid)
  pcall(vim.api.nvim_buf_del_extmark, bufnr, state.ns, uid)
  clear_range_marks(bufnr, uid)
  local buids = state.buffer_uids[bufnr]
  if buids then
    buids[uid] = nil
    if not next(buids) then state.buffer_uids[bufnr] = nil end
  end
  state.comment_data[uid] = nil
  state.hidden[uid] = nil
  state.unanchored[uid] = nil
end

return M
