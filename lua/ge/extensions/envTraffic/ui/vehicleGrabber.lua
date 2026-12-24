local M={}
local im=ui_imgui
local terra=require('envTraffic/bridge/terraEnvironment')
local core=require('envTraffic/physics/geRuntime')
local spring=require('envTraffic/physics/vehicleGrabSpring')(core)
local V=core.V
local nativeLink=require('envTraffic/bridge/nativeNodeLink')
local rigidParts=require('envTraffic/physics/generalFragmentManager')
local lod=require('envTraffic/presentation/lod')
local grab,captured,native,hooks
local groups={}
local invalidPoints,movedPoints,remappedPoints={},{},{}
local samplePhase=0
local pairsBySource={}
local mountLoads={}
local mountResistance=10
local xray=false
local surfaceDebug=false
local surfaceCounts={chassis=0,attached=0,detached=0}
local depthMarkers,depthMarkerCount={},0
local depthLines,depthLineCount={},0
local markerScopes,lineScopes={},{}
local pendingFix
local BASE_RADIUS=.05
local MAX_DISTANCE=200
local VLUA_RADIUS_SQ=30*30
local MIN_ALIGNMENT=.95
local CONE_SIN=math.sqrt(1-MIN_ALIGNMENT*MIN_ALIGNMENT)
local activeColor=ColorF(1,.4,0,1)
local couplingColor=ColorF(0,1,1,1)
local minimumColor=ColorF(1-(74/255)*.3,1,1-(227/255)*.3,1)
local ACTIVE_STYLE,COUPLING_STYLE=0,-1
local linkColor=ColorF(0,0,0,180/255)
local bounds=setmetatable({},{__mode="k"})
local scanCandidate,nativeCandidate={point={}},{point={}}
local lastRayReach,lastRayVisible

local function scopeEntity(entity,fleet,fragment)
  if fleet or (fragment and entity.vluaGrabScope) then return entity end
end
local function inRange(entity,camera)
  return not entity or (camera and not lod.isFar(entity.state.pos,camera,VLUA_RADIUS_SQ))
end
local function clearDepthQueues()
  depthMarkerCount,depthLineCount=0,0
  for i in pairs(markerScopes) do markerScopes[i]=nil end
  for i in pairs(lineScopes) do lineScopes[i]=nil end
end
local function poseOf(g)
  -- A pose sample belongs to one synchronous UI or constraint refresh only.
  if g.samplePhase~=samplePhase then
    local pose,shape
    if g.fleet then pose,shape=g.fleet.grabPose(g.entity,g.epoch)
    elseif g.fragment then pose,shape=g.fragment.grabPose(g.entity,g.epoch)
    else pose,shape=g.entity.instance.getDestructionVfxTarget() end
    g.samplePhase,g.samplePose,g.sampleShape=samplePhase,pose,shape
  end
  return g.samplePose,g.sampleShape
end
local function physicsState(group)
  if group.fleet or group.fragment then return group.entity.state end
  return group.entity.instance.getGrabPhysicsState()
end
local function eachSupport(entity,owner,fragment,pose,visit)
  if owner then owner.eachGrabSupport(entity,pose,visit)
  elseif not fragment and entity.instance.eachGrabSupport then entity.instance.eachGrabSupport(visit) end
end
local function fragmentOwner(entity,fleet,fragment)
  if fragment then return nil,0 end
  if fleet then return fleet.getGrabFragmentOwner(entity) end
  if entity.instance.getGrabFragmentOwner then return entity.instance.getGrabFragmentOwner() end
  return entity.instance,0
end
local function sync(group)
  if not group.fleet then return true end
  -- Range teardown sends only the final empty snapshot.
  if group.rangeDropped and next(group.points) then return true end
  if not group.fleet.sendGrab(group.entity,group.epoch,group.points,native.state.strength) then return false end
  for _,g in pairs(group.points) do
    if g.sharedForce then g.sharedImpulse=nil end
    g.articulatedImpulse,g.articulatedTorque=nil,nil
  end
  return true
end
local function finishDrag()
  local g=grab
  grab=nil;captured=false
  if not g then return end
  native.onNodegrab(false)
  if g.previousCamera and commands.isFreeCamera() then
    commands.setGameCamera()
    core_camera.setByName(0,g.previousCamera,true)
  end
end
local function erasePoint(g)
  local group=g.group
  if g.part then group.partCount=group.partCount-1 end
  group.points[g.index]=nil
  if not next(group.points) then groups[group.entity]=nil end
end
local function unlinkPoint(g)
  local group=g.group
  if grab==g then finishDrag() end
  if pendingFix==g then pendingFix=nil end
  nativeLink.remove(g)
  erasePoint(g)
  sync(group)
end
local function removePoint(g)
  local pair=g.pair
  if pair then
    pairsBySource[pair.a]=nil
    pair.a.pair,pair.b.pair=nil,nil
    local other=pair.a==g and pair.b or pair.a
    unlinkPoint(other)
  end
  unlinkPoint(g)
end
local function dropGroup(group)
  while next(group.points) do
    local _,g=next(group.points)
    removePoint(g)
  end
end
function M.cancel(e)
  if e then
    if groups[e] then dropGroup(groups[e]) end
  else
    while next(groups) do local _,group=next(groups);dropGroup(group) end
    captured=false;pendingFix=nil;mountLoads={};clearDepthQueues()
  end
end
local function releaseDrag()
  local g=grab
  local group=g.group
  finishDrag()
  if not g.pinned then
    erasePoint(g)
    sync(group)
  end
end
local function revealAllowed()
  return native and native.state.mouseActive and not native.state.active
    and (grab~=nil or not native.state.grabbing)
end
local function hasPins()
  for _,group in pairs(groups) do
    for _,g in pairs(group.points) do if g.pinned then return true end end
  end
  return false
