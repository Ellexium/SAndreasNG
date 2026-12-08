-- ELLEXIUM CAMERA SPEED BRIDGE
-- GE Lua extension.
-- Receives airspeed from Vehicle Lua and exposes it to ellexiumOrbit.

local M = {}

local speedsByVehicleId = {}
local lastRequestByVehicleId = {}
local requestInterval = 0.05 -- 20hz

local function safeNumber(v, fallback)
  v = tonumber(v)
  if v == nil or v ~= v or v == math.huge or v == -math.huge then return fallback end
  return v
end

local function nowClock()
  return os and os.clock and os.clock() or 0
end

local function escapeLuaString(s)
  s = tostring(s or '')
  s = s:gsub('\\', '\\\\')
  s = s:gsub("'", "\\'")
  return s
end

function M.setVehicleSpeed(vehicleId, airspeed, airflowspeed, wheelspeed)
  vehicleId = tonumber(vehicleId)
  if not vehicleId then return end

  speedsByVehicleId[vehicleId] = {
    airspeed = safeNumber(airspeed, 0),
    airflowspeed = safeNumber(airflowspeed, nil),
    wheelspeed = safeNumber(wheelspeed, nil),
    time = nowClock(),
    source = 'live'
  }
end

function M.getSpeed(vehicleId)
  vehicleId = tonumber(vehicleId)
  if not vehicleId then return nil end

  local rec = speedsByVehicleId[vehicleId]
  if not rec then return nil end
  return rec.airspeed or rec.airflowspeed or rec.wheelspeed
end

function M.getRecord(vehicleId)
  vehicleId = tonumber(vehicleId)
  if not vehicleId then return nil end
  return speedsByVehicleId[vehicleId]
end

function M.requestVehicleSpeed(vehicle)
  if not vehicle then return end

  local now = nowClock()
  local idOk, vehicleId = pcall(function() return vehicle:getID() end)
  if not idOk or vehicleId == nil then return false end
  if now - (lastRequestByVehicleId[vehicleId] or -requestInterval) < requestInterval then return true end
  lastRequestByVehicleId[vehicleId] = now

  local cmd = [[
    local airspeed = 0
    local airflowspeed = 0
    local wheelspeed = 0

    if electrics and electrics.values then
      airspeed = tonumber(electrics.values.airspeed) or 0
      airflowspeed = tonumber(electrics.values.airflowspeed) or 0
      wheelspeed = tonumber(electrics.values.wheelspeed) or 0
    end

    obj:queueGameEngineLua(
      'extensions.ellexiumCameraSpeedBridge.setVehicleSpeed('
      .. tostring(obj:getID()) .. ','
      .. tostring(airspeed) .. ','
      .. tostring(airflowspeed) .. ','
      .. tostring(wheelspeed) .. ')'
    )
  ]]

  local ok = pcall(function()
    vehicle:queueLuaCommand(cmd)
  end)

  if not ok then
    -- Keep quiet. Camera should fallback if bridge cannot read.
  end
end

function M.clear()
  speedsByVehicleId = {}
  lastRequestByVehicleId = {}
end

function M.onVehicleSwitched()
  M.clear()
end

function M.onVehicleSpawned()
  M.clear()
end

function M.onExtensionLoaded()
  log('I', 'EllexiumCameraSpeedBridge', 'loaded')
end

function M.onExtensionUnloaded()
  log('I', 'EllexiumCameraSpeedBridge', 'unloaded')
end

return M
