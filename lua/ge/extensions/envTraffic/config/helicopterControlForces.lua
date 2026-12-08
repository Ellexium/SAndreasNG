-- Helicopter-only input force multipliers. Single authoritative physics path.
-- These values scale commanded pitch, roll and yaw moments only, not lift,
-- gravity, attitude restoration or angular damping.
local M={}
local storage=require('envTraffic/config/storage')
local NAME='helicopter_control_forces.json'
local values={pitch=67,roll=71,yaw=52}
local steps={pitch=10,roll=10,yaw=10}
local gains={pitch=1,roll=1,yaw=1}
local loaded=false
local lastError=nil
local function rounded(value,minimum,maximum)
  return math.max(minimum,math.min(maximum,math.floor(value+0.5)))
end
local function sync()
  for name in pairs(gains) do gains[name]=values[name]*0.01 end
end
function M.load()
  if loaded then return end
  loaded=true
  local saved=storage.readSetting(NAME)
  if saved then
    if saved.version~=1 or type(saved.values)~='table' or type(saved.steps)~='table' then
      lastError='Invalid helicopter control force settings format; expected version 1'
    else
      for name in pairs(values) do
        local value=saved.values[name]
        if type(value)=='number' and value==value and value~=math.huge and value~=-math.huge then
          values[name]=rounded(value,0,300)
        end
        local step=saved.steps[name]
        if type(step)=='number' and step==step and step~=math.huge and step~=-math.huge then
          steps[name]=rounded(step,1,100)
        end
      end
    end
  end
  sync()
end
local function save()
  local ok,reason=storage.writeSetting(NAME,{version=1,values=values,steps=steps})
  if not ok then
    lastError='Helicopter control force settings save failed: '..tostring(reason)
    log('E','EnvTraffic.HelicopterForces',lastError)
  else lastError=nil end
  return ok,reason
end
function M.get() M.load();return values,steps,lastError end
function M.factors() M.load();return gains end
function M.set(name,value)
  M.load()
  if values[name]==nil or type(value)~='number' or value~=value or value==math.huge or value==-math.huge then
    return false,'Unknown helicopter force or invalid value: '..tostring(name)
  end
  local normalized=rounded(value,0,300)
  if values[name]==normalized then return true end
  values[name]=normalized
  gains[name]=normalized*0.01
  return save()
end
function M.step(name,value)
  M.load()
  if steps[name]==nil or type(value)~='number' or value~=value or value==math.huge or value==-math.huge then
    return false,'Unknown helicopter force step: '..tostring(name)
  end
  local normalized=rounded(value,1,100)
  if steps[name]==normalized then return true end
  steps[name]=normalized
  return save()
end
return M
