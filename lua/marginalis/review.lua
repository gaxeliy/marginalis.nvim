-- Review buffer: every note in one editable draft buffer.
-- Deliberately NO two-way sync — the review copy is a draft the user edits
-- freely (tweaking wording before pasting it into an LLM); the canonical
-- notes stay in the store and are untouched by edits made here.
local clipboard = require 'marginalis.clipboard'
local comments_mod = require 'marginalis.comments'
local fmt = require 'marginalis.format'

local M = {}

local HEADER_FMT = '=== %s:%s ==='

---@class MarginalisReviewHeaderTarget
---@field abspath string
---@field line integer

-- Keyed by the exact header line text (not by line number), so target
-- lookup stays correct after the user inserts/deletes lines in the draft.
---@type table<string, MarginalisReviewHeaderTarget>
local header_targets = {}

---@param comments MarginalisComment[]
---@return string[] lines
---@return table<string, MarginalisReviewHeaderTarget> targets
local function format_review(comments)
  ---@type string[]
  local out = {}
  ---@type table<string, MarginalisReviewHeaderTarget>
  local targets = {}
  for _, c in ipairs(comments) do
    local header = HEADER_FMT:format(c.relpath, fmt.range_label(c.line, c.end_line))
    targets[header] = { abspath = c.abspath, line = c.line }
    out[#out + 1] = header
    for _, l in ipairs(vim.split(c.text, '\n', { plain = true })) do
      out[#out + 1] = l
    end
    out[#out + 1] = ''
  end
  return out, targets
end

---@type integer?
local review_buf = nil
local review_unload_bound = false

---@return integer?
local function find_review_buffer()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b) == 'marginalis://review' then
      return b
    end
  end
  return nil
end

---@param bufnr integer
---@return nil
local function bind_review_unload(bufnr)
  if review_unload_bound then return end
  review_unload_bound = true
  vim.api.nvim_create_autocmd('BufUnload', {
    group = vim.api.nvim_create_augroup('MarginalisReview', { clear = true }),
    buffer = bufnr,
    once = true,
    callback = function()
      review_buf = nil
      review_unload_bound = false
    end,
  })
end

---@param bufnr integer
---@param lnum integer
---@return string? abspath
---@return integer? line
local function review_header_path(bufnr, lnum)
  local text = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ''
  local target = header_targets[text]
  if target then return target.abspath, target.line end
  local rel, start = text:match('^=== (.+):(%d+)%-?%d* ===$')
  if not rel then return nil, nil end
  local parsed = tonumber(start)
  if not parsed then return nil, nil end
  local line_nr = math.floor(parsed)
  if line_nr < 1 then return nil, nil end
  -- resolve a manually edited header only against an existing note, never
  -- by resolving an arbitrary path against the current working directory.
  for _, c in ipairs(comments_mod.get_all_comments()) do
    if c.relpath == rel and c.line == line_nr then return c.abspath, line_nr end
  end
  return nil, nil
end

---@return nil
local function close_review_buffer()
  local rb = review_buf
  if not (rb and vim.api.nvim_buf_is_valid(rb)) then
    rb = find_review_buffer()
  end
  if rb and vim.api.nvim_buf_is_valid(rb) then
    vim.api.nvim_buf_delete(rb, { force = true })
  end
  review_buf = nil
  review_unload_bound = false
  header_targets = {}
end

---@return nil
local function close_review_window()
  local wins = vim.api.nvim_tabpage_list_wins(0)
  if #wins > 1 then
    pcall(function() vim.cmd('close') end)
  else
    close_review_buffer()
  end
end

--- Open (or focus) the review buffer listing every note. Unsaved edits in
--- the review copy are preserved on re-open; an unmodified copy is
--- re-rendered from the canonical store.
---@return nil
function M.open_review()
  local comments = comments_mod.get_all_comments()
  if #comments == 0 then
    vim.notify('marginalis: no comments yet', vim.log.levels.WARN)
    return
  end

  local lines, targets = format_review(comments)
  local rb = review_buf
  if not (rb and vim.api.nvim_buf_is_valid(rb)) then
    rb = find_review_buffer()
  end
  if rb and vim.api.nvim_buf_is_valid(rb) then
    review_buf = rb
    vim.bo[rb].bufhidden = 'hide'
    vim.bo[rb].swapfile = false
    if vim.api.nvim_buf_is_loaded(rb) then
      local focused = false
      for _, win in ipairs(vim.fn.win_findbuf(rb)) do
        vim.api.nvim_set_current_win(win)
        focused = true
        break
      end
      if not focused then
        pcall(function() vim.cmd('sbuffer ' .. rb) end)
      end
      if vim.bo[rb].modified then
        vim.notify('marginalis: review copy has unsaved edits — kept as edited',
          vim.log.levels.WARN)
        return
      end
    else
      pcall(function() vim.cmd('sbuffer ' .. rb) end)
    end
  else
    -- a listed, plain buffer: API set_lines must set 'modified' (nofile
    -- buffers never do), so unsaved review edits can be detected on re-open
    review_buf = vim.api.nvim_create_buf(true, false)
    vim.bo[review_buf].bufhidden = 'hide'
    vim.bo[review_buf].swapfile = false
    vim.api.nvim_buf_set_name(review_buf, 'marginalis://review')
    pcall(function() vim.cmd('sbuffer ' .. review_buf) end)
  end

  if not vim.api.nvim_buf_is_loaded(review_buf) then
    pcall(vim.fn.bufload, review_buf)
  end
  vim.bo[review_buf].modifiable = true
  vim.api.nvim_buf_set_lines(review_buf, 0, -1, false, lines)
  vim.bo[review_buf].modified = false
  header_targets = targets
  bind_review_unload(review_buf)

  -- buffer-local keys: q close, gy copy the review copy, CR jump to the
  -- note header under the cursor (descs feed which-key)
  vim.keymap.set('n', 'q', close_review_window,
    { buffer = review_buf, silent = true, desc = 'marginalis: close review buffer' })
  vim.keymap.set('n', 'gy', M.copy_review, { buffer = review_buf, silent = true,
    desc = 'marginalis: copy review copy to clipboard' })
  vim.keymap.set('n', '<CR>', function()
    local abspath, line = review_header_path(review_buf, vim.fn.line '.')
    if abspath then
      close_review_window()
      comments_mod.jump_to_comment({ abspath = abspath, line = line or 1 })
    end
  end, { buffer = review_buf, silent = true,
    desc = 'marginalis: jump to note' })
end

--- Copy the whole review buffer (as edited by the user) to the "+" register.
---@return nil
function M.copy_review()
  if not (review_buf and vim.api.nvim_buf_is_valid(review_buf)) then
    vim.notify('marginalis: no review buffer open', vim.log.levels.WARN)
    return
  end
  local ls = vim.api.nvim_buf_get_lines(review_buf, 0, -1, false)
  local has_provider = clipboard.copy(table.concat(ls, '\n'), true)
  if not has_provider then
    vim.notify(
      'marginalis: clipboard provider not found; review copy is in the unnamed register '
        .. '(run :checkhealth provider)',
      vim.log.levels.WARN
    )
    return
  end
  vim.notify(('marginalis: review copy (%d lines) copied to clipboard'):format(#ls))
end

--- Close the review buffer, discarding the review copy.
---@return nil
function M.close_review()
  close_review_buffer()
end

return M
