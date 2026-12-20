-- marginalis.nvim — margin notes for code review + LLM context building.
--
-- Leave visual comments anchored to code lines (extmarks + virt_lines),
-- navigate between them, pick them in Telescope, and export everything
-- to the system clipboard as `path/to/file.ext:42 comment text`.
--
-- Optional JSON persistence: comments survive editor restarts (anchored
-- by line number + anchor line's text + up to 3 context lines before/after,
-- searched across the whole buffer, so they follow edits).
--
-- Requires Neovim >= 0.10. Telescope is optional (quickfix fallback).
--
-- Usage:
--   Plug 'gaxeliy/marginalis.nvim'
--   lua require('marginalis').setup {}

local clipboard = require 'marginalis.clipboard'
local comments = require 'marginalis.comments'
local config = require 'marginalis.config'
local export = require 'marginalis.export'
local paths = require 'marginalis.path'
local picker = require 'marginalis.picker'
local preview = require 'marginalis.preview'
local render = require 'marginalis.render'
local review = require 'marginalis.review'
local state = require 'marginalis.state'

local M = {}

---@return MarginalisConfig?
function M._config()
  return state.did_setup and state.cfg or nil
end

--- Internal test hook: runtime sidecar sizes. Not public API.
---@return MarginalisRuntimeCounts
function M._runtime_state_counts()
  return state.runtime_state_counts()
end

--- Internal test hook: pure collection without syncing. Not public API.
---@return MarginalisComment[]
function M._collect_comments()
  return comments._collect_comments()
end

--- Internal test hook: explicit live-to-store sync. Not public API.
---@return nil
function M._sync_live_comments()
  comments._sync_live_comments()
end

