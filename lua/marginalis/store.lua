-- Persistence store: JSON codec, validation/merge, migration and atomic IO.
local fmt = require 'marginalis.format'
local anchor = require 'marginalis.anchor'

local M = {}

local UID_MAX = 2147483647

--- Create a fresh in-memory store state.
---@return MarginalisStoreState
function M.new_state()
  return { files = {}, index = {}, uids = {}, next_uid = 1, write_blocked = false }
end

---@param value MarginalisJsonValue
---@param default integer
---@return integer
local function to_integer(value, default)
  local n = nil
  if type(value) == 'number' then
    n = value
  elseif type(value) == 'string' then
    n = tonumber(value)
  end
  if type(n) ~= 'number' or n ~= n or n == math.huge or n == -math.huge then
    return default
  end
  if n % 1 ~= 0 then return default end
  if n < -9007199254740991 or n > 9007199254740991 then return default end
  return math.floor(n)
end

-- Store file format: {"version": 1, "files": {...}}. Anything else
-- (corrupt JSON, arrays, foreign maps, future versions) is ignored: the
-- store simply loads empty, never crashing. Unreadable-but-existing files
-- are preserved byte-for-byte as "<path>.unreadable" before the next save
-- can replace them, so failed reads never destroy recoverable data.
---@param data MarginalisJsonValue
---@return table<string, MarginalisJsonValue>?
function M.extract_files(data)
  if type(data) ~= 'table' or data.version ~= 1 then return nil end
  local files = data.files
  if type(files) ~= 'table' then return nil end
  return files
end

