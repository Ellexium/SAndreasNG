
-- ELLEXIUM ORBIT PRESETS
-- Built-in presets live in the mod folder. Custom presets live in user settings.
-- Loading a preset is intentionally NOT a patch over current settings:
--   settings.lua defaults + preset overrides = current settings JSON

local M = {}

local BUILTIN_FOLDER = 'ellexiumOrbitPresetsBuiltIn'
local CUSTOM_FOLDER = 'settings/ellexium/ellexiumOrbitPresets'
local PRESET_KIND = 'ellexiumOrbitPreset'
local PRESET_VERSION = 1
local AUTHOR_CACHE_FILENAME = '_preset_author_cache.json'

M.BUILTIN_FOLDER = BUILTIN_FOLDER
M.CUSTOM_FOLDER = CUSTOM_FOLDER
M.PRESET_KIND = PRESET_KIND
M.PRESET_VERSION = PRESET_VERSION
M.AUTHOR_CACHE_FILENAME = AUTHOR_CACHE_FILENAME

local function safeNumber(v, fallback)
  v = tonumber(v)
  if v == nil then return fallback end
  return v
end

local function shallowCopy(src)
  local out = {}
  for k, v in pairs(src or {}) do
    out[k] = v
  end
  return out
end

local function tableCount(t)
  local count = 0
  for _, _ in pairs(t or {}) do
    count = count + 1
  end
  return count
end

local function trim(value)
  return tostring(value or ''):gsub('^%s+', ''):gsub('%s+$', '')
end

local function safeFileToken(value)
  local s = trim(value)
  s = s:gsub('[^%w%-%_%. ]+', '_')
  s = s:gsub('%s+', '_')
  s = s:gsub('_+', '_')
  s = s:gsub('^_+', ''):gsub('_+$', '')
  if s == '' then s = 'preset' end
  return s
end

local function presetNameValidationError(value)
  local s = trim(value)

  if s == '' then
    return 'Preset name is required.'
  end

  if s:find('[%c]') then
    return 'Preset names cannot use control characters.'
  end

local illegal = s:match('[<>:"/\\|%?%*]')

  if illegal then
    return 'Preset names cannot use this character: ' .. illegal
  end

  if s == '.' or s == '..' then
    return 'Preset name cannot be just dots.'
  end

  if s:match('^[%.%s]+$') then
    return 'Preset name needs at least one normal character.'
  end

  if s:match('[%.%s]$') then
    return 'Preset name cannot end with a space or dot.'
  end

  local lower = s:lower()
  local stem = lower:match('^([^%.]+)') or lower
  if stem == 'con' or stem == 'prn' or stem == 'aux' or stem == 'nul'
      or stem:match('^com[1-9]$') or stem:match('^lpt[1-9]$') then
    return 'Preset name cannot use a reserved Windows name like CON, PRN, AUX, NUL, COM1, or LPT1.'
  end

  return nil
end

local function authorValidationError(value)
  local s = trim(value)

  -- Author is optional, but if the user types one, keep it clean enough that it
  -- cannot create weird UI/status output or poison saved preset metadata.
  if s == '' then
    return nil
  end

  if s:find('[%c]') then
    return 'Author names cannot use control characters.'
  end

  local illegal = s:match('[<>:"/\\|%?%*]')

  if illegal then
    return 'Author names cannot use this character: ' .. illegal
  end

  return nil
end

local function ensureJsonExt(name)
  name = safeFileToken(name)
  if not name:lower():match('%.json$') then
    name = name .. '.json'
  end
  return name
end

local function baseName(path)
  local s = tostring(path or '')
  s = s:gsub('\\', '/')
  return s:match('([^/]+)$') or s
end

local function displayNameFromFile(fileName)
  local s = tostring(fileName or ''):gsub('%.json$', '')
  s = s:gsub('_+', ' '):gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
  return s ~= '' and s or tostring(fileName or 'Preset')
end

local function joinPath(folder, fileName)
  return tostring(folder or '') .. '/' .. tostring(fileName or '')
end

local function ensureFolder(path)
  pcall(function()
    if FS and FS.directoryCreate then
      FS:directoryCreate(path)
    end
  end)
end

local function readJson(path)
  local ok, data = pcall(function()
    if jsonReadFile then
      return jsonReadFile(path)
    end
    return nil
  end)

  if ok and type(data) == 'table' then
    return data, nil
  end

  return nil, 'Could not parse JSON. Check commas, brackets, and quotes.'
