-- Shared initial pose for manually simulated GELua vehicles.
-- Each vehicle class supplies its own original spacing and ground-clearance values.
local M={}

function M.resolve(P,instanceId,surfaceHeight,forwardBase,forwardRow,sideGap,probeAbove,spawnLift,groundLift,placement)
  if placement then
    local p,f=placement.pos,placement.forward
    return P.v(p.x,p.y,p.z),P.v(f.x,f.y,0)
  end
  local pos,forward=P.v(0,0,5),P.v(0,1,0)
  local vehicle=be and be:getPlayerVehicle(0)
  if vehicle then
    local ok,p=pcall(function() return vehicle:getPosition() end)
    if ok and p then pos=P.v(p.x,p.y,p.z) end
    local ok2,f=pcall(function() return vehicle:getDirectionVector() end)
    if ok2 and f then forward=P.v(f.x,f.y,0) end
  elseif core_camera and core_camera.getPosition and core_camera.getForward then
    local p,f=core_camera.getPosition(),core_camera.getForward()
    if p and f then pos=P.v(p.x,p.y,p.z);forward=P.v(f.x,f.y,0) end
  end
  forward=P.v(forward.x,forward.y,0)
  if P.length(forward)<0.5 then forward=P.v(0,1,0) end
  forward=P.unit(forward)
  pos=P.add(pos,P.mul(forward,forwardBase+math.floor(instanceId/4)*forwardRow))
  if instanceId>0 then
    local right=P.v(forward.y,-forward.x,0)
    pos=P.add(pos,P.mul(right,((instanceId-1)%4-1.5)*sideGap))
  end
  local height=surfaceHeight(pos.x,pos.y,pos.z+probeAbove)
  pos.z=math.max(pos.z+spawnLift,(height or pos.z)+groundLift)
  return pos,forward
end

return M
