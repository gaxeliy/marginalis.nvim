-- Runtime plugin state, persistence scheduling and store-facing CRUD wrappers.
local config = require 'marginalis.config'
local store_mod = require 'marginalis.store'

local M = {}

---@type MarginalisConfig
M.cfg = vim.deepcopy(config.defaults) --[[@as MarginalisConfig]]
M.did_setup = false

-- Namespace ids are stable per name; every comment extmark lives in `ns`.
M.ns = vim.api.nvim_create_namespace 'marginalis_comments'
-- Namespace for range markers (tint highlight + '│' continuators). Separate
-- from `ns` on purpose so range extmarks are never mistaken for comments.
M.range_ns = vim.api.nvim_create_namespace 'marginalis_range'

-- Comment payloads: extmark id -> { text, line, end_line }. line is the
-- last synced anchor line, so end_line can shift with live edits.
---@type table<integer, MarginalisCommentPayload>
M.comment_data = {}
-- bufnr -> uid -> true: which comment uids currently belong to a buffer.
---@type table<integer, table<integer, boolean>>
M.buffer_uids = {}
-- uid -> true when visuals are toggled off.
---@type table<integer, boolean>
M.hidden = {}
-- uid -> true when restore fell back without an anchor match.
---@type table<integer, boolean>
M.unanchored = {}
-- bufnr -> uid -> { row -> extmark_id } range markers, per buffer.
---@type table<integer, table<integer, table<string|integer, integer>>>
M.range_marks = {}

-- Persistent store state (files + per-path/global uid indexes + next_uid +
-- write_blocked when the existing store path could not be read safely).
M.store = store_mod.new_state()

-- ---------------------------------------------------------------------------
-- Persistence scheduling
-- ---------------------------------------------------------------------------

---@return boolean
function M.write_store()
  return store_mod.write(M.cfg, M.store)
end

-- Debounced save: edits can come in bursts (anchor re-sync, restore, ...).
-- A new schedule REPLACES the pending one (its timer is stopped), so the
-- last schedule is always the one that fires.
local persist_timer = nil
local persist_depth = 0
local persist_dirty = false

---@return nil
local function schedule_persist_now()
  if not M.cfg.persist then return end
  if persist_timer then
    pcall(vim.uv.timer_stop, persist_timer)
  end
  persist_timer = vim.defer_fn(function()
    persist_timer = nil
    M.write_store()
  end, 300)
end

--- Cancel the pending debounce timer; optionally flush its dirty state
--- synchronously through the currently configured store (setup() calls this
--- before replacing the configuration).
---@param write_pending boolean
---@return nil
function M.cancel_persist(write_pending)
  local had_pending = persist_timer ~= nil or persist_dirty
  if persist_timer then
    pcall(vim.uv.timer_stop, persist_timer)
    persist_timer = nil
  end
  persist_dirty = false
  if write_pending and had_pending then
    M.write_store()
  end
end

---@return nil
function M.mark_dirty()
  if not M.cfg.persist then return end
  if persist_depth > 0 then
    persist_dirty = true
    return
  end
  schedule_persist_now()
end

-- Run `fn` while coalescing all persistence marks into one scheduled write.
---@param fn fun()
---@return nil
function M.with_persist_batch(fn)
  persist_depth = persist_depth + 1
  local ok, err = pcall(fn)
  persist_depth = persist_depth - 1
  if persist_depth == 0 and persist_dirty then
    persist_dirty = false
    schedule_persist_now()
  end
  if not ok then error(err, 0) end
end

--- Flush the store to disk synchronously (bypasses and cancels the debounce).
---@return nil
function M.flush_store()
  M.cancel_persist(false)
  M.write_store()
end

-- ---------------------------------------------------------------------------
-- Store CRUD wrappers (mark dirty exactly when the store changed)
-- ---------------------------------------------------------------------------

---@param path string
---@param uid integer
---@param text string
---@return nil
function M.update_store_entry(path, uid, text)
  if store_mod.update_text(M.store, path, uid, text) then M.mark_dirty() end
end

---@param path string
---@param bufnr integer
---@param line integer
---@param end_line integer
---@param text string
---@param uid integer
---@param update_anchor boolean
---@return boolean created
function M.sync_store_entry(path, bufnr, line, end_line, text, uid, update_anchor)
  local changed, created = store_mod.sync_entry(
    M.store, path, bufnr, line, end_line, text, uid, update_anchor)
  if changed then M.mark_dirty() end
  return created
