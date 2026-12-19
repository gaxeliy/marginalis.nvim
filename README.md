# marginalis.nvim

Margin notes for code review in Neovim: leave comments anchored to code lines,
navigate between them, and export everything to the system clipboard as
ready-to-paste LLM context.

## Features

- Comments are extmarks: `virt_lines` below the target line (the review-tool
  convention — a note on line 1 stays visible) + a `⚑` sign in the signcolumn.
- Multi-line notes get a range marker: a muted tint under the whole range
  (`range_marker = 'tint'`, the default), `│` continuators in the signcolumn
  (`'signs'`, low priority so gitsigns/LSP always win a contested line), or
  both (`'both'`). The note TEXT hangs BELOW the range END (the review-thread
  convention — GitHub/VSCode-style: the tinted block stays contiguous, the
  note reads after it), and the tint covers the LAST line of the range too
  (`end_row` semantics are exclusive; fixing it means L29-37 reads L37 tinted).
- Comment payloads live in a Lua table keyed by the extmark id (the same approach
  `vim.diagnostic` uses; extmarks have no `user_data` field in the set_extmark API).
- Review buffer (`<leader>Rb`): every note listed in one editable scratch
  buffer — tweak the wording freely, then `gy` copies the (edited) review
  copy to the system clipboard. There is NO two-way sync: the canonical
  notes stay in the store and are untouched by review-buffer edits.
- Line ranges: use visual mode (`v` / `V`) before `<leader>Ra`. Multi-line
  notes are addressable from any line of their range: edit, clear, preview
  and send use the note's anchor line for rendering and export, while
  `add_comment` duplicate refusal still checks only the anchor line.
- Toggle comment visibility per buffer — clean reading, hidden notes still export.
- Floating preview of the note above the cursor (keybind, or `on_hover` via CursorHold).
- Optional JSON persistence: comments survive restarts and follow code edits
  (anchor = line number + anchor line's text + up to 3 lines of context
  before/after, searched across the whole file; context disambiguates
  duplicate lines, and ties go to the nearest match).
- Export to the `+` register in `path/to/file.ext:42 comment text` form, with
  the commented code (`include_code`) and optional ±N context lines (`context_lines`).
- Send notes to OpenCode through Herdr (`<leader>Rs` current note, `<leader>RS`
  all project notes): only OpenCode terminals in the current tab (preferred) or
  another tab of the same space are targeted; ambiguous choices open
  `vim.ui.select`. On successful delivery the sent notes are removed from
  buffers and the store; failed or cancelled sends keep them.
- Telescope picker with in-picker actions (`<CR>` jump, `d`/`<C-d>` delete,
  `e`/`<C-e>` edit) and a quickfix fallback when Telescope is absent.
