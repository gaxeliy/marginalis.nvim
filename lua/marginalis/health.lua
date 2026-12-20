-- :checkhealth marginalis — verifies the environment the plugin runs in.
-- The module path follows the :checkhealth convention:
-- lua/marginalis/health.lua, entry point M.check().
local clipboard = require 'marginalis.clipboard'

local M = {}

---@param cfg MarginalisConfig
---@return nil
local function check_persistence(cfg)
  if not cfg.persist then
    vim.health.ok('persist = false: comments are session-only')
    return
  end
  local path = cfg.json_path
  local dir = vim.fn.fnamemodify(path, ':h')
  if vim.fn.isdirectory(dir) == 0 then
    vim.health.warn('store directory does not exist yet: ' .. dir,
      { 'Create it before saving comments (the plugin does not create it automatically)' })
    return
  end
  if vim.fn.filewritable(dir) ~= 2 then
    vim.health.error('store directory is not writable: ' .. dir)
    return
  end
  if vim.fn.isdirectory(path) == 1 then
    vim.health.error('store path is a directory: ' .. path)
    return
  end
  if vim.fn.filereadable(path) == 1 then
    if vim.fn.filewritable(path) ~= 1 then
      vim.health.error('store file is not writable: ' .. path)
      return
    end
  else
    local st = vim.uv.fs_stat(path)
    if st and st.type == 'file' then
      vim.health.error('store file is not readable: ' .. path)
      return
    end
  end
  vim.health.ok('store: ' .. path)
end

--- Entry point called by `:checkhealth marginalis`.
---@return nil
function M.check()
  vim.health.start('marginalis')

  if vim.fn.has('nvim-0.10') == 1 then
    vim.health.ok('Neovim >= 0.10')
  else
    vim.health.error('Neovim >= 0.10 is required', {
      'Upgrade Neovim: https://github.com/neovim/neovim/releases',
    })
  end

  local ok, mg = pcall(require, 'marginalis')
  if not ok then
    vim.health.error('the marginalis module failed to load: ' .. tostring(mg))
    return
  end
  ---@type MarginalisConfig?
  local cfg = mg._config()
  if cfg == nil then
    vim.health.warn('setup() has not been called', {
      "Add require('marginalis').setup {} to your config",
    })
  else
    vim.health.ok('setup() called (project_root: ' .. cfg.project_root .. ')')
    check_persistence(cfg)
  end

  local provider = clipboard.provider()
  if provider then
    vim.health.ok('clipboard provider for "+": ' .. provider)
  else
    vim.health.warn('no clipboard provider for the "+" register', {
      'Export falls back to the unnamed register',
      'Install xclip/wl-copy, or see :checkhealth provider',
    })
  end

  local telescope_ok = pcall(require, 'telescope.pickers')
    and pcall(require, 'telescope.finders')
    and pcall(require, 'telescope.actions')
    and pcall(require, 'telescope.actions.state')
    and pcall(require, 'telescope.config')
  if telescope_ok then
    vim.health.ok('telescope.nvim found: picker enabled (quickfix fallback on errors)')
  else
    vim.health.info('telescope.nvim not found or failed to load: the quickfix fallback is used')
  end
  local ok_wk, wk = pcall(require, 'which-key')
  if ok_wk and type(wk.add) == 'function' then
    vim.health.ok('which-key.nvim found: [R]eview group label')
  else
    vim.health.info('which-key.nvim not found (optional)')
  end

  local in_herdr = vim.env.HC_TERMINAL_ID ~= nil and vim.env.HC_TERMINAL_ID ~= ''
  if in_herdr then
    if vim.fn.executable('hc') == 1 then
      vim.health.ok('Herdr terminal ' .. vim.env.HC_TERMINAL_ID .. ': hc found (send to OpenCode)')
    else
      vim.health.warn('Herdr terminal detected but `hc` is not in PATH', {
        'Send to OpenCode uses the hc CLI',
      })
    end
  elseif vim.fn.executable('hc') == 1 then
    vim.health.info('hc found, but Neovim is not inside a Herdr terminal (send to OpenCode unavailable)')
  else
    vim.health.info('Herdr not detected (send to OpenCode requires Herdr and hc)')
  end
end

return M
