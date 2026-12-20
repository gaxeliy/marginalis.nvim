-- Default configuration values.
local M = {}

---@type MarginalisUserConfig
M.defaults = {
  -- Set a mapping lhs to `false` to disable it; `keymaps = false` disables all.
  keymaps = {
    add     = '<leader>Ra', -- n + v (visual selection = line range)
    edit    = '<leader>Re', -- edit comment on current line or range
    clear   = '<leader>Rc', -- remove comment on current line or range
    clear_all = '<leader>RC', -- remove ALL comments in the current project
    export  = '<leader>Rx', -- copy all comments to the "+" register
    pick    = '<leader>Rp', -- Telescope picker (quickfix fallback)
    review  = '<leader>Rb', -- open every note in one editable buffer
    toggle  = '<leader>Rt', -- show/hide comment visuals in current buffer
    preview = '<leader>Rv', -- floating preview of the comment on current line or range
    send    = '<leader>Rs', -- send current note to OpenCode via Herdr
    send_all = '<leader>RS', -- send ALL project notes to OpenCode via Herdr
    next    = ']R',         -- jump to next (visible) comment in buffer
    prev    = '[R',         -- jump to previous (visible) comment in buffer
  },
  sign_text = '⚑',          -- sidebar marker (max 2 cells)
  range_marker = 'tint',    -- multi-line note range: 'tint' (highlight under
                            -- the text) | 'signs' ('│' in the signcolumn,
                            -- low priority) | 'both'
  include_code = false,     -- export: append the commented code lines
  context_lines = 0,        -- export: N extra lines of context around each
                            -- comment ("  ~ "); >0 also includes the code
                            -- lines ("  > ")
  persist = true,           -- keep comments across sessions (JSON)
  json_path = nil,          -- default: stdpath('data')/marginalis.json;
                            -- relative paths are resolved at setup; a legacy
                            -- marginalia.json there is migrated once
  project_root = nil,       -- project scope (clear-all, export, send-all,
                            -- review buffer, picker); default: cwd at setup;
                            -- relative paths normalized to absolute at setup,
                            -- '/' and $HOME warn (very broad scope)
  preview = {               -- floating preview window
    on_hover = false,       -- open on CursorHold when a comment exists
    border = 'rounded',
  },
  telescope = {},           -- merged over picker defaults passed to pickers.new()
}

return M
