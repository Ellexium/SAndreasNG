-- Persistent aircraft missile handling; separate from the tank cannon.
local M={}
local storage=require('envTraffic/config/storage')
local filename='envtraffic_aircraft_missiles.json'
local specs={
  missileSpeed={101.610001,10,550},missileMass={250,1,250},
  missileLength={2.02999997,0.5,8},missileRadius={0.469999999,0.05,1},
  missileReload={0.8,0.1,10},missileGravity={0,0,20},
  missileMaxDistance={1250,50,5000},
}
local state
local function getState()
  if not state then
    local saved=storage.readSetting(filename)
    state={debugProjectileBody=not (type(saved)=='table' and saved.debugProjectileBody==false),
      debugAimLine=type(saved)=='table' and saved.debugAimLine==true or false,
      debugProjectileCollision=type(saved)=='table' and saved.debugProjectileCollision==true or false}
    for key,range in pairs(specs) do
      local n=type(saved)=='table' and tonumber(saved[key]) or nil
      state[key]=math.max(range[2],math.min(range[3],n or range[1]))
    end
  end
  return state
end
function M.get() return getState() end
function M.set(key,value)
  local s=getState()
  local old=s[key]
  if key=='debugAimLine' or key=='debugProjectileCollision' or key=='debugProjectileBody' then
    s[key]=value==true
  elseif specs[key] then
    local n=tonumber(value)
    if not n then return false,'Not a number' end
    local range=specs[key]
    s[key]=math.max(range[2],math.min(range[3],n))
  else return false,'Unknown missile setting' end
  local ok,err=storage.writeSetting(filename,s)
  if not ok then s[key]=old end
  return ok,err
end
function M.reset()
  local s=getState()
  local previous={}
  for k,v in pairs(s) do previous[k]=v end
  for key,range in pairs(specs) do s[key]=range[1] end
  s.debugAimLine=false
  s.debugProjectileCollision=false
  s.debugProjectileBody=true
  local ok,err=storage.writeSetting(filename,s)
  if not ok then for k,v in pairs(previous) do s[k]=v end end
  return ok,err
end
return M