end

local function writeJson(path, data)
  local ok = pcall(function()
    if jsonWriteFile then
      jsonWriteFile(path, data, true)
    elseif writeFile and jsonEncode then
      writeFile(path, jsonEncode(data, true))
    else
      error('No JSON writer available')
    end
  end)

  return ok == true
end

local function authorCachePath()
  return joinPath(CUSTOM_FOLDER, AUTHOR_CACHE_FILENAME)
end

local function readAuthorPreferences()
  local data = readJson(authorCachePath())

  if type(data) ~= 'table' then
    return { lastAuthor = '' }
  end

  return {
    lastAuthor = trim(data.lastAuthor or data.author or '')
  }
end

local function writeAuthorPreferences(author)
  author = trim(author)

  if author == '' then
    return false
  end

  ensureFolder(CUSTOM_FOLDER)

  return writeJson(authorCachePath(), {
    kind = 'ellexiumOrbitPresetPreferences',
    version = 1,
    lastAuthor = author,
    updatedAt = os and os.date and os.date('%Y-%m-%dT%H:%M:%S') or tostring(realtime or 0)
  })
end

local function pathExists(path)
  local exists = false

  pcall(function()
    if FS and FS.fileExists then
      exists = FS:fileExists(path) == true
    end
  end)

  if exists == true then
    return true
  end

  pcall(function()
    if _G and _G.fileExists then
      exists = _G.fileExists(path) == true
    end
  end)

  if exists == true then
    return true
  end

  pcall(function()
    if readFile then
      local data = readFile(path)
      exists = data ~= nil
    end
  end)

  return exists == true
end

local function removeFile(path)
  local removed = false

  local existedBefore = pathExists(path)

  pcall(function()
    if FS and FS.removeFile then
      local result = FS:removeFile(path)
      -- Some BeamNG builds return nil even when the delete succeeds. Treat a
      -- non-error call as a possible success, then verify below.
      removed = result == true or removed
    end
  end)

  pcall(function()
    if FS and FS.remove then
      local result = FS:remove(path)
      removed = result == true or removed
    end
  end)

  pcall(function()
    if deleteFile then
      local result = deleteFile(path)
      removed = result == true or removed
    end
  end)

  pcall(function()
    if os and os.remove then
      local result = os.remove(path)
      removed = result == true or removed
    end
  end)

  -- The important thing for the UI is whether the preset is gone. If the file
  -- existed before and no longer exists, report success even if the delete API
  -- returned nil/false. If it did not exist before, also treat that as gone so
  -- the UI can refresh the list instead of showing a scary false failure.
  if pathExists(path) ~= true then
    return true
  end

  return removed == true or existedBefore ~= true
end

local function normalizeFindFilesResult(raw)
  local out = {}

  if type(raw) ~= 'table' then
    return out
  end

  for _, value in pairs(raw) do
    if type(value) == 'string' and value:lower():match('%.json$') then
      table.insert(out, value)
    end
  end

  table.sort(out)
  return out
end

local function findJsonFiles(folder)
  local files = {}

  local attempts = {
    function()
      if FS and FS.findFiles then
        return FS:findFiles(folder, '*.json', 0, true, false)
      end
    end,
    function()
      if FS and FS.findFiles then
        return FS:findFiles(folder, '*.json', -1, true, false)
      end
    end,
    function()
      if FS and FS.findFiles then
        return FS:findFiles(folder, '*.json', 0)
      end
    end,
    function()
      if FS and FS.findFiles then
        return FS:findFiles(folder, '*.json')
      end
    end
  }

  for _, attempt in ipairs(attempts) do
    local ok, result = pcall(attempt)
    if ok then
      files = normalizeFindFilesResult(result)
      if #files > 0 then
        break
      end
    end
  end

  local out = {}
  for _, path in ipairs(files) do
    local fileName = baseName(path)

    if fileName ~= AUTHOR_CACHE_FILENAME then
      table.insert(out, {
      fileName = fileName,
      path = tostring(path):find('/', 1, true) and tostring(path) or joinPath(folder, fileName)
      })
    end
  end

  table.sort(out, function(a, b)
    return tostring(a.fileName) < tostring(b.fileName)
  end)

  return out
end

