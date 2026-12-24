-- Global, persistent modifiers for the existing independent GELua boat solver.
-- Identity values preserve V496. No per-boat overrides and no handling.cfg edits.
local M={}
local storage=require('envTraffic/config/storage')
local NAME='envtraffic_boat_handling_tuning.json'
local defaults={steeringRollMultiplier=0.430000007,buoyancyMultiplier=0.720000029,planingPropellerDepthM=0.25,maxHullImmersion=0.75}
local specs={steeringRollMultiplier={min=0,max=1.5},buoyancyMultiplier={min=0.55,max=1.25},planingPropellerDepthM={min=0,max=1.0},maxHullImmersion={min=0.5,max=0.95}}
local current=nil
local lastError=nil
local function valid(key,value)
  local limits=specs[key]
  local n=tonumber(value)
  if not limits or not n or n~=n or n==math.huge or n==-math.huge then return nil end
  if n<limits.min or n>limits.max then return nil end
  return n
end
local function copy(t)
  return {steeringRollMultiplier=t.steeringRollMultiplier,buoyancyMultiplier=t.buoyancyMultiplier,planingPropellerDepthM=t.planingPropellerDepthM,maxHullImmersion=t.maxHullImmersion}
end
function M.load()
  if current then return current end
  local saved=storage.readSetting(NAME,NAME)
  current=copy(defaults)
  local values=type(saved)=='table' and (saved.global or saved) or nil
  if type(values)=='table' then
    for key in pairs(defaults) do
      current[key]=valid(key,values[key]) or defaults[key]
    end
  end
  return current
end
function M.values() return M.load() end -- read-only by convention, stable reference for physics ticks
function M.snapshot() return copy(M.load()) end
local function save()
  local ok,err=storage.writeSetting(NAME,{version=1,global=copy(current)})
  if ok then lastError=nil else lastError=err end
  return ok,err
end
function M.set(key,value)
  M.load()
  local n=valid(key,value)
  if not n then return false,'Invalid boat handling tuner value' end
  local old=current[key];current[key]=n
  local ok,err=save()
  if not ok then current[key]=old end
  return ok,err
end
function M.reset()
  M.load()
  local old=copy(current)
  for key,v in pairs(defaults) do current[key]=v end
  local ok,err=save()
  if not ok then for key,v in pairs(old) do current[key]=v end end
  return ok,err
end
function M.lastError() return lastError end
return M
