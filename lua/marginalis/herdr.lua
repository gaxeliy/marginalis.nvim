-- Send notes to OpenCode through the Herdr CLI (`hc`) bridge.
--
-- Uses:
--   HC_TERMINAL_ID -> hc get <self> -> herdr.space / herdr.tab labels
--   hc ls --label herdr.space=<space> -> candidates in the same space
--   hc get <candidate> -> labels, parent (skip sub-agents), live status
--   hc send <candidate> <text> -> paste + Enter in the agent's prompt
-- Only OpenCode agent terminals are considered. The current tab wins over
-- other tabs of the same space; other spaces are never searched. Ambiguous
-- matches open vim.ui.select.
local M = {}

local OPENCODE_AGENT = 'opencode'
local HC_TIMEOUT_MS = 10000

---@param res MarginalisJsonValue
---@return string? err
local function result_error(res)
  if type(res) ~= 'table' then return 'invalid hc result' end
  local code = res.code
  local signal = res.signal
  local ok_code = type(code) == 'number' and code == 0
  local ok_signal = signal == nil or (type(signal) == 'number' and signal == 0)
  if ok_code and ok_signal then return nil end
  if type(code) == 'number' and code == 124 then return 'hc timed out' end
  local msg = vim.trim(type(res.stderr) == 'string' and res.stderr or '')
  if msg ~= '' then return msg end
  if type(signal) == 'number' and signal ~= 0 then
    return 'hc terminated by signal ' .. tostring(signal)
  end
  return 'hc exited with code ' .. tostring(code)
end

---@param args string[]
---@param timeout? integer
---@return MarginalisJsonValue data
---@return string? reason
local function hc_json(args, timeout)
  local argv = { 'hc' }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local wait_ms = timeout or HC_TIMEOUT_MS
  if wait_ms < 1 then wait_ms = 1 end
  local ok, res = pcall(function()
    return vim.system(argv, { text = true, timeout = wait_ms }):wait()
  end)
  if not ok then return nil, tostring(res) end
  if type(res) ~= 'table' then return nil, 'hc returned no result' end
  local err = result_error(res)
  if err then return nil, err end
  local decoded_ok, data = pcall(vim.json.decode, res.stdout or '')
  if not decoded_ok then return nil, 'invalid JSON from hc ' .. tostring(args[1]) end
  return data
end

-- JSON null decodes to vim.NIL (truthy userdata), not nil.
---@param v MarginalisJsonValue
---@return boolean
function M.json_nil(v)
  return v == nil or v == vim.NIL
end

---@param ... MarginalisJsonValue
---@return string?
function M.first_string(...)
  for i = 1, select('#', ...) do
    local v = select(i, ...)
    if type(v) == 'string' and v ~= '' then return v end
  end
  return nil
end

-- Is terminal `t` a live OpenCode terminal other than the current one?
---@param t MarginalisJsonValue
---@param self_id string
---@return boolean
function M.is_terminal_candidate(t, self_id)
  if type(t) ~= 'table' then return false end
  local program = M.first_string(t.agent, t.app)
  local is_live = M.json_nil(t.state) or t.state == 'live'
  return type(t.address) == 'string' and t.address ~= '' and t.address ~= self_id
    and program == OPENCODE_AGENT and is_live
end

