-- ===========================================================================
-- PHASE 17: send notes to OpenCode via Herdr (hc CLI)
-- ===========================================================================
local function test_send_to_opencode()
local send_dir = DATA .. '/p17'
vim.fn.delete(send_dir, 'rf')
vim.fn.chdir(DATA)
vim.fn.mkdir(send_dir, 'p')
local send_file = send_dir .. '/demo.lua'
write_file(send_file, 'local a = 1\nlocal b = 2\nlocal c = 3\nlocal d = 4\n')
local send_store_path = DATA .. '/p17.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(send_store_path .. suffix)
end
mg.setup { persist = true, json_path = send_store_path, project_root = send_dir,
  include_code = false, context_lines = 0 }
vim.cmd('edit ' .. vim.fn.fnameescape(send_file))
local send_buf = vim.api.nvim_get_current_buf()

-- Re-create both fixture notes (line 2 and line 4). Sending removes the sent
-- notes, so every subtest starts from a full fixture.
local function seed_notes()
  vim.api.nvim_set_current_buf(send_buf)
  for _, c in ipairs(mg.get_all_comments()) do
    mg.delete_comment(c)
  end
  vim.ui.input = function(_, cb) cb('first note') end
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  mg.add_comment()
  vim.ui.input = function(_, cb) cb('second note') end
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  mg.add_comment()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  mg.flush_store()
end
seed_notes()
local send_relpath = vim.fn.fnamemodify(send_file, ':t')
local current_note_export = send_relpath .. ':2 first note'
local all_notes_export = send_relpath .. ':2 first note\n' .. send_relpath .. ':4 second note'
assert(vim.fn.maparg('<leader>Rs', 'n') ~= '', '17: send keymap registered')
assert(vim.fn.maparg('<leader>RS', 'n') ~= '', '17: send-all keymap registered')

local saved_terminal_env = vim.env.HC_TERMINAL_ID
local saved_system = vim.system
local saved_select = vim.ui.select
local saved_schedule = vim.schedule
local hc_calls, send_calls = {}, {}

