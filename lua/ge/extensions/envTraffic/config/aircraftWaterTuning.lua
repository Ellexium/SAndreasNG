-- Global helicopter flotation interpretation; original GTA data is preserved.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_aircraft_water_tuning.json'
local current,lastError
local function valid(value)
  local n=tonumber(value)
  return n and n==n and n~=math.huge and n~=-math.huge and n>=0.5 and n<=3 and n
end
function M.load()
  if current then return current end
  local stored=storage.readSetting(FILE,FILE)
  current={helicopterBuoyancyScale=valid(stored and stored.helicopterBuoyancyScale) or 1.07000005}
  return current
end
function M.values() return M.load() end
function M.snapshot() return {helicopterBuoyancyScale=M.load().helicopterBuoyancyScale} end
function M.set(value)
  local n=valid(value)
  if not n then return false,'Helicopter buoyancy scale must be between 0.5 and 3' end
  local cfg=M.load();local previous=cfg.helicopterBuoyancyScale
  cfg.helicopterBuoyancyScale=n
  local ok,err=storage.writeSetting(FILE,{version=1,helicopterBuoyancyScale=n})
  lastError=ok and nil or err
  if not ok then cfg.helicopterBuoyancyScale=previous end
  return ok,err
end
function M.lastError() return lastError end
return M
