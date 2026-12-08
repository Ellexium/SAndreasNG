-- EnvTraffic owns only GELua car input shaping; the standalone GT4 app owns native cars.
local M={}
local storage=require('envTraffic/config/storage')
local groundControls=require('envTraffic/manual/groundControls')
local NAME='gt4_input_limiter.json'
local values={accel=98,brake=100,steerIn=100,steerReturn=90}
local steps={accel=10,brake=10,steerIn=10,steerReturn=10}
local loaded=false
local lastError=nil
local function limit(value,low,high)
  return math.max(low,math.min(high,math.floor(value+0.5)))
end
local function applyGELua()
  return groundControls.setInputLimiter(values.accel/100,values.brake/100,
    values.steerIn/100,values.steerReturn/100)
end
local function save()
  local ok,why=storage.writeSetting(NAME,{version=1,values=values,steps=steps})
  if not ok then lastError='GT4 settings save failed: '..tostring(why);log('E','EnvTraffic.InputLimiter',lastError) end
  return ok,why
end
function M.load()
  if loaded then return end
  loaded=true
  local saved=storage.readSetting(NAME)
  if saved then
    if saved.version~=1 or type(saved.values)~='table' or type(saved.steps)~='table' then
      lastError='Invalid GT4 input limiter settings format; expected version 1'
      log('E','EnvTraffic.InputLimiter',lastError)
    else
      for name in pairs(values) do
        local v=saved.values[name]
        if type(v)=='number' then values[name]=limit(v,0,100) end
        local step=saved.steps[name]
        if type(step)=='number' then steps[name]=limit(step,1,100) end
      end
    end
  end
  applyGELua()
end
function M.get() M.load();return values,steps,lastError end
function M.set(name,value)
  M.load()
  if values[name]==nil or type(value)~='number' or value~=value then
    return false,'Unknown GT4 setting or invalid value: '..tostring(name)
  end
  local normalized=limit(value,0,100)
  if values[name]==normalized then return true end
  values[name]=normalized
  applyGELua()
  return save()
end
function M.step(name,value)
  M.load()
  if steps[name]==nil or type(value)~='number' or value~=value then
    return false,'Unknown GT4 scroll step: '..tostring(name)
  end
  local normalized=limit(value,1,100)
  if steps[name]==normalized then return true end
  steps[name]=normalized
  return save()
end
function M.error() return lastError end
return M