local function stub_hc(own, terminals, details)
  hc_calls, send_calls = {}, {}
  vim.system = function(cmd, _opts, on_exit)
    hc_calls[#hc_calls + 1] = cmd
    local sub = cmd[2]
    local res
    if sub == 'get' and cmd[3] == 't2f' then
      res = { code = 0, stdout = vim.json.encode(own), stderr = '' }
    elseif sub == 'ls' then
      res = { code = 0, stdout = vim.json.encode { terminals = terminals }, stderr = '' }
    elseif sub == 'get' then
      local d = details[cmd[3]]
      if d then
        res = { code = 0, stdout = vim.json.encode(d), stderr = '' }
      else
        res = { code = 1, stdout = '', stderr = 'unknown terminal' }
      end
    elseif sub == 'send' then
      send_calls[#send_calls + 1] = { address = cmd[3], text = cmd[4] }
      res = { code = 0, stdout = '', stderr = '' }
    else
      res = { code = 1, stdout = '', stderr = 'unexpected hc ' .. tostring(sub) }
    end
    if on_exit then on_exit(res) end
    return { wait = function() return res end }
  end
  vim.schedule = function(fn) fn() end
end

local function fake_terminal(address, agent, where, extra)
  local t = { address = address, agent = agent, state = 'live', where = where or address, cwd = send_dir }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

local function fake_detail(address, space, tab, extra)
  local d = {
    address = address,
    state = 'live',
    -- Real `hc get --json` emits "parent": null for root terminals, which
    -- vim.json.decode turns into vim.NIL (truthy userdata), not nil.
    parent = vim.NIL,
    labels = { ['herdr.space'] = space, ['herdr.tab'] = tab },
    foreground = { cwd = send_dir, name = 'opencode' },
    status = { app = 'opencode', state = 'idle' },
  }
  for k, v in pairs(extra or {}) do d[k] = v end
  return d
end

local function forbid_chooser()
  vim.ui.select = function()
    error('unexpected chooser in an unambiguous send test')
  end
end

local own_terminal = {
  address = 't2f',
  state = 'live',
  labels = { ['herdr.space'] = 'spA', ['herdr.tab'] = 'tb1' },
  foreground = { cwd = send_dir, name = 'nvim' },
}
forbid_chooser()

-- 17a. current line has no note: warn before touching Herdr
seed_notes()
vim.env.HC_TERMINAL_ID = 't2f'
stub_hc(own_terminal, {}, {})
vim.api.nvim_win_set_cursor(0, { 3, 0 })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no comment on line 3', 1, true),
  '17a: send current without a note warns, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#hc_calls == 0 and #send_calls == 0, '17a: no hc call without a note')

-- 17b. not inside Herdr: warn, no child process
seed_notes()
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.env.HC_TERMINAL_ID = nil
stub_hc(own_terminal, {}, {})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('not inside Herdr', 1, true),
  '17b: missing HC_TERMINAL_ID warns, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#hc_calls == 0 and #send_calls == 0, '17b: no hc call outside Herdr')

-- 17c. single OpenCode in the same tab receives the current note export.
-- Own terminal, shell, Claude, sub-agent and another-space OpenCode are
-- present in the fixture and must all be skipped.
seed_notes()
vim.env.HC_TERMINAL_ID = 't2f'
local fake_terminals = {
  fake_terminal('t2f', 'opencode', 'self tab'),
  fake_terminal('tZ', 'zsh', 'shell tab'),
  fake_terminal('tB', 'claude', 'claude tab'),
  fake_terminal('tA', 'opencode', 'demo tab'),
  fake_terminal('tSub', 'opencode', 'sub tab'),
  fake_terminal('tOther', 'opencode', 'other tab'),
}
local fake_details = {
  tA = fake_detail('tA', 'spA', 'tb1'),
  tSub = fake_detail('tSub', 'spA', 'tb1', { parent = 'tA' }),
  tOther = fake_detail('tOther', 'spB', 'tb1'),
}
stub_hc(own_terminal, fake_terminals, fake_details)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17c: same-tab OpenCode sends silently, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1, '17c: one send, got ' .. #send_calls)
assert(send_calls[1].address == 'tA', '17c: target is tA, got ' .. tostring(send_calls[1].address))
assert(send_calls[1].text == current_note_export,
  '17c: current note export sent, got ' .. vim.inspect(send_calls[1].text))
local saw_ls_label = false
for _, cmd in ipairs(hc_calls) do
  if cmd[2] == 'ls' and cmd[3] == '--json' and cmd[4] == '--label'
    and cmd[5] == 'herdr.space=spA' then
    saw_ls_label = true
  end
end
assert(saw_ls_label, '17c: hc ls filtered by herdr.space label')
-- The sent note is removed; the other note stays in buffer and store.
local marks_after_current = vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {})
assert(#marks_after_current == 1 and marks_after_current[1][2] + 1 == 4,
  '17c: only the unsent note remains in the buffer, got ' .. vim.inspect(marks_after_current))
mg.flush_store()
local store_after_current = read_store(send_store_path)
local entries_after_current = store_after_current and store_after_current.files[send_file] or {}
assert(#entries_after_current == 1 and entries_after_current[1].line == 4,
  '17c: only the unsent note remains in the store, got ' .. vim.inspect(entries_after_current))

-- 17d. send-all sends every project note in the export format and removes all
seed_notes()
mg.export_to_clipboard()
local clipboard_text = vim.fn.getreg('+')
assert(clipboard_text == all_notes_export, '17d: clipboard export matches expected notes')
stub_hc(own_terminal, fake_terminals, fake_details)
reset_warnings()
mg.send_all_comments()
assert(#WARNINGS == 0, '17d: send-all sends silently, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1 and send_calls[1].address == 'tA', '17d: all notes sent to tA')
assert(send_calls[1].text == clipboard_text,
  '17d: all notes export sent, got ' .. vim.inspect(send_calls[1].text))
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 0,
  '17d: all sent notes removed from the buffer')
mg.flush_store()
local store_after_all = read_store(send_store_path)
local entries_after_all = store_after_all and store_after_all.files[send_file] or {}
assert(#entries_after_all == 0, '17d: all sent notes removed from the store')
send_calls = {}
reset_warnings()
mg.send_all_comments()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no comments to send', 1, true),
  '17d: send-all with no notes warns, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17d: send-all with no notes sends nothing')

-- 17e. own terminal appears as OpenCode: never targeted
seed_notes()
stub_hc(own_terminal, { fake_terminal('t2f', 'opencode', 'self tab') }, {})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no OpenCode agent in this tab or space', 1, true),
  '17e: own terminal skipped, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17e: nothing sent to self')

