-- Dedicated vehicle manager presentation only: the real GELua actor, never its native host.
local M={active=false}
local entry,bounds,points,nativeId
local incompatible=false
local aircraftBounds={}

function M.clear()
  M.active=false
  entry,bounds,nativeId=nil,nil,nil
end

function M.routeActive()
  local route=ui_router and ui_router.getCurrent and ui_router.getCurrent()
  local name=route and route.request and route.request.name
  return name=='pause' or name=='pause.vehicle' or name=='pause.manageVehicles'
end

-- Non-car descriptors are external asset data. Normalize once per highlight.
local function normalizeBounds(raw)
  if type(raw)~='table' then return nil end
  local lo,hi=raw.minimum,raw.maximum
  if type(lo)~='table' or type(hi)~='table' then return nil end
  local x0,y0,z0=tonumber(lo[1]),tonumber(lo[2]),tonumber(lo[3])
  local x1,y1,z1=tonumber(hi[1]),tonumber(hi[2]),tonumber(hi[3])
  if not (x0 and y0 and z0 and x1 and y1 and z1 and x0<x1 and y0<y1 and z0<z1
      and x0>-math.huge and y0>-math.huge and z0>-math.huge
      and x1<math.huge and y1<math.huge and z1<math.huge) then return nil end
  aircraftBounds[1],aircraftBounds[2],aircraftBounds[3]=-x1,-y1,z0
  aircraftBounds[4],aircraftBounds[5],aircraftBounds[6]=-x0,-y0,z1
  return aircraftBounds
end

function M.set(actor)
  if entry==actor and M.active then return true end
  M.clear()
  if not actor or incompatible then return end
  -- Native drawing API is an external engine boundary, checked only on entry.
  if not debugDrawer or not debugDrawer.drawLineInstance then
    incompatible=true
    log('W','EnvTraffic.VehicleManager','GELua highlight disabled: native drawLineInstance unavailable')
    return
  end
  local pose,geometry=actor.instance.getPauseHighlightGeometry()
  if not pose or not geometry then return end
  local b=actor.kind=='car' and geometry or normalizeBounds(geometry.bounds) or normalizeBounds(geometry.chassisBounds)
  if not b then return end
  if not points then
    points={}
    for i=1,8 do points[i]=vec3(0,0,0) end
  end
  entry,bounds=actor,b
  M.active=true
  return true
end

function M.setNative(id,vehicle)
  if not vehicle or not vehicle.getSpawnWorldOOBB or not debugDrawer or not debugDrawer.drawLineInstance then M.clear();return false end
  local box=vehicle:getSpawnWorldOOBB()
  if not box or not box.getPoint then M.clear();return false end
  M.clear()
  if not points then points={};for i=1,8 do points[i]=vec3(0,0,0) end end
  nativeId=id
  M.active=true
  return true
end

function M.draw(registry)
  if nativeId then
    local v=be:getObjectByID(nativeId)
    if not v or v.playerUsable~=true or not v:getActive() then M.clear();return end
    local box=v:getSpawnWorldOOBB()
    if not box or not box.getPoint then M.clear();return end
    for i=1,8 do local q=box:getPoint(i-1);points[i]:set(q.x,q.y,q.z) end
  else
    if not entry or registry.get(entry.id)~=entry then M.clear();return end
    local pose=entry.instance.getPauseHighlightGeometry()
    if not pose then M.clear();return end
    local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
    local b=bounds
    for i=1,8 do
      local x=(i==2 or i==3 or i==6 or i==7) and b[4] or b[1]
      local y=(i==3 or i==4 or i==7 or i==8) and b[5] or b[2]
      local z=i>4 and b[6] or b[3]
      points[i]:set(p.x+r.x*x+f.x*y+u.x*z,p.y+r.y*x+f.y*y+u.y*z,p.z+r.z*x+f.z*y+u.z*z)
    end
  end
  -- Same white/orange pulse, alpha and thickness as native Manage Vehicles.
  local pulse=(math.sin(os.clock()*4)+1)*0.5
  local color=ColorF(1,1-0.6*pulse,1-pulse,0.95)
  for i=1,4 do
    local j=i%4+1
    debugDrawer:drawLineInstance(points[i],points[j],3,color)
    debugDrawer:drawLineInstance(points[i+4],points[j+4],3,color)
    debugDrawer:drawLineInstance(points[i],points[i+4],3,color)
  end
end
return M
