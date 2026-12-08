local M={}
local sensors=require('envTraffic/diagnostics/damageSensors')
local sqrt,max,abs=math.sqrt,math.max,math.abs
-- Evaluate a sensor OBB in world space, with back-facing parts downgraded
-- from detachment to hinge release. Selection stays per part, not per car.
function M.each(blast,car,entries,pose,offset,angles,damage,fn)
  local h=car.vehicleDef.hybrid
  local hinges=h.closureHinges or h.doorHinges or {}
  local bx,by,bz=blast.x,blast.y,blast.z
  local cx,cy,cz=pose.pos.x,pose.pos.y,pose.pos.z
  local towardX,towardY,towardZ=bx-cx,by-cy,bz-cz
  for _,id in ipairs(entries.order) do
    local box=sensors.worldBox(entries.parts[id],hinges[id],angles(id),pose,offset,damage(id))
    if box then
      local x,y,z=bx-box.center.x,by-box.center.y,bz-box.center.z
      local ext=box.halfExtents
      local a=max(0,abs(x*box.x.x+y*box.x.y+z*box.x.z)-ext[1])
      local b=max(0,abs(x*box.y.x+y*box.y.y+z*box.y.z)-ext[2])
      local c=max(0,abs(x*box.z.x+y*box.z.y+z*box.z.z)-ext[3])
      local dist=sqrt(a*a+b*b+c*c)
      local tier=dist<=blast.breakRadius and 1 or dist<=blast.popRadius and 2
        or dist<=blast.damageRadius and 3 or 4
      if tier<4 then
        local px,py,pz=box.center.x-cx,box.center.y-cy,box.center.z-cz
        if tier==1 and px*towardX+py*towardY+pz*towardZ<0 then tier=2 end
        fn(id,tier,hinges[id],dist)
      end
    end
  end
end
return M