- Works in regular buffers and [diffview.nvim](https://github.com/sindrets/diffview.nvim) review buffers.

## Install

vim-plug:

```vim
Plug 'gaxeliy/marginalis.nvim'
lua require('marginalis').setup {}
```

lazy.nvim:

```lua
{
  'gaxeliy/marginalis.nvim',
  opts = {},
}
```

nvim's built-in `vim.pack` (Neovim 0.12+):

```lua
vim.pack.add {
  -- pin to the 0.1.x release line (semver tags)
  { src = 'https://github.com/gaxeliy/marginalis.nvim', version = vim.version.range('0.1') },
}
require('marginalis').setup {}
```

Run `:checkhealth marginalis` to verify the environment (clipboard provider,
store writability, optional integrations). Full docs: `:help marginalis`.

## Default keymaps

| Keys         | Action                                           |
|--------------|--------------------------------------------------|
| `<leader>Ra` | add note (normal = current line, visual = range) |
| `<leader>Re` | edit note on the current line                    |
| `<leader>Rc` | clear note on the current line                   |
| `<leader>RC` | clear ALL notes in the current project           |
| `<leader>Rx` | export all notes to the clipboard                |
| `<leader>Rs` | send current note to OpenCode (Herdr) and remove it |
| `<leader>RS` | send ALL project notes to OpenCode (Herdr) and remove them |
| `<leader>Rp` | pick notes (Telescope / quickfix)                |
| `<leader>Rb` | review buffer: all notes in one editable place   |
| `<leader>Rt` | toggle note visibility in the current buffer     |
| `<leader>Rv` | floating preview of the note on the current line |
| `]R` / `[R`  | next / previous (visible) note in the buffer     |

`<leader>R` and `[R` leave common `<leader>g*`, `<leader>h*` (gitsigns),
`<leader>q*`, `<leader>s*`, `<leader>t*`, `<leader>u*` prefixes and `]c`/`[c`
free. Every mapping can be disabled by setting it to `false`.

## Setup options

```lua
require('marginalis').setup {
  keymaps = {
    add     = '<leader>Ra',
    edit    = '<leader>Re',
    clear   = '<leader>Rc',
    clear_all = '<leader>RC',
    export  = '<leader>Rx',
    send    = '<leader>Rs',
    send_all = '<leader>RS',
    pick    = '<leader>Rp',
    review  = '<leader>Rb',
    toggle  = '<leader>Rt',
    preview = '<leader>Rv',
    next    = ']R',
    prev    = '[R',
  },
  sign_text = '⚑',
  range_marker = 'tint',   -- multi-line note range: 'tint' (highlight under
                           -- the text, including the LAST line; 'end_row'
                           -- semantics are exclusive) | 'signs' ('│' in
                           -- the signcolumn, low priority) | 'both'
  include_code = false,  -- export appends the commented code lines ("  > ")
  context_lines = 0,     -- export adds ±N context lines ("  ~ ") and also the
                         -- commented code lines ("  > ") when > 0
  persist = true,
  json_path = nil,       -- default: stdpath('data')/marginalis.json
  project_root = nil,    -- project scope (default: the directory nvim was
                         -- opened in — captured once at setup, so later
                         -- :cd never silently rescopes it)
  preview = {
    on_hover = false,    -- open the floating preview on CursorHold
    border = 'rounded',
  },
  telescope = {},        -- overrides for pickers.new()
}
```

`include_code` and `preview.on_hover` are opt-in (off by default).

### Project scope

The store is **one global JSON** (comments keyed by absolute file path), but
every "work on one project at a time" feature is scoped to the *current
project* — the directory nvim was opened in (`project_root`, captured at
setup). Export, sending all notes (`<leader>RS`), the review buffer, the
picker, and `<leader>RC` only ever see notes whose files live under that
root: notes from other projects stay in the store but are invisible here and
can never be wiped by accident. Override the
root when the opened directory is not the project root (monorepos, `nvim
--cmd 'cd ...'`, session managers): `project_root = '/abs/path/to/root'`.
`]R` / `[R` navigate within the current buffer, which is inherently in-scope.

## Public API

```lua
local mg = require('marginalis')
mg.add_comment()
mg.edit_comment()
mg.clear_current_comment()
mg.toggle_comments()
mg.preview_comment()
mg.next_comment() / mg.prev_comment()
mg.pick_comments()
mg.export_to_clipboard()
mg.open_review() / mg.copy_review() / mg.close_review() -- review buffer
mg.send_current_comment()  -- send cursor-line note to OpenCode via Herdr; removes it on success
mg.send_all_comments()     -- send all project notes to OpenCode via Herdr; removes them on success
mg.delete_comment(comment) -- the object returned by get_all_comments
mg.get_all_comments()      -- current project only: { abspath, relpath, line, end_line, text, uid, bufnr? }
mg.clear_project_comments() -- wipe every note under project_root (the LLM cleanup button)
mg.flush_store()           -- synchronous store write (bypasses the debounce)
```

## Export format

```
lua/custom/plugins/diffview.lua:19 diffview_close should use a command
lua/custom/plugins/diffview.lua:20-25 this block duplicates the default config
```

With `include_code = true` each entry also gets the commented lines
(prefixed `  > `). With `context_lines = 2` each entry also gets two lines
of context around it (prefixed `  ~ `) **and** the commented code lines
(`  > `), even when `include_code = false`:

```
lua/marginalis/init.lua:88 namespace is created twice here
  ~ local cfg = vim.deepcopy(defaults)
  > local ns = vim.api.nvim_create_namespace('marginalis_comments')
  > local ns = vim.api.nvim_create_namespace('marginalis_comments')
  ~ -- namespace is created in setup()
```

## Send to OpenCode (Herdr)

Requires Herdr (desktop app) with `hc` available in `PATH` and Neovim running
inside a Herdr terminal (`$HC_TERMINAL_ID` is set). Notes are sent through the
Herdr bridge (`hc` CLI), so the target agent receives them as a pasted prompt
in its terminal. Run `:checkhealth marginalis` to see whether Herdr was
detected and `hc` is available.

Targeting:

- Only terminals whose Herdr-reported program/app is OpenCode are considered;
  shells, Claude Code, etc. are ignored.
- Only the current tab and other tabs of the current space are searched. The
  current tab wins; if the current tab has no OpenCode terminal, another tab
  of the same space is used. Other spaces are never searched.
- The Neovim terminal itself and sub-agents (`parent ~= nil`) are excluded.
- Exactly one candidate in the winning scope is used immediately; multiple
  candidates open `vim.ui.select` (Herdr location label, status, cwd,
  terminal address).
- If no OpenCode agent is found in the current tab/space, or Neovim is not
  inside Herdr, or `hc` fails, a warning is shown and nothing is sent or
  removed.

Sending uses the same format as `export_to_clipboard`: send-all sends the
project export, send-current sends just the cursor note's entry (both respect
`include_code` and `context_lines` when enabled). After a successful
`hc send`, the sent notes are removed from their buffers and the store.
Cancelling the picker or any failure keeps the notes untouched. `hc send`
refuses to type into a blocked agent unless forced; the plugin never forces
it — resolve the agent's dialog first.

