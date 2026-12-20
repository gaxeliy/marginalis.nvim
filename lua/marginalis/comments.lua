-- Comment CRUD, collection/sync, navigation and sending to OpenCode.
local anchor = require 'marginalis.anchor'
local export = require 'marginalis.export'
local fmt = require 'marginalis.format'
local herdr = require 'marginalis.herdr'
local paths = require 'marginalis.path'
local render = require 'marginalis.render'
local state = require 'marginalis.state'

local M = {}

--- Effective end line of a range note after live edits above/below it,
--- clamped to the current buffer size.
---@param bufnr integer
---@param line integer
---@param payload MarginalisCommentPayload
---@return integer
local function effective_end_line(bufnr, line, payload)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local delta = line - payload.line
  local end_line = math.max(line, payload.end_line + delta)
  return math.min(end_line, math.max(line, line_count))
end

-- Returns the payload for a comment anchored to `line` (1-indexed).
---@param bufnr integer
---@param line integer
---@return MarginalisCommentPayload?
local function find_comment_at_line(bufnr, line)
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
  for _, m in ipairs(marks) do
    if m[2] == line - 1 then
      return state.comment_data[m[1]]
    end
  end
  return nil
end

-- Returns the note addressed by the cursor.
-- An exact anchor match wins; otherwise a multi-line note whose range
-- covers `line` (anchor < line <= end_line) is used. When ranges overlap,
-- the note with the nearest anchor above the cursor (greatest anchor_line)
-- wins. The anchor line is returned separately so callers never render,
-- export or re-anchor the note at the cursor line.
---@param bufnr integer
---@param line integer
---@return MarginalisLocatedComment?
local function find_comment_for_cursor(bufnr, line)
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
  local best_id, best_payload, best_anchor
  for _, m in ipairs(marks) do
    local payload = state.comment_data[m[1]]
    if payload then
      local anchor_line = m[2] + 1
      if anchor_line == line then
        return { id = m[1], payload = payload, anchor_line = anchor_line }
      end
      local end_line = effective_end_line(bufnr, anchor_line, payload)
      if line > anchor_line and line <= end_line
        and (best_anchor == nil or anchor_line > best_anchor) then
        best_id, best_payload, best_anchor = m[1], payload, anchor_line
      end
    end
  end
  if best_id and best_payload and best_anchor then
    return { id = best_id, payload = best_payload, anchor_line = best_anchor }
  end
  return nil
end


