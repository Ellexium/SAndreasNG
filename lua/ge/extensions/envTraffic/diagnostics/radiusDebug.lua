-- EnvTraffic V028Z radius volume visualizer.
-- Independent 3D radius volumes around the active camera and/or BeamNG player vehicle.

local M={}
local driverFocus=require('envTraffic/traffic/driverFocus')
local population=require('envTraffic/traffic/populationManager')

local mode="off" -- off | camera | player | both
local shape="sphere" -- sphere | cylinder
local radiusMeters=150.0
local forwardArrow=false

-- The sphere uses BeamNG's native debug sphere so the radius is a genuine
-- world-space 3D volume instead of a nearly invisible ground ring.
local SPHERE_ALPHA=0.10

-- Cylinder-stack visualization: several horizontal rings spanning a full
-- diameter vertically. This deliberately looks like a stack of hoops so it is
-- easy to judge the horizontal radius even when the camera sits inside it.
local CYLINDER_SEGMENTS=48
local CYLINDER_RINGS=11
local CAMERA_RGB={r=0.10,g=0.85,b=1.00}
local PLAYER_RGB={r=1.00,g=0.55,b=0.10}

local function point(x,y,z)
  return vec3(x,y,z)
end

local function getCameraPos()
  if core_camera and type(core_camera.getPosition)=="function" then
    local ok,p=pcall(function() return core_camera.getPosition() end)
    if ok and p then return p end
  end
  if type(getCameraPosition)=="function" then
    local ok,p=pcall(getCameraPosition)
    if ok and p then return p end
  end
  return nil
end

local function getPlayerPos()
  local pos=driverFocus.position()
  return pos
end

local function drawCircleXY(center,radius,z,color,width)
  local prev=nil
  local first=nil
  for i=0,CYLINDER_SEGMENTS-1 do
    local a=(i/CYLINDER_SEGMENTS)*math.pi*2
    local p=point(
      (center.x or 0)+math.cos(a)*radius,
      (center.y or 0)+math.sin(a)*radius,
      z
    )
    if not first then first=p end
    if prev then debugDrawer:drawLine(prev,p,color,width or 2) end
    prev=p
  end
  if prev and first then debugDrawer:drawLine(prev,first,color,width or 2) end
end

local function drawGreatCircle(center,radius,plane,color,width)
  local prev=nil
  local first=nil
  local cx,cy,cz=center.x or 0,center.y or 0,center.z or 0
  for i=0,CYLINDER_SEGMENTS-1 do
    local a=(i/CYLINDER_SEGMENTS)*math.pi*2
    local ca,sa=math.cos(a),math.sin(a)
    local x,y,z=cx,cy,cz
    if plane=="xy" then x=cx+ca*radius; y=cy+sa*radius
    elseif plane=="xz" then x=cx+ca*radius; z=cz+sa*radius
    else y=cy+ca*radius; z=cz+sa*radius end
    local p=point(x,y,z)
    if not first then first=p end
    if prev then debugDrawer:drawLine(prev,p,color,width or 2) end
    prev=p
  end
  if prev and first then debugDrawer:drawLine(prev,first,color,width or 2) end
end

local function drawSphereVolume(center,radius,rgb)
  radius=math.abs(tonumber(radius) or 0)
  if radius<=0 or not center or not debugDrawer then return end

  -- Native translucent 3D volume plus three orthogonal great circles. The
  -- cage keeps the radius readable even while the camera is inside the sphere.
  local fill=ColorF(rgb.r,rgb.g,rgb.b,SPHERE_ALPHA)
  local edge=ColorF(rgb.r,rgb.g,rgb.b,0.82)
  local c=point(center.x or 0,center.y or 0,center.z or 0)
  debugDrawer:drawSphere(c,radius,fill)
  drawGreatCircle(center,radius,"xy",edge,2)
  drawGreatCircle(center,radius,"xz",edge,2)
  drawGreatCircle(center,radius,"yz",edge,2)
end

local function drawCylinderStack(center,radius,rgb)
  radius=math.abs(tonumber(radius) or 0)
  if radius<=0 or not center or not debugDrawer then return end

  local cx,cy,cz=center.x or 0,center.y or 0,center.z or 0
  local halfHeight=radius

  for i=0,CYLINDER_RINGS-1 do
    local t=(CYLINDER_RINGS==1) and 0.5 or (i/(CYLINDER_RINGS-1))
    local z=cz-halfHeight+(2*halfHeight*t)
    -- Make the center, top and bottom hoops slightly stronger.
    local isKey=(i==0 or i==CYLINDER_RINGS-1 or i==math.floor((CYLINDER_RINGS-1)/2))
    local alpha=isKey and 0.95 or 0.52
    local ringColor=ColorF(rgb.r,rgb.g,rgb.b,alpha)
    drawCircleXY({x=cx,y=cy,z=z},radius,z,ringColor,isKey and 3 or 2)
  end