end
local function ensureGroup(best)
  local group=groups[best.entity]
  if not group then
    group={entity=best.entity,shape=best.shape,fleet=best.fleet,fragment=best.fragment,points={},
      strength=native.state.strength,partCount=0,
      physicsKind=best.fragment and 'fragment' or (best.fleet and 'car' or best.entity.kind),
      apply=best.fragment and spring.fragmentGroup or ((best.fleet or best.entity.kind=='car') and spring.carGroup or spring.siGroup)}
    if best.fragment then group.epoch=best.entity.activationSerial end
    if best.fleet then
      group.epoch=best.entity._populationEpoch or 0
      if not best.fleet.forcePlayerInteracted(best.entity.id) then return false end
      group.armIn=2;group.sendIn=0
    end
    groups[best.entity]=group
  end
  return group
end
local function setPointStrength(g,strength)
  if g.strength==strength then return end
  g.strength=strength
  if strength==0 then
    local f=g.sharedForce
    if f then f.x,f.y,f.z=0,0,0;g.sharedImpulse=nil end
    f=g.articulatedForce
    if f then f.x,f.y,f.z=0,0,0;g.articulatedImpulse,g.articulatedTorque=nil,nil end
  end
end
local function publishStrength(group,strength)
  if group.strength==strength then return end
  group.strength=strength
  for _,g in pairs(group.points) do setPointStrength(g,strength) end
  if group.fleet then group.sendIn=0 end
end
local function migratePoint(g,body,manager)
  -- The same object is retained by nativeLink and pairsBySource. Only its
  -- physics owner and coordinate basis change; never release the mouse/pin.
  g.entity,g.shape,g.index,g.sphere=body,body.shape,g.partIndex,body.shape.spheres[g.partIndex]
  g.fragment,g.fleet,g.supportIdentity=manager,nil,nil
  g.part,g.partIndex,g.partActivation,g.partManager=nil,nil,nil,nil
  g.hinge,g.articulatedForce,g.articulatedImpulse,g.articulatedTorque=nil,nil,nil,nil
  local group=ensureGroup(g)
  g.group=group
  setPointStrength(g,group.strength)
  group.points[g.index]=g
  if g.pair or g.nativeLink then group.tow=nativeLink.towSettings() end
  if g.nativeLink then g.nativeLink.previousSource=nil end
end
local supportGroup
local function refreshSupport(i,identity,x,y,z)
  local g=supportGroup.points[i]
  if g and g.supportIdentity==identity then
    g.sphere[1],g.sphere[2],g.sphere[3]=x,y,z
    g.supportSeen=true
  end
end
local function clearOrphanMountLoads()
  for root,row in pairs(mountLoads) do
    local g=row.point
    if not g or g.group.points[g.index]~=g then mountLoads[root]=nil end
  end
end
local function pruneRange()
  local camera,sampled,dropped
  for _,group in pairs(groups) do
    local entity=scopeEntity(group.entity,group.fleet,group.fragment)
    if entity then
      if not sampled then camera=core_camera.getPosition();sampled=true end
      if not inRange(entity,camera) then group.rangeDropped=true;dropped=true end
    end
  end
  if dropped then
    local active=grab
    for _,group in pairs(groups) do
      if group.rangeDropped then dropGroup(group) end
    end
    clearOrphanMountLoads()
    -- Auto-freecam release may restore a different camera during cancellation.
    if active and not grab and active.previousCamera and next(groups) then return pruneRange() end
  end
  return camera,sampled
end
function M.current()
  if not next(groups) then return grab end
  local camera,sampled=pruneRange()
  if grab and (not im.IsMouseDown(0) or not native.state.grabbing) then
    local previousCamera=grab.previousCamera
    releaseDrag()
    if previousCamera and next(groups) then camera,sampled=pruneRange() end
  end
  if not next(groups) then return grab end
  samplePhase=samplePhase+1
  local invalidCount,moveCount=0,0
  -- Resolve transfers before validating a parent's filtered collision shape.
  for _,group in pairs(groups) do
    if group.partCount>0 then
      for _,g in pairs(group.points) do
        if g.part then
          local body=g.partManager.resolveGrabPart(g.part,g.partActivation)
          if group.fleet and not poseOf(group) then body=nil end
          if body then
            movedPoints[moveCount+1],movedPoints[moveCount+2]=g,body
            moveCount=moveCount+2
          elseif body==nil then
            invalidCount=invalidCount+1;invalidPoints[invalidCount]=g
          end
        end
      end
    end
  end
  for i=1,invalidCount do
    local g=invalidPoints[i];invalidPoints[i]=nil
    if g.group.points[g.index]==g then removePoint(g) end
  end
  for i=1,moveCount,2 do
    local g,body=movedPoints[i],movedPoints[i+1]
    movedPoints[i],movedPoints[i+1]=nil,nil
    local old=g.group
    if old.points[g.index]==g then
      local existing=groups[body]
      if existing and existing.epoch~=body.activationSerial then dropGroup(existing) end
      if old.points[g.index]==g then
        if body.vluaGrabScope and not sampled then camera=core_camera.getPosition();sampled=true end
        if body.vluaGrabScope and not inRange(body,camera) then
          removePoint(g)
          clearOrphanMountLoads()
        else
          erasePoint(g)
          sync(old)
          migratePoint(g,body,g.partManager)
        end
      end
    end
  end
  for _,group in pairs(groups) do
    local pose,shape=poseOf(group)
    if not pose or not shape or ((group.fleet or group.fragment) and shape~=group.shape) then
      dropGroup(group)
    else
      group.shape=shape
      publishStrength(group,native.state.strength)
      local hasSupports,remapCount=false,0
      local offset
      for i,g in pairs(group.points) do
        if g.part then
          if offset==nil then local _;_,offset=fragmentOwner(group.entity,group.fleet,group.fragment) end
          if not g.partManager.attachedGrabPoint(g.part,g.partIndex,pose,offset,g.sphere) then removePoint(g) end
        elseif i<-1000 then
          local partOwner=fragmentOwner(group.entity,group.fleet,group.fragment)
          local surface=partOwner and rigidParts.getChassisSurface(partOwner)
          if not surface or surface[-i-1000]~=g.supportIdentity then removePoint(g) end
        elseif i<0 then g.supportSeen=false;hasSupports=true
        elseif shape.spheres[i]~=g.sphere then
          -- Aircraft COL masks compact the original array in place.
          local found
          for j,sp in ipairs(shape.spheres) do if sp==g.sphere then found=j;break end end
          if found then
            remappedPoints[remapCount+1],remappedPoints[remapCount+2]=g,found
            remapCount=remapCount+2
          else removePoint(g) end
        end
      end
      if remapCount>0 then
        for i=1,remapCount,2 do
          local g=remappedPoints[i]
          if group.points[g.index]==g then group.points[g.index]=nil
          else remappedPoints[i]=nil end
        end
        for i=1,remapCount,2 do
          local g,index=remappedPoints[i],remappedPoints[i+1]
          remappedPoints[i],remappedPoints[i+1]=nil,nil
          if g then g.index=index;group.points[index]=g end
        end
      end
      if hasSupports and groups[group.entity] then
        supportGroup=group
        eachSupport(group.entity,group.fleet,group.fragment,pose,refreshSupport)
        supportGroup=nil
        for i,g in pairs(group.points) do
          if i<0 and i>=-1000 and not g.part and not g.supportSeen then removePoint(g) end
        end
      end
    end
  end
  return grab
