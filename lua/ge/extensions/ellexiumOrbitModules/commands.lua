-- ELLEXIUM ORBIT COMMAND IMPLEMENTATION
-- Shared command backend for the ellexiumOrbitCommands GE extension.
-- No global command registration; the camera supplies its live refresh context.

local M = {}

local presets = require('ellexiumOrbitModules/presets')
local orbitSettings = require('ellexiumOrbitModules/settings')
local ctx = {}

local function getActive(ctx)
  if ctx and ctx.getActiveInstance then
    return ctx.getActiveInstance()
  end

  return nil
end

local function requestSettingsRefresh(ctx, resetAfterRefresh)
  if ctx and ctx.requestSettingsRefresh then
    ctx.requestSettingsRefresh(resetAfterRefresh == true)
  end
end


local function uiMessage(text, time, icon, category)
  if ui_message then
    ui_message(text, time, icon, category)
  end
end

local function logInfo(text)
  if log then
    log('I', 'ellexiumOrbit', tostring(text or ''))
  end
end

local function logWarn(text)
  if log then
    log('W', 'ellexiumOrbit', tostring(text or ''))
  end
end

local RESET_AFTER_SETTING_CATEGORIES = {
  ['View Adjustment'] = true,
  ['Framing'] = true,
  -- ['Uncategorized'] = true
}

local RESET_AFTER_SETTING_KEYS = {
  ellexiumOrbitDistance = true,
  ellexiumOrbitPitch = true,
  ellexiumOrbitYaw = true
}

local function shouldResetAfterSettingChange(key)
  key = tostring(key or '')

  if key == '' then
    return false
  end

  if RESET_AFTER_SETTING_KEYS[key] == true then
    return true
  end

  local category = nil

  if orbitSettings and orbitSettings.getCategory then
    pcall(function()
      category = orbitSettings.getCategory(key, nil)
    end)
  end

  return RESET_AFTER_SETTING_CATEGORIES[tostring(category or '')] == true
end


function M.register(cameraContext)
  ctx = cameraContext or {}
end

function M.supportsEnvTraffic()
  -- The camera mode registers this context when its module has loaded.
  return type(ctx.getActiveInstance) == 'function'
end

M.refreshSettings = function()
  requestSettingsRefresh(ctx, false)

  logInfo('Settings refresh requested')
  uiMessage('Ellexium Orbit settings refresh requested', 1.5, 'info', 'info')

  return true
end

M.setSetting = function(key, value)
  local ok = orbitSettings.setValue(key, value)

  if ok ~= true then
    uiMessage('Failed to update Ellexium setting: ' .. tostring(key), 2.0, 'warning', 'warning')
    return false
  end

  requestSettingsRefresh(ctx, shouldResetAfterSettingChange(key))
  logInfo('Setting updated: ' .. tostring(key) .. '=' .. tostring(value))

  return true
end



M.listPresets = function()
  if not orbitSettings then
    return { ok = false, error = 'Settings module unavailable.' }
  end

  return presets.list(orbitSettings)
end

M.loadPreset = function(source, fileName)
  if not orbitSettings then
    return { ok = false, error = 'Settings module unavailable.' }
  end

  local result = presets.load(orbitSettings, source, fileName)

  if result and result.ok == true then
    -- presets.load writes a fully-resolved table: settings.lua defaults + preset overrides.
    -- Refresh the active camera settings cache immediately so any UI read that happens
    -- right after this command sees the resolved/default-filled preset, not the old
    -- cached settings from before the preset load. The normal camera refresh request
    -- below still applies the settings to the live camera on the next camera update.
    if orbitSettings.forceReload then
      pcall(function()
        orbitSettings.forceReload(getActive(ctx))
      end)
    end

    requestSettingsRefresh(ctx, true)
    uiMessage(
      'Loaded preset: ' .. tostring(result.name or fileName),
      result.warningCount and result.warningCount > 0 and 3.5 or 2.0,
      result.warningCount and result.warningCount > 0 and 'warning' or 'info',
      result.warningCount and result.warningCount > 0 and 'warning' or 'info'
    )
    logInfo('Loaded preset: ' .. tostring(source) .. '/' .. tostring(fileName))
  else
    local err = result and result.error or 'unknown error'
    uiMessage('Could not load preset: ' .. tostring(err), 4.0, 'warning', 'warning')
    logWarn('Could not load preset ' .. tostring(source) .. '/' .. tostring(fileName) .. ': ' .. tostring(err))
  end

  return result
