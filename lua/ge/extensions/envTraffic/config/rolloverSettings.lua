-- Player option for GTA-style steering recovery on overturned GELua cars.
local M={}
local storage=require('envTraffic/config/storage')
local enabled=false
local loaded=false
local FILE='steer_to_flip.json'
function M.load()
  if loaded then return end
  loaded=true
  local saved=storage.readSetting(FILE)
  enabled=saved and saved.steerToFlipOverVehicle==true or false
end
function M.get() return enabled end
function M.set(value)
  if type(value)~='boolean' then return false,'Expected a boolean' end
  if value==enabled then return true end
  local ok,why=storage.writeSetting(FILE,{version=1,steerToFlipOverVehicle=value})
  if not ok then return false,why end
  enabled=value
  return true
end
return M