end

local function drawVolume(center,radius,rgb)
  if shape=="cylinder" then
    drawCylinderStack(center,radius,rgb)
  else
    drawSphereVolume(center,radius,rgb)
  end
end

function M.setMode(value)
  value=tostring(value or "off")
  if value~="off" and value~="camera" and value~="player" and value~="both" then return false end
  mode=value
  return true
end

function M.setShape(value)
  value=tostring(value or "sphere")
  if value~="sphere" and value~="cylinder" then return false end
  shape=value
  return true
end

function M.setRadius(value)
  local n=tonumber(value)
  if not n then return false end
  radiusMeters=math.abs(n)
  return true
end

function M.setForwardArrow(enabled)
  forwardArrow=(not not enabled)
  return true
end

-- Debug-only forward heading. The window is no longer tied to speed.
local function arrowHeading()
  local active=driverFocus.active()
  if active then
    local s=active.state
    local v=s and s.moveSpeed
    if v and v.x*v.x+v.y*v.y>0.0001 then return v end
    return s and s.forward
  end
  local veh=be and be:getPlayerVehicle(0)
  if not veh then return nil end
  local ok,v=pcall(function() return veh:getDirectionVector() end)
  return ok and v
end

local function drawForwardArrow()
  if not debugDrawer then return end
  local p=getPlayerPos()
  if not p then return end
  local px,py,pz=p.x or 0,p.y or 0,(p.z or 0)+2.2
  local dir=arrowHeading()
  if not dir then return end
  local len=math.sqrt(dir.x*dir.x+dir.y*dir.y)
  if len<1e-4 then return end
  local fx,fy=dir.x/len,dir.y/len
  local minimum=population.forwardSpawnMinimum()
  local maximum=population.forwardSpawnMaximum()
  local base=point(px,py,pz)
  local ex,ey=px+fx*minimum,py+fy*minimum
  local tip=point(ex,ey,pz)
  local c=ColorF(1.0,0.88,0.1,0.96)
  debugDrawer:drawLine(base,tip,c,4)
  local wing=math.min(12,math.max(5,minimum*.04))
  local ax,ay=-fy,fx
  debugDrawer:drawLine(tip,point(ex-fx*wing+ax*wing*.45,ey-fy*wing+ay*wing*.45,pz),c,4)
  debugDrawer:drawLine(tip,point(ex-fx*wing-ax*wing*.45,ey-fy*wing-ay*wing*.45,pz),c,4)
  -- Thin cyan continuation and end bar show the max population radius.
  local cx,cy=px+fx*maximum,py+fy*maximum
  local outer=ColorF(.13,.83,1,.80)
  debugDrawer:drawLine(tip,point(cx,cy,pz),outer,2)
  debugDrawer:drawLine(point(cx-ax*7,cy-ay*7,pz),
    point(cx+ax*7,cy+ay*7,pz),outer,3)
end

function M.getSnapshot()
  local cp=getCameraPos()
  local pp=getPlayerPos()
  return {
    mode=mode,
    shape=shape,
    radiusMeters=radiusMeters,
    forwardArrow=forwardArrow,
    forwardArrowMinimum=population.forwardSpawnMinimum(),
    forwardArrowMaximum=population.forwardSpawnMaximum(),
    cameraAvailable=cp~=nil,
    playerAvailable=pp~=nil,
    cameraPos=cp and {x=cp.x,y=cp.y,z=cp.z} or nil,
    playerPos=pp and {x=pp.x,y=pp.y,z=pp.z} or nil,
  }
end

function M.onPreRender()
  if forwardArrow then drawForwardArrow() end
  if mode=="off" then return end
  if mode=="camera" or mode=="both" then
    drawVolume(getCameraPos(),radiusMeters,CAMERA_RGB)
  end
  if mode=="player" or mode=="both" then
    drawVolume(getPlayerPos(),radiusMeters,PLAYER_RGB)
  end
end

function M.reset()
  mode="off"
  shape="sphere"
  radiusMeters=150.0
  forwardArrow=false
end

return M
