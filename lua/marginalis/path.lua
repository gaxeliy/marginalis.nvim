-- Path and buffer-name helpers.
local M = {}

---@param bufnr integer
---@return string
function M.buffer_path(bufnr)
  return vim.fs.normalize(vim.api.nvim_buf_get_name(bufnr))
end

--- Display path relative to `root` when the file is under it. Outside the
--- root it is home-relative when possible, otherwise absolute — never
--- cwd-relative, so exported/review headers stay stable across :cd. Control
--- characters are neutralized so a path cannot inject lines.
---@param path string
---@param root? string
---@return string
function M.to_relpath(path, root)
  local norm_path = vim.fs.normalize(path)
  local display = nil
  if root and root ~= '' then
    local norm_root = vim.fs.normalize(root):gsub('/+$', '')
    if norm_root == '' then norm_root = '/' end
    local prefix = norm_root == '/' and '/' or (norm_root .. '/')
    if norm_path == norm_root then
      display = '.'
    elseif norm_path:sub(1, #prefix) == prefix then
      display = norm_path:sub(#prefix + 1)
    end
  end
  if not display then
    local home = vim.fs.normalize(vim.fn.fnamemodify('~', ':p')):gsub('/+$', '')
    if home ~= '' and norm_path == home then
      display = '~'
    elseif home ~= '' and norm_path:sub(1, #home + 1) == home .. '/' then
      display = '~/' .. norm_path:sub(#home + 2)
    else
      display = norm_path
    end
  end
  if display == '' then display = path end
  return (display:gsub('%c', '?'))
end

--- Does `path` belong to the project rooted at `root`? Prefix match with a
--- separator boundary (/proj matches /proj/a.lua, not /proj-other/a.lua).
---@param path string?
---@param root string?
---@return boolean
function M.in_project(path, root)
  if not path or path == '' then return false end
  root = root and vim.fs.normalize(root) or ''
  if root == '' then return false end
  path = vim.fs.normalize(path)
  if vim.fn.has 'win32' == 1 then
    path = path:lower()
    root = root:lower()
  end
  if root == '/' then return path:sub(1, 1) == '/' end
  root = root:gsub('/+$', '')
  return path == root or path:sub(1, #root + 1) == root .. '/'
end

-- Normal file buffers only: skips nofile/quickfix/etc. and pseudo-URIs.
-- diffview.nvim review buffers are regular named buffers, so they pass.
---@param bufnr integer
---@return boolean
function M.is_normal_buffer(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  if vim.bo[bufnr].buftype ~= '' then return false end
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name ~= '' and not name:match '^[a-zA-Z][a-zA-Z0-9+.-]*://'
end

return M
