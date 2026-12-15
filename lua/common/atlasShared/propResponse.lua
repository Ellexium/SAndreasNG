-- Shared SI velocity envelope, used before paired solver impulses and again
-- at native delivery (where asynchronous in-flight impulses are visible).
local M={}
function M.limit(vx,vy,vz,dx,dy,dz,speed,up)
  local d2=dx*dx+dy*dy+dz*dz
  if d2<=1e-16 then return 0 end
  local v2=vx*vx+vy*vy+vz*vz
  local dot=vx*dx+vy*dy+vz*dz
  local room=math.max(0,speed*speed-v2)
  -- Do not slow an already-fast body administratively, but do not add energy
  -- above its existing speed. Braking remains possible.
  local scale=math.min(1,speed/math.sqrt(d2),
    (-dot+math.sqrt(dot*dot+d2*room))/d2)
  if dz>0 then scale=math.min(scale,math.max(0,up-math.max(0,vz))/dz) end
  return math.max(0,scale)
end
return M