--- Copy all comments to the "+" (system clipboard) register:
---   path/to/file.ext:42 comment text
---   path/to/file.ext:42-45 multi line comment
--- cfg.include_code = true appends the commented code as "  > ..." lines;
--- cfg.context_lines > 0 adds "  ~ ..." context lines around them and
--- also includes the "  > ..." code lines.
--- When no clipboard provider is available, the text is additionally
--- placed in the unnamed register (fallback) and the user is warned;
--- with a working provider the unnamed register is left untouched.
---@return nil
function M.export_to_clipboard()
  local notes = comments.get_all_comments()
  if #notes == 0 then
    vim.notify('marginalis: no comments to export', vim.log.levels.WARN)
    return
  end
  local text = export.format(notes, state.cfg)
  local has_provider = clipboard.copy(text, true)
  if not has_provider then
    vim.notify(
      'marginalis: clipboard provider not found; text is in the unnamed register '
        .. '(run :checkhealth provider)',
      vim.log.levels.WARN
    )
    return
  end
  vim.notify(('marginalis: %d comment(s) copied to clipboard'):format(#notes))
end

-- Public API: thin facade over the feature modules.
M.add_comment = comments.add_comment
M.edit_comment = comments.edit_comment
M.clear_current_comment = comments.clear_current_comment
M.clear_project_comments = comments.clear_project_comments
M.toggle_comments = comments.toggle_comments
M.get_all_comments = comments.get_all_comments
M.send_current_comment = comments.send_current_comment
M.send_all_comments = comments.send_all_comments
M.delete_comment = comments.delete_comment
M.next_comment = comments.next_comment
M.prev_comment = comments.prev_comment
M.preview_comment = preview.preview_comment
M.pick_comments = picker.pick_comments
M.open_review = review.open_review
M.copy_review = review.copy_review
M.close_review = review.close_review
M.flush_store = state.flush_store

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------

-- { {mode, lhs} } — everything the last setup() mapped
---@type string[][]
local mapped_keys = {}

---@param cfg MarginalisConfig
---@return nil
local function setup_keymaps(cfg)
  -- Re-setup must not accumulate stale mappings (config reloads, tests).
  for _, mk in ipairs(mapped_keys) do
    pcall(vim.keymap.del, mk[1], mk[2])
  end
  mapped_keys = {}
  local km = cfg.keymaps or {}
  ---@param lhs string|false?
  ---@param rhs string|fun()
  ---@param modes string|string[]
  ---@param desc string
  ---@return nil
  local function map(lhs, rhs, modes, desc)
    if not lhs then return end
    ---@type string[]
    local mode_list = type(modes) == 'table' and modes or { modes or 'n' }
    vim.keymap.set(mode_list, lhs, rhs, { desc = desc, silent = true })
    for _, mode in ipairs(mode_list) do
      mapped_keys[#mapped_keys + 1] = { mode, lhs }
    end
  end
  map(km.add, M.add_comment, { 'n', 'v' }, '[R]eview: add margin note')
  map(km.edit, M.edit_comment, 'n', '[R]eview: edit margin note')
  map(km.clear, M.clear_current_comment, 'n', '[R]eview: clear margin note')
  map(km.clear_all, M.clear_project_comments, 'n', '[R]eview: clear ALL comments in project')
  map(km.export, M.export_to_clipboard, 'n', '[R]eview: export to clipboard')
  map(km.send, M.send_current_comment, 'n', '[R]eview: send note to OpenCode')
  map(km.send_all, M.send_all_comments, 'n', '[R]eview: send all notes to OpenCode')
  map(km.pick, M.pick_comments, 'n', '[R]eview: pick comments')
  map(km.review, M.open_review, 'n', '[R]eview: open the review buffer')
  map(km.toggle, M.toggle_comments, 'n', '[R]eview: toggle comment visibility')
  map(km.preview, M.preview_comment, 'n', '[R]eview: preview comment')
  map(km.next, M.next_comment, 'n', '[R]eview: next comment')
  map(km.prev, M.prev_comment, 'n', '[R]eview: previous comment')

  -- which-key group label (no-op if which-key is absent).
  local ok_wk, wk = pcall(require, 'which-key')
  if ok_wk and wk.add then
    wk.add { { '<leader>R', group = '[R]eview (marginalis)' } }
  end
end

---@param cfg MarginalisConfig
---@return nil
local function setup_autocmds(cfg)
  local group = vim.api.nvim_create_augroup('Marginalis', { clear = true })
  -- Re-apply styles when the colorscheme changes.
  vim.api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = render.define_highlights,
  })
  -- Restore persisted comments when a file buffer is opened.
  vim.api.nvim_create_autocmd('BufReadPost', {
    group = group,
    callback = function(args) comments.restore_buffer_comments(args.buf) end,
  })
  -- Drop runtime sidecar state when buffers are unloaded/deleted.
  vim.api.nvim_create_autocmd('BufUnload', {
    group = group,
    callback = function(args) state.reset_buffer_state(args.buf, false) end,
  })
  vim.api.nvim_create_autocmd({ 'BufDelete', 'BufWipeout' }, {
    group = group,
    callback = function(args) state.reset_buffer_state(args.buf, true) end,
  })
  -- Optional floating preview on hover.
  if type(cfg.preview) == 'table' and cfg.preview.on_hover then
    vim.api.nvim_create_autocmd('CursorHold', {
      group = group,
      callback = function()
        local bufnr = vim.api.nvim_get_current_buf()
        if not paths.is_normal_buffer(bufnr) then return end
        local found = comments.find_comment_for_cursor(bufnr, vim.fn.line '.')
        if found then
          preview.preview_comment()
        else
          preview.close_preview()
        end
      end,
    })
  end
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = state.write_store,
  })
end