-- Returns { candidates } (same tab first, else other tabs of the same space)
-- or nil, reason. Candidates: { address, tab, where, cwd, status }.
---@return MarginalisHerdrTarget[]? targets
---@return string? reason
function M.resolve_targets()
  local self_id = vim.env.HC_TERMINAL_ID
  if not self_id or self_id == '' then
    return nil, 'not inside Herdr (HC_TERMINAL_ID is not set)'
  end
  -- One overall deadline bounds the sequential hc queries instead of
  -- freezing the UI for 10s per terminal.
  local deadline = vim.uv.now() + HC_TIMEOUT_MS
  ---@return integer? timeout
  local function remaining()
    local left = deadline - vim.uv.now()
    if left < 1 then return nil end
    return math.floor(left)
  end
  local t = remaining()
  if not t then return nil, 'timed out querying Herdr' end
  local own, err = hc_json({ 'get', self_id, '--json' }, t)
  if not own then return nil, 'cannot query Herdr (' .. tostring(err) .. ')' end
  if type(own) ~= 'table' then return nil, 'invalid Herdr context from hc get' end
  local labels = own.labels
  if type(labels) ~= 'table' then labels = {} end
  local space = M.first_string(labels['herdr.space'])
  local tab = M.first_string(labels['herdr.tab'])
  if not space or not tab then
    return nil, 'cannot determine the Herdr space/tab for ' .. self_id
  end
  t = remaining()
  if not t then return nil, 'timed out querying Herdr' end
  local listing, ls_err = hc_json({ 'ls', '--json', '--label', 'herdr.space=' .. space }, t)
  if not listing then return nil, 'cannot list Herdr terminals (' .. tostring(ls_err) .. ')' end
  if type(listing) ~= 'table' then return nil, 'Herdr returned no terminal list' end
  local terminals = listing.terminals
  if type(terminals) ~= 'table' then return nil, 'Herdr returned no terminal list' end

  ---@type MarginalisHerdrTarget[]
  local in_tab = {}
  ---@type MarginalisHerdrTarget[]
  local in_space = {}
  for _, t in ipairs(terminals) do
    if type(t) == 'table' and M.is_terminal_candidate(t, self_id) then
      local address = t.address
      if type(address) == 'string' then
        local dt = remaining()
        if not dt then return nil, 'timed out querying Herdr' end
        local detail = hc_json({ 'get', address, '--json' }, dt)
        if type(detail) == 'table' then
          -- Root terminals have "parent": null -> vim.NIL; sub-agents have
          -- a non-empty parent address and are not auto-targeted.
          local is_subagent = type(detail.parent) == 'string' and detail.parent ~= ''
          local detail_live = M.json_nil(detail.state) or detail.state == 'live'
          if not is_subagent and detail_live then
            local dlabels = detail.labels
            if type(dlabels) ~= 'table' then dlabels = {} end
            local dspace = M.first_string(dlabels['herdr.space'])
            local dtab = M.first_string(dlabels['herdr.tab'])
            if dspace == space then
              local fg = detail.foreground
              if type(fg) ~= 'table' then fg = {} end
              local status = 'unknown'
              local raw_status = detail.status
              if type(raw_status) == 'table' then
                status = M.first_string(raw_status.state, raw_status.app) or status
              else
                status = M.first_string(raw_status, t.status) or status
              end
              ---@type MarginalisHerdrTarget
              local candidate = {
                address = address,
                tab = dtab,
                where = M.first_string(t.where, address) or address,
                cwd = M.first_string(fg.cwd, detail.cwd, t.cwd) or '',
                status = status,
              }
              local list = (dtab ~= nil and dtab == tab) and in_tab or in_space
              list[#list + 1] = candidate
            end
          end
        end
      end
    end
  end
  local pool = #in_tab > 0 and in_tab or in_space
  if #pool == 0 then return nil, 'no OpenCode agent in this tab or space' end
  return pool
end

--- Send text to one target. `on_sent(comment)` is invoked for each comment
--- after a successful send; its failure does not abort cleanup of the rest.
---@param target MarginalisHerdrTarget
---@param text string
---@param comments MarginalisComment[]
---@param on_sent fun(c: MarginalisComment)
---@return nil
function M.send_terminal(target, text, comments, on_sent)
  local count = #comments
  local ok, err = pcall(vim.system, { 'hc', 'send', target.address, text },
    { text = true, timeout = HC_TIMEOUT_MS },
    function(res)
      vim.schedule(function()
        local send_err = result_error(res)
        if not send_err then
          -- The note is done once the agent has it: remove the sent notes
          -- (and only them) from buffers and the store, unless the snapshot
          -- changed while the async send was in flight.
          for _, c in ipairs(comments) do
            pcall(on_sent, c)
          end
          vim.notify(('marginalis: sent %d comment(s) to OpenCode (%s) and removed them')
            :format(count, target.address))
        else
          vim.notify(('marginalis: failed to send to OpenCode (%s): %s'):format(target.address, send_err),
            vim.log.levels.WARN)
        end
      end)
    end)
  if not ok then
    vim.notify('marginalis: failed to run hc: ' .. tostring(err), vim.log.levels.WARN)
  end
end

--- Resolve a target (prompting when ambiguous) and send `text`; `on_sent`
--- is called for each comment after successful delivery.
---@param text string
---@param comments MarginalisComment[]
---@param on_sent fun(c: MarginalisComment)
---@return nil
function M.send_text(text, comments, on_sent)
  local targets, err = M.resolve_targets()
  if not targets then
    vim.notify('marginalis: ' .. (err or 'unknown error'), vim.log.levels.WARN)
    return
  end
  if #targets == 1 then
    M.send_terminal(targets[1], text, comments, on_sent)
    return
  end
  vim.ui.select(targets, {
    prompt = 'Send to OpenCode:',
    format_item = function(c)
      return ('%s  [%s]  %s  (%s)'):format(c.where, c.status, c.cwd, c.address)
    end,
  }, function(choice)
    if choice then M.send_terminal(choice, text, comments, on_sent) end
  end)
end

return M
