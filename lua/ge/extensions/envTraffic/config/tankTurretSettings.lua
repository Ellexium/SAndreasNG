-- Persistent controls for articulated tank turrets (same IDE tank type as roadwheels).
local M={}
local storage=require('envTraffic/config/storage')
local filename='envtraffic_tank_turret.json'
local specs={
  yawSpeed={45,5,180},pitchSpeed={25,5,120},
  yawAcceleration={125,5,720},yawDeceleration={180,5,900},
  pitchAcceleration={85,5,540},pitchDeceleration={92.6999969,5,720},
  pitchUpper={14.8000002,0,85},pitchLowerFront={-5,-35,15},pitchLowerRear={-0.100000001,-20,45},
  rearTransitionDegrees={105,15,180},
  shellSpeed={170.199997,10,550},shellMass={190.600006,1,250},
  shellReload={1.10000002,0.3,10},shellGravity={9.81,0,20},
  shellMaxDistance={677.299988,50,2000},
  shellCubeLength={0.899999976,0.5,15},shellCubeWidth={1.20000005,0.3,6},
  shellCubeHeight={1.10000002,0.3,6},shellSphereRadius={0.300000012,0.08,0.6},
  shellRestitution={0.2,0,0.95},
  shellAngularDamping={1.60000002,0,25},
  shellGroundFriction={0.5,0,2},
  shellRollingResistance={1,0,20},
  shellInertiaMultiplier={3,0.25,30},
  shellMaxAngularSpeed={360,0,3600},
  recoilImpulse={10890.7002,0,12000},recoilVerticalBias={-0.899999976, -1,1},
  recoilLeverHeight={0.8,0,4},
}
local state
local function getState()
  if not state then
    local saved=storage.readSetting(filename)
    state={debugAimLine=false,debugShellCollision=false}
    for key,range in pairs(specs) do
      local n=type(saved)=='table' and tonumber(saved[key]) or nil
      state[key]=math.max(range[2],math.min(range[3],n or range[1]))
    end
    state.debugShellCollision=type(saved)=='table' and saved.debugShellCollision==true or false
    state.debugAimLine=type(saved)=='table' and (saved.debugAimLine==true or saved.debugAimLimits==true) or false
  end
  return state
end
function M.get() return getState() end
function M.set(key,value)
  local s=getState()
  local old=s[key]
  if key=='debugAimLine' or key=='debugShellCollision' then s[key]=value==true
  elseif specs[key] then
    local n=tonumber(value)
    if not n then return false,'Not a number' end
    local r=specs[key]
    s[key]=math.max(r[2],math.min(r[3],n))
  else return false,'Unknown turret setting' end
  local ok,err=storage.writeSetting(filename,s)
  if not ok then s[key]=old end
  return ok,err
end
function M.reset()
  local s=getState()
  local previous={}
  for k,v in pairs(s) do previous[k]=v end
  for key,r in pairs(specs) do s[key]=r[1] end
  s.debugAimLine=false
  s.debugShellCollision=false
  local ok,err=storage.writeSetting(filename,s)
  if not ok then for k,v in pairs(previous) do s[k]=v end end
  return ok,err
end
return M