---@param bufnr integer
---@return nil
local function restore_buffer_comments(bufnr)
  if not paths.is_normal_buffer(bufnr) then return end
  local path = paths.buffer_path(bufnr)
  local entries = state.store.files[path]
  if not entries then return end
  local old_uids = state.buffer_uids[bufnr]
  if old_uids then
    for uid in pairs(old_uids) do
      state.comment_data[uid] = nil
      state.unanchored[uid] = nil
    end
  end
  state.buffer_uids[bufnr] = nil
  vim.api.nvim_buf_clear_namespace(bufnr, state.ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(bufnr, state.range_ns, 0, -1)
  state.range_marks[bufnr] = nil
  local raw = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  ---@type string[]
  local trimmed = {}
  for i, l in ipairs(raw) do trimmed[i] = vim.trim(l) end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  state.with_persist_batch(function()
    for _, e in ipairs(entries) do
      local line, matched = anchor.find_line(trimmed, e.line, e.anchor, e.before or {}, e.after or {})
      -- File may have shrunk since the comment was stored: clamp to EOF.
      line = math.max(1, math.min(line, line_count))
      local end_line = e.end_line
      if matched and line ~= e.line then
        -- Anchor moved: move the range end by the same delta before clamping.
        end_line = end_line + (line - e.line)
      end
      end_line = math.max(line, math.min(end_line, line_count))
      if matched then
        state.unanchored[e.uid] = nil
      else
        state.unanchored[e.uid] = true
      end
      render.render_extmark(bufnr, e.uid, line, end_line, e.text, not state.hidden[e.uid])
      if line ~= e.line or end_line ~= e.end_line or matched then
        state.sync_store_entry(path, bufnr, line, end_line, e.text, e.uid, matched)
      end
    end
  end)
end


--- Add a comment anchored to the cursor line or visual selection range
--- (rendered below the line / range end).
---@return nil
function M.add_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  if not paths.is_normal_buffer(bufnr) then
    vim.notify('marginalis: not a normal file buffer', vim.log.levels.WARN)
    return
  end
  local mode = vim.fn.mode()
  local visual = mode == 'v' or mode == 'V' or mode == '\22'
  local line, end_line
  if visual then
    -- `'<`/`'>` are unreliable while visual mode is still active (they lag
    -- behind the current selection); `v` mark + cursor are always correct.
    line = vim.fn.getpos 'v'[2]
    if line == 0 then line = vim.fn.line '.' end -- paranoia: unset `v` mark
    end_line = vim.fn.line '.'
    -- The range is captured: leave visual mode before prompting so the editor
    -- is back in normal mode after the note. vim.ui.input restores the mode it
    -- was invoked from, so exiting after the callback would be undone.
    vim.cmd.normal({ args = { '\27' }, bang = true })
  else
    line, end_line = vim.fn.line '.', vim.fn.line '.'
  end
  if line > end_line then line, end_line = end_line, line end

  -- One note per anchor line: find/edit/clear/preview all address the
  -- (single) comment anchored at a line, so a second one would be dead.
  if find_comment_at_line(bufnr, line) then
    vim.notify('marginalis: a note already exists on this line', vim.log.levels.WARN)
    return
  end

  local range_label = ('L%s'):format(fmt.range_label(line, end_line))
  vim.ui.input({ prompt = ('Margin note (%s): '):format(range_label) }, function(text)
    if not text or text == '' then return end
    if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
      return
    end
    if line > vim.api.nvim_buf_line_count(bufnr) or end_line > vim.api.nvim_buf_line_count(bufnr) then
      vim.notify('marginalis: buffer changed while adding note; note not added',
        vim.log.levels.WARN)
      return
    end
    if find_comment_at_line(bufnr, line) then
      vim.notify('marginalis: a note already exists on this line', vim.log.levels.WARN)
      return
    end
    local uid = state.alloc_uid()
    render.render_extmark(bufnr, uid, line, end_line, text, true)

    local path = paths.buffer_path(bufnr)
    local anchor_line = vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or ''
    local before, after = anchor.context(bufnr, line)
    state.add_store_entry(path, {
      line = line,
      end_line = end_line,
      text = text,
      anchor = anchor_line,
      before = before,
      after = after,
      uid = uid,
    })
  end)
end

--- Edit the note addressed by the cursor (anchor line or any line of its
--- range; text pre-filled). <C-c> (interrupt) is treated as cancel, not an
--- error.
---@return nil
function M.edit_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  if not paths.is_normal_buffer(bufnr) then
    vim.notify('marginalis: not a normal file buffer', vim.log.levels.WARN)
    return
  end
  local cursor_line = vim.fn.line '.'
  local found = find_comment_for_cursor(bufnr, cursor_line)
  if not found then
    vim.notify('marginalis: no comment on line ' .. cursor_line, vim.log.levels.WARN)
    return
  end
  local id, payload, anchor_line = found.id, found.payload, found.anchor_line
  local CANCEL = '\27'
  local ok, new_text = pcall(vim.fn.input, {
    prompt = 'Edit margin note: ',
    default = payload.text or '',
    cancelreturn = CANCEL,
  })
  if not ok or new_text == CANCEL or new_text == '' or new_text == payload.text then
    return -- cancelled or interrupted: keep the note as it was
  end
  local end_line = effective_end_line(bufnr, anchor_line, payload)
  render.render_extmark(bufnr, id, anchor_line, end_line, new_text, not state.hidden[id])
  state.update_store_entry(paths.buffer_path(bufnr), id, new_text)
end

--- Remove the comment addressed by the cursor (its anchor line or any line
--- of its multi-line range).
---@return nil
function M.clear_current_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  if not paths.is_normal_buffer(bufnr) then
    vim.notify('marginalis: not a normal file buffer', vim.log.levels.WARN)
    return
  end
  local line = vim.fn.line '.'
  local found = find_comment_for_cursor(bufnr, line)
  if not found then
    vim.notify('marginalis: no comment on line ' .. line, vim.log.levels.WARN)
    return
  end
  local id = found.id
  render.delete_comment(bufnr, id)
  state.remove_store_entry(paths.buffer_path(bufnr), id)
  vim.notify('marginalis: comment removed')
end

--- Remove EVERY comment in the current PROJECT — the files under the
--- directory nvim was opened in (cfg.project_root, default = cwd at setup) —
--- in one go: live extmarks, range marks, and store entries. The "sent it
--- to the LLM, now clean up" button: comments belonging to other projects
--- (files outside the root) are untouched.
---@return nil
function M.clear_project_comments()
  local root = vim.fs.normalize(state.cfg.project_root or vim.fn.getcwd())
  local removed = 0
  state.with_persist_batch(function()
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(bufnr) and paths.is_normal_buffer(bufnr) then
        local path = paths.buffer_path(bufnr)
        if paths.in_project(path, root) then
          local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
          for _, m in ipairs(marks) do
            render.delete_comment(bufnr, m[1])
            state.remove_store_entry(path, m[1])
            removed = removed + 1
          end
        end
      end
    end
    -- Remove every remaining project path from the store: store-only files
    -- and orphan entries of loaded files must not survive the wipe.
    ---@type string[]
    local to_drop = {}
    for path, entries in pairs(state.store.files) do
      if paths.in_project(path, root) and #entries > 0 then
        removed = removed + #entries
        to_drop[#to_drop + 1] = path
        for _, entry in ipairs(entries) do
          state.forget_uid(entry.uid)
        end
      end
    end
    for _, path in ipairs(to_drop) do
      state.remove_store_path(path)
    end
    if removed > 0 then state.mark_dirty() end
  end)
  if removed == 0 then
    vim.notify('marginalis: no comments in this project', vim.log.levels.WARN)
    return
  end
  vim.notify(('marginalis: %d comment(s) removed'):format(removed))
end

--- Toggle visibility of the comment visuals in the current buffer.
--- Hidden comments keep their positions and still count for export/pick,
--- but are invisible and skipped by next/prev navigation.
---@return nil
function M.toggle_comments()
  local bufnr = vim.api.nvim_get_current_buf()
  if not paths.is_normal_buffer(bufnr) then
    vim.notify('marginalis: not a normal file buffer', vim.log.levels.WARN)
    return
  end
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
  if #marks == 0 then
    vim.notify('marginalis: no comments in this buffer', vim.log.levels.WARN)
    return
  end
  local any_hidden = false
  for _, m in ipairs(marks) do
    if state.hidden[m[1]] then
      any_hidden = true
      break
    end
  end
  -- Semantics: if anything is hidden, this press shows everything;
  -- otherwise (everything visible) it hides everything.
  local visible = any_hidden
  for _, m in ipairs(marks) do
    local payload = state.comment_data[m[1]]
    if payload then
      local line = m[2] + 1
      local end_line = effective_end_line(bufnr, line, payload)
      render.render_extmark(bufnr, m[1], line, end_line, payload.text, visible)
      if visible then
        state.hidden[m[1]] = nil
      else
        state.hidden[m[1]] = true
      end
    end
  end
  vim.notify(visible and 'marginalis: comments shown' or 'marginalis: comments hidden')
end


--- Sync live extmarks into the store (positions, anchors, self-healing).
---@return nil
local function sync_live_comments()
  state.with_persist_batch(function()
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(bufnr) and paths.is_normal_buffer(bufnr) then
        local path = paths.buffer_path(bufnr)
        local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
        for _, m in ipairs(marks) do
          local payload = state.comment_data[m[1]]
          if payload then
            local line = m[2] + 1
            local end_line = effective_end_line(bufnr, line, payload)
            if payload.line ~= line or payload.end_line ~= end_line then
              payload.line = line
              payload.end_line = end_line
            end
            local update_anchor = not state.unanchored[m[1]]
            local by_uid = state.store.index[path]
            if not update_anchor and not (by_uid and by_uid[m[1]]) then
              update_anchor = true
              state.unanchored[m[1]] = nil
            end
            -- Keep the store's positions in sync with the live extmarks
            -- (also re-creates entries lost from the store, self-healing).
            local created = state.sync_store_entry(path, bufnr, line, end_line,
              payload.text, m[1], update_anchor)
            if created then state.unanchored[m[1]] = nil end
          end
        end
      end
    end
  end)
end

--- Collect comments without mutating the store.
--- Loaded buffers are scanned via extmarks (positions always fresh), unloaded
--- files come from the persistence store. Hidden comments are included.
---@return MarginalisComment[]
local function collect_comments()
  ---@type MarginalisComment[]
  local comments = {}
  ---@type table<string, boolean>
  local seen_paths = {}
  local root = vim.fs.normalize(state.cfg.project_root or vim.fn.getcwd())

  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and paths.is_normal_buffer(bufnr) then
      local path = paths.buffer_path(bufnr)
      seen_paths[path] = true
      local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
      for _, m in ipairs(marks) do
        local payload = state.comment_data[m[1]]
        if payload then
          local line = m[2] + 1
          local end_line = effective_end_line(bufnr, line, payload)
          comments[#comments + 1] = {
            bufnr = bufnr,
            abspath = path,
            relpath = paths.to_relpath(path, root),
            line = line,
            end_line = end_line,
            text = payload.text,
            uid = m[1],
          }
        end
      end
    end
  end

  for path, entries in pairs(state.store.files) do
    if not seen_paths[path] then
      for _, e in ipairs(entries) do
        comments[#comments + 1] = {
          abspath = path,
          relpath = paths.to_relpath(path, root),
          line = e.line,
          end_line = e.end_line,
          text = e.text,
          uid = e.uid,
        }
      end
    end
  end

  -- Project scope: cfg.project_root. Comments whose file is outside the
  -- root are invisible to project-wide operations.
  ---@type MarginalisComment[]
  local scoped = {}
  for _, c in ipairs(comments) do
    if paths.in_project(c.abspath, root) then scoped[#scoped + 1] = c end
  end
  comments = scoped

  table.sort(comments, function(a, b)
    if a.abspath ~= b.abspath then return a.abspath < b.abspath end
    return a.line < b.line
  end)
  return comments
end

--- Collect every comment in the CURRENT PROJECT.
--- The persistence store is one global file for every reviewed project, but
--- the review buffer, picker, export, clipboard copy, and send-all represent
--- ONE project at a time — the directory nvim was opened in (cfg.project_root).
--- Syncs live extmarks into the store first (self-healing), then collects.
--- Returns a list sorted by path, then line:
---   { abspath, relpath, line, end_line, text, uid, bufnr? }
---@return MarginalisComment[]
function M.get_all_comments()
  sync_live_comments()
  return collect_comments()
end

--- Internal test hook: pure collection without syncing. Not public API.
---@return MarginalisComment[]
function M._collect_comments()
  return collect_comments()
end

--- Internal test hook: explicit live-to-store sync. Not public API.
---@return nil
function M._sync_live_comments()
  sync_live_comments()
end


-- Remove a comment object from live loaded buffer(s)/extmarks and the store.
-- Shared by :delete_comment (which notifies) and send-to-OpenCode cleanup.
---@param c MarginalisComment
---@return nil
local function delete_comment_object(c)
  ---@type table<integer, boolean>
  local seen = {}
  ---@param bufnr integer
  ---@return nil
  local function drop(bufnr)
    if seen[bufnr] then return end
    if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
      seen[bufnr] = true
      render.delete_comment(bufnr, c.uid)
    end
  end
  if type(c.bufnr) == 'number' then drop(c.bufnr) end
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if not seen[bufnr] and vim.api.nvim_buf_is_loaded(bufnr) and paths.is_normal_buffer(bufnr)
      and paths.buffer_path(bufnr) == c.abspath then
      drop(bufnr)
    end
  end
  state.forget_uid(c.uid)
  state.remove_store_entry(c.abspath, c.uid)
end

-- Delete a note after a successful async send only if it still matches the
-- snapshot that was sent (same uid and text). Notes edited or replaced while
-- hc was running are left alone.
---@param c MarginalisComment
---@return nil
local function delete_sent_comment(c)
  local payload = state.comment_data[c.uid]
  if payload ~= nil and payload.text ~= c.text then return end
  local by_uid = state.store.index[c.abspath]
  local entry = by_uid and by_uid[c.uid]
  if payload == nil and entry ~= nil and entry.text ~= c.text then return end
  delete_comment_object(c)
end

--- Send the note addressed by the cursor (anchor line or any line of its
--- range) to an OpenCode agent via Herdr. On successful delivery the note is
--- removed from the buffer and store.
---@return nil
function M.send_current_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  if not paths.is_normal_buffer(bufnr) then
    vim.notify('marginalis: not a normal file buffer', vim.log.levels.WARN)
    return
  end
  local line = vim.fn.line '.'
  local found = find_comment_for_cursor(bufnr, line)
  if not found then
    vim.notify('marginalis: no comment on line ' .. line, vim.log.levels.WARN)
    return
  end
  local id, payload, anchor_line = found.id, found.payload, found.anchor_line
  local path = paths.buffer_path(bufnr)
  local end_line = effective_end_line(bufnr, anchor_line, payload)
  local root = vim.fs.normalize(state.cfg.project_root or vim.fn.getcwd())
  ---@type MarginalisComment
  local comment = {
    bufnr = bufnr,
    abspath = path,
    relpath = paths.to_relpath(path, root),
    line = anchor_line,
    end_line = end_line,
    text = payload.text,
    uid = id,
  }
  herdr.send_text(export.format({ comment }, state.cfg), { comment }, delete_sent_comment)
end

--- Send every note in the current project to an OpenCode agent via Herdr.
--- On successful delivery the sent notes are removed from their buffers and
--- the store.
---@return nil
function M.send_all_comments()
  local comments = M.get_all_comments()
  if #comments == 0 then
    vim.notify('marginalis: no comments to send', vim.log.levels.WARN)
    return
  end
  herdr.send_text(export.format(comments, state.cfg), comments, delete_sent_comment)
end


---@param c MarginalisJumpTarget
---@return boolean ok
local function jump_to_comment(c)
  if c.bufnr and vim.api.nvim_buf_is_valid(c.bufnr) then
    for _, win in ipairs(vim.fn.win_findbuf(c.bufnr)) do
      vim.api.nvim_set_current_win(win)
      local ok = pcall(vim.api.nvim_win_set_cursor, win, { c.line, 0 })
      if ok then vim.cmd 'normal! zz' end
      return ok
    end
    local ok = pcall(vim.api.nvim_set_current_buf, c.bufnr)
    if not ok then
      vim.notify('marginalis: cannot open ' .. c.abspath, vim.log.levels.WARN)
      return false
    end
  else
    local ok = pcall(function() vim.cmd('edit ' .. vim.fn.fnameescape(c.abspath)) end)
    if not ok then
      vim.notify('marginalis: cannot open ' .. c.abspath, vim.log.levels.WARN)
      return false
    end
  end
  local ok = pcall(vim.api.nvim_win_set_cursor, 0, { c.line, 0 })
  if ok then vim.cmd 'normal! zz' end
  return ok
end

--- Delete a comment object (as returned by get_all_comments).
---@param c MarginalisComment
---@return nil
function M.delete_comment(c)
  delete_comment_object(c)
  vim.notify('marginalis: comment deleted')
end

---@param direction integer
---@return nil
local function jump_adjacent(direction)
  local bufnr = vim.api.nvim_get_current_buf()
  ---@type integer[]
  local lines = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})) do
    if not state.hidden[m[1]] then
      lines[#lines + 1] = m[2] + 1
    end
  end
  if #lines == 0 then
    vim.notify('marginalis: no comments in this buffer', vim.log.levels.WARN)
    return
  end
  table.sort(lines)
  local cursor = vim.fn.line '.'
  local target = direction > 0 and lines[1] or lines[#lines] -- wrap around
  if direction > 0 then
    for _, l in ipairs(lines) do
      if l > cursor then target = l break end
    end
  else
    for i = #lines, 1, -1 do
      if lines[i] < cursor then target = lines[i] break end
    end
  end
  vim.api.nvim_win_set_cursor(0, { target, 0 })
  vim.cmd 'normal! zz'
end

---@return nil
function M.next_comment() jump_adjacent(1) end

---@return nil
function M.prev_comment() jump_adjacent(-1) end


--- Reassign live comment uids that collide with the newly loaded store's
--- uids (e.g. after switching to another session's store whose uids start
--- at 1) so global sidecar tables and extmark ids stay unambiguous. Buffers
--- whose path has entries in the new store are skipped: restore will replace
--- their extmarks from the store. Must run BEFORE restore_buffer_comments.
---@return nil
function M.reassign_colliding_live_uids()
  local store_uids = state.store.uids
  ---@type table<integer, boolean>
  local busy = {}
  for uid in pairs(store_uids) do busy[uid] = true end

  ---@type MarginalisLiveUidItem[]
  local live = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and paths.is_normal_buffer(bufnr) then
      local path = paths.buffer_path(bufnr)
      if state.store.files[path] == nil then
        local marks = vim.api.nvim_buf_get_extmarks(bufnr, state.ns, 0, -1, {})
        for _, m in ipairs(marks) do
          local uid = m[1]
          local payload = state.comment_data[uid]
          if payload then
            busy[uid] = true
            live[#live + 1] = {
              bufnr = bufnr,
              uid = uid,
              row = m[2],
              payload = payload,
              hidden = state.hidden[uid] == true,
              unanchored = state.unanchored[uid] == true,
            }
          end
        end
      end
    end
  end

  for _, item in ipairs(live) do
    if store_uids[item.uid] ~= nil then
      local new_uid = state.alloc_uid()
      while busy[new_uid] do
        new_uid = state.alloc_uid()
      end
      busy[new_uid] = true
      local line = item.row + 1
      local end_line = effective_end_line(item.bufnr, line, item.payload)
      render.delete_comment(item.bufnr, item.uid)
      render.render_extmark(item.bufnr, new_uid, line, end_line,
        item.payload.text, not item.hidden)
      if item.hidden then state.hidden[new_uid] = true end
      if item.unanchored then state.unanchored[new_uid] = true end
    end
  end
end

M.jump_to_comment = jump_to_comment
M.find_comment_for_cursor = find_comment_for_cursor
M.find_comment_at_line = find_comment_at_line
M.restore_buffer_comments = restore_buffer_comments

return M