end

M.savePreset = function(name, author)
  if not orbitSettings then
    return { ok = false, error = 'Settings module unavailable.' }
  end

  local result = presets.saveCustom(orbitSettings, name, author)

  if result and result.ok == true then
    uiMessage(
      'Saved preset: ' .. tostring(result.name) .. ' (' .. tostring(result.settingCount or 0) .. ' changed setting(s))',
      2.5,
      'save',
      'save'
    )
    logInfo('Saved preset: ' .. tostring(result.path))
  else
    local err = result and result.error or 'unknown error'
    uiMessage('Could not save preset: ' .. tostring(err), 4.0, 'warning', 'warning')
    logWarn('Could not save preset: ' .. tostring(err))
  end

  return result
end

M.deletePreset = function(fileName)
  if not orbitSettings then
    return { ok = false, error = 'Settings module unavailable.' }
  end

  local result = presets.deleteCustom(orbitSettings, fileName)

  if result and result.ok == true then
    uiMessage('Deleted custom preset: ' .. tostring(fileName), 2.0, 'delete', 'delete')
    logInfo('Deleted custom preset: ' .. tostring(result.path))
  else
    local err = result and result.error or 'unknown error'
    uiMessage('Could not delete preset: ' .. tostring(err), 4.0, 'warning', 'warning')
    logWarn('Could not delete preset ' .. tostring(fileName) .. ': ' .. tostring(err))
  end

  return result
end

M.applyResolvedSettings = function(values)
  if not orbitSettings then
    return { ok = false, error = 'Settings module unavailable.' }
  end

  local result = presets.applyResolvedSettings(orbitSettings, values)

  if result and result.ok == true then
    requestSettingsRefresh(ctx, true)
    uiMessage('Applied resolved Ellexium settings.', 2.0, 'info', 'info')
    logInfo('Applied resolved settings table')
  else
    local err = result and result.error or 'unknown error'
    uiMessage('Could not apply resolved settings: ' .. tostring(err), 4.0, 'warning', 'warning')
    logWarn('Could not apply resolved settings: ' .. tostring(err))
  end

  return result
end

M.describeSetting = function(key)
  key = tostring(key or '')

  if key == '' then
    uiMessage('Usage: extensions.ellexiumOrbitCommands.describeSetting("ellexiumOrbitFov")', 4.0, 'info', 'info')
    return nil
  end

  local description = nil

  if orbitSettings and orbitSettings.getDescription then
    description = orbitSettings.getDescription(key, nil)
  end

  if description == nil or description == '' then
    uiMessage('No description found for setting: ' .. key, 4.0, 'warning', 'warning')
    logWarn('No description found for setting: ' .. key)
    return nil
  end

  uiMessage(key .. ': ' .. description, 6.0, 'info', 'info')
  logInfo(key .. ': ' .. description)

  return description
end

M.getSettingDescriptions = function()
  if orbitSettings and orbitSettings.shallowCopyDescriptions then
    return orbitSettings.shallowCopyDescriptions()
  end

  return {}
end

M.getSettingValue = function(key)
  key = tostring(key or '')

  if key == '' then
    uiMessage('Usage: extensions.ellexiumOrbitCommands.getSettingValue("ellexiumOrbitFov")', 4.0, 'info', 'info')
    return nil
  end

  if orbitSettings and orbitSettings.getValue then
    return orbitSettings.getValue(key, nil, getActive(ctx))
  end

  return nil
end

M.getSettingValues = function()
  if orbitSettings and orbitSettings.shallowCopyValues then
    return orbitSettings.shallowCopyValues(getActive(ctx))
  end

  return {}
end

M.getSettingDefinition = function(key)
  key = tostring(key or '')

  if key == '' then
    uiMessage('Usage: extensions.ellexiumOrbitCommands.getSettingDefinition("ellexiumOrbitFov")', 4.0, 'info', 'info')
    return nil
  end

  if orbitSettings and orbitSettings.getDefinition then
    return orbitSettings.getDefinition(key, nil)
  end

  return nil
end

