-- In-game GELua part handles. Only the existing cosmetic adjustment owner writes transforms.
local M={}
local im=ui_imgui
local selectedVehicle,selectedPart,owner
local viewPointerBlocked=false
local mode='Move'
local drag
local hoverAxis
local gizmoCapturedMouse=false
-- Cylinder/sphere use ColorF; solid triangles use packed 0xRRGGBBAA.
local function gizmoColor(r,g,b)
  local function byte(v) return math.floor(v*255+0.5) end
  return {native=ColorF(r,g,b,1),packed=byte(r)*16777216+byte(g)*65536+byte(b)*256+255}
end
local axesColors={gizmoColor(1,0.25,0.25),gizmoColor(0.3,1,0.3),gizmoColor(0.3,0.5,1)}
local activeColor=gizmoColor(1,1,0.3)
local poseUnavailable=false
local tau=math.pi*2

local function length(v) return math.sqrt(v.x*v.x+v.y*v.y+v.z*v.z) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function sub(a,b) return vec3(a.x-b.x,a.y-b.y,a.z-b.z) end
local function add(a,b) return vec3(a.x+b.x,a.y+b.y,a.z+b.z) end
local function mul(a,n) return vec3(a.x*n,a.y*n,a.z*n) end
local function cross(a,b)
  return vec3(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
end
local function normalize(a) local n=length(a);return n>0 and mul(a,1/n) or a end
local function clamp(a,lo,hi) return math.max(lo,math.min(hi,a)) end
local function copy(a) return {a[1],a[2],a[3]} end
local function getSnapshot()
  local pose=envTraffic.selectorCurrentGELuaCosmeticGizmo(selectedPart,selectedVehicle)
  if not pose then return nil end
  return pose.adjustment,pose
end
local function endDrag()
  if not drag then return end
  drag=nil
  envTraffic.selectorEndCurrentGELuaCosmeticAdjustmentGesture(selectedVehicle)
  if owner=='vue' then envTraffic._notifyCarConfigChanged(selectedVehicle) end
end
function M.disable(requester)
  if requester and owner~=requester then return end
  endDrag()
  selectedVehicle,selectedPart,owner=nil,nil,nil
  viewPointerBlocked=false
  poseUnavailable=false
  hoverAxis=nil
  gizmoCapturedMouse=false
end
function M.enable(vehicleId,partId,requester)
  if owner=='vue' and requester~='vue' then return end
  if M.isActive(vehicleId,partId,requester) then return end
  M.disable()
  if envTraffic.selectorSplitActive() then return end
  selectedVehicle,selectedPart,owner=vehicleId,partId,requester
end
function M.isActive(vehicleId,partId,requester)
  return selectedVehicle==vehicleId and selectedPart==partId and (not requester or requester==owner)
end
function M.isViewOwned() return owner=='vue' end
function M.isViewDragging(id) return owner=='vue' and drag~=nil and selectedVehicle==id end
function M.setViewPointerBlocked(value)
  if owner=='vue' then
    viewPointerBlocked=value
    if value then endDrag();hoverAxis=nil;gizmoCapturedMouse=false end
  end
end
function M.getMode() return mode end
function M.isPoseUnavailable() return poseUnavailable end
function M.setMode(value,requester)
  if owner=='vue' and requester~='vue' then return end
  if mode~=value then endDrag();mode=value end
end
local function sizeFor(position)
  local camera=core_camera.getPosition()
  return clamp(length(sub(position,camera))*0.105,0.35,1.9)
end
local function closestAxis(ray,point,axis)
  local r=vec3(ray.dir)
  local w=sub(vec3(ray.pos),point)
  local c=dot(r,axis)
  local denominator=1-c*c
  if denominator<0.003 then return nil end
  local t=(dot(w,axis)-c*dot(w,r))/denominator
  local s=(dot(point,r)-dot(vec3(ray.pos),r))+c*t
  local dist=length(sub(add(point,mul(axis,t)),add(vec3(ray.pos),mul(r,s))))
  return t,dist,s
end
local function ringPosition(ray,point,axis)
  local o,r=vec3(ray.pos),vec3(ray.dir)
  local denominator=dot(r,axis)
  if math.abs(denominator)<0.035 then return nil end
  local t=dot(sub(point,o),axis)/denominator
  if t<=0 then return nil end
  local v=sub(add(o,mul(r,t)),point)
  return v,length(v)
end
local function findHovered(ray,pose,handleSize)
  local best,bestDist=nil,math.huge
  for i=1,3 do
    local axis=normalize(vec3(pose.axes[i]))
    local metric
    if mode=='Rotate' then
      local _,r=ringPosition(ray,vec3(pose.position),axis)
      if r then metric=math.abs(r-handleSize*0.84) end
    else
      local t,dist,s=closestAxis(ray,vec3(pose.position),axis)
      if t and t>=handleSize*0.13 and t<=handleSize*1.20 and s>0 then metric=dist end
    end
    if metric and metric<handleSize*0.18 and metric<bestDist then
      best,bestDist=i,metric
    end
  end
  return best
end
local function startDrag(ray,state,pose,axisIndex,handleSize)
  local axis=normalize(vec3(pose.axes[axisIndex]))
  local origin=vec3(pose.position)
  local start
  if mode=='Rotate' then
    start=ringPosition(ray,origin,axis)
    if not start then return end
    start=normalize(start)
  else
    start=closestAxis(ray,origin,axis)
    if not start then return end
  end
  drag={axisIndex=axisIndex,axis=axis,origin=origin,offsetAxes=pose.offsetAxes,
    position=copy(state.position),rotation=copy(state.rotation),scale=copy(state.scale),
    start=start,lastAngle=0,totalAngle=0,size=handleSize,
    gesture=selectedPart..':gizmo:'..mode}
end
local function apply(field,axis,value)
  return envTraffic.selectorSetCurrentGELuaCosmeticAdjustment(selectedPart,
    field,{axis=axis,value=value},drag.gesture)
end
local function moveDrag(ray)
  local t=closestAxis(ray,drag.origin,drag.axis)
  if not t then return end
  local delta=mul(drag.axis,t-drag.start)
  local values={}
  for i=1,3 do
    values[i]=drag.position[i]+dot(delta,vec3(drag.offsetAxes[i]))
    if values[i]<-20 or values[i]>20 then return end
  end
  for i=1,3 do
    local ok=apply('position',i,values[i])
    if not ok then return end
  end
end
local function rotateDrag(ray)
  local vector=ringPosition(ray,drag.origin,drag.axis)
  if not vector then return end
  vector=normalize(vector)
  local raw=math.atan2(dot(cross(drag.start,vector),drag.axis),dot(drag.start,vector))
  local diff=raw-drag.lastAngle
  if diff>math.pi then diff=diff-tau elseif diff< -math.pi then diff=diff+tau end
  drag.totalAngle=drag.totalAngle+diff
  drag.lastAngle=raw
  local angle=drag.rotation[drag.axisIndex]+math.deg(drag.totalAngle)
  if angle>=-360 and angle<=360 then apply('rotation',drag.axisIndex,angle) end
end
local function scaleDrag(ray)
  local t=closestAxis(ray,drag.origin,drag.axis)
  if not t then return end
  local value=clamp(drag.scale[drag.axisIndex]+(t-drag.start)/drag.size,0.05,10)
  apply('scale',drag.axisIndex,value)
end

-- A camera drag owns right mouse input; the gizmo only captures active left drags.
function M.update()
  if not selectedVehicle then return end
  if (owner=='vue' and viewPointerBlocked) or im.GetIO().KeyCtrl or im.IsMouseDown(1) then
    endDrag()
    hoverAxis=nil
    gizmoCapturedMouse=false
    return
  end
  local state,pose=getSnapshot()
  if not state then
    if owner=='vue' then local id=selectedVehicle;M.disable('vue');envTraffic._notifyCarConfigChanged(id);return end
    poseUnavailable=true
    endDrag()
    hoverAxis=nil
    gizmoCapturedMouse=false
    return
  end
  poseUnavailable=false
  local mouseDown=im.IsMouseDown(0)
  if drag and not mouseDown then
    endDrag()
    hoverAxis=nil
    gizmoCapturedMouse=false
    return
  end
  local capturedByOtherUI=im.GetIO().WantCaptureMouse and not gizmoCapturedMouse
  gizmoCapturedMouse=false
  if not drag and capturedByOtherUI then
    hoverAxis=nil
    return
  end
  local ray=getCameraMouseRay()
  if not ray then
    endDrag()
    hoverAxis=nil
    return
  end
  if drag then
    im.SetNextFrameWantCaptureMouse(true)
    gizmoCapturedMouse=true
    if mode=='Move' then moveDrag(ray)
    elseif mode=='Rotate' then rotateDrag(ray)
    else scaleDrag(ray) end
    return
  end
  local size=sizeFor(vec3(pose.position))
  hoverAxis=findHovered(ray,pose,size)
  if hoverAxis and mouseDown and im.IsMouseClicked(0) then
    startDrag(ray,state,pose,hoverAxis,size)
    if drag then
      im.SetNextFrameWantCaptureMouse(true)
      gizmoCapturedMouse=true
    end
  end
end

-- Native world-space markers, with depth testing disabled like node-grab X-ray.
-- Input picking continues to use the same world-space axes and dimensions.
local function line(a,b,radius,color)
  debugDrawer:drawCylinder(a,b,radius,color,false)
end
local coneSegments=16
local coneCos,coneSin={},{}
for i=1,coneSegments-1 do
  local theta=tau*i/coneSegments
  coneCos[i],coneSin[i]=math.cos(theta),math.sin(theta)
end
local function arrow(origin,axis,size,color)
  local tip=add(origin,mul(axis,size))
  local base=add(origin,mul(axis,size*0.73))
  line(origin,base,size*0.018,color.native)
  local anchor=math.abs(axis.z)<0.85 and vec3(0,0,1) or vec3(0,1,0)
  local u=mul(normalize(cross(axis,anchor)),size*0.12)
  local v=cross(axis,u)
  local first=add(base,u)
  local previous=first
  for i=1,coneSegments do
    local point=i==coneSegments and first or vec3(
      base.x+u.x*coneCos[i]+v.x*coneSin[i],
      base.y+u.y*coneCos[i]+v.y*coneSin[i],
      base.z+u.z*coneCos[i]+v.z*coneSin[i])
    debugDrawer:drawTriSolid(previous,point,tip,color.packed,false)
    debugDrawer:drawTriSolid(base,point,previous,color.packed,false)
    previous=point
  end
end
function M.draw()
  if not selectedVehicle or im.GetIO().KeyCtrl or im.IsMouseDown(1) then return end
  local _,pose=getSnapshot()
  poseUnavailable=not pose
  if not pose then return end
  local position=vec3(pose.position)
  local size=sizeFor(position)
  for i=1,3 do
    local axis=normalize(vec3(pose.axes[i]))
    local color=(drag and drag.axisIndex==i or not drag and hoverAxis==i)
        and activeColor or axesColors[i]
    if mode=='Rotate' then
      local anchor=math.abs(axis.z)<0.85 and vec3(0,0,1) or vec3(0,1,0)
      local u=mul(normalize(cross(axis,anchor)),size*0.84)
      local v=cross(axis,u)
      local old=add(position,u)
      for segment=1,32 do
        local theta=tau*segment/32
        local nextPoint=add(position,add(mul(u,math.cos(theta)),mul(v,math.sin(theta))))
        line(old,nextPoint,size*0.012,color.native)
        old=nextPoint
      end
    elseif mode=='Move' then
      arrow(position,axis,size,color)
    else
      local tip=add(position,mul(axis,size))
      line(position,tip,size*0.018,color.native)
      debugDrawer:drawSphere(tip,size*0.11,color.native,false)
    end
  end
  debugDrawer:drawSphere(position,size*0.045,activeColor.native,false)
end
return M