end
function M.cancelNative(id) nativeLink.cancelVehicle(id,removePoint) end
function M.setTearResistance(value)
  if value==nil then return mountResistance end
  if type(value)~='number' or not (value>0 and value<math.huge) then return false,'Use a finite resistance multiplier > 0' end
  mountResistance=value
  return value
end
function M.setXray(value)
  if value==nil then return xray and 1 or 0 end
  if value~=0 and value~=1 then return false,'Use 0 (depth test) or 1 (X-ray)' end
  xray=value==1
  return value
end
local function applyMountFailures()
  local changed=false
  for root,row in pairs(mountLoads) do
    local g=row.point
    if row.failed and g.part and g.group.points[g.index]==g and g.strength>0 and g.nativeReaction~=false then
      if g.partManager.resolveGrabPart(g.part,g.partActivation)==false and g.partManager.grabFailureLimit(root) then
        changed=g.partManager.tearGrabPart(root) or changed
      end
      mountLoads[root]=nil
    end
  end
  return changed
end
local function accumulateMountLoads(dt)
  for _,row in pairs(mountLoads) do
    row.fx,row.fy,row.fz,row.tx,row.ty,row.tz,row.point=0,0,0,0,0,0,nil
  end
  for _,group in pairs(groups) do
    if group.partCount>0 then
      local s=physicsState(group)
      for _,g in pairs(group.points) do
        if g.part and g.strength>0 and g.nativeReaction~=false then
          local root=g.partManager.grabFailureRoot(g.part)
          if root then
            local limit=g.partManager.grabFailureLimit(root)
            if limit then
              local row=mountLoads[root]
              if not row then row={strain=0,fx=0,fy=0,fz=0,tx=0,ty=0,tz=0};mountLoads[root]=row end
              local fx,fy,fz,tx,ty,tz=spring.mountLoad(s,g,group.physicsKind,1/30)
              row.fx,row.fy,row.fz=row.fx+fx,row.fy+fy,row.fz+fz
              row.tx,row.ty,row.tz=row.tx+tx,row.ty+ty,row.tz+tz
              row.point,row.limit=g,limit
            end
          end
        end
      end
    end
  end
  for root,row in pairs(mountLoads) do
    if not row.point then mountLoads[root]=nil
    else
      local lever=math.max(.15,root.grabExtent)
      local limit=row.limit*mountResistance
      local fx,fy,fz,tx,ty,tz=row.fx,row.fy,row.fz,row.tx,row.ty,row.tz
      local ratio=math.max(math.sqrt(fx*fx+fy*fy+fz*fz)/limit,math.sqrt(tx*tx+ty*ty+tz*tz)/(limit*lever))
      row.strain=math.max(0,row.strain+dt*(ratio>1 and ratio-1 or -1))
      row.failed=ratio>=3 or row.strain>=.12
    end
  end
end
function M.constraints(dt)
  M.current()
  if dt and dt>0 and applyMountFailures() then M.current() end
  if dt then
    nativeLink.tick(dt,poseOf,spring,removePoint)
    if dt>0 then
      for _,group in pairs(groups) do
        if group.partCount>0 then
          local s,offset
          local sampled=false
          for _,g in pairs(group.points) do
            if g.articulatedForce then
              if not sampled then
                s=physicsState(group)
                local _;_,offset=fragmentOwner(group.entity,group.fleet,group.fragment)
                sampled=true
              end
              g.hinge=s and g.partManager.attachedGrabHinge(g.part,g.partIndex,s,offset,g.sphere)
              if not g.hinge then removePoint(g)
              elseif not g.pair then spring.hingePull(s,g,dt,group.physicsKind) end
            end
          end
        end
      end
    end
    for a,pair in pairs(pairsBySource) do
      local b=pair.b
      local sa,sb=physicsState(a.group),physicsState(b.group)
      if not sa or not sb then removePoint(a)
      elseif dt>0 then
        local f,pa,pb=spring.pairForce(sa,a,a.group.physicsKind,sb,b,b.group.physicsKind,dt)
        a.target,b.target=pb,pa
        local opposite=V.mul(f,-1)
        if a.hinge then a.sharedForce=f;spring.queueHingeImpulse(sa,a,f,dt)
        else spring.queuePairImpulse(a,f,dt) end
        if b.hinge then b.sharedForce=opposite;spring.queueHingeImpulse(sb,b,opposite,dt)
        else spring.queuePairImpulse(b,opposite,dt) end
      end
    end
    if dt>0 then accumulateMountLoads(dt) end
  end
  return groups