---@param value MarginalisJsonValue
---@param keep_last boolean
---@return string[]?
function M.clean_context(value, keep_last)
  if type(value) ~= 'table' then return nil end
  local vals = {}
  for _, s in ipairs(value) do
    if type(s) ~= 'string' then break end
    vals[#vals + 1] = vim.trim(s)
  end
  if #vals > anchor.CONTEXT then
    local out = {}
    local first = keep_last and (#vals - anchor.CONTEXT + 1) or 1
    for i = first, first + anchor.CONTEXT - 1 do out[#out + 1] = vals[i] end
    return out
  end
  return vals
end

---@param a string[]?
---@param b string[]?
---@return boolean
function M.same_list(a, b)
  if type(a) ~= 'table' and type(b) ~= 'table' then return a == b end
  if type(a) ~= 'table' or type(b) ~= 'table' or #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

---@param state MarginalisStoreState
---@return integer
function M.alloc_uid(state)
  local uid = state.next_uid
  if uid < 1 or uid > UID_MAX then uid = 1 end
  local start = uid
  while state.uids[uid] ~= nil do
    uid = uid + 1
    if uid > UID_MAX then uid = 1 end
    if uid == start then break end -- store full (defensive; unreachable in practice)
  end
  state.next_uid = uid < UID_MAX and uid + 1 or 1
  return uid
end

---@param state MarginalisStoreState
---@param path string
---@param uid integer
---@return MarginalisStoreEntry?
function M.find_entry(state, path, uid)
  local by_uid = state.index[path]
  if not by_uid then return nil end
  return by_uid[uid]
end

---@param state MarginalisStoreState
---@param path string
---@param entry MarginalisStoreEntry
---@return nil
function M.add_entry(state, path, entry)
  if state.files[path] == nil then
    state.files[path] = {}
  end
  local entries = state.files[path]
  entries[#entries + 1] = entry
  local by_uid = state.index[path]
  if by_uid == nil then
    by_uid = {}
    state.index[path] = by_uid
  end
  by_uid[entry.uid] = entry
  state.uids[entry.uid] = entry
end

---@param state MarginalisStoreState
---@param path string
---@param uid integer
---@return boolean
function M.remove_entry(state, path, uid)
  local by_uid = state.index[path]
  if not by_uid then return false end
  local entry = by_uid[uid]
  if not entry then return false end
  local entries = state.files[path]
  if entries then
    for i, e in ipairs(entries) do
      if e == entry then
        table.remove(entries, i)
        break
      end
    end
    if #entries == 0 then state.files[path] = nil end
  end
  by_uid[uid] = nil
  state.uids[uid] = nil
  if next(by_uid) == nil then state.index[path] = nil end
  return true
end

---@param state MarginalisStoreState
---@param path string
---@return boolean
function M.remove_path(state, path)
  local entries = state.files[path]
  if entries == nil then return false end
  for _, entry in ipairs(entries) do
    state.uids[entry.uid] = nil
  end
  state.files[path] = nil
  state.index[path] = nil
  return true
end

---@param state MarginalisStoreState
---@param path string
---@param uid integer
---@param text string
---@return boolean
function M.update_text(state, path, uid, text)
  local entry = M.find_entry(state, path, uid)
  if not entry then return false end
  if entry.text == text then return false end
  entry.text = text
  return true
end

---@param state MarginalisStoreState
---@param path string
---@param bufnr integer
---@param line integer
---@param end_line integer
---@param text string
---@param uid integer
---@param update_anchor boolean
---@return boolean changed
---@return boolean created
function M.sync_entry(state, path, bufnr, line, end_line, text, uid, update_anchor)
  local e = M.find_entry(state, path, uid)
  -- When the entry is missing (self-healing), always capture the live anchor
  -- and context even if restore flagged the note as unanchored: otherwise the
  -- re-created entry would be permanently anchor-less.
  local refresh_anchor = update_anchor or not e
  local live = refresh_anchor and vim.api.nvim_buf_is_valid(bufnr)
    and vim.api.nvim_buf_is_loaded(bufnr)
  ---@type string?
  local anchor_text = nil
  ---@type string[]?
  local before = nil
  ---@type string[]?
  local after = nil
  if live then
    anchor_text = vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or ''
    before, after = anchor.context(bufnr, line)
  end
  local created = false
  if not e then
    e = {
      line = line,
      end_line = end_line,
      text = text,
      anchor = anchor_text,
      uid = uid,
      before = before,
      after = after,
    }
    M.add_entry(state, path, e)
    created = true
  end
  local changed = created
  if e.line ~= line then e.line = line; changed = true end
  if e.end_line ~= end_line then e.end_line = end_line; changed = true end
  if e.text ~= text then e.text = text; changed = true end
  if live then
    if e.anchor ~= anchor_text then e.anchor = anchor_text; changed = true end
    if not M.same_list(e.before, before) then e.before = before; changed = true end
    if not M.same_list(e.after, after) then e.after = after; changed = true end
  end
  return changed, created
end

---@param state MarginalisStoreState
---@param path string
---@param entries MarginalisJsonValue
---@return nil
function M.merge_entries(state, path, entries)
  if type(entries) ~= 'table' then return end
  ---@type MarginalisStoreEntry[]
  local clean = {}
  ---@type table<integer, boolean>
  local used = {}
  for _, e in ipairs(entries) do
    if type(e) == 'table' then
      local text = e.text
      if type(text) == 'string' and text ~= '' then
        local uid = to_integer(e.uid, 0)
        if uid < 1 or uid > UID_MAX or state.uids[uid] ~= nil or used[uid] then
          uid = 0
        end
        if uid == 0 then
          uid = state.next_uid
          if uid < 1 or uid > UID_MAX then uid = 1 end
          local start_uid = uid
          while state.uids[uid] ~= nil or used[uid] do
            uid = uid + 1
            if uid > UID_MAX then uid = 1 end
            if uid == start_uid then break end
          end
          state.next_uid = uid < UID_MAX and uid + 1 or 1
        end
        used[uid] = true
        local line = math.max(1, to_integer(e.line, 1))
        local end_line = fmt.clamp_end_line(line, to_integer(e.end_line, line))
        ---@type MarginalisStoreEntry
        local entry = {
          line = line,
          end_line = end_line,
          text = text,
          uid = uid,
        }
        local raw_anchor = e.anchor
        if type(raw_anchor) == 'string' then entry.anchor = raw_anchor end
        local before = M.clean_context(e.before, true)
        local after = M.clean_context(e.after, false)
        if before then entry.before = before end
        if after then entry.after = after end
        clean[#clean + 1] = entry
        if uid < UID_MAX then
          state.next_uid = math.max(state.next_uid, uid + 1)
        end
      end
    end
  end
  for _, entry in ipairs(clean) do
    M.add_entry(state, path, entry)
  end
end

---@param state MarginalisStoreState
---@return string
function M.encode(state)
  return vim.json.encode {
    version = 1,
    files = next(state.files) == nil and vim.empty_dict() or state.files,
  }
end

--- Write the current state to cfg.json_path atomically. Returns true on
--- success (false when persist=false or the write failed, with an error
--- notification for failures).
---@param cfg MarginalisConfig
---@param state MarginalisStoreState
---@return boolean
function M.write(cfg, state)
  if not cfg.persist then return false end
  if state.write_blocked then
    vim.notify('marginalis: store is unavailable; refusing to overwrite ' .. cfg.json_path,
      vim.log.levels.ERROR)
    return false
  end
  -- Read the current store first. A path that exists but cannot be read (or is
  -- a directory) must never be atomically replaced by a write: block instead.
  local prev = nil
  local f = io.open(cfg.json_path, 'r')
  if f then
    prev = f:read '*a'
    f:close()
  else
    local st = vim.uv.fs_stat(cfg.json_path)
    if st then
      vim.notify('marginalis: store is not readable; refusing to overwrite ' .. cfg.json_path,
        vim.log.levels.ERROR)
      return false
    end
  end
  local ok, data = pcall(M.encode, state)
  if not ok then
    vim.notify('marginalis: failed to encode store: ' .. tostring(data), vim.log.levels.ERROR)
    return false
  end
  -- Atomic-ish write: a per-process tmp file + rename, so a crash mid-write
  -- cannot corrupt the store and concurrent instances do not share a tmp name.
  -- The previous valid content is COPIED to .bak first; a directory-shaped
  -- json_path is detected above and never replaced.
  local tmp = cfg.json_path .. '.tmp.' .. tostring(vim.fn.getpid())
  local write_ok, written = pcall(vim.fn.writefile, { data }, tmp)
  if not write_ok or written ~= 0 then
    pcall(os.remove, tmp)
    vim.notify('marginalis: failed to write store to ' .. cfg.json_path,
      vim.log.levels.ERROR)
    return false
  end
  if prev and #prev > 0 then
    -- Only overwrite .bak with a previous store that actually parses; a
    -- corrupt current file must not destroy the last good backup.
    local prev_ok, prev_data = pcall(vim.json.decode, prev)
    local prev_files = prev_ok and M.extract_files(prev_data) or nil
    if prev_files then
      local bf = io.open(cfg.json_path .. '.bak', 'w')
      if bf then
        local wrote = bf:write(prev)
        local closed = bf:close()
        if not wrote or not closed then
          vim.notify('marginalis: failed to write store backup ' .. cfg.json_path .. '.bak',
            vim.log.levels.WARN)
        end
      else
        vim.notify('marginalis: cannot write store backup ' .. cfg.json_path .. '.bak',
          vim.log.levels.WARN)
      end
    end
  end
  local moved = vim.uv.fs_rename(tmp, cfg.json_path)
  if not moved then
    os.remove(tmp) -- do not litter
    vim.notify('marginalis: failed to finalize store write to ' .. cfg.json_path,
      vim.log.levels.ERROR)
    return false
  end
  return true
end

---@param path string
---@return table? st
---@return boolean unreadable
---@return string? err_msg
local function stat_checked(path)
  local st, err_msg, err_code = vim.uv.fs_stat(path)
  if st then return st, false, nil end
  if err_code == 'ENOENT' then return nil, false, nil end
  return nil, true, err_msg or ('cannot stat ' .. path)
end

--- Load the store into `state`, migrating the legacy default path once.
--- An unreadable/foreign-typed store blocks writes until a later setup()
--- succeeds, so the existing file is never silently overwritten.
---@param cfg MarginalisConfig
---@param state MarginalisStoreState
---@param legacy_json_path string?
---@return nil
function M.load(cfg, state, legacy_json_path)
  state.files = {}
  state.index = {}
  state.uids = {}
  state.write_blocked = false
  if not cfg.persist then return end -- persist=false: no cross-session state at all
  local source = cfg.json_path
  local migrating = false
  -- Default-path migration: if marginalis.json does not exist yet (stat,
  -- not readability: an existing corrupt/foreign new store must win) but the
  -- legacy marginalia.json does, read the legacy store, write the new one and
  -- only then mark the legacy file as migrated.
  local st, stat_bad, stat_err = stat_checked(cfg.json_path)
  if st == nil and not stat_bad and legacy_json_path then
    local legacy_st, legacy_bad = stat_checked(legacy_json_path)
    if legacy_st and legacy_st.type == 'file' then
      source = legacy_json_path
      migrating = true
      st = legacy_st
    elseif legacy_bad then
      vim.notify('marginalis: cannot inspect legacy store at ' .. legacy_json_path,
        vim.log.levels.WARN)
    end
  end
  if stat_bad then
    state.write_blocked = true
    vim.notify('marginalis: cannot access store at ' .. source .. ': ' .. tostring(stat_err)
      .. '; refusing to overwrite it', vim.log.levels.WARN)
    return
  end
  if not st then return end
  if st.type ~= 'file' then
    state.write_blocked = true
    vim.notify('marginalis: store path is not a regular file: ' .. source
      .. '; persistence disabled', vim.log.levels.WARN)
    return
  end
  local f = io.open(source, 'r')
  if not f then
    state.write_blocked = true
    vim.notify('marginalis: cannot read store at ' .. source .. '; refusing to overwrite it',
      vim.log.levels.WARN)
    return
  end
  local raw = f:read '*a'
  f:close()
  if raw == nil then
    state.write_blocked = true
    vim.notify('marginalis: failed reading store at ' .. source .. '; refusing to overwrite it',
      vim.log.levels.WARN)
    return
  end
  local ok, data = pcall(vim.json.decode, raw)
  local files = ok and M.extract_files(data) or nil
  if not files then
    -- Preserve non-empty unreadable bytes before any later save can replace
    -- them. Empty files carry no data worth preserving.
    if cfg.persist and raw and #raw > 0 then
      local out = io.open(source .. '.unreadable', 'w')
      if out then
        local wrote = out:write(raw)
        local closed = out:close()
        if not wrote or not closed then
          vim.notify('marginalis: failed to preserve unreadable store at '
            .. source .. '.unreadable', vim.log.levels.WARN)
        end
      else
        vim.notify('marginalis: cannot write unreadable-store copy at '
          .. source .. '.unreadable', vim.log.levels.WARN)
      end
    end
    return
  end
  for path, entries in pairs(files) do
    if type(path) == 'string' then
      M.merge_entries(state, path, entries)
    end
  end
  if migrating and legacy_json_path and M.write(cfg, state) then
    local migrated = legacy_json_path .. '.migrated'
    if not os.rename(legacy_json_path, migrated) then
      vim.notify('marginalis: store migrated to ' .. cfg.json_path
        .. ', but could not rename ' .. legacy_json_path .. ' to .migrated',
        vim.log.levels.WARN)
    end
  end
end

return M
