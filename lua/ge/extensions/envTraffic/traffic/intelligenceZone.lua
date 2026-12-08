-- Focus admission for native traffic signal compliance. Base AI, safety braking and
-- physics never depend on this switch. Camera is the default focus.
local M={}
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
function M.update(cars,playerProxy,cameraPos)
  -- On camera failure, fall back to the player so missing camera state does
  -- not permanently disable intelligence in otherwise valid gameplay.
  local playerPos=playerProxy and playerProxy.state and playerProxy.state.pos
  local focus=focusMode=='camera' and (cameraPos or playerPos) or playerPos
  local count=0
  for _,car in ipairs(cars) do
    local p=car.state and car.state.pos
    local near=false
    if not car.parkedStatus and p and focus then
      local dx,dy=p.x-focus.x,p.y-focus.y
      near=dx*dx+dy*dy+((p.z or 0)-(focus.z or 0))^2<=radiusSquared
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