end
function M.ownsMouse()
  return grab~=nil or (captured==true and revealAllowed())
end
local function worldPoint(pose,x,y,z)
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  return p.x+(r.x*x+f.x*y+u.x*z),p.y+(r.y*x+f.y*y+u.y*z),p.z+(r.z*x+f.z*y+u.z*z)
end
local function projectXYZ(view,x,y,z)
  local o,f,r,u=view.origin,view.forward,view.right,view.up
  local dx,dy,dz=x-o.x,y-o.y,z-o.z
  local depth=dx*f.x+dy*f.y+dz*f.z
  if depth<=.04 then return end
  return view.cx+(dx*r.x+dy*r.y+dz*r.z)*view.focal/depth,
    view.cy-(dx*u.x+dy*u.y+dz*u.z)*view.focal/depth,depth
end
local function markerXYZ(view,x,y,z,radius)
  if not radius or radius<=0 or xray then return x,y,z end
  local o=view.origin
  local dx,dy,dz=x-o.x,y-o.y,z-o.z
  local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
  if dist<1e-12 then return x,y,z end
  -- Move along the camera ray to the facing physical surface.
  local reach=math.min(radius,dist*.5)
  return x-(dx/dist)*reach,y-(dy/dist)*reach,z-(dz/dist)*reach
end
local function depthMarkerXYZ(x,y,z,radius,style,a,b)
  local i=depthMarkerCount+1
  depthMarkers[i],depthMarkers[i+1],depthMarkers[i+2],depthMarkers[i+3],depthMarkers[i+4]=x,y,z,radius,style
  if a then markerScopes[i]=a end
  if b then markerScopes[i+1]=b end
  depthMarkerCount=i+4
end
local function depthLineXYZ(ax,ay,az,bx,by,bz,a,b)
  local i=depthLineCount+1
  depthLines[i],depthLines[i+1],depthLines[i+2],depthLines[i+3],depthLines[i+4],depthLines[i+5]=ax,ay,az,bx,by,bz
  if a then lineScopes[i]=a end
  if b then lineScopes[i+1]=b end
  depthLineCount=i+5
end
-- Recovered native node radius and RGBA interpolation (0x14013985B).
local function markerColor(style)
  if style==ACTIVE_STYLE then return activeColor end
  if style==COUPLING_STYLE then return couplingColor end
  if style==.3 then return minimumColor end
  return ColorF(1-(74/255)*style,1,1-(227/255)*style,1)
end
function M.drawDepthMarkers()
  local depthTest=not xray
  local camera=(next(markerScopes) or next(lineScopes)) and core_camera.getPosition()
  local lastA,lastB,visible=nil,nil,true
  for i=1,depthLineCount,6 do
    local a,b=lineScopes[i],lineScopes[i+1]
    if a~=lastA or b~=lastB then
      lastA,lastB,visible=a,b,inRange(a,camera) and inRange(b,camera)
    end
    if visible then
      debugDrawer:drawCylinder(vec3(depthLines[i],depthLines[i+1],depthLines[i+2]),vec3(depthLines[i+3],depthLines[i+4],depthLines[i+5]),BASE_RADIUS*.3,linkColor,depthTest)
    end
  end
  for i=1,depthMarkerCount,5 do
    local a,b=markerScopes[i],markerScopes[i+1]
    if a~=lastA or b~=lastB then
      lastA,lastB,visible=a,b,inRange(a,camera) and inRange(b,camera)
    end
    if visible then
      debugDrawer:drawSphere(vec3(depthMarkers[i],depthMarkers[i+1],depthMarkers[i+2]),depthMarkers[i+3],markerColor(depthMarkers[i+4]),depthTest)
    end
  end
  clearDepthQueues()
end
local function capture()
  im.SetNextFrameWantCaptureMouse(true)
  captured=true
end
-- Native-sized picking sphere at the displayed marker, not the buried COL centre.
local function pickDistanceXYZ(origin,dir,x,y,z)
  local dx,dy,dz=x-origin.x,y-origin.y,z-origin.z
  local along=dx*dir.x+dy*dir.y+dz*dir.z
  if along<=0 then return end
  local px,py,pz=dx-dir.x*along,dy-dir.y*along,dz-dir.z*along
  local perpendicular=px*px+py*py+pz*pz
  if perpendicular>BASE_RADIUS*BASE_RADIUS then return end
  return math.max(0,along-math.sqrt(BASE_RADIUS*BASE_RADIUS-perpendicular))
end
local function unobstructed(origin,dir,reach)
  if xray or reach<=0 then return true end
  -- Both scans share an unchanged ray in this update; never reuse across frames or different reaches.
  if reach==lastRayReach then return lastRayVisible end
  local hit=terra.castStaticRay(origin.x,origin.y,origin.z,dir.x,dir.y,dir.z,reach)
  lastRayReach,lastRayVisible=reach,not hit or hit>=reach-.001
  return lastRayVisible
end
local function pickNative(view,origin,dir,limit)
  local best,metric=nil,math.huge
  nativeLink.eachNode(function(vehicle,id,node,wx,wy,wz)
    local dx,dy,dz=wx-origin.x,wy-origin.y,wz-origin.z
    if dx*dx+dy*dy+dz*dz>MAX_DISTANCE*MAX_DISTANCE then return end
    local d=pickDistanceXYZ(origin,dir,wx,wy,wz)
    if not d or d>limit or d>=metric then return end
    local x,y=projectXYZ(view,wx,wy,wz)
    if x and x>=view.left and x<=view.rightEdge and y>=view.top and y<=view.bottom and unobstructed(origin,dir,d) then
      best=nativeCandidate
      best.vehicle,best.id,best.node,best.metric=vehicle,id,node,d
      best.point.x,best.point.y,best.point.z=wx,wy,wz
      metric=d
    end
  end)
  return best