end

---@param path string
---@param uid integer
---@return nil
function M.remove_store_entry(path, uid)
  if store_mod.remove_entry(M.store, path, uid) then M.mark_dirty() end
end

---@param path string
---@return nil
function M.remove_store_path(path)
  if store_mod.remove_path(M.store, path) then M.mark_dirty() end
end

---@return integer
function M.alloc_uid()
  return store_mod.alloc_uid(M.store)
end

---@param path string
---@param entry MarginalisStoreEntry
---@return nil
function M.add_store_entry(path, entry)
  store_mod.add_entry(M.store, path, entry)
  M.mark_dirty()
end

---@param cfg MarginalisConfig
---@param legacy_json_path string?
---@return nil
function M.configure(cfg, legacy_json_path)
  M.cfg = cfg
  store_mod.load(cfg, M.store, legacy_json_path)
end

-- ---------------------------------------------------------------------------
-- Runtime sidecar cleanup / reconciliation
-- ---------------------------------------------------------------------------

--- Drop runtime sidecar entries for a buffer that is unloaded/deleted.
--- On unload the visibility preference is kept; on delete/wipeout it is
--- cleared too (the buffer and its comment identities are gone).
---@param bufnr integer
---@param clear_hidden boolean
---@return nil
function M.reset_buffer_state(bufnr, clear_hidden)
  local uids = M.buffer_uids[bufnr]
  if uids then
    for uid in pairs(uids) do
      M.comment_data[uid] = nil
      M.unanchored[uid] = nil
      if clear_hidden then M.hidden[uid] = nil end
    end
    -- On unload buffer_uids is intentionally kept so a later delete/wipeout
    -- can still clear hidden visibility; on delete/wipeout it is dropped.
    if clear_hidden then M.buffer_uids[bufnr] = nil end
  end
  M.range_marks[bufnr] = nil
end

--- Forget all runtime sidecar state for one comment uid (including entries
--- attached to unloaded buffers).
---@param uid integer
---@return nil
function M.forget_uid(uid)
  M.comment_data[uid] = nil
  M.hidden[uid] = nil
  M.unanchored[uid] = nil
  for bufnr, uids in pairs(M.buffer_uids) do
    if uids[uid] then
      uids[uid] = nil
      if not next(uids) then M.buffer_uids[bufnr] = nil end
    end
  end
  for bufnr, by_uid in pairs(M.range_marks) do
    if by_uid[uid] then
      by_uid[uid] = nil
      if not next(by_uid) then M.range_marks[bufnr] = nil end
    end
  end
end

--- Reconcile runtime sidecar tables with the live buffers and freshly loaded
--- store after setup() re-entry: keep visibility only for comments that still
--- exist (live or stored), and drop payload/range state with no live owner.
---@return nil
function M.reconcile_runtime_state()
  ---@type table<integer, boolean>
  local live_uids = {}
  for bufnr, uids in pairs(M.buffer_uids) do
    if not vim.api.nvim_buf_is_valid(bufnr) then
      M.buffer_uids[bufnr] = nil
    elseif vim.api.nvim_buf_is_loaded(bufnr) then
      for uid in pairs(uids) do live_uids[uid] = true end
    end
  end
  ---@type table<integer, boolean>
  local allowed_hidden = {}
  for uid in pairs(live_uids) do allowed_hidden[uid] = true end
  for _, entries in pairs(M.store.files) do
    for _, entry in ipairs(entries) do allowed_hidden[entry.uid] = true end
  end
  for uid in pairs(M.hidden) do
    if not allowed_hidden[uid] then M.hidden[uid] = nil end
  end
  for uid in pairs(M.comment_data) do
    if not live_uids[uid] then M.comment_data[uid] = nil end
  end
  for uid in pairs(M.unanchored) do
    if M.comment_data[uid] == nil then M.unanchored[uid] = nil end
  end
  for bufnr in pairs(M.range_marks) do
    if not (vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr)) then
      M.range_marks[bufnr] = nil
    end
  end
end

---@param t table
---@return integer
local function count_keys(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

---@return MarginalisRuntimeCounts
function M.runtime_state_counts()
  return {
    comments = count_keys(M.comment_data),
    hidden = count_keys(M.hidden),
    unanchored = count_keys(M.unanchored),
    range_marks = count_keys(M.range_marks),
    buffer_uids = count_keys(M.buffer_uids),
  }
end

return M
