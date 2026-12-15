-- Global aircraft water tuning; original GTA handling data stays unchanged.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_aircraft_water_tuning.json'
local specs={
  helicopterBuoyancyScale={default=1.07000005,min=0.5,max=3},
  seaplaneLowSpeedDrag={default=3,min=0,max=8},
  seaplanePlaningSpeedMps={default=12.5,min=5,max=30}
}
local current,lastError
local function valid(spec,value)
  local n=tonumber(value)
  return n and n>=spec.min and n<=spec.max and n
end
function M.load()
  if current then return current end
  local stored=storage.readSetting(FILE,FILE)
  current={}
  for key,spec in pairs(specs) do
    current[key]=valid(spec,stored and stored[key]) or spec.default
  end
  return current
end
function M.values() return M.load() end
function M.snapshot()
  local cfg=M.load()
  local out={}
  for key in pairs(specs) do out[key]=cfg[key] end
  return out
end
function M.set(key,value)
  local spec=specs[key]
  local n=spec and valid(spec,value)
  if not n then return false,'Invalid aircraft water tuning value' end
  local cfg=M.load();local previous=cfg[key]
  cfg[key]=n
  local data=M.snapshot();data.version=2
  local ok,err=storage.writeSetting(FILE,data)
  lastError=err
  if not ok then cfg[key]=previous end
  return ok,err
end
function M.lastError() return lastError end
return M