end
local function rebaseRay(g,ray,dir,point)
  g.depth=V.dot(V.sub(point,ray.pos),dir)
  g.offset=V.sub(point,V.add(ray.pos,V.mul(dir,g.depth)))
end
local function targetOnRay(g,ray,dir)
  local depth=g.depth
  local p=V.add(ray.pos,g.offset)
  -- Shorten the pull ray at static surfaces without changing its stored reach.
  local hit=terra.castStaticRay(p.x,p.y,p.z,dir.x,dir.y,dir.z,depth)
  if hit and hit<depth then depth=math.max(0,hit-.05) end
  g.target=V.add(p,V.mul(dir,depth))
end
local function cameraView(io)
  local viewport=im.GetMainViewport()
  local size=viewport.Size
  if size.x<=0 or size.y<=0 then return end
  local ray=getCameraMouseRay()
  if not ray then return end
  local dir,len=V.norm(ray.dir)
  if len<=0 then return end
  local camera=core_camera.getPosition()
  if not camera then return end
  local q=core_camera.getQuat()
  local view={origin=vec3(camera),
    right=q*vec3(1,0,0),forward=q*vec3(0,1,0),up=q*vec3(0,0,1),
    left=viewport.Pos.x,top=viewport.Pos.y,rightEdge=viewport.Pos.x+size.x,bottom=viewport.Pos.y+size.y,
    cx=viewport.Pos.x+size.x*.5,cy=viewport.Pos.y+size.y*.5,
    focal=size.y*.5/math.tan(math.rad(core_camera.getFovDeg())*.5)}
  local mouse=io.MousePos
  if mouse.x<view.left or mouse.x>view.rightEdge or mouse.y<view.top or mouse.y>view.bottom then
    return view,ray,dir
  end
  return view,ray,dir,mouse.x,mouse.y
end
-- Distance to the infinite alignment cone and range sphere give necessary bounds.
local function requiredRadiusSq(origin,dir,x,y,z)
  local dx,dy,dz=x-origin.x,y-origin.y,z-origin.z
  local d2=dx*dx+dy*dy+dz*dz
  local distance=math.sqrt(d2)
  local along=dx*dir.x+dy*dir.y+dz*dir.z
  local radius=math.max(0,distance-MAX_DISTANCE)
  if along<MIN_ALIGNMENT*distance then
    if along<=-CONE_SIN*distance then return d2 end
    radius=math.max(radius,MIN_ALIGNMENT*math.sqrt(d2-along*along)-CONE_SIN*along)
  end
  return radius*radius
end
-- Maximum absolute Gram row sum bounds squared stretch, including rounded worker bases.
local function stretchSq(r,f,u)
  local rf=math.abs(r.x*f.x+r.y*f.y+r.z*f.z)
  local ru=math.abs(r.x*u.x+r.y*u.y+r.z*u.z)
  local fu=math.abs(f.x*u.x+f.y*u.y+f.z*u.z)
  return math.max(r.x*r.x+r.y*r.y+r.z*r.z+rf+ru,
    f.x*f.x+f.y*f.y+f.z*f.z+rf+fu,u.x*u.x+u.y*u.y+u.z*u.z+ru+fu)
