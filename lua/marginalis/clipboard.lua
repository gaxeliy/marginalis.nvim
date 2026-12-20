-- Clipboard helpers shared by the plugin and :checkhealth.
local M = {}

-- String forms accepted by Neovim's provider#clipboard#Executable().
-- Any other non-empty string makes g:clipboard invalid (no fallback to
-- built-in providers), mirroring Neovim's own behaviour.
local STRING_PROVIDERS = {
  osc52 = true,
  pbcopy = true,
  ['wl-copy'] = true,
  wayclip = true,
  xsel = true,
  xclip = true,
  lemonade = true,
  doitclient = true,
  win32yank = true,
  putclip = true,
  clip = true,
  termux = true,
  tmux = true,
}

---@param map MarginalisJsonValue
---@return boolean
local function has_plus_mapping(map)
  if type(map) ~= 'table' then return false end
  local value = map['+']
  return type(value) == 'function' or type(value) == 'string' or type(value) == 'table'
end

--- Human-readable clipboard provider for "+" (nil when none is found).
---@return string?
function M.provider()
  local configured = vim.g.clipboard
  if configured ~= nil and configured ~= false then
    if type(configured) == 'string' then
      -- Neovim treats an unknown g:clipboard string as an error instead of
      -- falling back to built-in providers; do the same.
      if not STRING_PROVIDERS[configured] then return nil end
      local ok, exe = pcall(vim.fn['provider#clipboard#Executable'])
      if ok and type(exe) == 'string' and exe ~= '' then return exe end
      return configured
    elseif type(configured) == 'table' then
      -- A valid g:clipboard dictionary has copy/paste dictionaries with at
      -- least a "+" mapping (string command, list of args or Lua function).
      if not (has_plus_mapping(configured.copy) and has_plus_mapping(configured.paste)) then
        return nil
      end
      local name = configured.name
      if type(name) == 'string' and name ~= '' then return name end
      return 'g:clipboard (user-defined provider)'
    end
    -- g:clipboard = true/vim.NIL/etc. is invalid in Neovim: no provider.
    return nil
  end
  -- g:clipboard = false means "use Neovim's built-in providers"; unset does
  -- the same. Invalid values were returned above and never fall through.
  local ok, exe = pcall(vim.fn['provider#clipboard#Executable'])
  if ok and type(exe) == 'string' and exe ~= '' then
    return exe
  end
  return nil
end

--- Whether a clipboard provider for "+" is available.
---@return boolean
function M.available()
  return M.provider() ~= nil
end

--- Write text to "+". With `fallback_unnamed`, also mirror it to the
--- unnamed register when no provider is available (or writing "+" fails).
--- Returns true when the text was written through a working provider.
---@param text string
---@param fallback_unnamed boolean
---@return boolean
function M.copy(text, fallback_unnamed)
  if M.available() then
    local ok = pcall(vim.fn.setreg, '+', text)
    if ok then return true end
  end
  if fallback_unnamed then
    vim.fn.setreg('"', text)
  end
  return false
end

return M