-- 17f. sub-agents (parent ~= nil) are not auto-targets
seed_notes()
stub_hc(own_terminal, { fake_terminal('tSub', 'opencode', 'sub tab') },
  { tSub = fake_detail('tSub', 'spA', 'tb1', { parent = 'tA' }) })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no OpenCode agent in this tab or space', 1, true),
  '17f: sub-agent skipped, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17f: nothing sent to a sub-agent')

-- 17g. Claude in the same tab and OpenCode in another space are ignored
seed_notes()
stub_hc(own_terminal, {
  fake_terminal('tB', 'claude', 'claude tab'),
  fake_terminal('tOther', 'opencode', 'other tab'),
}, {
  tB = fake_detail('tB', 'spA', 'tb1', { foreground = { cwd = send_dir, name = 'claude' } }),
  tOther = fake_detail('tOther', 'spB', 'tb1'),
})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('no OpenCode agent in this tab or space', 1, true),
  '17g: wrong space / non-OpenCode ignored, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17g: nothing sent across spaces or to Claude')

-- 17h. no OpenCode in this tab, one in another tab of the same space: use it
seed_notes()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'space tab') },
  { tA = fake_detail('tA', 'spA', 'tb2') })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17h: same-space other-tab agent accepted, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1 and send_calls[1].address == 'tA',
  '17h: other tab of same space targeted')
assert(send_calls[1].text == current_note_export, '17h: current note export sent')

-- 17h2. both a current-tab and another-tab OpenCode exist: current tab wins
seed_notes()
stub_hc(own_terminal, {
  fake_terminal('tT', 'opencode', 'current tab'),
  fake_terminal('tO', 'opencode', 'other tab'),
}, {
  tT = fake_detail('tT', 'spA', 'tb1'),
  tO = fake_detail('tO', 'spA', 'tb2'),
})
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17h2: same-tab preference sends silently, got ' .. vim.inspect(WARNINGS))
assert(#send_calls == 1 and send_calls[1].address == 'tT',
  '17h2: current-tab candidate wins over other tab, got ' .. tostring(send_calls[1] and send_calls[1].address))

-- 17i. two OpenCode agents in the same tab: chooser selects; cancel sends none
seed_notes()
local chooser_capture = {}
stub_hc(own_terminal, {
  fake_terminal('tE', 'opencode', 'tab E'),
  fake_terminal('tF', 'opencode', 'tab F'),
}, {
  tE = fake_detail('tE', 'spA', 'tb1'),
  tF = fake_detail('tF', 'spA', 'tb1'),
})
vim.ui.select = function(items, opts, on_choice)
  chooser_capture.items = items
  chooser_capture.opts = opts
  chooser_capture.formatted = {}
  for _, item in ipairs(items) do
    chooser_capture.formatted[#chooser_capture.formatted + 1] = opts.format_item(item)
  end
  on_choice(items[2])
end
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0, '17i: chooser selection sends silently, got ' .. vim.inspect(WARNINGS))
assert(chooser_capture.items and #chooser_capture.items == 2, '17i: chooser lists both candidates')
assert(chooser_capture.opts and chooser_capture.opts.prompt == 'Send to OpenCode:',
  '17i: chooser prompt set')
assert(chooser_capture.formatted[1]:find('tE', 1, true) and chooser_capture.formatted[2]:find('tF', 1, true),
  '17i: chooser labels include terminal addresses')
assert(#send_calls == 1 and send_calls[1].address == 'tF',
  '17i: selected candidate receives the note, got ' .. tostring(send_calls[1] and send_calls[1].address))
seed_notes()
send_calls = {}
local chooser_cancelled = false
vim.ui.select = function(_, _, on_choice)
  chooser_cancelled = true
  on_choice(nil)
end
reset_warnings()
mg.send_current_comment()
assert(chooser_cancelled and #send_calls == 0 and #WARNINGS == 0,
  '17i: cancelling the chooser sends nothing')
reset_warnings()
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 2,
  '17i: cancelling the chooser keeps both notes in the buffer')