end
local function boundRadiusSq(shape)
  local b=bounds[shape]
  if b and b.revision==shape.planRevision and b.count==#shape.spheres then return b.radiusSq end
  local r2=0
  for _,p in ipairs(shape.spheres) do
    r2=math.max(r2,p[1]*p[1]+p[2]*p[2]+p[3]*p[3])
  end
  bounds[shape]={revision=shape.planRevision,count=#shape.spheres,radiusSq=r2}
  return r2
end
local function scan(registry,fleet,fragments,view,origin,dir,draw)
  local best,bestMetric=nil,math.huge
  local e,pose,shape,owner,fragment,points,needSq,poseStretch,scope
  local function consider(i,wx,wy,wz,radius,sp,identity,record,partIndex,sx,sy,sz)
    local dx,dy,dz=wx-origin.x,wy-origin.y,wz-origin.z
    local distanceSq=dx*dx+dy*dy+dz*dz
    if distanceSq>MAX_DISTANCE*MAX_DISTANCE then return end
    local along=dx*dir.x+dy*dir.y+dz*dir.z
    if along<=0 or along*along<=MIN_ALIGNMENT*MIN_ALIGNMENT*distanceSq then return end
    local alignment=along/(math.sqrt(distanceSq)+1e-25)
    if alignment<=MIN_ALIGNMENT then return end
    local x,y=projectXYZ(view,wx,wy,wz)
    if not x or x<view.left or x>view.rightEdge or y<view.top or y>view.bottom then return end
    -- A chassis mesh sample is already on the visible surface, unlike a COL centre.
    local markerRadius=i<-1000 and not record and math.min(radius,BASE_RADIUS) or radius
    local mx,my,mz=markerXYZ(view,wx,wy,wz,markerRadius)
    if draw then
      local scale=math.max(.3,(alignment-.99)*100)
      depthMarkerXYZ(mx,my,mz,BASE_RADIUS*scale,scale,scope)
    end
    local metric=pickDistanceXYZ(origin,dir,mx,my,mz)
    if metric and (metric<bestMetric or (metric==bestMetric and record and best and not best.part)) and unobstructed(origin,dir,metric) then
      best=scanCandidate
      best.entity,best.shape,best.sphere,best.index=e,shape,sp,i
      best.point.x,best.point.y,best.point.z=wx,wy,wz
      best.mx,best.my,best.mz=mx,my,mz
      best.fleet,best.fragment,best.supportIdentity,best.metric=owner,fragment,identity,metric
      best.part,best.partIndex,best.partActivation=record,partIndex,record and record.body.activationSerial
      best.partManager,best.visualRadius=record and fragments,markerRadius
      best.pose,best.sx,best.sy,best.sz=record and pose,sx,sy,sz
      bestMetric=metric
    end
  end
  local function support(i,identity,x,y,z,radius)
    if points and points[i] then return end
    if needSq>0 and (x*x+y*y+z*z)*poseStretch<needSq then return end
    local wx,wy,wz=worldPoint(pose,x,y,z)
    consider(i,wx,wy,wz,radius,nil,identity,nil,nil,x,y,z)
  end
  local function acceptPart(p,r,f,u,radiusSq)
    local required=requiredRadiusSq(origin,dir,p.x,p.y,p.z)
    return required==0 or radiusSq*stretchSq(r,f,u)>=required
  end
  local function attached(i,record,partIndex,x,y,z,radius)
    if points and points[i] then return end
    consider(i,x,y,z,radius,nil,nil,record,partIndex)
  end
  local function visit(entity,p,sh,o,frag)
    if not p or not sh or not sh.spheres or (grab and entity==grab.entity) then return end
    e,pose,shape,owner,fragment=entity,p,sh,o,frag
    scope=scopeEntity(e,owner,fragment)
    local group=groups[e]
    points=group and group.points
    local pos=pose.pos
    needSq=requiredRadiusSq(origin,dir,pos.x,pos.y,pos.z)
    if needSq>0 then poseStretch=stretchSq(pose.right,pose.forward,pose.up) end
    eachSupport(e,owner,fragment,pose,support)
    local partOwner,offset=fragmentOwner(e,owner,fragment)
    if partOwner then
      fragments.eachAttachedGrab(partOwner,pose,offset,acceptPart,attached)
      if fragments.eachChassisGrab(partOwner,support) then return end
    end
    if needSq>0 and boundRadiusSq(shape)*poseStretch<needSq then return end
    for i,sp in ipairs(shape.spheres) do
      if not points or not points[i] then
        local wx,wy,wz=worldPoint(pose,sp[1],sp[2],sp[3])
        consider(i,wx,wy,wz,sp[4],sp)
      end
    end
  end
  registry.each(function(entity)
    local p,sh=entity.instance.getDestructionVfxTarget()
    visit(entity,p,sh)
  end)
  fleet.eachGrabVehicle(visit,view.origin,VLUA_RADIUS_SQ)
  fragments.eachGrabBody(function(b,p,sh) visit(b,p,sh,nil,fragments) end,view.origin,VLUA_RADIUS_SQ)
  return best
end
local function materialize(best)
  local sphere=best.sphere
  if best.part then
    local pose,p=best.pose,best.point
    local r,f,u=pose.right,pose.forward,pose.up
    local dx,dy,dz=p.x-pose.pos.x,p.y-pose.pos.y,p.z-pose.pos.z
    sphere={dx*r.x+dy*r.y+dz*r.z,dx*f.x+dy*f.y+dz*f.z,dx*u.x+dy*u.y+dz*u.z}
  elseif best.supportIdentity then
    sphere={best.sx,best.sy,best.sz}
  end
  return {entity=best.entity,shape=best.shape,sphere=sphere,index=best.index,point=V.copy(best.point),
    fleet=best.fleet,fragment=best.fragment,supportIdentity=best.supportIdentity,part=best.part,
    partIndex=best.partIndex,partActivation=best.partActivation,partManager=best.partManager,visualRadius=best.visualRadius}
end
local function addPoint(best)
  best.target=best.point
  best.strength=native.state.strength
  best.force=0
  local group=ensureGroup(best)
  if not group then return false end
  best.group=group
  if best.part and (best.part.rotorKind or (best.part.grabPlan and best.part.grabPlan.hinge)) then best.articulatedForce=V.new() end
  group.points[best.index]=best
  if best.part then group.partCount=group.partCount+1 end
  return group
end
local function startGrab(best,ray,dir)
  best=materialize(best)
  rebaseRay(best,ray,dir,best.point)
  if best.depth<=0 then return false end
  local group=addPoint(best)
  if not group then return false end
  if not sync(group) then
    erasePoint(best)
    return false
  end
  if group.fleet then group.sendIn=1/30 end
  grab=best
  -- Keep the stock Nodegrabber action map alive after the reveal binding is released.
  native.onNodegrab(true)
  if not commands.isFreeCamera() then
    grab.previousCamera=core_camera.getActiveCamName(0)
    grab.rebasePending=true
    commands.setFreeCamera()
  end
  im.SetNextFrameWantCaptureMouse(false)
  captured=false
  return true
end
local function attachPair(a,b)
  b=materialize(b)
  local group=addPoint(b)
  if not group then return false end
  local pair={a=a,b=b}
  a.pair,b.pair=pair,pair
  a.target,b.target=b.point,spring.point(poseOf(a.group),a.sphere)
  a.sharedForce,b.sharedForce=V.new(),V.new()
  a.pinned,b.pinned=true,true
  a.group.tow,group.tow=nativeLink.towSettings(),nativeLink.towSettings()
  pairsBySource[a]=pair
  if group.fleet then group.sendIn=0 end
  if a.group.fleet then a.group.sendIn=0 end
  return true
end
function M.install(extension)
  native=extension
  local h={grab=native.grab,setMouseActive=native.setMouseActive,fixCurrentNode=native.fixCurrentNode,changeStrength=native.changeStrength}
  hooks=h
  h.grabWrapper=function(value,deviceName)
    -- ImGui owns the mouse gesture over our points; native actions still work elsewhere.
    if M.ownsMouse() then return end
    return h.grab(value,deviceName)
  end
  h.mouseWrapper=function(enabled)
    h.setMouseActive(enabled)
    if enabled then
      -- The native setter ignores strength while its render/drag mode is inactive.
      be.nodeGrabber:setStrength(native.state.strength)
    elseif grab then
      be.nodeGrabber:renderNodes(false)
    end
  end
  h.fixWrapper=function()
    if not grab and not (revealAllowed() and hasPins()) then return h.fixCurrentNode() end
    pendingFix=grab or true
  end
  h.strengthWrapper=function(value,filterType)
    -- The active virtual grab consumes the ImGui wheel, not the native action.
    if not grab and not (revealAllowed() and hasPins()) then return h.changeStrength(value,filterType) end
  end
  native.changeStrength=h.strengthWrapper
  native.grab=h.grabWrapper
  native.setMouseActive=h.mouseWrapper
  native.fixCurrentNode=h.fixWrapper
end
function M.uninstall()
  surfaceDebug=false
  M.cancel()
  if not hooks then return end
  -- Restore only our own wrappers; do not overwrite another extension's changes.
  if native.changeStrength==hooks.strengthWrapper then native.changeStrength=hooks.changeStrength end
  if native.grab==hooks.grabWrapper then native.grab=hooks.grab end
  if native.setMouseActive==hooks.mouseWrapper then native.setMouseActive=hooks.setMouseActive end
  if native.fixCurrentNode==hooks.fixWrapper then native.fixCurrentNode=hooks.fixCurrentNode end
  hooks,native=nil,nil
end
local function drawLabel(view,mx,my,g,px,py,pz,slot,candidate)
  if not mx then return end
  local force,mass=g.force,g.mass
  if g.sharedForce then
    force=V.len(g.sharedForce);mass=force/9.80665
  elseif g.nativeLink then
    force=g.strength==0 and 0 or g.nativeLink.force
    mass=force/9.80665
  elseif g.fleet then
    local state=g.entity.state
    force,mass=spring.carForceMagnitude(state,g),state.mass
  end
  if g.strength==0 then force=0 end
  local text=string.format('Strength: %d%% | Force: %s%.0f N | %s kg',
    math.floor(g.strength+.5),(g.fleet or g.nativeLink) and '~' or '',force,mass and string.format('%.0f',mass) or '...')
  if g.pinned then
    local dx,dy,dz=g.target.x-px,g.target.y-py,g.target.z-pz
    text=text..string.format(' | %.2f m',math.sqrt(dx*dx+dy*dy+dz*dz))
  end
  if g.part then text=text..' | Part: '..(g.part.grabPlan and g.part.grabPlan.name or g.part.kind or 'gear')
  elseif g.index<-1000 then text=text..' | Chassis surface' end
  if g.nativeLink then text=text..string.format(' | Native #%d | Hold: %d%%',g.nativeLink.node,math.floor((g.strength==0 and 0 or g.nativeLink.compliance)*100+.5))
  elseif g.pair then text=text..' | EnvTraffic link'
  elseif candidate then
    text=text..(candidate.vehicle and string.format(' | Middle-click: connect native #%d',candidate.node) or ' | Middle-click: connect EnvTraffic')
  end
  local size=im.CalcTextSize(text)
  local pad=im.GetStyle().WindowPadding
  local x=math.max(view.left,math.min(mx+14,view.rightEdge-size.x-2*pad.x))
  local y=math.max(view.top,math.min(my-size.y-2*pad.y-12,view.bottom-size.y-2*pad.y))
  im.SetNextWindowPos(im.ImVec2(x,y),im.Cond_Always)
  im.SetNextWindowBgAlpha(.92)
  local flags=im.WindowFlags_NoTitleBar+im.WindowFlags_NoResize+im.WindowFlags_NoMove
    +im.WindowFlags_NoSavedSettings+im.WindowFlags_NoInputs+im.WindowFlags_AlwaysAutoResize
    +im.WindowFlags_NoFocusOnAppearing+im.WindowFlags_NoBringToFrontOnFocus
  if im.Begin('##EnvTrafficGrabForce'..slot,nil,flags) then im.TextUnformatted(text) end
  im.End()
end
function M.surfaceDebug(value)
  if value~=nil then surfaceDebug=value end
  return surfaceDebug,surfaceCounts
end
function M.drawRigidSurfaces(registry,fleet,fragments)
  if not surfaceDebug then return end
  local camera=core_camera.getPosition()
  local counts=surfaceCounts
  counts.chassis,counts.attached,counts.detached=0,0,0
  if not camera then return end
  local chassisColor=ColorF(.15,.65,1,.38)
  local attachedColor=ColorF(.2,1,.55,.38)
  local detachedColor=ColorF(1,.55,.15,.38)
  local function drawCar(entity,pose,shape,owner)
    local partOwner,offset=fragmentOwner(entity,owner,nil)
    if not partOwner or not fragments.getChassisSurface(partOwner) then return end
    fragments.eachChassisGrab(partOwner,function(_,_,x,y,z,radius)
      local wx,wy,wz=worldPoint(pose,x,y,z)
      debugDrawer:drawSphere(vec3(wx,wy,wz),radius,chassisColor)
      counts.chassis=counts.chassis+1
    end)
    fragments.eachAtlasComponentSphere(partOwner,pose,offset,function(x,y,z,radius)
      debugDrawer:drawSphere(vec3(x,y,z),radius,attachedColor)
      counts.attached=counts.attached+1
    end)
  end
  registry.each(function(entity)
    if entity.kind=='car' then
      local pose,shape=entity.instance.getDestructionVfxTarget()
      if pose and not lod.isFar(pose.pos,camera,VLUA_RADIUS_SQ) then drawCar(entity,pose,shape) end
    end
  end)
  fleet.eachGrabVehicle(drawCar,camera,VLUA_RADIUS_SQ)
  fragments.eachGrabBody(function(body,pose,shape)
    if body.record and body.record.context.car and not lod.isFar(pose.pos,camera,VLUA_RADIUS_SQ) then
      for _,sp in ipairs(shape.spheres) do
        local x,y,z=worldPoint(pose,sp[1],sp[2],sp[3])
        debugDrawer:drawSphere(vec3(x,y,z),sp[4],detachedColor)
        counts.detached=counts.detached+1
      end
    end
  end,camera,VLUA_RADIUS_SQ)
end
function M.update(registry,fleet,dt,fragments)
  clearDepthQueues()
  M.current()
  local reveal=revealAllowed()
  if not grab and not reveal and not next(groups) then captured=false;return end
  local io=im.GetIO()
  local looking=im.IsMouseDown(1)
  if looking and captured then im.SetNextFrameWantCaptureMouse(false) end
  local canInteract=grab or not (io.WantTextInput or (io.WantCaptureMouse and not captured))
  captured=false
  local view,ray,dir,mx,my=cameraView(io)
  -- A temporarily unavailable cursor/view must not remove world anchors.
  if grab and not view then releaseDrag() end
  local strengthChanged=false
  local fix=pendingFix
  pendingFix=nil
  if canInteract and im.IsMouseClicked(2) then fix=grab or true end
  if canInteract and (grab or (reveal and hasPins())) then
    local wheel=io.MouseWheel
    if wheel~=0 then
      native.addStrength(wheel*5)
      strengthChanged=true
    end
  end
  if grab then
    im.SetNextFrameWantCaptureMouse(false)
    if not grab.pinned then
      if grab.rebasePending then
        if commands.isFreeCamera() then
          rebaseRay(grab,ray,dir,grab.target)
          grab.rebasePending=nil
        end
      else
        targetOnRay(grab,ray,dir)
      end
    end
  end
  local candidate,best
  if view and canInteract and mx and ((grab and not grab.pinned and not looking) or (reveal and not grab)) then
    lastRayReach=nil
    best=scan(registry,fleet,fragments,view,ray.pos,dir,reveal)
    if grab then
      candidate=pickNative(view,ray.pos,dir,best and best.metric or math.huge)
      if best and (not candidate or best.metric<candidate.metric) then candidate=best end
      best=nil
    end
  end
  if canInteract and fix then
    if grab and fix==grab and not grab.pinned then
      if not candidate or (candidate.vehicle and nativeLink.attach(grab,candidate)) or (not candidate.vehicle and attachPair(grab,candidate)) then
        grab.pinned=true
        if grab.group.fleet then grab.group.sendIn=0 end
      end
    elseif not grab and fix==true and reveal then M.cancel() end
  end
  for _,group in pairs(groups) do
    if strengthChanged then publishStrength(group,native.state.strength) end
    if group.fleet then
      group.sendIn=group.sendIn-dt
      group.armIn=group.armIn-dt
      if group.armIn<=0 then
        if group.fleet.forcePlayerInteracted(group.entity.id) then group.armIn=2
        else dropGroup(group) end
      end
      if groups[group.entity] and (strengthChanged or group.sendIn<=0) then
        if sync(group) then
          local moving=grab and grab.group==group and not grab.pinned
          if not moving then for _,g in pairs(group.points) do if g.part or g.nativeReaction or g.sharedForce then moving=true;break end end end
          group.sendIn=moving and 1/30 or .2
        else dropGroup(group) end
      end
    end
  end
  if not view then return end
  if best then
    depthMarkerXYZ(best.mx,best.my,best.mz,BASE_RADIUS*1.1,ACTIVE_STYLE,scopeEntity(best.entity,best.fleet,best.fragment))
    if not looking then
      capture()
      if im.IsMouseClicked(0) then startGrab(best,ray,dir) end
    end
  end
  if candidate and grab and not grab.pinned then
    local source=scopeEntity(grab.entity,grab.fleet,grab.fragment)
    if candidate.vehicle then
      local p=candidate.point
      depthMarkerXYZ(p.x,p.y,p.z,BASE_RADIUS*1.3,COUPLING_STYLE,source)
    else
      depthMarkerXYZ(candidate.mx,candidate.my,candidate.mz,BASE_RADIUS*1.3,COUPLING_STYLE,source,scopeEntity(candidate.entity,candidate.fleet,candidate.fragment))
    end
  end
  local slot=0
  for _,group in pairs(groups) do
    local pose
    local scope=scopeEntity(group.entity,group.fleet,group.fragment)
    for _,g in pairs(group.points) do
      if not g.pair or g.pair.a==g then
        pose=pose or poseOf(group)
        local sp=g.sphere
        local px,py,pz=worldPoint(pose,sp[1],sp[2],sp[3])
        local target=g.target
        local tx,ty,tz=target.x,target.y,target.z
        local targetRadius,otherScope
        if g.pair then
          local other=g.pair.b
          otherScope=scopeEntity(other.entity,other.fleet,other.fragment)
          local osp=other.sphere
          tx,ty,tz=worldPoint(poseOf(other.group),osp[1],osp[2],osp[3])
          targetRadius=other.visualRadius
        end
        local ax,ay,az=markerXYZ(view,px,py,pz,g.visualRadius)
        local bx,by,bz=markerXYZ(view,tx,ty,tz,targetRadius)
        depthMarkerXYZ(ax,ay,az,BASE_RADIUS*.8,ACTIVE_STYLE,scope,otherScope)
        depthMarkerXYZ(bx,by,bz,BASE_RADIUS*.8,ACTIVE_STYLE,scope,otherScope)
        depthLineXYZ(ax,ay,az,bx,by,bz,scope,otherScope)
        if g.pinned then
          if native.state.mouseActive then
            local x,y=projectXYZ(view,tx,ty,tz)
            if x and x>=view.left and x<=view.rightEdge and y>=view.top and y<=view.bottom then
              slot=slot+1;drawLabel(view,x,y,g,px,py,pz,slot)
            end
          end
        elseif g==grab then slot=slot+1;drawLabel(view,mx,my,g,px,py,pz,slot,candidate) end
      end
    end
  end
  nativeCandidate.vehicle=nil
  scanCandidate.entity,scanCandidate.shape,scanCandidate.sphere,scanCandidate.pose=nil,nil,nil,nil
  scanCandidate.fleet,scanCandidate.fragment,scanCandidate.supportIdentity,scanCandidate.part,scanCandidate.partManager=nil,nil,nil,nil,nil
end
return M