M.getSettingDefinitions = function()
  if orbitSettings and orbitSettings.shallowCopyDefinitions then
    return orbitSettings.shallowCopyDefinitions()
  end

  return {}
end

M.getSettingMetadata = function(key)
  key = tostring(key or '')

  if key == '' then
    uiMessage('Usage: extensions.ellexiumOrbitCommands.getSettingMetadata("ellexiumOrbitFov")', 4.0, 'info', 'info')
    return nil
  end

  if orbitSettings and orbitSettings.getMetadata then
    return orbitSettings.getMetadata(key, nil)
  end

  return nil
end

M.getSettingMetadataAll = function()
  if orbitSettings and orbitSettings.shallowCopyMetadata then
    return orbitSettings.shallowCopyMetadata()
  end

  return {}
end

M.getSettingTitle = function(key)
  key = tostring(key or '')
  if key == '' then return nil end
  if orbitSettings and orbitSettings.getTitle then return orbitSettings.getTitle(key, nil) end
  return nil
end

M.getSettingTitles = function()
  if orbitSettings and orbitSettings.shallowCopyTitles then return orbitSettings.shallowCopyTitles() end
  return {}
end

M.getSettingCategory = function(key)
  key = tostring(key or '')
  if key == '' then return nil end
  if orbitSettings and orbitSettings.getCategory then return orbitSettings.getCategory(key, nil) end
  return nil
end

M.getSettingCategories = function()
  if orbitSettings and orbitSettings.shallowCopyCategories then return orbitSettings.shallowCopyCategories() end
  return {}
end

M.getSettingType = function(key)
  key = tostring(key or '')
  if key == '' then return nil end
  if orbitSettings and orbitSettings.getSettingType then return orbitSettings.getSettingType(key, nil) end
  return nil
end

M.getSettingTypes = function()
  if orbitSettings and orbitSettings.shallowCopySettingTypes then return orbitSettings.shallowCopySettingTypes() end
  return {}
end

M.getSettingRange = function(key)
  key = tostring(key or '')
  if key == '' then return nil end
  if orbitSettings and orbitSettings.getRange then return orbitSettings.getRange(key, nil) end
  return nil
end

M.getSettingRanges = function()
  if orbitSettings and orbitSettings.shallowCopyRanges then return orbitSettings.shallowCopyRanges() end
  return {}
end

M.getSettingTags = function(key)
  key = tostring(key or '')
  if key == '' then return nil end
  if orbitSettings and orbitSettings.getTags then return orbitSettings.getTags(key, nil) end
  return nil
end

M.getSettingTagsAll = function()
  if orbitSettings and orbitSettings.shallowCopyTags then return orbitSettings.shallowCopyTags() end
  return {}
end

M.showSettingInfo = function(key)
  key = tostring(key or '')

  if key == '' then
    uiMessage('Usage: extensions.ellexiumOrbitCommands.showSettingInfo("ellexiumOrbitFov")', 4.0, 'info', 'info')
    return nil
  end

  local metadata = nil

  if orbitSettings and orbitSettings.getMetadata then
    metadata = orbitSettings.getMetadata(key, nil)
  end

  if type(metadata) ~= 'table' then
    uiMessage('No setting metadata found for: ' .. key, 4.0, 'warning', 'warning')
    logWarn('No setting metadata found for: ' .. key)
    return nil
  end

  local rangeText = 'none'

  if type(metadata.range) == 'table' then
    rangeText = tostring(metadata.range.min) .. ' to ' .. tostring(metadata.range.max) .. ' step ' .. tostring(metadata.range.step)
  end

  local tagsText = ''

  if type(metadata.tags) == 'table' then
    tagsText = table.concat(metadata.tags, ', ')
  end

  local currentValue = nil

  if orbitSettings and orbitSettings.getValue then
    currentValue = orbitSettings.getValue(key, nil, getActive(ctx))
  end

  local summary = string.format(
    '%s | value=%s | default=%s | type=%s | category=%s | range=%s | tags=%s | %s',
    tostring(metadata.title or key),
    tostring(currentValue),
    tostring(metadata.default),
    tostring(metadata.settingType),
    tostring(metadata.category),
    tostring(rangeText),
    tostring(tagsText),
    tostring(metadata.description or '')
  )

  uiMessage(summary, 8.0, 'info', 'info')
  logInfo(summary)

  return metadata
end

return M
