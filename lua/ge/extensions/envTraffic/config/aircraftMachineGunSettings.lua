local M={}
local storage=require('envTraffic/config/storage')
local filename='envtraffic_aircraft_machine_guns.json'
local specs={
 shellSpeed={420,10,1200},shellMass={6.61999989,0.01,250},shellReload={0.095,0.025,10},
 polmavFireRateMultiplier={.5,.1,2},
 shellGravity={9.81,0,30},shellMaxDistance={650,25,5000},
 shellCubeLength={0.899999976,0.5,15},shellCubeWidth={1.20000005,0.3,6},
 shellCubeHeight={1.10000002,0.3,6},shellSphereRadius={0.200000003,0.01,2},
 shellRestitution={0.12,0,0.95},shellAngularDamping={5,0,25},
 shellGroundFriction={0.8,0,2},shellRollingResistance={3,0,20},
 shellInertiaMultiplier={1,0.25,30},shellMaxAngularSpeed={360,0,3600},
 projectileSize={0.12,0.01,2},cylinderLength={1,0.05,15},cylinderRadius={0.18,0.01,2},
 minSpeed={45,0,1000},maxDeflection={3.40700006,0,180},maxLifetime={3,0.05,20},
}
local state
local function getState()
 if not state then
  local saved=storage.readSetting(filename)
  state={shape='cylinder',debugShellCollision=false,debugProjectileBody=true}
  if type(saved)=='table' then
   state.shape=saved.shape=='cylinder' and 'cylinder' or 'cube'
   state.debugShellCollision=saved.debugShellCollision==true
   state.debugProjectileBody=saved.debugProjectileBody~=false
  end
  for key,range in pairs(specs) do
   local n=type(saved)=='table' and tonumber(saved[key]) or nil
   state[key]=math.max(range[2],math.min(range[3],n or range[1]))
  end
 end
 return state
end
function M.get() return getState() end
function M.set(key,value)
 local s=getState();local old=s[key]
 if key=='shape' then
  if value~='cube' and value~='cylinder' then return false,'Invalid shape' end
  s.shape=value
 elseif key=='debugShellCollision' or key=='debugProjectileBody' then s[key]=value==true
 elseif specs[key] then
  local n=tonumber(value)
  if not n then return false,'Not a number' end
  local r=specs[key];s[key]=math.max(r[2],math.min(r[3],n))
 else return false,'Unknown machine gun setting' end
 local ok,err=storage.writeSetting(filename,s)
 if not ok then s[key]=old end
 return ok,err
end
function M.reset()
 local s=getState();local old={}
 for key,value in pairs(s) do old[key]=value end
  for key,r in pairs(specs) do s[key]=r[1] end
  s.shape='cylinder';s.debugShellCollision=false;s.debugProjectileBody=true
 local ok,err=storage.writeSetting(filename,s)
 if not ok then for key,value in pairs(old) do s[key]=value end end
 return ok,err
end
return M