local function settingTypeFor(orbitSettings, key)
  if orbitSettings and orbitSettings.getSettingType then
    local t = orbitSettings.getSettingType(key, nil)
    if t ~= nil and t ~= '' then return tostring(t) end
  end

  local defaultValue = orbitSettings and orbitSettings.DEFAULTS and orbitSettings.DEFAULTS[key]
  if type(defaultValue) == 'boolean' then return 'switch' end
  if type(defaultValue) == 'number' then return 'number' end
  return 'text'
end

local function coercePresetValue(orbitSettings, key, value)
  local defaults = orbitSettings.DEFAULTS or {}
  local ranges = orbitSettings.RANGES or {}

  if defaults[key] == nil then
    return nil, false, 'Unknown setting ignored: ' .. tostring(key)
  end

  local settingType = settingTypeFor(orbitSettings, key)
  local defaultValue = defaults[key]

  if settingType == 'switch' then
    if type(value) == 'boolean' then
      return value, true, nil
    end

    if value == 1 or value == '1' or value == 'true' or value == 'True' or value == 'enabled' or value == 'Enabled' then
      return true, true, 'Switch value coerced: ' .. tostring(key)
    end

    if value == 0 or value == '0' or value == 'false' or value == 'False' or value == 'disabled' or value == 'Disabled' then
      return false, true, 'Switch value coerced: ' .. tostring(key)
    end

    return nil, false, 'Invalid switch value skipped: ' .. tostring(key)
  end

  if settingType == 'number' then
    local n = tonumber(value)

    if n == nil then
      return nil, false, 'Invalid number skipped: ' .. tostring(key)
    end

    local out = n
    local range = ranges[key] or {}
    local minV = tonumber(range.min)
    local maxV = tonumber(range.max)
    local warning = nil

    if minV ~= nil and out < minV then
      out = minV
      warning = 'Number value clamped: ' .. tostring(key)
    end

    if maxV ~= nil and out > maxV then
      out = maxV
      warning = 'Number value clamped: ' .. tostring(key)
    end

    return out, true, warning
  end

  if value == nil then
    return tostring(defaultValue or ''), true, 'Text value was nil and defaulted: ' .. tostring(key)
  end

  if type(value) ~= 'string' then
    return tostring(value), true, 'Text value coerced: ' .. tostring(key)
  end

  return value, true, nil
end

