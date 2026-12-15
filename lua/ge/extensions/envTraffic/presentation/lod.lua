-- EnvTraffic shared presentation/physics LOD selection (consumer-neutral; Atlas-ready).
-- Fail open if camera geometry is unavailable; never freeze based on stale rendered poses.
local M={}
local driverFocus=require('envTraffic/traffic/driverFocus')
local RAD=math.pi/180
-- Hoisted helpers: a frustum query must not allocate one capturing closure per
-- visible traffic car. Keep the same OBB plane projection in all five tests.
local function boxPlaneExtent(nx,ny,nz,hx,hy,hz,a,b,c)
  return hx*math.abs(nx*a.x+ny*a.y+nz*a.z)+
    hy*math.abs(nx*b.x+ny*b.y+nz*b.z)+
    hz*math.abs(nx*c.x+ny*c.y+nz*c.z)
end
-- Camera getters are an external BeamNG API boundary. Keep the single pcall
-- but supply a stable function instead of constructing a closure per update.
local function getVideoMode() return GFXDevice.getVideoMode() end
-- Use the native rotation convention, with owned reusable vectors and quaternion.
local rotation
local function cameraAxes(c,ctx,cam)
  if not cam.pos then
    cam.pos,cam.forward,cam.right,cam.up=vec3(),vec3(),vec3(),vec3()
  end
  rotation=rotation or quat()
  cam.pos:set(c.getPositionXYZ(ctx))
  rotation:set(c.getQuatXYZW(ctx))
  cam.forward:set(0,1,0);cam.forward:setRotate(rotation)
  cam.right:set(1,0,0);cam.right:setRotate(rotation)
  cam.up:set(0,0,1);cam.up:setRotate(rotation)
end
function M.camera(out)
  local c=core_camera
  if not c then return nil end
  out=out or {}
  if not pcall(cameraAxes,c,nil,out) then return nil end
  local fov=65*RAD
  if type(c.getFovRad)=="function" then
    local good,v=pcall(c.getFovRad)
    if good and tonumber(v) and v>0 then fov=v end
  elseif type(c.getFovDeg)=="function" then
    local good,v=pcall(c.getFovDeg)
    if good and tonumber(v) and v>0 then fov=v*RAD end
  end
  local aspect=16/9
  if GFXDevice and type(GFXDevice.getVideoMode)=="function" then
    local good,vm=pcall(getVideoMode)
    if good and vm and tonumber(vm.width) and tonumber(vm.height) and vm.height>0 then
      aspect=math.max(0.25,math.min(8,vm.width/vm.height))
    end
  end
  local tv=math.tan(math.max(.05,math.min(math.pi-.05,fov))*.5)
  out.tanV,out.tanH=tv,tv*aspect
  out._spotlightMargin=nil
  return out
end
-- Native gameengine.lua compensates narrow split views after finalCameraData
-- is produced. Match that projection, not the full-window aspect ratio.
local function appendCamera(result,ctx,width,height,split)
  local c=core_camera
  local fov=c.getFovRad(ctx)
  if not (fov>0 and fov<math.pi) then result.complete=false;return end
  local aspect=width/height
  if split and aspect<16/9 then
    local target=2*math.atan(math.tan(fov*.5)*(16/9)/aspect)
    fov=fov+(target-fov)*.33
  end
  local i=result.count+1
  local cam=result[i]
  if not cam then cam={};result[i]=cam end
  cameraAxes(c,ctx,cam)
  cam.context,cam.width,cam.height=ctx,width,height
  cam.fovDeg=fov/RAD
  local tv=math.tan(fov*.5)
  local th=tv*aspect
  if cam.tanV~=tv or cam.tanH~=th then cam._spotlightMargin=nil end
  cam.tanV,cam.tanH=tv,th
  result.count=i
end

-- Native splitScreen reconfigure publishes onSplitScreenLayoutChanged after
-- rebuilding contexts and applying all resolutions (including solo views).
-- Cache scalar layout data, never engine view handles. Retry incomplete layouts.
local splitContexts,splitWidths,splitHeights={},{},{}
local layoutDirty=true
local splitCount=0
function M.invalidateCameraLayout()
  layoutDirty=true
end
local function refreshSplitLayout()
  local ids=core_camera.getContextIds()
  table.sort(ids)
  splitCount=0
  layoutDirty=false
  for i=1,#ids do
    local ctx=ids[i]
    if ctx:match('^splitscreen%d+$') then
      splitCount=splitCount+1
      local view=RenderViewManagerInstance:getView(ctx)
      local res=view and view.resolution
      local w,h=res and res.x or 0,res and res.y or 0
      splitContexts[splitCount],splitWidths[splitCount],splitHeights[splitCount]=ctx,w,h
      if w<=0 or h<=0 then layoutDirty=true end
    end
  end
  for i=splitCount+1,#splitContexts do
    splitContexts[i],splitWidths[i],splitHeights[i]=nil,nil,nil
  end