## Persistence details

- File: `stdpath('data')/marginalis.json`, format `{"version":1,"files":{...}}`.
- One-time migration: if the default `marginalis.json` is absent and a legacy
  `marginalia.json` exists, its notes are loaded, written to
  `marginalis.json`, and the old file is renamed to `marginalia.json.migrated`.
  An explicitly configured `json_path` is used as is (no fallback), and an
  existing new store is never replaced by the legacy one.
- Writes are crash-safe: the new content is written to a `tmp` file, the
  previous content is **copied** to `.bak` (the live store file is never
  momentarily absent, and a directory-shaped path is never renamed), then
  the `tmp` file is renamed over the store. A write that cannot be
  finalized notifies the user instead of failing silently.
- Foreign/corrupt store shapes are ignored: the plugin loads an empty
  store, never crashes, and preserves the unreadable bytes as
  `<path>.unreadable` before the next save can replace them.
- Two concurrent nvim instances both writing the store: last write wins
  (documented limitation; entries are self-healing from live extmarks).
- Restore stores up to 3 trimmed context lines before and after the anchor.
  On reload the anchor line is searched across the whole buffer; matching
  context lines rank candidates, and ties pick the line closest to the stored
  position. Legacy entries without context fall back to whole-buffer anchor
  search.

## Testing

```bash
tests/run.sh        # PASS / SKIP / FAIL per suite, exit code 1 on failure
tests/matrix.sh     # the suite on pinned Neovim versions (portable builds,
                    # cached in ~/.cache — the system nvim is untouched)
tests/mutate.sh     # mutation testing: 55 targeted mutations must all be killed
```

`core` and `fuzz` always run headlessly (plugin only). `telescope` and
`diffview` suites run when the respective plugins are installed and print a
`WARNING ... skipping` line otherwise. `mutate.sh` applies one behavior-
breaking change at a time to the module and expects the core suite to fail —
a surviving mutation marks a behavior no test pins. Every module fix lands
together with the test that pins it.

CI runs `tests/run.sh` on a Neovim matrix (v0.10.4, v0.11.7, v0.12.5,
stable; nightly is allowed to fail) and `tests/mutate.sh` on stable.

## Requirements

- Neovim >= 0.10
- Telescope (optional). The quickfix fallback is used when telescope is
  missing or fails to start. Telescope's own Neovim requirement applies —
  e.g. telescope.nvim as of 2026 needs Neovim >= 0.11.7
- A clipboard provider for `+` (X11/Wayland: `xclip`/`wl-copy`; see `:checkhealth provider`)
- OpenCode + Herdr are optional: sending notes needs the `hc` CLI in `PATH`
  and Neovim running inside a Herdr terminal; everything else works without it.

## License

[MIT](LICENSE)
