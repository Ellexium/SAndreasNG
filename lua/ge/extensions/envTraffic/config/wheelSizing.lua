-- Wheel dimension source for road vehicles. Applied on catalog load, not per frame.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_wheel_sizing.json'
local valid={geometry=true,ide_ratio=true,ide_absolute=true}
local mode='ide_ratio'
local loaded=false
local saveError=nil
function M.get()
  if not loaded then
    loaded=true
    local data=storage.readSetting(FILE,FILE)
    if data then
      if valid[data.mode] then mode=data.mode
      else
        saveError='Invalid wheel sizing mode in '..FILE..'; using ide_ratio until corrected'
        log('E','EnvTrafficWheelSizing',saveError)
      end
    end
  end
  return mode
end
function M.set(value)
  if not valid[value] then return false,'Unknown wheel sizing mode: '..tostring(value) end
  M.get()
  if mode==value then return true end
  local ok,reason=storage.writeSetting(FILE,{version=1,mode=value})
  if not ok then saveError=reason;return false,reason end
  saveError=nil
  mode=value
  return true
end
function M.error() M.get();return saveError end
return M