end

-- Caller-owned reusable records. Only the first count entries are current.
function M.collectCameras(result)
  result.count=0
  result.split=false
  result.complete=core_camera~=nil and RenderViewManagerInstance~=nil
  if not result.complete then layoutDirty=true;return end
  if render_splitScreen and render_splitScreen.getCurrentConfiguration() then
    result.split=true
    if layoutDirty then refreshSplitLayout() end
    if splitCount>0 then
      for i=1,splitCount do
        local w,h=splitWidths[i],splitHeights[i]
        if w<=0 or h<=0 then result.complete=false
        elseif w~=2 or h~=2 then appendCamera(result,splitContexts[i],w,h,true) end
      end
      if result.count==0 then result.complete=false end
      return
    end
    result.complete=false;layoutDirty=true;return
  else
    layoutDirty=true
  end
  -- Main view can resize independently of split-screen layout notifications.
  local view=RenderViewManagerInstance:getView('main')
  local res=view and view.resolution
  if res and res.x>0 and res.y>0 then appendCamera(result,'main',res.x,res.y,false) end
  if result.count==0 then result.complete=false end
end

-- Distances are shared admission: the nearest displayed camera wins.
local function distanceSquared(p,ref)
  local x,y,z=p.x-ref.x,p.y-ref.y,p.z-ref.z
  return x*x+y*y+z*z
end
function M.nearestDistanceSquared(views,p,fallback)
  if not views then return fallback and distanceSquared(p,fallback) end
  if not views.complete then
    return fallback and not views.split and views.count==0 and distanceSquared(p,fallback) or nil
  end
  local nearest=distanceSquared(p,views[1].pos)
  for i=2,views.count do
    local d=distanceSquared(p,views[i].pos)
    if d<nearest then nearest=d end
  end
  return nearest
end

-- A conservative full-sphere frustum test for one-shot actor placement/removal.
function M.sphereVisible(cam,p,radius)
  if not cam then return true end
  local x,y,z=p.x-cam.pos.x,p.y-cam.pos.y,p.z-cam.pos.z
  local f,r,u=cam.forward,cam.right,cam.up
  local d=x*f.x+y*f.y+z*f.z
  if d < -radius then return false end
  local h,v=cam.tanH,cam.tanV
  local side=math.abs(x*r.x+y*r.y+z*r.z)
  local elev=math.abs(x*u.x+y*u.y+z*u.z)
  return side-d*h<=radius*math.sqrt(1+h*h) and elev-d*v<=radius*math.sqrt(1+v*v)
end
-- A missing view cannot prove that a shared effect is out of range.
-- Nil z preserves the horizontal-only skidmark admission metric.
function M.withinCameraDistance(views,x,y,z,radiusSq)
  if not views.complete then return true end
  for i=1,views.count do
    local p=views[i].pos
    local dx,dy,dz=x-p.x,y-p.y,z and z-p.z or 0
    if dx*dx+dy*dy+dz*dz<=radiusSq then return true end
  end
  return false
end
function M.distanceReference(out)
  if core_camera then
    local good,x,y,z=pcall(core_camera.getPositionXYZ)
    if good and x then
      if out then out:set(x,y,z);return out,"camera" end
      return vec3(x,y,z),"camera"
    end
  end
  -- When camera geometry is unavailable, fall back to the same effective
  -- player as traffic population/physics. Normal camera tiers are unchanged.
  local p,kind=driverFocus.position()
  if p then return p,kind end
  return nil,"none"
end
function M.referencePosition(camera)
  if camera then return camera.pos,"camera" end
  return M.distanceReference()
end
function M.isFar(pos,ref,radiusSq)
  if not pos or not ref then return false end
  local x,y,z=pos.x-ref.x,pos.y-ref.y,pos.z-ref.z
  return x*x+y*y+z*z>radiusSq
