-- GE-side cache of Vehicle Lua electrics airspeed (m/s).
local M = {}
local speedsByVehicleId = {}
local lastRequestByVehicleId = {}
local REQUEST_INTERVAL = 0.05

local requestCommand = [[
  local speed = electrics and electrics.values and tonumber(electrics.values.airspeed) or 0
  if speed ~= speed or math.abs(speed) == math.huge then speed = 0 end
  obj:queueGameEngineLua('extensions.envTrafficCameraSpeedBridge.setVehicleSpeed('
    .. obj:getID() .. ',' .. speed .. ')')
]]

function M.setVehicleSpeed(vehicleId, airspeed)
  speedsByVehicleId[vehicleId] = airspeed
end

function M.getSpeed(vehicleId)
  return speedsByVehicleId[vehicleId]
end

function M.requestVehicleSpeed(vehicle, vehicleId)
  local now = os.clock()
  local lastRequest = lastRequestByVehicleId[vehicleId]
  if lastRequest and now - lastRequest < REQUEST_INTERVAL then return end
  lastRequestByVehicleId[vehicleId] = now
  vehicle:queueLuaCommand(requestCommand)
end

function M.clear()
  speedsByVehicleId = {}
  lastRequestByVehicleId = {}
end

M.onVehicleSwitched = M.clear
local function invalidateVehicle(id)
  speedsByVehicleId[id] = nil
  lastRequestByVehicleId[id] = nil
end

M.onVehicleSpawned = invalidateVehicle
M.onVehicleDestroyed = invalidateVehicle

return M
