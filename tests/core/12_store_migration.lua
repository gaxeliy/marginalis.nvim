-- ===========================================================================
-- Store rename migration: default marginalis.json falls back to legacy
-- marginalia.json once, writes the new store, then renames the old file to
-- marginalia.json.migrated. Explicit json_path / existing new store / corrupt
-- legacy / persist=false never migrate.
-- ===========================================================================
local function test_store_migration()
  vim.fn.chdir(DATA)
  local saved_xdg = vim.env.XDG_DATA_HOME

  -- 1. legacy-only default path: migrate, write new store, rename old
  local migration_root = DATA .. '/xdg_migration'
  vim.fn.delete(migration_root, 'rf')
  local migration_nvim_dir = migration_root .. '/nvim'
  local migration_proj = migration_root .. '/proj'
  vim.fn.mkdir(migration_nvim_dir, 'p')
  vim.fn.mkdir(migration_proj, 'p')
  vim.env.XDG_DATA_HOME = migration_root
  local migration_file = migration_proj .. '/demo.lua'
  write_file(migration_file, 'local a = 1\nlocal b = 2\n')
  local legacy_path = migration_nvim_dir .. '/marginalia.json'
  local new_path = migration_nvim_dir .. '/marginalis.json'
  local legacy_payload = vim.json.encode {
    version = 1,
    files = {
      [migration_file] = { { line = 2, end_line = 2, text = 'migrated note', anchor = 'local b = 2', uid = 7 } },
    },
  }
  write_file(legacy_path, legacy_payload)
  mg.setup { persist = true, project_root = migration_proj }
  assert(mg._config().json_path == new_path,
    'migration: default json_path is marginalis.json, got ' .. tostring(mg._config().json_path))
  assert(vim.fn.filereadable(new_path) == 1, 'migration: new store written')
  assert(vim.fn.filereadable(legacy_path) == 0, 'migration: old store renamed away')
  assert(vim.fn.filereadable(legacy_path .. '.migrated') == 1,
    'migration: old store marked .migrated')
  assert(read_raw(legacy_path .. '.migrated') == legacy_payload,
    'migration: .migrated preserves old bytes')
  local migrated_store = read_store(new_path)
  local migrated_entries = migrated_store and migrated_store.files[migration_file] or {}
  assert(#migrated_entries == 1 and migrated_entries[1].text == 'migrated note',
    'migration: entries copied to new store, got ' .. vim.inspect(migrated_entries))
  local migrated_collected = mg.get_all_comments()
  assert(#migrated_collected == 1 and migrated_collected[1].text == 'migrated note',
    'migration: migrated notes are visible')

  -- 2. new store already exists: legacy is ignored and untouched
  local existing_root = DATA .. '/xdg_migration_existing'
  vim.fn.delete(existing_root, 'rf')
  local existing_nvim = existing_root .. '/nvim'
  local existing_proj = existing_root .. '/proj'
  vim.fn.mkdir(existing_nvim, 'p')
  vim.fn.mkdir(existing_proj, 'p')
  vim.env.XDG_DATA_HOME = existing_root
  local existing_file = existing_proj .. '/demo.lua'
  write_file(existing_file, 'local x = 1\n')
  local existing_legacy = existing_nvim .. '/marginalia.json'
  local existing_new = existing_nvim .. '/marginalis.json'
  local existing_legacy_payload = vim.json.encode {
    version = 1,
    files = { [existing_file] = { { line = 1, end_line = 1, text = 'legacy note', anchor = 'local x = 1', uid = 1 } } },
  }
  local existing_new_payload = vim.json.encode {
    version = 1,
    files = { [existing_file] = { { line = 1, end_line = 1, text = 'new note', anchor = 'local x = 1', uid = 2 } } },
  }
  write_file(existing_legacy, existing_legacy_payload)
  write_file(existing_new, existing_new_payload)
  mg.setup { persist = true, project_root = existing_proj }
  local existing_collected = mg.get_all_comments()
  assert(#existing_collected == 1 and existing_collected[1].text == 'new note',
    'migration: existing new store wins over legacy, got ' .. vim.inspect(existing_collected))
  assert(vim.fn.filereadable(existing_legacy) == 1
      and read_raw(existing_legacy) == existing_legacy_payload,
    'migration: legacy untouched when new store exists')
  assert(vim.fn.filereadable(existing_legacy .. '.migrated') == 0,
    'migration: existing new store does not rename legacy')
  assert(read_raw(existing_new) == existing_new_payload,
    'migration: existing new store not rewritten')

  -- 3. explicit json_path: no fallback to the legacy default path
  local explicit_root = DATA .. '/xdg_migration_explicit'
  vim.fn.delete(explicit_root, 'rf')
  local explicit_nvim = explicit_root .. '/nvim'
  local explicit_proj = explicit_root .. '/proj'
  vim.fn.mkdir(explicit_nvim, 'p')
  vim.fn.mkdir(explicit_proj, 'p')
  vim.env.XDG_DATA_HOME = explicit_root
  local explicit_legacy = explicit_nvim .. '/marginalia.json'
  local explicit_json = explicit_root .. '/custom.json'
  write_file(explicit_legacy, vim.json.encode {
    version = 1,
    files = { [explicit_proj .. '/demo.lua'] = { { line = 1, end_line = 1, text = 'legacy note', anchor = 'local x = 1', uid = 1 } } },
  })
  mg.setup { persist = true, json_path = explicit_json, project_root = explicit_proj }
  assert(mg._config().json_path == explicit_json, 'migration: explicit json_path kept')
  assert(vim.fn.filereadable(explicit_json) == 0, 'migration: explicit path not populated')
  assert(vim.fn.filereadable(explicit_legacy) == 1
      and vim.fn.filereadable(explicit_legacy .. '.migrated') == 0,
    'migration: explicit path does not touch legacy default store')
  assert(#mg.get_all_comments() == 0, 'migration: explicit path does not read legacy store')

  -- 4. corrupt legacy: preserve bytes as .unreadable, do not create new store
  local corrupt_root = DATA .. '/xdg_migration_corrupt'
  vim.fn.delete(corrupt_root, 'rf')
  local corrupt_nvim = corrupt_root .. '/nvim'
  local corrupt_proj = corrupt_root .. '/proj'
  vim.fn.mkdir(corrupt_nvim, 'p')
  vim.fn.mkdir(corrupt_proj, 'p')
  vim.env.XDG_DATA_HOME = corrupt_root
  local corrupt_legacy = corrupt_nvim .. '/marginalia.json'
  local corrupt_new = corrupt_nvim .. '/marginalis.json'
  local corrupt_raw = '{ not valid json'
  write_file(corrupt_legacy, corrupt_raw)
  mg.setup { persist = true, project_root = corrupt_proj }
  assert(vim.fn.filereadable(corrupt_new) == 0, 'migration: corrupt legacy does not create new store')
  assert(vim.fn.filereadable(corrupt_legacy) == 1 and read_raw(corrupt_legacy) == corrupt_raw,
    'migration: corrupt legacy left in place')
  assert(vim.fn.filereadable(corrupt_legacy .. '.unreadable') == 1
      and read_raw(corrupt_legacy .. '.unreadable') == corrupt_raw,
    'migration: corrupt legacy bytes preserved as .unreadable')
  assert(#mg.get_all_comments() == 0, 'migration: corrupt legacy loads empty store')

  -- 5. persist=false: no cross-session state, no migration
  local nopersist_root = DATA .. '/xdg_migration_nopersist'
  vim.fn.delete(nopersist_root, 'rf')
  local nopersist_nvim = nopersist_root .. '/nvim'
  local nopersist_proj = nopersist_root .. '/proj'
  vim.fn.mkdir(nopersist_nvim, 'p')
  vim.fn.mkdir(nopersist_proj, 'p')
  vim.env.XDG_DATA_HOME = nopersist_root
  local nopersist_legacy = nopersist_nvim .. '/marginalia.json'
  local nopersist_new = nopersist_nvim .. '/marginalis.json'
  write_file(nopersist_legacy, vim.json.encode {
    version = 1,
    files = { [nopersist_proj .. '/demo.lua'] = { { line = 1, end_line = 1, text = 'persisted', anchor = 'x', uid = 1 } } },
  })
  mg.setup { persist = false, project_root = nopersist_proj }
  assert(vim.fn.filereadable(nopersist_new) == 0, 'migration: persist=false writes nothing')
  assert(vim.fn.filereadable(nopersist_legacy) == 1
      and vim.fn.filereadable(nopersist_legacy .. '.migrated') == 0,
    'migration: persist=false does not touch legacy store')
  assert(#mg.get_all_comments() == 0, 'migration: persist=false has no store entries')

  -- Clean break: old module path is gone
  assert(not pcall(require, 'marginalia'), 'rename: old require("marginalia") is removed')

  vim.env.XDG_DATA_HOME = saved_xdg
end
test_store_migration()