end
-- VLO enters at 150m on axis and 100m at the screen edge; retain it
-- for 5m below the entry threshold, never inside the 100m detail sphere.
function M.vloOnly(cam,car,distSq)
  if not distSq or distSq<100*100 then return false end
  if distSq>=150*150 then return true end
  if not cam then return false end
  local p=car.state.pos
  local dx,dy,dz=p.x-cam.pos.x,p.y-cam.pos.y,p.z-cam.pos.z
  local depth=dx*cam.forward.x+dy*cam.forward.y+dz*cam.forward.z
  if depth<=0 then return true end
  local side=dx*cam.right.x+dy*cam.right.y+dz*cam.right.z
  local elev=dx*cam.up.x+dy*cam.up.y+dz*cam.up.z
  local edge=math.min(1,math.max(math.abs(side)/(depth*cam.tanH),math.abs(elev)/(depth*cam.tanV)))
  local threshold=150-50*edge*edge
  if car._hybridVloOnly then threshold=math.max(100,threshold-5) end
  return distSq>=threshold*threshold
end
function M.visible(cam,car,lightTanH,lightTanV,pose)
  if not cam or not car or not car.state then return true end
  local s=pose or car.state -- explicit submitted pose only for presentation-sensitive callers
  local p=s.pos
  local dx,dy,dz=p.x-cam.pos.x,p.y-cam.pos.y,p.z-cam.pos.z
  local depth=dx*cam.forward.x+dy*cam.forward.y+dz*cam.forward.z
  local side=dx*cam.right.x+dy*cam.right.y+dz*cam.right.z
  local elev=dx*cam.up.x+dy*cam.up.y+dz*cam.up.z
  -- Never use an unrelated real vehicle as the frustum footprint.
  -- Unknown geometry is visible until its own descriptor becomes available.
  if not car.halfWidth or not car.frontExtent or not car.rearExtent or not car.halfHeight then
    return true
  end
  local hx=math.max(0.1,car.halfWidth)
  local hy=math.max(.1,car.frontExtent,car.rearExtent)
  local hz=math.max(.4,car.halfHeight)
  -- Exact projection of oriented chassis bounds onto each frustum plane.
  local a,b,c=s.right,s.forward,s.up
  if not a or not b or not c then return true end
  local f,r,u=cam.forward,cam.right,cam.up
  if depth<=0.02 and depth+boxPlaneExtent(f.x,f.y,f.z,hx,hy,hz,a,b,c)<=0.02 then return false end
  local th,tv=lightTanH or cam.tanH,lightTanV or cam.tanV
  if side>depth*th and side-depth*th>boxPlaneExtent(r.x-f.x*th,r.y-f.y*th,r.z-f.z*th,hx,hy,hz,a,b,c) then return false end
  if -side>depth*th and -side-depth*th>boxPlaneExtent(-r.x-f.x*th,-r.y-f.y*th,-r.z-f.z*th,hx,hy,hz,a,b,c) then return false end
  if elev>depth*tv and elev-depth*tv>boxPlaneExtent(u.x-f.x*tv,u.y-f.y*tv,u.z-f.z*tv,hx,hy,hz,a,b,c) then return false end
  if -elev>depth*tv and -elev-depth*tv>boxPlaneExtent(-u.x-f.x*tv,-u.y-f.y*tv,-u.z-f.z*tv,hx,hy,hz,a,b,c) then return false end
  return true
end
-- Reject only when every displayed camera rejects. An incomplete view set
-- cannot prove that a vehicle is offscreen.
function M.visibleAny(views,car)
  if not views.complete then return true end
  for i=1,views.count do
    if M.visible(views[i],car) then return true end
  end
  return false
end
function M.vloOnlyAll(views,car,nearestSq)
  if not nearestSq or nearestSq<100*100 then return false end
  if nearestSq>=150*150 then return true end
  if not views.complete then return false end
  if views.count==1 then return M.vloOnly(views[1],car,nearestSq) end
  for i=1,views.count do
    local cam=views[i]
    if not M.vloOnly(cam,car,distanceSquared(car.state.pos,cam.pos)) then return false end
  end
  return true
end

-- Add an angular buffer beyond both horizontal and vertical screen edges.
-- Cache the expanded tangents on this frame's camera, not per traffic car.
-- At 0 degrees the normal frustum planes and their exact OBB tests are retained.
local function lightingTans(cam,margin)
  if margin<=0 then return cam.tanH,cam.tanV end
  if cam._spotlightMargin~=margin then
    local extra=margin*RAD
    local halfMax=math.pi*0.5-0.01
    cam._spotlightTanH=math.tan(math.min(halfMax,math.atan(cam.tanH)+extra))
    cam._spotlightTanV=math.tan(math.min(halfMax,math.atan(cam.tanV)+extra))
    cam._spotlightMargin=margin
  end
  return cam._spotlightTanH,cam._spotlightTanV
