-- Shared LuaCATS type declarations (no runtime code).

--- Raw JSON boundary value. Nested tables are validated field-by-field by
--- the parser that consumes them.
---@alias MarginalisJsonValue nil|boolean|number|string|userdata|table

---@class MarginalisComment
---@field bufnr? integer
---@field abspath string
---@field relpath string
---@field line integer
---@field end_line integer
---@field text string
---@field uid integer

---@class MarginalisCommentPayload
---@field text string
---@field line integer
---@field end_line integer

---@class MarginalisLocatedComment
---@field id integer
---@field payload MarginalisCommentPayload
---@field anchor_line integer

---@class MarginalisLiveUidItem
---@field bufnr integer
---@field uid integer
---@field row integer
---@field payload MarginalisCommentPayload
---@field hidden boolean
---@field unanchored boolean

---@class MarginalisStoreEntry
---@field line integer
---@field end_line integer
---@field text string
---@field anchor? string
---@field before? string[]
---@field after? string[]
---@field uid integer

---@class MarginalisStoreState
---@field files table<string, MarginalisStoreEntry[]>
---@field index table<string, table<integer, MarginalisStoreEntry>>
---@field uids table<integer, MarginalisStoreEntry>
---@field next_uid integer
---@field write_blocked boolean

---@class MarginalisJumpTarget
---@field abspath string
---@field line integer
---@field bufnr? integer

---@class MarginalisRuntimeCounts
---@field comments integer
---@field hidden integer
---@field unanchored integer
---@field range_marks integer
---@field buffer_uids integer

---@class MarginalisHerdrTarget
---@field address string
---@field tab? string
---@field where string
---@field cwd string
---@field status string

---@class MarginalisCodeContext
---@field before string[]
---@field code string[]
---@field after string[]

---@class MarginalisExportOptions
---@field include_code? boolean
---@field context_lines? integer

---@class MarginalisPreviewConfig
---@field on_hover? boolean
---@field border? string|table

---@class MarginalisConfig
---@field keymaps table<string, string|false>
---@field sign_text string
---@field range_marker string
---@field include_code boolean
---@field context_lines integer
---@field persist boolean
---@field json_path string
---@field project_root string
---@field preview MarginalisPreviewConfig|false
---@field telescope table|false

---@class MarginalisUserConfig
---@field keymaps? table<string, string|false>|false
---@field sign_text? string
---@field range_marker? string
---@field include_code? boolean
---@field context_lines? integer
---@field persist? boolean
---@field json_path? string
---@field project_root? string
---@field preview? MarginalisPreviewConfig|false
---@field telescope? table|false
