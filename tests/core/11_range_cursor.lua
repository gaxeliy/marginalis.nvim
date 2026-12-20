-- ===========================================================================
-- Range notes are addressable from every line of their range (including the
-- last line where the note text hangs): edit/clear/send/preview use the note's
-- anchor line, while add_comment duplicate refusal stays anchor-only.
-- ===========================================================================
local function test_range_cursor_interactions()
  vim.fn.chdir(DATA)
  local range_dir = DATA .. '/range_cursor'
  vim.fn.delete(range_dir, 'rf')
  vim.fn.mkdir(range_dir, 'p')
  local range_store = DATA .. '/range_cursor_store.json'
  for _, suffix in ipairs({ '', '.bak', '.tmp', '.unreadable' }) do
    vim.fn.delete(range_store .. suffix)
  end
  local range_file = range_dir .. '/demo.lua'
  write_file(range_file, table.concat({
    'local l1 = 1',
    'local l2 = 2',
    'local l3 = 3',
    'local l4 = 4',
    'local l5 = 5',
    'local l6 = 6',
  }, '\n') .. '\n')
  mg.setup { persist = true, json_path = range_store, project_root = range_dir }
  vim.cmd('edit ' .. vim.fn.fnameescape(range_file))
  local range_buf = vim.api.nvim_get_current_buf()
  local range_rel = vim.fn.fnamemodify(range_file, ':t')

  local function add_note(text, first, last)
    vim.ui.input = function(_, cb) cb(text) end
    vim.api.nvim_win_set_cursor(0, { first, 0 })
    if last > first then
      vim.cmd(('normal! %dGV%dj'):format(first, last - first))
    end
    mg.add_comment()
  end
  local function marks_at()
    return #vim.api.nvim_buf_get_extmarks(range_buf, ns, 0, -1, {})
  end
  local function comments_by_text()
    local out = {}
    for _, c in ipairs(mg.get_all_comments()) do out[c.text] = c end
    return out
  end
  local function store_entries()
    mg.flush_store()
    local s = read_store(range_store)
    return s and s.files[range_file] or {}
  end
  local function preview_text_at(line)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    mg.preview_comment()
    local floats = float_windows()
    assert(#floats == 1, 'range cursor: preview opens at line ' .. line)
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(floats[1]), 0, -1, false)
    vim.cmd('doautocmd CursorMoved')
    assert(#float_windows() == 0, 'range cursor: preview closes on move')
    return table.concat(lines, '\n')
  end

  add_note('range body', 2, 4)
  assert(marks_at() == 1, 'range cursor: initial range note')

  -- add_comment duplicate guard remains anchor-only: a note can still be
  -- created on a line inside an existing range
  add_note('line4 note', 4, 4)
  local cs = comments_by_text()
  assert(marks_at() == 2 and cs['range body'] and cs['line4 note'],
    'range cursor: add inside an existing range still allowed')
  -- exact anchor note on line 4 wins over the covering range note
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  mg.clear_current_comment()
  cs = comments_by_text()
  assert(marks_at() == 1 and cs['range body'] and not cs['line4 note'],
    'range cursor: exact anchor note cleared at line 4, range untouched')

  -- edit from the last line keeps the original anchor and end_line
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  local real_input = vim.fn.input
  vim.fn.input = function() return 'range body edited' end
  mg.edit_comment()
  vim.fn.input = real_input
  cs = comments_by_text()
  local edited = cs['range body edited']
  assert(edited and edited.line == 2 and edited.end_line == 4,
    'range cursor: edit from last line keeps anchor/range, got ' .. vim.inspect(edited))
  local em = vim.api.nvim_buf_get_extmarks(range_buf, ns, 0, -1, {})
  assert(#em == 1 and em[1][2] + 1 == 2,
    'range cursor: anchor extmark stays at line 2 after edit, got ' .. vim.inspect(em))
  local se = store_entries()
  assert(#se == 1 and se[1].line == 2 and se[1].end_line == 4
      and se[1].text == 'range body edited',
    'range cursor: store keeps anchor/range after edit, got ' .. vim.inspect(se))

  -- preview from last and middle lines uses the anchor range in the header
  local prev_last = preview_text_at(4)
  assert(prev_last:find(range_rel .. ':2-4', 1, true),
    'range cursor: preview from last line uses anchor range, got ' .. prev_last)
  assert(prev_last:find('range body edited', 1, true),
    'range cursor: preview from last line shows note text')
  local prev_mid = preview_text_at(3)
  assert(prev_mid:find(range_rel .. ':2-4', 1, true),
    'range cursor: preview from middle line uses anchor range, got ' .. prev_mid)

  -- clear from the last line removes the range note and its store entry
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  mg.clear_current_comment()
  assert(marks_at() == 0, 'range cursor: clear from last line removes range note')
  assert(#store_entries() == 0, 'range cursor: cleared range note removed from store')

  -- overlapping ranges: nearest anchor above the cursor wins, boundaries
  -- inclusive, exact anchor notes still win
  add_note('outer note', 1, 5)
  add_note('inner note', 3, 6)
  local prev1 = preview_text_at(1)
  assert(prev1:find(range_rel .. ':1-5', 1, true) and prev1:find('outer note', 1, true),
    'range cursor: line 1 targets outer anchor, got ' .. prev1)
  local prev2 = preview_text_at(2)
  assert(prev2:find(range_rel .. ':1-5', 1, true) and prev2:find('outer note', 1, true),
    'range cursor: line 2 targets covering outer range, got ' .. prev2)
  local prev4 = preview_text_at(4)
  assert(prev4:find(range_rel .. ':3-6', 1, true) and prev4:find('inner note', 1, true),
    'range cursor: overlapping line 4 picks nearest anchor above, got ' .. prev4)
  local prev5 = preview_text_at(5)
  assert(prev5:find(range_rel .. ':3-6', 1, true) and prev5:find('inner note', 1, true),
    'range cursor: overlapping last line 5 picks inner range, got ' .. prev5)
  local prev6 = preview_text_at(6)
  assert(prev6:find(range_rel .. ':3-6', 1, true) and prev6:find('inner note', 1, true),
    'range cursor: inclusive end line 6 targets inner range, got ' .. prev6)
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  mg.clear_current_comment()
  cs = comments_by_text()
  assert(cs['outer note'] and not cs['inner note'],
    'range cursor: clear on overlapping line removes nearest anchor note')
end
test_range_cursor_interactions()