end
-- Once an expanded view would reach behind the camera, tan(FOV/2) is no
-- longer a valid frustum representation. For wide margins, measure the
-- angular separation from the *original rectangular frustum*. The nearest
-- direction lies inside it, on one of its four faces, or at one of its corners.
-- Use a bounding sphere only for this wide-angle admission test so an
-- offscreen but partially visible vehicle is never prematurely excluded.
local function lightingWideVisible(cam,car,margin)
  local s=car.state
  local p=s.pos
  local dx,dy,dz=p.x-cam.pos.x,p.y-cam.pos.y,p.z-cam.pos.z
  local depth=dx*cam.forward.x+dy*cam.forward.y+dz*cam.forward.z
  local side=dx*cam.right.x+dy*cam.right.y+dz*cam.right.z
  local elev=dx*cam.up.x+dy*cam.up.y+dz*cam.up.z
  local hx=math.max(car.halfWidth or 0,car.halfWidth and 0.1 or 2)
  local hy=math.max(car.frontExtent or 0,car.rearExtent or 0,car.frontExtent and car.rearExtent and 0.1 or 5)
  local hz=math.max(car.halfHeight or 0,car.halfHeight and 0.4 or 2)
  local radius=math.sqrt(hx*hx+hy*hy+hz*hz)
  local distSq=depth*depth+side*side+elev*elev
  if distSq<=radius*radius then return true end
  local dist=math.sqrt(distSq)
  local limit=margin*RAD+math.asin(radius/dist)
  if limit>=math.pi then return true end
  local threshold=math.cos(limit)
  local th,tv=cam.tanH,cam.tanV
  if depth>=0 and math.abs(side)<=th*depth and math.abs(elev)<=tv*depth then return true end
  -- Four corner rays: the best corner matches the signs of side and elev.
  local best=(depth+th*math.abs(side)+tv*math.abs(elev))
    /(dist*math.sqrt(1+th*th+tv*tv))
  if best>=threshold then return true end
  -- Each rectangular face is a sector of a plane through the camera.
  -- The orthogonal projection is the nearest ray only when it is inside
  -- the face; otherwise the nearest point is one of the corners above.
  for sign=-1,1,2 do
    local q=(depth+sign*th*side)/(1+th*th)
    if q>0 and math.abs(elev)<=tv*q then
      local norm=math.sqrt((1+th*th)*q*q+elev*elev)
      local similarity=((1+th*th)*q*q+elev*elev)/(dist*norm)
      if similarity>=threshold then return true end
    end
    q=(depth+sign*tv*elev)/(1+tv*tv)
    if q>0 and math.abs(side)<=th*q then
      local norm=math.sqrt((1+tv*tv)*q*q+side*side)
      local similarity=((1+tv*tv)*q*q+side*side)/(dist*norm)
      if similarity>=threshold then return true end
    end
  end
  return false
end
-- Spotlight culling must not inherit visible()'s fail-open behavior for
-- incomplete vehicle bounds/axes. Fall back to a conservative view-sphere.
function M.lightingVisible(cam,car,marginDegrees)
  local margin=marginDegrees or 0
  if margin>=180 then return true end
  -- Preserve V951's oriented-box test and existing 0-20 degree behavior.
  -- Wider margins may wrap behind the camera and require a spherical test.
  if margin>20 then return lightingWideVisible(cam,car,margin) end
  local th,tv=lightingTans(cam,margin)
  local s=car.state
  if car.halfWidth and car.frontExtent and car.rearExtent and car.halfHeight
      and s.right and s.forward and s.up then
    return M.visible(cam,car,th,tv)
  end
  local p=s.pos
  local dx,dy,dz=p.x-cam.pos.x,p.y-cam.pos.y,p.z-cam.pos.z
  local depth=dx*cam.forward.x+dy*cam.forward.y+dz*cam.forward.z
  local side=dx*cam.right.x+dy*cam.right.y+dz*cam.right.z
  local elev=dx*cam.up.x+dy*cam.up.y+dz*cam.up.z
  local hx=math.max(2,car.halfWidth or 0)
  local hy=math.max(5,car.frontExtent or 0,car.rearExtent or 0)
  local hz=math.max(2,car.halfHeight or 0)
  local radius=math.sqrt(hx*hx+hy*hy+hz*hz)
  if depth+radius<=0.02 then return false end
  if math.abs(side)-depth*th>radius*math.sqrt(1+th*th) then return false end
  if math.abs(elev)-depth*tv>radius*math.sqrt(1+tv*tv) then return false end
  return true
end
function M.lightingVisibleAny(views,car,margin)
  if views.count==0 then return false end
  if not views.complete then return true end
  for i=1,views.count do
    if M.lightingVisible(views[i],car,margin) then return true end
  end
  return false
end
return M
