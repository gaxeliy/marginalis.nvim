-- Floating preview of the note addressed by the cursor.
local comments = require 'marginalis.comments'
local fmt = require 'marginalis.format'
local paths = require 'marginalis.path'
local state = require 'marginalis.state'

local M = {}

local preview_ns = vim.api.nvim_create_namespace 'marginalis_preview'

---@type integer?
local preview_win = nil
---@type integer?
local preview_buf = nil

---@return nil
function M.close_preview()
  if preview_win and vim.api.nvim_win_is_valid(preview_win) then
    vim.api.nvim_win_close(preview_win, true)
  end
  preview_win = nil
  if preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
    vim.api.nvim_buf_delete(preview_buf, { force = true })
  end
  preview_buf = nil
end

--- Show the note addressed by the cursor (anchor line or any line of its
--- range) in a floating window above the cursor. Closes on cursor move /
--- leaving the buffer / insert.
---@return nil
function M.preview_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  if not paths.is_normal_buffer(bufnr) then
    vim.notify('marginalis: not a normal file buffer', vim.log.levels.WARN)
    return
  end
  local line = vim.fn.line '.'
  local found = comments.find_comment_for_cursor(bufnr, line)
  if not found then
    vim.notify('marginalis: no comment on line ' .. line, vim.log.levels.WARN)
    return
  end
  local payload, anchor_line = found.payload, found.anchor_line
  M.close_preview()

  local path = paths.buffer_path(bufnr)
  local delta = anchor_line - payload.line
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local end_line = math.min(math.max(anchor_line, payload.end_line + delta),
    math.max(anchor_line, line_count))
  local range = fmt.range_label(anchor_line, end_line)
  local root = vim.fs.normalize(state.cfg.project_root or vim.fn.getcwd())
  local header = ('%s:%s'):format(paths.to_relpath(path, root), range)

  local content = { header, '' }
  for _, text_line in ipairs(vim.split(payload.text, '\n', { plain = true })) do
    content[#content + 1] = text_line
  end
  content = vim.list_slice(content, 1, math.min(#content, 20))

  local width = 0
  for _, l in ipairs(content) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width = math.max(20, math.min(width + 2, 100))

  local pb = vim.api.nvim_create_buf(false, true)
  vim.bo[pb].bufhidden = 'wipe'
  vim.api.nvim_buf_set_lines(pb, 0, -1, false, content)
  vim.bo[pb].modified = false
  -- Banner highlight on the header line (dedicated namespace; never the
  -- comment namespace, so a scratch preview extmark cannot mimic a note id).
  vim.api.nvim_buf_set_extmark(pb, preview_ns, 0, 0, {
    end_row = 0, end_col = #header,
    hl_group = 'MarginalisBanner',
  })

  local win = vim.api.nvim_open_win(pb, false, {
    relative = 'cursor',
    anchor = 'SW',
    row = -1,
    col = 0,
    width = width,
    height = math.max(1, math.min(#content, 20)),
    border = (type(state.cfg.preview) == 'table' and state.cfg.preview.border) or 'rounded',
    style = 'minimal',
    focusable = false,
  })
  vim.wo[win].wrap = true
  preview_win = win
  preview_buf = pb

  local group = vim.api.nvim_create_augroup('MarginalisPreview', { clear = true })
  ---@return boolean
  local function dismiss()
    M.close_preview()
    return true -- delete the autocmds
  end
  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'BufLeave', 'InsertEnter' }, {
    group = group,
    buffer = bufnr,
    once = true,
    callback = dismiss,
  })
end

return M