local function normalizePresetData(path, source, fileName, data)
  if type(data) ~= 'table' then
    return {
      source = source,
      fileName = fileName,
      path = path,
      name = displayNameFromFile(fileName),
      valid = false,
      status = 'invalid',
      message = 'Could not parse JSON.',
      warnings = {},
      errors = { 'Could not parse JSON.' },
      canDelete = source == 'custom'
    }
  end

  local warnings = {}
  local errors = {}
  local settingsTable = nil

  if data.kind ~= nil and tostring(data.kind) ~= PRESET_KIND then
    table.insert(warnings, 'Unexpected kind: ' .. tostring(data.kind))
  end

  if type(data.settings) == 'table' then
    settingsTable = data.settings
  else
    -- Backward/tiny-preset fallback: allow raw setting tables, but warn.
    local rawCandidate = {}
    for k, v in pairs(data) do
      if k ~= 'kind' and k ~= 'version' and k ~= 'name' and k ~= 'description' and k ~= 'author' and k ~= 'tags' and k ~= 'createdAt' and k ~= 'updatedAt' then
        rawCandidate[k] = v
      end
    end

    if tableCount(rawCandidate) > 0 then
      settingsTable = rawCandidate
      table.insert(warnings, 'Preset has no settings object. Treated top-level setting keys as a legacy preset.')
    end
  end

  if type(settingsTable) ~= 'table' then
    table.insert(errors, 'Missing settings object.')
    settingsTable = {}
  end

  local status = #errors > 0 and 'invalid' or (#warnings > 0 and 'warning' or 'valid')
  local name = trim(data.name or '')

  if name == '' then
    name = displayNameFromFile(fileName)
    table.insert(warnings, 'Missing display name. Using file name.')
    if status == 'valid' then status = 'warning' end
  end

  return {
    source = source,
    fileName = fileName,
    path = path,
    name = name,
    description = tostring(data.description or ''),
    author = tostring(data.author or ''),
    version = data.version or 1,
    valid = #errors == 0,
    status = status,
    message = (#errors > 0 and errors[1]) or (#warnings > 0 and warnings[1]) or 'Ready.',
    warnings = warnings,
    errors = errors,
    warningCount = #warnings,
    errorCount = #errors,
    settingCount = tableCount(settingsTable),
    canDelete = source == 'custom'
  }
end

local function validateSettingsForLoad(orbitSettings, settingsTable)
  local validSettings = {}
  local warnings = {}
  local errors = {}

  for key, value in pairs(settingsTable or {}) do
    local coerced, ok, warning = coercePresetValue(orbitSettings, key, value)

    if ok == true then
      validSettings[key] = coerced
      if warning then
        table.insert(warnings, warning)
      end
    else
      table.insert(warnings, warning or ('Skipped setting: ' .. tostring(key)))
    end
  end

  return validSettings, warnings, errors
end

local function readPresetRecord(source, fileName)
  local folder = source == 'builtin' and BUILTIN_FOLDER or CUSTOM_FOLDER
  local safeName = baseName(fileName)
  local path = joinPath(folder, safeName)
  local data, readError = readJson(path)
  local record = normalizePresetData(path, source, safeName, data)

  if readError and record.valid ~= true then
    record.message = readError
    record.errors = { readError }
    record.errorCount = 1
  end

  return record, data
end

function M.list(orbitSettings)
  ensureFolder(CUSTOM_FOLDER)

  local result = {
    ok = true,
    kind = 'ellexiumOrbitPresetList',
    version = PRESET_VERSION,
    builtinFolder = BUILTIN_FOLDER,
    customFolder = CUSTOM_FOLDER,
    preferences = readAuthorPreferences(),
    presets = {},
    builtin = {},
    custom = {}
  }

  local sources = {
    { source = 'builtin', folder = BUILTIN_FOLDER },
    { source = 'custom', folder = CUSTOM_FOLDER }
  }

  for _, src in ipairs(sources) do
    local files = findJsonFiles(src.folder)

    for _, file in ipairs(files) do
      local data = readJson(file.path)
      local record = normalizePresetData(file.path, src.source, file.fileName, data)

      if record.valid == true and type(data) == 'table' then
        local settingsTable = type(data.settings) == 'table' and data.settings or data
        local validSettings, validationWarnings = validateSettingsForLoad(orbitSettings, settingsTable)
        record.validSettingCount = tableCount(validSettings)

        if #validationWarnings > 0 then
          for _, warning in ipairs(validationWarnings) do
            table.insert(record.warnings, warning)
          end
          record.warningCount = #record.warnings
          if record.status == 'valid' then
            record.status = 'warning'
            record.message = validationWarnings[1]
          end
        end
      end

      table.insert(result.presets, record)
      if src.source == 'builtin' then
        table.insert(result.builtin, record)
      else
        table.insert(result.custom, record)
      end
    end
  end

  return result
end

function M.load(orbitSettings, source, fileName)
  source = tostring(source or '') == 'builtin' and 'builtin' or 'custom'
  fileName = baseName(fileName)

  local record, data = readPresetRecord(source, fileName)

  if record.valid ~= true then
    return {
      ok = false,
      source = source,
      fileName = fileName,
      preset = record,
      error = record.message or 'Invalid preset file.'
    }
  end

  local settingsTable = type(data.settings) == 'table' and data.settings or data
  local presetSettings, warnings = validateSettingsForLoad(orbitSettings, settingsTable)

  local defaults = shallowCopy(orbitSettings.DEFAULTS or {})
  local previous = orbitSettings.readFile and orbitSettings.readFile() or nil
  previous = type(previous) == 'table' and previous or shallowCopy(defaults)

  local resolved = shallowCopy(defaults)

  for key, value in pairs(presetSettings) do
    resolved[key] = value
  end

  local ok = orbitSettings.writeFile and orbitSettings.writeFile(resolved) or false

  if ok ~= true then
    return {
      ok = false,
      source = source,
      fileName = fileName,
      preset = record,
      error = 'Failed to write current settings file.'
    }
  end

  return {
    ok = true,
    source = source,
    fileName = fileName,
    preset = record,
    name = record.name,
    settingCount = tableCount(presetSettings),
    warningCount = #warnings + (record.warningCount or 0),
    warnings = warnings,
    previousSettings = previous,
    resolvedSettings = resolved,
    message = #warnings > 0
      and ('Loaded with ' .. tostring(#warnings) .. ' warning(s).')
      or 'Loaded preset.'
  }
end

local function valuesEqual(a, b, settingType)
  if settingType == 'number' then
    local na = tonumber(a)
    local nb = tonumber(b)
    return na ~= nil and nb ~= nil and math.abs(na - nb) < 0.0000001
  end

  if settingType == 'switch' then
    return (a == true) == (b == true)
  end

  return tostring(a == nil and '' or a) == tostring(b == nil and '' or b)
end

function M.saveCustom(orbitSettings, name, author)
  name = trim(name)
  author = trim(author)

  local validationError = presetNameValidationError(name)

  if validationError then
    return { ok = false, error = validationError }
  end

  local authorError = authorValidationError(author)

  if authorError then
    return { ok = false, error = authorError }
  end

  ensureFolder(CUSTOM_FOLDER)

  local authorPreferences = readAuthorPreferences()
  local resolvedAuthor = author ~= '' and author or trim(authorPreferences.lastAuthor or '')
  if resolvedAuthor == '' then
    resolvedAuthor = 'User'
  end

  if author ~= '' then
    writeAuthorPreferences(author)
  end

  local current = orbitSettings.readFile and orbitSettings.readFile() or nil
  current = type(current) == 'table' and current or shallowCopy(orbitSettings.DEFAULTS or {})

  local settingsOut = {}

  for key, defaultValue in pairs(orbitSettings.DEFAULTS or {}) do
    local currentValue = current[key]

    if currentValue == nil then
      currentValue = defaultValue
    end

    local coerced, ok = coercePresetValue(orbitSettings, key, currentValue)
    if ok == true then
      local settingType = settingTypeFor(orbitSettings, key)
      if not valuesEqual(coerced, defaultValue, settingType) then
        settingsOut[key] = coerced
      end
    end
  end

  local fileName = ensureJsonExt(name)
  local path = joinPath(CUSTOM_FOLDER, fileName)
  local now = os and os.date and os.date('%Y-%m-%dT%H:%M:%S') or tostring(realtime or 0)

  local existing = readJson(path)
  local createdAt = type(existing) == 'table' and existing.createdAt or now

  local preset = {
    kind = PRESET_KIND,
    version = PRESET_VERSION,
    name = name,
    description = '',
    author = resolvedAuthor,
    createdAt = createdAt,
    updatedAt = now,
    settings = settingsOut
  }

  local ok = writeJson(path, preset)

  if ok ~= true then
    return { ok = false, error = 'Failed to write preset file.', path = path, fileName = fileName }
  end

  return {
    ok = true,
    name = name,
    fileName = fileName,
    path = path,
    author = resolvedAuthor,
    settingCount = tableCount(settingsOut),
    preferences = readAuthorPreferences(),
    list = M.list(orbitSettings)
  }
end

function M.getPreferences()
  ensureFolder(CUSTOM_FOLDER)
  return { ok = true, preferences = readAuthorPreferences(), path = authorCachePath() }
end

function M.deleteCustom(orbitSettings, fileName)
  local safeName = baseName(fileName)

  if safeName == '' then
    return { ok = false, error = 'Missing preset file name.' }
  end

  local path = joinPath(CUSTOM_FOLDER, safeName)
  local ok = removeFile(path)
  local list = M.list(orbitSettings)

  -- Be tolerant of BeamNG file delete APIs that remove the file but return nil/false.
  -- The UI should care about the final preset list: if the file is gone from Custom,
  -- the delete succeeded.
  if ok ~= true and list and type(list.custom) == 'table' then
    local stillListed = false

    for _, preset in ipairs(list.custom) do
      if preset and preset.fileName == safeName then
        stillListed = true
        break
      end
    end

    if stillListed ~= true then
      ok = true
    end
  end

  return {
    ok = ok == true,
    fileName = safeName,
    path = path,
    error = ok == true and nil or 'Failed to remove custom preset.',
    list = list
  }
end

function M.applyResolvedSettings(orbitSettings, values)
  if type(values) ~= 'table' then
    return { ok = false, error = 'Settings value table required.' }
  end

  local resolved = shallowCopy(orbitSettings.DEFAULTS or {})
  local warnings = {}

  for key, value in pairs(values) do
    local coerced, ok, warning = coercePresetValue(orbitSettings, key, value)

    if ok == true then
      resolved[key] = coerced
      if warning then table.insert(warnings, warning) end
    else
      table.insert(warnings, warning or ('Skipped setting: ' .. tostring(key)))
    end
  end

  local ok = orbitSettings.writeFile and orbitSettings.writeFile(resolved) or false

  return {
    ok = ok == true,
    warningCount = #warnings,
    warnings = warnings,
    resolvedSettings = resolved,
    error = ok == true and nil or 'Failed to write settings file.'
  }
end

return M