--- Configure the plugin.
---   require('marginalis').setup { include_code = true }
--- Re-entry is a reload: pending debounced changes are flushed to the previous
--- store and its timer is cancelled, preview/review UI is closed, the
--- configured store is reloaded and loaded buffers with stored notes are
--- re-rendered. Live notes in buffers absent from the new store are kept (with
--- colliding uids remapped) and healed into the new store on the next
--- collection.
---@param user_opts? MarginalisUserConfig
---@return nil
function M.setup(user_opts)
  local re_setup = state.did_setup
  state.did_setup = true
  if re_setup then
    state.cancel_persist(true)
    preview.close_preview()
    review.close_review()
  end
  local cfg = vim.tbl_deep_extend('force', vim.deepcopy(config.defaults), user_opts or {}) --[[@as MarginalisConfig]]
  if type(cfg.keymaps) ~= 'table' then
    cfg.keymaps = {} -- keymaps = false => no mappings at all
  end
  local explicit_json = type(user_opts) == 'table' and user_opts.json_path or nil
  if explicit_json ~= nil and (type(explicit_json) ~= 'string' or explicit_json == '') then
    vim.notify('marginalis: json_path must be a non-empty string; ignoring',
      vim.log.levels.WARN)
    explicit_json = nil
  elseif type(explicit_json) == 'string' then
    explicit_json = vim.fs.normalize(vim.fn.fnamemodify(explicit_json, ':p'))
  end
  cfg.json_path = explicit_json
    or vim.fs.joinpath(vim.fn.stdpath 'data', 'marginalis.json')
  local legacy_json_path = explicit_json == nil
    and vim.fs.joinpath(vim.fn.stdpath 'data', 'marginalia.json') or nil

  local ctx = cfg.context_lines
  if type(ctx) ~= 'number' or ctx ~= ctx or ctx == math.huge or ctx == -math.huge
    or ctx % 1 ~= 0 or ctx < 0 then
    vim.notify('marginalis: context_lines must be a non-negative integer, falling back to 0',
      vim.log.levels.WARN)
    cfg.context_lines = 0
  end
  if type(cfg.sign_text) ~= 'string' or cfg.sign_text == ''
    or cfg.sign_text:find('%c') then
    vim.notify("marginalis: sign_text must be a non-empty, single-line string, falling back to '⚑'",
      vim.log.levels.WARN)
    cfg.sign_text = '⚑'
  else
    local sign_width = vim.fn.strdisplaywidth(cfg.sign_text)
    if sign_width < 1 or sign_width > 2 then
      vim.notify("marginalis: sign_text must fit in 2 cells, falling back to '⚑'",
        vim.log.levels.WARN)
      cfg.sign_text = '⚑'
    end
  end

  -- Capture the project root once at setup so later :cd/autochdir never
  -- silently rescopes project-wide actions. Relative paths are resolved
  -- against the cwd at setup time.
  local raw_root = cfg.project_root or vim.fn.getcwd()
  if type(raw_root) ~= 'string' or raw_root == '' then
    raw_root = vim.fn.getcwd()
  end
  local root = vim.fs.normalize(vim.fn.fnamemodify(raw_root, ':p'))
  local home = vim.fs.normalize(vim.fn.fnamemodify('~', ':p'))
  if root == '/' or root == home then
    vim.notify('marginalis: project_root ' .. root
      .. ' is very broad; project-wide actions may affect many projects',
      vim.log.levels.WARN)
  end
  cfg.project_root = root

  if cfg.range_marker ~= 'tint' and cfg.range_marker ~= 'signs'
    and cfg.range_marker ~= 'both' then
    vim.notify("marginalis: unknown range_marker '" .. tostring(cfg.range_marker)
      .. "', falling back to 'tint'", vim.log.levels.WARN)
    cfg.range_marker = 'tint'
  end

  render.define_highlights()
  state.configure(cfg, legacy_json_path)
  setup_autocmds(cfg)
  setup_keymaps(cfg)

  -- Remap live notes that would collide with uids in the newly loaded store
  -- BEFORE restoring stored notes, so restoring one buffer cannot overwrite
  -- another live buffer's payload in the global uid sidecar.
  comments.reassign_colliding_live_uids()
  -- Buffers that are already open when setup() runs.
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      comments.restore_buffer_comments(bufnr)
    end
  end
  state.reconcile_runtime_state()
end

return M