mg.flush_store()
local store_after_cancel = read_store(send_store_path)
local entries_after_cancel = store_after_cancel and store_after_cancel.files[send_file] or {}
assert(#entries_after_cancel == 2, '17i: cancelling the chooser keeps both notes in the store')
forbid_chooser()

-- 17j. hc failure surfaces as a warning, sends nothing and keeps the notes
seed_notes()
vim.system = function(cmd, _opts, on_exit)
  hc_calls[#hc_calls + 1] = cmd
  local res = { code = 1, stdout = '', stderr = 'boom' }
  if on_exit then on_exit(res) end
  return { wait = function() return res end }
end
vim.schedule = function(fn) fn() end
send_calls = {}
hc_calls = {}
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 1 and WARNINGS[1]:find('cannot query Herdr', 1, true)
    and WARNINGS[1]:find('boom', 1, true),
  '17j: hc failure warns with detail, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#send_calls == 0, '17j: nothing sent after hc failure')
local saw_send_call = false
for _, cmd in ipairs(hc_calls) do
  if cmd[2] == 'send' then saw_send_call = true end
end
assert(not saw_send_call, '17j: hc send was not invoked after query failure')
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 2,
  '17j: failed query keeps both notes')
mg.flush_store()
local store_after_query_fail = read_store(send_store_path)
local entries_after_query_fail = store_after_query_fail and store_after_query_fail.files[send_file] or {}
assert(#entries_after_query_fail == 2, '17j: failed query keeps both store entries')

-- 17k. hc send failure (e.g. blocked agent) warns with stderr detail and
-- keeps the notes (nothing is removed unless delivery succeeded)
seed_notes()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
local base_system = vim.system
vim.system = function(cmd, opts, on_exit)
  if cmd[2] == 'send' then
    send_calls[#send_calls + 1] = { address = cmd[3], text = cmd[4] }
    local res = { code = 1, stdout = '', stderr = 'blocked: resolve the dialog first' }
    if on_exit then on_exit(res) end
    return { wait = function() return res end }
  end
  return base_system(cmd, opts, on_exit)
end
reset_warnings()
mg.send_current_comment()
assert(#send_calls == 1, '17k: send attempted')
assert(#WARNINGS == 1 and WARNINGS[1]:find('failed to send to OpenCode', 1, true)
    and WARNINGS[1]:find('blocked', 1, true),
  '17k: send failure warns with stderr, got ' .. vim.inspect(WARNINGS))
reset_warnings()
assert(#vim.api.nvim_buf_get_extmarks(send_buf, ns, 0, -1, {}) == 2,
  '17k: failed send keeps both notes in the buffer')
mg.flush_store()
local store_after_failed_send = read_store(send_store_path)
local entries_after_failed_send = store_after_failed_send and store_after_failed_send.files[send_file] or {}
assert(#entries_after_failed_send == 2, '17k: failed send keeps both notes in the store')

-- 17l. send text respects include_code (same export formatter as clipboard)
seed_notes()
mg.setup { persist = true, json_path = send_store_path, project_root = send_dir,
  include_code = true, context_lines = 0 }
seed_notes()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
reset_warnings()
mg.send_current_comment()
assert(#WARNINGS == 0 and #send_calls == 1, '17l: include_code send succeeds')
assert(send_calls[1].text:find('  > local b = 2', 1, true),
  '17l: sent note includes commented code line, got ' .. vim.inspect(send_calls[1].text))

-- 17m. range note addressed from its last line exports the full anchor
-- range and removes the note after successful delivery
local range_send_store = DATA .. '/send_range_store.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(range_send_store .. suffix)
end
local range_send_file = send_dir .. '/range_send.lua'
write_file(range_send_file,
  'local s1 = 1\nlocal s2 = 2\nlocal s3 = 3\nlocal s4 = 4\nlocal s5 = 5\n')
mg.setup { persist = true, json_path = range_send_store, project_root = send_dir,
  include_code = false, context_lines = 0 }
vim.cmd('edit ' .. vim.fn.fnameescape(range_send_file))
local range_send_buf = vim.api.nvim_get_current_buf()
vim.ui.input = function(_, cb) cb('range send note') end
vim.cmd('normal! 2GV2j')
mg.add_comment()
mg.flush_store()
vim.api.nvim_win_set_cursor(0, { 4, 0 })
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
reset_warnings()
mg.send_current_comment()
local range_send_rel = vim.fn.fnamemodify(range_send_file, ':t')
assert(#WARNINGS == 0 and #send_calls == 1, '17m: range send succeeds')
assert(send_calls[1].text == range_send_rel .. ':2-4 range send note',
  '17m: full anchor range exported from last line, got ' .. vim.inspect(send_calls[1].text))
assert(#vim.api.nvim_buf_get_extmarks(range_send_buf, ns, 0, -1, {}) == 0,
  '17m: sent range note removed')
mg.flush_store()
local store_after_range = read_store(range_send_store)
local entries_after_range = store_after_range and store_after_range.files[range_send_file] or {}
assert(#entries_after_range == 0, '17m: sent range note removed from store')

-- 17n. hc send has a timeout and a timed-out send keeps the notes
local timeout_store = DATA .. '/send_timeout_store.json'
for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
  vim.fn.delete(timeout_store .. suffix)
end
local timeout_file = send_dir .. '/send_timeout.lua'
write_file(timeout_file, 'local t1 = 1\nlocal t2 = 2\nlocal t3 = 3\n')
mg.setup { persist = true, json_path = timeout_store, project_root = send_dir,
  include_code = false, context_lines = 0 }
vim.cmd('edit ' .. vim.fn.fnameescape(timeout_file))
local timeout_buf = vim.api.nvim_get_current_buf()
vim.ui.input = function(_, cb) cb('timeout note') end
vim.api.nvim_win_set_cursor(0, { 2, 0 })
mg.add_comment()
mg.flush_store()
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
local base_timeout_system = vim.system
local seen_timeout_opts = nil
vim.system = function(cmd, opts, on_exit)
  if cmd[2] == 'send' then
    seen_timeout_opts = opts
    send_calls[#send_calls + 1] = { address = cmd[3], text = cmd[4] }
    local res = { code = 124, signal = 15, stdout = '', stderr = '' }
    if on_exit then on_exit(res) end
    return { wait = function() return res end }
  end
  return base_timeout_system(cmd, opts, on_exit)
end
reset_warnings()
mg.send_current_comment()
assert(#send_calls == 1, '17n: send attempted')
assert(type(seen_timeout_opts) == 'table' and type(seen_timeout_opts.timeout) == 'number'
    and seen_timeout_opts.timeout > 0 and seen_timeout_opts.text == true,
  '17n: hc send passes a positive timeout option: ' .. vim.inspect(seen_timeout_opts))
assert(#WARNINGS == 1 and WARNINGS[1]:find('failed to send to OpenCode', 1, true)
    and WARNINGS[1]:find('timed out', 1, true),
  '17n: timed-out send warns with a timeout reason, got ' .. vim.inspect(WARNINGS))
assert(#vim.api.nvim_buf_get_extmarks(timeout_buf, ns, 0, -1, {}) == 1,
  '17n: timed-out send keeps the note in the buffer')

-- 17o. snapshot guard: a note edited while the async send is in flight is
-- not deleted when the old snapshot is reported as delivered
vim.system = base_timeout_system
stub_hc(own_terminal, { fake_terminal('tA', 'opencode', 'demo tab') },
  { tA = fake_detail('tA', 'spA', 'tb1') })
local pending_send_exit
local base_snapshot_system = vim.system
vim.system = function(cmd, opts, on_exit)
  if cmd[2] == 'send' then
    pending_send_exit = on_exit
    return { wait = function() return { code = 0, stdout = '', stderr = '' } end }
  end
  return base_snapshot_system(cmd, opts, on_exit)
end
vim.api.nvim_set_current_buf(timeout_buf)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
reset_warnings()
mg.send_current_comment()
assert(pending_send_exit ~= nil, '17o: async send callback captured')
local real_input_snapshot = vim.fn.input
vim.fn.input = function() return 'edited while sending' end
mg.edit_comment()
vim.fn.input = real_input_snapshot
pending_send_exit({ code = 0, stdout = '', stderr = '' })
local kept_edited = false
for _, c in ipairs(mg.get_all_comments()) do
  if c.text == 'edited while sending' then kept_edited = true end
end
assert(kept_edited, '17o: note edited while sending must be kept')
assert(#vim.api.nvim_buf_get_extmarks(timeout_buf, ns, 0, -1, {}) == 1,
  '17o: edited note still rendered in the buffer')

vim.system = saved_system
vim.ui.select = saved_select
vim.schedule = saved_schedule
vim.env.HC_TERMINAL_ID = saved_terminal_env
end
test_send_to_opencode()

