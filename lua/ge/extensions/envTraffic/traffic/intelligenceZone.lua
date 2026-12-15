-- Focus admission for native traffic signal compliance. Base AI, safety braking and
-- physics never depend on this switch. Camera is the default focus.
local M={}
local driverFocus=require("envTraffic/traffic/driverFocus")
local lod=require("envTraffic/presentation/lod")
local players,views={},{}
local fallbackPosition=vec3()
local focusMode='camera'
local radiusMeters=75
local radiusSquared=75*75
function M.getSettings() return {mode=focusMode,radiusMeters=radiusMeters} end
function M.setMode(value)
  if value~='camera' and value~='player' then return false end
  focusMode=value
  return true
end
function M.setRadius(value)
  value=tonumber(value)
  if not value or value~=value then return false end
  radiusMeters=math.max(1,math.min(1000,value))
  radiusSquared=radiusMeters*radiusMeters
  return true
end
local function withinRadius(p,q)
  local dx,dy,dz=p.x-q.x,p.y-q.y,p.z-q.z
  return dx*dx+dy*dy+dz*dz<=radiusSquared
end
local function nearAny(p,refs)
  for i=1,refs.count do
    if withinRadius(p,refs[i].pos) then return true end
  end
  return false
end
function M.update(cars)
  if #cars==0 then return 0 end
  local refs,backup,fallback
  if focusMode=='camera' then
    lod.collectCameras(views)
    refs=views
    if not views.complete then
      -- During view construction retain known cameras and use physical players
      -- for missing camera coverage. Do not admit the entire map.
      driverFocus.collect(players)
      backup=players
      if views.count==0 and not views.split then
        fallback=lod.distanceReference(fallbackPosition)
      end
    end
  else
    driverFocus.collect(players)
    refs=players
  end
  local count=0
  for _,car in ipairs(cars) do
    local p=car.state.pos
    local near=false
    if not car.parkedStatus then
      near=nearAny(p,refs) or (backup and nearAny(p,backup))
        or (fallback and withinRadius(p,fallback)) or false
    end
    if near then count=count+1 end
    local was=car._intelligenceNearby
    car._intelligenceNearby=near
    if not near and was~=false then
      -- Focus affects native signal compliance only;
      -- base 30/20-Hz driver collision avoidance remains active everywhere.
      car._signalGreenEpisode=nil
      car._signalEncounter=nil
      car.signal=nil;car.signalQueued=false;car.signalProtected=false
      car.signalControl=nil
      if car.ai then car.ai.signalControl=nil end
    end
  end
  return count
end
return M
