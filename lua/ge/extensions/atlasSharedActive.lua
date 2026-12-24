local atlas=require('atlasShared/vehicleAtlas')
local M={}
function M.onExtensionLoaded()
  if be then be:queueAllObjectLua('extensions.load("atlasSharedVehicle")') end
end
local function prepareVehicle(vehicleId,reason)
  atlas.invalidateVehicle(vehicleId,reason)
  local vehicle=be:getObjectByID(vehicleId)
  if vehicle then
    vehicle:queueLuaCommand('if atlasSharedVehicle then atlasSharedVehicle.refreshStructure() else extensions.load("atlasSharedVehicle") end')
  end
end
function M.onVehicleSpawned(vehicleId)
  prepareVehicle(vehicleId,'vehicleSpawnedHook')
end
function M.onVehicleReplaced(vehicleId)
  prepareVehicle(vehicleId,'vehicleReplacedHook')
end
function M.onVehicleResetted(vehicleId)
  atlas.invalidateVehicle(vehicleId,'vehicleResetHook',true)
end
function M.onVehicleDestroyed(vehicleId)
  atlas.invalidateVehicle(vehicleId,'vehicleDestroyedHook')
end
function M.onVehicleActiveChanged(vehicleId,active)
  atlas.onVehicleActiveChanged(vehicleId,active)
end
function M.onExtensionUnloaded()
  if be then be:queueAllObjectLua('extensions.unload("atlasSharedVehicle")') end
  atlas.clear()
end
return M
