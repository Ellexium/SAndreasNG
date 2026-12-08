-- Read-only manual-car geometry observation for EnvTraffic Lab's Terrain tab.
-- Terra owns the water query. This module merely chooses the physically lowest
-- point of the current manual-car collision/wheel geometry in world coordinates.
-- Called by UI at ~5 Hz; never part of the manual or fleet physics steps.
local M={}

local labels={'FL','RL','FR','RR'}

function M.lowestPoint(pose,vehicle,contacts)
  if not pose or not pose.pos or not pose.right or not pose.forward or not pose.up or not vehicle then
    return nil
  end
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local bestZ=math.huge
  local bestX,bestY,bestSource
  local function consider(x,y,z,radius,source)
    local wx=p.x+r.x*x+f.x*y+u.x*z
    local wy=p.y+r.y*x+f.y*y+u.y*z
    local wz=p.z+r.z*x+f.z*y+u.z*z-(radius or 0)
    if wz<bestZ then
      bestX,bestY,bestZ,bestSource=wx,wy,wz,source
    end
  end

  local col=vehicle.collision
  local spheres=col and col.spheres
  if spheres and #spheres>0 then
    for i=1,#spheres do
      local v=spheres[i]
      consider(v[1],v[2],v[3],v[4],'COL sphere '..i)
    end
    -- These triangles are physical COL faces, not shadow geometry.
    local faces=col.faces
    if faces then
      for i=1,#faces do
        local v=faces[i]
        consider(v[1],v[2],v[3],0,'COL mesh')
        consider(v[4],v[5],v[6],0,'COL mesh')
        consider(v[7],v[8],v[9],0,'COL mesh')
      end
    end
  else
    -- Catalog bounds are a conservative geometric envelope when no authored
    -- collision mesh exists. Include the roof: it can become lowest if rolled.
    local halfWidth=vehicle.halfWidth or 0
    local front=vehicle.frontExtent or 0
    local rear=vehicle.rearExtent or 0
    local bottom=vehicle.chassisBottomExtent or vehicle.halfHeight or 0
    local top=vehicle.chassisTopExtent or vehicle.halfHeight or 0
    for _,x in ipairs({-halfWidth,halfWidth}) do
      for _,y in ipairs({-rear,front}) do
        consider(x,y,-bottom,0,'chassis bounds')
        consider(x,y,top,0,'chassis bounds')
      end
    end
  end

  -- Include the tyre tread: a shallow River/WaterBlock may reach the wheels
  -- while the chassis origin and body are completely above the water.
  -- Match the existing wheel presentation's suspension-compression formula.
  local h=pose.handling
  local wheels=vehicle.wheels
  if wheels then
    local lower=(h and h.suspensionLowerLimit) or -0.14
    local upper=(h and h.suspensionUpperLimit) or 0
    for i=1,math.min(#wheels,4) do
      local w=wheels[i]
      local radius=(vehicle.radii and vehicle.radii[i]) or vehicle.radius
      if w and radius then
        local centerZ=w.z+lower
        local contact=contacts and contacts[i]
        if contact and contact.hit and contact.compression~=nil and h then
          local t=math.max(0,math.min(1,contact.compression))
          local contactStartZ=w.z+upper
          local contactEndZ=w.z+lower-radius
          centerZ=contactStartZ+(contactEndZ-contactStartZ)*t+radius
        end
        consider(w.x,w.y,centerZ,radius,'wheel '..labels[i])
      end
    end
  end
  if bestSource then
    return {position={bestX,bestY,bestZ},source=bestSource,
      belowChassisOriginM=p.z-bestZ}
  end
  return nil
end

return M
