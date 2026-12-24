-- Public GE Lua API for SAndreasNG Orbit settings and capabilities.
-- The camera mode remains a constructor; this extension owns the console/UI namespace.
local M = {}
local commands = require('envTrafficOrbitModules/commands')

M.setSetting = commands.setSetting
M.resetDefaults = commands.resetDefaults
M.supportsEnvTraffic = commands.supportsEnvTraffic

-- Read persisted values rather than the camera's deferred per-instance cache.
function M.getVueSettings()
  local settings = require('envTrafficOrbitModules/settings')
  return {metadata = settings.shallowCopyMetadata(), values = settings.shallowCopyValues()}
end

return M
