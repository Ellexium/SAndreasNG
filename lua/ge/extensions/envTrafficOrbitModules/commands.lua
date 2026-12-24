-- ENVTRAFFIC ORBIT COMMAND IMPLEMENTATION
-- Shared command backend for the envTrafficOrbitCommands GE extension.
-- No global command registration; the camera supplies its live refresh context.

local M = {}

local orbitSettings = require('envTrafficOrbitModules/settings')
local ctx = {}

local function uiMessage(text, time, icon, category)
  if ui_message then
    ui_message(text, time, icon, category)
  end
end

local function logInfo(text)
  if log then
    log('I', 'envTrafficOrbit', tostring(text or ''))
  end
end

local RESET_AFTER_SETTING_CATEGORIES = {
  ['View Adjustment'] = true,
  ['Framing'] = true,
}

local RESET_AFTER_SETTING_KEYS = {
  envTrafficOrbitDistance = true,
  envTrafficOrbitPitch = true,
}

local function shouldResetAfterSettingChange(key)
  return RESET_AFTER_SETTING_KEYS[key] == true
    or RESET_AFTER_SETTING_CATEGORIES[orbitSettings.getCategory(key)] == true
end

function M.register(cameraContext)
  ctx = cameraContext or {}
end

function M.supportsEnvTraffic()
  -- The camera mode registers this context when its module has loaded.
  return ctx.requestSettingsRefresh ~= nil
end

M.setSetting = function(key, value)
  local ok = orbitSettings.setValue(key, value)

  if ok ~= true then
    uiMessage('Failed to update SAndreasNG Orbit setting: ' .. tostring(key), 2.0, 'warning', 'warning')
    return false
  end

  if ctx.requestSettingsRefresh then ctx.requestSettingsRefresh(shouldResetAfterSettingChange(key)) end
  logInfo('Setting updated: ' .. tostring(key) .. '=' .. tostring(value))

  return true
end



M.resetDefaults = function()
  local values = orbitSettings.resetDefaults()
  if not values then
    uiMessage('Could not reset camera settings.', 4.0, 'warning', 'warning')
    return { ok = false }
  end
  if ctx.requestSettingsRefresh then ctx.requestSettingsRefresh(true) end
  uiMessage('Camera settings reset to defaults.', 2.0, 'info', 'info')
  return { ok = true, values = values }
end

return M
