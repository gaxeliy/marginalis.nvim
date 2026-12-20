-- Telescope picker for review comments, with a quickfix fallback.
local comments_mod = require 'marginalis.comments'
local fmt = require 'marginalis.format'
local state = require 'marginalis.state'

local M = {}

-- Shared quickfix fallback: used when Telescope is missing OR fails to
-- start (e.g. a telescope.nvim version that does not support this Neovim).
---@param comments MarginalisComment[]
---@return nil
local function open_quickfix(comments)
  local qf = {}
  for _, c in ipairs(comments) do
    qf[#qf + 1] = {
      filename = c.abspath,
      lnum = c.line,
      text = fmt.single_line(c.text),
    }
  end
  vim.fn.setqflist(qf, 'r')
  vim.fn.setqflist({}, 'a', { title = 'Marginalis: review comments' })
  vim.cmd 'copen'
end

--- Telescope picker over all comments (falls back to the quickfix list).
--- Bindings inside the picker: <CR> jump, d/<C-d> delete, e/<C-e> edit.
---@return nil
function M.pick_comments()
  local comments = comments_mod.get_all_comments()
  if #comments == 0 then
    vim.notify('marginalis: no comments yet', vim.log.levels.WARN)
    return
  end

  local ok_telescope, err = pcall(function()
    local pickers = require 'telescope.pickers'
    local finders = require 'telescope.finders'
    local actions = require 'telescope.actions'
    local action_state = require 'telescope.actions.state'
    local conf = require('telescope.config').values

    ---@param action 'jump'|'delete'|'edit'
    ---@return fun(prompt_bufnr: integer): nil
    local function act(action)
      return function(prompt_bufnr)
        local entry = action_state.get_selected_entry()
        actions.close(prompt_bufnr)
        if not entry then return end
        if action == 'jump' then
          comments_mod.jump_to_comment(entry.value)
        elseif action == 'delete' then
          comments_mod.delete_comment(entry.value)
        elseif action == 'edit' then
          if comments_mod.jump_to_comment(entry.value) then
            comments_mod.edit_comment()
          end
        end
      end
    end

    pickers.new(vim.tbl_deep_extend('force', {
      prompt_title = 'Marginalis: Review Comments',
      finder = finders.new_table {
        results = comments,
        entry_maker = function(c)
          local label = ('%s:%s %s'):format(c.relpath,
            fmt.range_label(c.line, c.end_line), fmt.single_line(c.text))
          return {
            value = c,
            display = label,
            ordinal = label,
            filename = c.abspath,
            lnum = c.line,
          }
        end,
      },
      sorter = conf.generic_sorter {},
      previewer = conf.grep_previewer {},
      attach_mappings = function(_, map)
        actions.select_default:replace(act('jump'))
        map('n', 'd', act('delete'))
        map('n', 'e', act('edit'))
        map('i', '<C-d>', act('delete'))
        map('i', '<C-e>', act('edit'))
        return true
      end,
    }, state.cfg.telescope or {})):find()
  end)
  if not ok_telescope then
    vim.notify('marginalis: telescope failed to start (' .. tostring(err)
      .. ') — opened the quickfix list instead', vim.log.levels.WARN)
    open_quickfix(comments)
  end
end

return M
