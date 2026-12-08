-- One session-lifetime BeamNG player anchor for any number of GELua vehicles.
-- Native controls/camera context only; never a traffic worker or sound carrier.
local M={}
local MODEL='envtrafficcontrol'
local TAG='EnvTraffic.ControlCarrier'
local groundControls=require('envTraffic/manual/groundControls')
local inputLimiter=require('envTraffic/manual/geluaInputLimiter')
local carrierCapture=require('envTraffic/diagnostics/carrierCapture')
local catalog=require('envTraffic/catalog/catalog')
local discovery=require('envTraffic/catalog/discovery')
local id=nil
local previousNativeId=nil
local targetId=nil
local targetKind=nil
local targetEntry
local targetHeadlights=0
local lastTargetId=nil
local epoch=0
local lastError=nil
local spawned,deleted=0,0
local lastSequence=0
local lastHomeSequence=0
local offsets={}
local parkedEntryId=nil
-- Reuse the two owned position records; nil x means no valid history.
local lastSubmittedPos={}
local lastPresentationPos={}
local lastPresentationRotation=nil
local nativeOriginPos,nativeOriginRot,nativeTeleport,nativePose
local nativeFrozen=false
local freecamPos=nil
local freecamForward=nil
local freecamAge=math.huge
local entering=false
local recoveryInputEnabled=false
local hudClock=0
local targetAckEpoch=nil
local targetRetryClock=0
local targetRetries=0
local targetRetryDelay=1
local hudLast={-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1}
local mirroredLast={-2,-2,-2,-2}
local mirroredSequence=0
local HUD_INTERVAL=0.05
local HUD_KEEPALIVE=0.5
local hudKeepalive=0
local function object()
  return id and be:getObjectByID(id)
end
local function player()
  return be:getPlayerVehicle(0)
end
local function rememberOrigin(v)
  nativeOriginPos=v:getOriginalPosition()
  nativeOriginRot=quat(v:getOriginalRotation())
end
local function clearPlacement()
  nativeTeleport,nativePose=nil,nil
end

-- Native soft-body axes, not SceneObject rotation, are authoritative.
-- setClusterPosRelRot applies the delta on the right: actual * delta.
local sqrt=math.sqrt
local function rotationCorrection(previous,desired)
  local x,y,z,w=previous.x,previous.y,previous.z,previous.w
  local norm=x*x+y*y+z*z+w*w
  local ix,iy,iz,iw=-x/norm,-y/norm,-z/norm,w/norm
  local a,b,c,d=desired.x,desired.y,desired.z,desired.w
  -- Quaternions q and -q encode the same orientation; keep the short arc.
  if a*x+b*y+c*z+d*w<0 then a,b,c,d=-a,-b,-c,-d end
  local dx=iw*a+ix*d+iy*c-iz*b
  local dy=iw*b-ix*c+iy*d+iz*a
  local dz=iw*c+ix*b-iy*a+iz*d
  local dw=iw*d-ix*a-iy*b-iz*c
  local length=sqrt(dx*dx+dy*dy+dz*dz+dw*dw)
  return dx/length,dy/length,dz/length,dw/length
end

-- The engine owns safe placement and publishes its achieved pose. No hook
-- or replacement of spawn.safeTeleport is required.
local function captureNativePose()
  local result=spawn.takeLastSafeTeleportPose(id)
  if result then
    nativePose=result
    nativeTeleport='waiting'
  end
end

-- The native pose packet contains no repair flag. A native reset event is the
-- authoritative repair signal. Do not route it into the regular R sequence
-- when the same placement is already awaiting delivery.
function M.noteNativeReset(vehicleId)
  if targetKind~='gelua' or not M.contains(vehicleId) or not M.isSelected() then return false end
  captureNativePose()
  if not nativeTeleport then return false end
  nativeTeleport='repair'
  return true
end

function M.takeNativeTeleport(onlyPending,force,explicitOnly)
  if (onlyPending and not force and not nativeTeleport) or targetKind~='gelua' or not M.isSelected() then return end
  if not onlyPending or force then captureNativePose() end
  local v=object()
  local pos,rot,repair,source
  if nativePose then
    -- Native reset callbacks can arrive on the following frame. Give a newly
    -- observed packet one update boundary before treating it as non-repair.
    -- Do not allow presentation follow to overwrite the pending placement.
    if nativeTeleport~='repair' and not force then
      if not onlyPending then return end
      if nativeTeleport=='waiting' then nativeTeleport='move';return end
    end
    local result=nativePose
    pos=vec3(result.x,result.y,result.z)
    rot=quat(result.rx,result.ry,result.rz,result.rw)
    repair=nativeTeleport=='repair'
    source='safe'
    rememberOrigin(v)
  elseif not onlyPending and not explicitOnly then
    -- Preserve the existing direct-setter observer, but no snapshot table
    -- allocation on each render frame.
    local p,q=nativeOriginPos,nativeOriginRot
    rememberOrigin(v)
    if not p then return end
    pos,rot=nativeOriginPos,nativeOriginRot
    local x,y,z=p.x-pos.x,p.y-pos.y,p.z-pos.z
    if x*x+y*y+z*z<=1e-6 and math.abs(q.x*rot.x+q.y*rot.y+q.z*rot.z+q.w*rot.w)>=0.999999 then return end
    repair=false
    source='origin'
  else return end
  clearPlacement()
  lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
  freecamPos=nil;freecamForward=nil;freecamAge=math.huge
  return targetKind,targetId,{pos=pos,forward=rot*vec3(0,-1,0),up=rot*vec3(0,0,1)},repair,source
end

function M.setNativeFreeze(vehicleId,requestedId,token,value)
  if targetKind~='gelua' or not M.contains(vehicleId) or not M.isSelected() or requestedId~=targetId or token~=epoch then return end
  nativeFrozen=value==true
  return targetKind,targetId
end

function M.frozenGELuaId()
  if nativeFrozen and targetKind=='gelua' and M.isSelected() then return targetId end
end

function M.releaseMissionFreeze(token)
  if not targetId or not M.isSelected() then return false end
  object():queueLuaCommand(string.format(
    "controller.setFreeze(0); obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._missionFreezeReleased(%d,%d,%d,%d,%%s) end',tostring(controller.isFrozen==true)))",
    token,id,targetId,epoch))
  return true
end
local function nativeFallback()
  local nativeVehicles=require('envTraffic/manual/nativeVehicles')
  if previousNativeId then
    local v=nativeVehicles.find(previousNativeId)
    if v then return v end
  end
  local options=nativeVehicles.list()
  if #options>0 then return be:getObjectByID(options[1].id) end
end
local function spawnPos()
  local v=player()
  if v then return v:getPosition() end
  return core_camera.getPosition()
end
local function homeArguments(entry)
  local h=entry.home
  local p,f,u=h.pos,h.forward,h.up
  return string.format(',%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g',p.x,p.y,p.z,f.x,f.y,f.z,u.x,u.y,u.z)
end
local function queueTarget()
  local v=object()
  if not v then return false,'Control carrier missing while assigning a target' end
  v:queueLuaCommand(string.format(
    "local c=controller.getController('envTrafficControlCarrier'); if c then c.setTarget(%d,%d,%q,%q,%d%s) end",
    targetId or 0,epoch,targetKind or 'gelua',
    targetKind=='traffic' and 'car' or targetKind=='gelua' and (M._vehicleType or 'car') or 'car',targetHeadlights,
    targetEntry and homeArguments(targetEntry) or ''))
  return true
end
-- Native Home is a projection of the current logical owner's Home, not a second owner.
function M.syncHome(entry)
  if targetEntry~=entry or not M.isSelected() then return end
  object():queueLuaCommand(string.format(
    "controller.getController('envTrafficControlCarrier').setHome(%d,%d%s)",targetId,epoch,homeArguments(entry)))
end
local function renewBinding()
  epoch=epoch+1;lastSequence=0;lastHomeSequence=0;M._lastActionSeq=0;hudClock=HUD_INTERVAL;hudKeepalive=HUD_KEEPALIVE
  targetAckEpoch=nil;targetRetryClock=0;targetRetryDelay=1;targetRetries=0
  mirroredSequence=0
  for i=1,#mirroredLast do mirroredLast[i]=-2 end
  for i=1,#hudLast do hudLast[i]=-1 end
end
-- VLua init is an actual lifetime boundary; a previously acknowledged epoch
-- cannot describe a freshly initialized controller, even with the same native ID.
function M.controllerReady(vehicleId)
  if not targetId or not M.contains(vehicleId) or not M.isSelected() then return false end
  if targetEntry and targetEntry.kind=='car' then
    targetHeadlights=select(3,targetEntry.instance.getHudTelemetry())>0 and 1 or 0
  end
  renewBinding()
  return queueTarget()
end
function M.ensure()
  local existing=object()
  if existing and existing:getJBeamFilename()==MODEL then return true end
  if existing then
    log('W',TAG,'Native Replace Current replaced the control host; it will be recreated on next GELua selection')
    id=nil
  end
  if id then
    lastError='Previously created GELua control carrier '..id..' was removed externally'
    log('E',TAG,lastError)
    id=nil
  end
  local p=spawnPos()
  local vehicle=core_vehicles.spawnNewVehicle(MODEL,{
    config='vehicles/envtrafficcontrol/base.pc',
    pos=vec3(p.x,p.y,p.z+0.7),rot=quat(0,0,0,1),
    vehicleName='EnvTraffic_GELua_Control',autoEnterVehicle=false,
    canSpawnAnotherVehicleCheck=false,removeTraffic=false,safeSpawn=false,cling=false
  })
  if not vehicle then
    lastError='Control carrier spawn failed: '..tostring(vehicle)
    log('E',TAG,lastError)
    return false,lastError
  end
  id=vehicle:getID()
  vehicle.playerUsable=false
  lastError=nil
  lastSubmittedPos.x=nil
  lastPresentationPos.x=nil
  lastPresentationRotation=nil
  spawned=spawned+1
  log('I',TAG,'Created GELua control carrier ID '..id)
  return true
end
-- Resolve the carrier's standing offset only when selecting a vehicle.
local function offsetFor(entry,shape,revision)
  if not shape then
    local _,currentShape,currentRevision=entry.instance.getDestructionVfxTarget()
    shape,revision=currentShape,currentRevision
  end
  if not shape or not shape.spheres or #shape.spheres==0 then
    return nil,'GELua vehicle '..entry.id..' has no collision bounds for its control carrier'
  end
  local cached=offsets[entry.id]
  if cached and cached.shape==shape and cached.revision==revision then return cached end
  local minX,minY,minZ,maxY=math.huge,math.huge,math.huge,-math.huge
  for i=1,#shape.spheres do
    local sp=shape.spheres[i]
    local x,y,z,r=sp[1],sp[2],sp[3],sp[4]
    minX=math.min(minX,x-r)
    minY=math.min(minY,y-r)
    maxY=math.max(maxY,y+r)
    minZ=math.min(minZ,z-r)
  end
  for i=1,#(shape.faces or {}) do
    local face=shape.faces[i]
    for j=1,9,3 do
      minX=math.min(minX,face[j])
      minY=math.min(minY,face[j+1])
      maxY=math.max(maxY,face[j+1])
      minZ=math.min(minZ,face[j+2])
    end
  end
  local x,y=minX-0.75,minY+(maxY-minY)*0.72
  do
    local model=entry.instance.getManagerStatus().model
    local source=({helicopter=discovery.helicopter,plane=discovery.plane,
      boat=discovery.boat,hovercraft=discovery.hovercraft})[entry.kind]
    local row=source and source(model)
    local def=row and row.descriptor or (entry.kind=='car' and catalog.getDefinition(model))
    local dummies=def and def.dummies
    if dummies and dummies.coordinateSpace=='beamng_vehicle_local_meters' and type(dummies.entries)=='table' then
      local door,seat
      for i=1,#dummies.entries do
        local dummy=dummies.entries[i]
        local p=dummy.position
        if type(p)=='table' and type(p[1])=='number' and type(p[2])=='number' then
          if dummy.name=='door_lf_dummy' then door=p
          elseif dummy.name=='ped_frontseat' then seat=p end
          if door and seat then break end
        end
      end
      -- Converter DFF positions are (-X,-Y,+Z); the live pose uses GTA axes.
      if door then
        x=-door[1]-0.3048
        -- In the supplied DFFs the door mesh center is 0.60-0.67m aft of its hinge.
        y=-door[2]-0.65
      elseif seat then
        -- The GTA front-seat marker can sit on the right; stay outside the left hull.
        x=math.min(-seat[1]-0.6096,minX-0.3048)
        y=-seat[2]
      end
    end
  end
  local offset={shape=shape,revision=revision,x=x,y=y,z=minZ+0.7}
  offsets[entry.id]=offset
  return offset
end
local function anchorCoordinates(pose,offset)
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  return p.x+r.x*offset.x+f.x*offset.y+u.x*offset.z,
    p.y+r.y*offset.x+f.y*offset.y+u.y*offset.z,
    p.z+r.z*offset.x+f.z*offset.y+u.z*offset.z
end
function M.entryAnchor(entry)
  local pose,shape,revision=entry.instance.getDestructionVfxTarget()
  if not pose then return nil end
  local offset=offsetFor(entry,shape,revision)
  if not offset then return nil end
  local x,y,z=anchorCoordinates(pose,offset)
  return vec3(x,y,z)
end
function M.nearestEntry(registry,point,maxDistanceSq)
  local nearest,nearestDistSq=nil,maxDistanceSq or math.huge
  registry.each(function(entry)
    if not entry.playerSelectable then return end
    local pose,shape,revision=entry.instance.getDestructionVfxTarget()
    if pose then
      local offset=offsetFor(entry,shape,revision)
      if offset then
        local x,y,z=anchorCoordinates(pose,offset)
        local dx,dy,dz=x-point.x,y-point.y,z-point.z
        local distSq=dx*dx+dy*dy+dz*dz
        if distSq<nearestDistSq then
          nearest,nearestDistSq=entry,distSq
        end
      end
    end
  end)
  return nearest,nearestDistSq
end
function M.forget(target)
  offsets[target]=nil
  if parkedEntryId==target then parkedEntryId=nil end
end
local function selectNativeCarrier(v)
  local current=player()
  if not current or current:getID()~=id then
    local nativeVehicles=require('envTraffic/manual/nativeVehicles')
    if current then
      local valid=nativeVehicles.find(current:getID())
      if valid then previousNativeId=current:getID() end
    end
    -- Explicit native selection is allowed even though normal Tab cycling is not.
    -- Restore unselectable status on both success and exception paths.
    entering=true
    v.playerUsable=true
    local unicycle=current and current:getJBeamFilename()=='unicycle' and current or nil
    local entered,enterError
    if unicycle then
      entered,enterError=pcall(gameplay_walk.getInVehicle,v)
    else
      entered,enterError=pcall(be.enterVehicle,be,0,v)
    end
    v.playerUsable=false
    entering=false
    if not entered then
      lastError='BeamNG control-carrier enterVehicle failed: '..tostring(enterError)
      log('E',TAG,lastError)
      return false,lastError
    end
    local selected=player()
    if not selected or selected:getID()~=id then
      lastError='BeamNG refused explicit selection of control carrier ID '..id
      log('E',TAG,lastError)
      return false,lastError
    end
    if unicycle and unicycle:getActive() then
      be.nodeGrabber:clearVehicleFixedNodes(unicycle:getID())
      unicycle:setActive(0)
    end
  end
  return true
end
-- Use a scoped input map rather than replacing any native recovery function.
function M.setRecoveryInputEnabled(enabled)
  if enabled==recoveryInputEnabled then return end
  local map=scenetree.findObject('EnvTrafficRecoveryActionMap')
  if not map then
    if enabled then log('E',TAG,'EnvTrafficRecoveryActionMap missing; reload input bindings') end
    recoveryInputEnabled=false
    return
  end
  if enabled then map:push() else map:pop() end
  recoveryInputEnabled=enabled
end
function M.enter(entry,preservePlacement)
  local ok,why=M.ensure()
  if not ok then return false,why end
  local v=object()
  if not v then
    lastError='Native control carrier disappeared during selection'
    return false,lastError
  end
  local selected,reason=selectNativeCarrier(v)
  if not selected then return false,reason end
  if preservePlacement then captureNativePose()
  else
    spawn.takeLastSafeTeleportPose(id);clearPlacement()
  end
  rememberOrigin(v);nativeFrozen=false
  targetId=entry.id
  targetEntry=entry
  targetKind='gelua'
  M._vehicleType=entry.kind
  -- Each GELua car owns its lights; native carrier light state is borrowed.
  targetHeadlights=entry.kind=='car' and (select(3,entry.instance.getHudTelemetry())>0 and 1 or 0) or 0
  parkedEntryId=nil
  lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
  freecamPos=nil;freecamForward=nil;freecamAge=math.huge
  lastTargetId=targetId
  renewBinding()
  local bound,reason=queueTarget()
  M.setRecoveryInputEnabled(bound and not preservePlacement)
  return bound,reason
end
-- VLua Inspector cars share the existing physical carrier. No extra JBeam
-- simulation is created; only the target descriptor and pose follow change.
function M.enterTraffic(trafficId,fleet)
  local car=fleet.getControlledDriverFocus(trafficId)
  if not car then return false,'Traffic driver is not controlled' end
  local ok,reason=M.ensure()
  if not ok then return false,reason end
  local v=object()
  ok,reason=selectNativeCarrier(v)
  if not ok then return false,reason end
  clearPlacement()
  nativeOriginPos,nativeOriginRot=nil,nil
  nativeFrozen=false
  targetEntry=nil
  targetId=trafficId;targetKind='traffic';M._vehicleType='car'
  targetHeadlights=car._driverHeadlights and 1 or 0
  parkedEntryId=nil
  lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
  freecamPos=nil;freecamForward=nil;freecamAge=math.huge
  lastTargetId=nil
  renewBinding()
  M.setRecoveryInputEnabled(false)
  return queueTarget()
end
function M.releaseTraffic()
  if targetKind~='traffic' then return true end
  M.release()
  if M.isSelected() then
    local replacement=nativeFallback()
    if replacement then be:enterVehicle(0,replacement) else be:exitVehicle(0) end
  end
  return true
end
function M.targetType() return targetKind end
function M.targetAcknowledged() return targetAckEpoch==epoch end
function M.matchesSelectedTarget(carrierId,kind,requestedId)
  return id==carrierId and targetKind==kind and targetId==requestedId and M.isSelected()
end
function M.release(skipNative)
  M.setRecoveryInputEnabled(false)
  nativeOriginPos,nativeOriginRot=nil,nil;clearPlacement();nativeFrozen=false
  if targetKind=='gelua' then parkedEntryId=targetId end
  lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
  freecamPos=nil;freecamForward=nil;freecamAge=math.huge
  targetEntry=nil;targetId=nil;targetKind=nil;M._vehicleType=nil;targetHeadlights=0;epoch=epoch+1;lastSequence=0;lastHomeSequence=0;M._lastActionSeq=0;hudClock=0;hudKeepalive=0
  targetAckEpoch=nil;mirroredSequence=0
  for i=1,#mirroredLast do mirroredLast[i]=-2 end
  if not skipNative and object() then return queueTarget() end
  return true
end
-- A native reload can select a newly spawned carrier before GE has updated
-- its stored ID. Adopt the selected host before using the usual GELua entry path.
function M.adoptSelected(v)
  assert(v:getJBeamFilename()==MODEL and player():getID()==v:getID(),
    'Only the active native control carrier may be adopted')
  if id~=v:getID() then
    log('I',TAG,'Adopted BeamNG-selected carrier '..v:getID()..' (previous '..tostring(id)..')')
    id=v:getID()
    clearPlacement()
    nativeOriginPos,nativeOriginRot=nil,nil
    targetAckEpoch=nil
  end
  v.playerUsable=false
  lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
end
function M.contains(vehicleId) return id~=nil and tonumber(vehicleId)==id end
function M.replacementTargetId() return targetId or lastTargetId end
function M.isEntering() return entering end
function M.isSelected()
  if not id then return false end
  local v=player()
  return v and v:getID()==id or false
end
function M.getDrivingTarget(vehicleId)
  if targetId and M.contains(vehicleId) and M.isSelected() then return targetKind,targetId,epoch end
end
function M.axes(vehicleId,requestedId,token,sequence,throttle,brake,steering,parking,registry,fleet)
  if not M.contains(vehicleId) or not M.isSelected() or requestedId~=targetId or
    token~=epoch or sequence<=lastSequence then return false end
  if targetKind=='gelua' then
    local selected=registry.selected()
    if not selected or selected.id~=targetId or (selected.kind~='car' and selected.kind~='boat') then return false end
  elseif targetKind=='traffic' then
    if fleet.getManualControlId()~=targetId then return false end
  else return false end
  lastSequence=sequence
  return groundControls.nativeAxes(requestedId,throttle,brake,steering,parking)
end
function M.action(vehicleId,requestedId,token,seq,name,value,registry,fleet)
  if not M.contains(vehicleId) or not M.isSelected() or requestedId~=targetId or
    token~=epoch or seq<= (M._lastActionSeq or 0) then return false end
  if targetKind=='gelua' then
    local e=registry.selected()
    if not e or e.id~=targetId or (e.kind~='car' and e.kind~='boat') then return false end
  elseif targetKind=='traffic' then
    if fleet.getManualControlId()~=targetId then return false end
  else return false end
  M._lastActionSeq=seq
  return groundControls.nativeAction(name,value)
end
function M.nativeHomeSaved(vehicleId,requestedId,token,sequence,registry)
  if not M.contains(vehicleId) or not M.isSelected() or targetKind~='gelua' or
    requestedId~=targetId or token~=epoch or sequence<=lastHomeSequence then return false end
  local entry=registry.selected()
  if not entry or entry.id~=requestedId then return false end
  lastHomeSequence=sequence
  local ok,why=registry.saveHome(requestedId)
  if ok then M.syncHome(entry) end
  return ok,why
end
-- Mirror the applied control inputs, not the physics-derived pedal proxy.
-- VLua still samples its own raw hardware axes separately for nativeAxes().
local function mirrorInputs(registry,v)
  if not targetId or targetAckEpoch~=epoch then return end
  local e=registry.selected()
  if not e or e.id~=targetId or e.kind~='car' then return end
  local gas,brake,steer,parking=groundControls.appliedAxes()
  if not gas then return end
  local last=mirroredLast
  if math.abs(gas-last[1])<0.001 and math.abs(brake-last[2])<0.001 and
     math.abs(steer-last[3])<0.001 and math.abs(parking-last[4])<0.001 then return end
  last[1],last[2],last[3],last[4]=gas,brake,steer,parking
  mirroredSequence=mirroredSequence+1
  v:queueLuaCommand(string.format(
    "controller.getController('envTrafficControlCarrier').setDriverInputs(%d,%d,%d,%.5f,%.5f,%.5f,%.5f)",
    e.id,epoch,mirroredSequence,gas,brake,steer,parking))
end
-- Selected-instance electrics are pushed to the native host at a bounded rate.
-- Driver axes and gauge packets have separate publication paths.
local healthSettings=require('envTraffic/config/healthSettings')
local function updateHud(dt,registry,v)
  if targetKind~='gelua' or targetId==nil or targetAckEpoch~=epoch then return end
  hudClock=hudClock+dt
  hudKeepalive=hudKeepalive+dt
  if hudClock<HUD_INTERVAL then return end
  local e=registry.selected()
  if not e or e.id~=targetId then return end
  hudClock=0
  local air,wheel,lights,parking,left,right,lit,rpm,gear,maxGears,fog=e.instance.getHudTelemetry()
  local fuel=e.fuelRemaining/e.fuelCapacity
  local coolant=(e.instance.isWaterDisabled() or e.waterLocked) and 0
    or 81+49*(1-math.max(0,math.min(1,e.health/healthSettings.get().maximum)))
  local last=hudLast
  if math.abs(air-last[1])<0.05 and math.abs(wheel-last[2])<0.05 and
    lights==last[3] and parking==last[4] and left==last[5] and
    right==last[6] and lit==last[7] and rpm==last[8] and gear==last[9] and
    maxGears==last[10] and coolant==last[11] and
    fuel==last[12] and fog==last[13] and
    hudKeepalive<HUD_KEEPALIVE-1e-6 then return end
  hudKeepalive=0
  last[1],last[2],last[3],last[4]=air,wheel,lights,parking
  last[5],last[6],last[7]=left,right,lit
  last[8],last[9]=rpm,gear
  last[10]=maxGears;last[11]=coolant;last[12]=fuel;last[13]=fog
  v:queueLuaCommand(string.format(
    "controller.getController('envTrafficControlCarrier').setHud(%d,%d,%.4f,%.4f,%d,%d,%d,%d,%d,%.1f,%d,%d,%.2f,%.5f,%d,%d)",
    e.id,epoch,air,wheel,lights,parking,left,right,lit,rpm,gear,maxGears,coolant,fuel,
    (e.kind~='car' and e.kind~='boat' or e.instance.isIgnitionEnabled()) and 1 or 0,fog))
end
local function followPose(registry,fleet,v)
  local pose
  if targetKind=='traffic' then
    local car=fleet.getControlledDriverFocus(targetId)
    pose=car and (car.renderPose or car.state)
  else
    local entry=registry.selected()
    if not entry or entry.id~=targetId then return end
    pose=entry.instance.getDestructionVfxTarget()
  end
  if not pose then return end

  -- Native F7 moves the carrier to freecam before this presentation follow can
  -- put it back. Only a recent freecam placement near the observed camera is valid.
  if targetKind=='gelua' and lastSubmittedPos.x~=nil and freecamPos and freecamAge<0.75 then
    local actual=v:getPosition()
    local previous=lastSubmittedPos
    local dx,dy,dz=actual.x-previous.x,actual.y-previous.y,actual.z-previous.z
    if dx*dx+dy*dy+dz*dz>64 then
      dx,dy,dz=actual.x-freecamPos.x,actual.y-freecamPos.y,actual.z-freecamPos.z
      if dx*dx+dy*dy+dz*dz<400 then
        local position=vec3(actual.x,actual.y,actual.z)
        local forward=freecamForward
        freecamPos=nil;freecamForward=nil;freecamAge=math.huge
        lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
        return position,forward
      end
    end
  end

  -- Consume the same render-filtered/interpolated pose as the PM body.
  -- Both PM visuals and the native-facing axis invert the local GTA forward.
  local pos,f,u=pose.pos,pose.forward,pose.up
  local actual=quatFromDir(v:getDirectionVector(),v:getDirectionVectorUp())
  local presented=quatFromDir(vec3(f.x,f.y,f.z),vec3(u.x,u.y,u.z))
  local desired=presented

  -- BeamNG applies cluster transforms on the following frame. Advance both
  -- position and orientation by one filtered-pose frame, not by the 90 ms tau.
  local x,y,z=pos.x,pos.y,pos.z
  local continuous=false
  if lastPresentationPos.x~=nil then
    local dx,dy,dz=x-lastPresentationPos.x,y-lastPresentationPos.y,z-lastPresentationPos.z
    continuous=dx*dx+dy*dy+dz*dz<64
    if continuous then x,y,z=x+dx,y+dy,z+dz end
  end
  lastPresentationPos.x,lastPresentationPos.y,lastPresentationPos.z=pos.x,pos.y,pos.z
  if continuous and lastPresentationRotation then
    local prev=lastPresentationRotation
    local dot=math.abs(prev.x*presented.x+prev.y*presented.y+prev.z*presented.z+prev.w*presented.w)
    if dot>0.96 then
      local dx,dy,dz,dw=rotationCorrection(prev,presented)
      local a,b,c,d=presented.x,presented.y,presented.z,presented.w
      desired=quat(d*dx+a*dw+b*dz-c*dy,
        d*dy-a*dz+b*dw+c*dx,
        d*dz+a*dy-b*dx+c*dw,
        d*dw-a*dx-b*dy-c*dz)
    end
  end
  lastPresentationRotation=presented
  local qx,qy,qz,qw=rotationCorrection(actual,desired)

  local carrierRow
  if carrierCapture.active() and targetKind=='gelua' then
    local entry=registry.selected()
    carrierRow=carrierCapture.before(entry,v,entry.instance.getResetPose(),pose,
      actual,desired,presented,qx,qy,qz,qw,lastSubmittedPos.x~=nil and lastSubmittedPos or nil,x,y,z)
  end
  v:setClusterPosRelRot(v:getRefNodeId(),x,y,z,qx,qy,qz,qw)
  if carrierRow then carrierCapture.after(carrierRow,v) end
  lastSubmittedPos.x,lastSubmittedPos.y,lastSubmittedPos.z=x,y,z
end
function M.follow(dt,registry,fleet)
  if targetKind=='traffic' and fleet.getManualControlId()~=targetId then
    M.releaseTraffic()
    return
  end
  local v=object()
  if not v or not M.isSelected() then return end
  dt=math.max(0,dt or 0)
  freecamAge=freecamAge+dt
  if targetId and targetAckEpoch~=epoch then
    targetRetryClock=targetRetryClock+dt
    if targetRetryClock>=targetRetryDelay then
      targetRetryClock=0
      targetRetries=targetRetries+1
      lastError='Native control carrier '..id..' did not acknowledge GELua target '..targetId..
        ' epoch '..epoch..' (attempt '..targetRetries..'). Check VLua controller load errors.'
      if targetRetries==1 or targetRetries==3 or targetRetries%8==0 then log('E',TAG,lastError) end
      local sent,why=queueTarget()
      if not sent then error(why) end
      targetRetryDelay=math.min(targetRetryDelay*2,8)
    end
  end
  if targetKind=='gelua' then
    mirrorInputs(registry,v)
    updateHud(dt,registry,v)
  end
end
local function followParked(registry,v)
  local entry=parkedEntryId and registry.get(parkedEntryId)
  if not entry then return end
  local pose,shape,revision=entry.instance.getDestructionVfxTarget()
  if not pose then return end
  local offset=offsetFor(entry,shape,revision)
  if not offset then return end
  local x,y,z=anchorCoordinates(pose,offset)
  v:setClusterPosRelRot(v:getRefNodeId(),x,y,z,0,0,0,1)
end
function M.followPresentation(registry,fleet)
  local v=object()
  if not v then return end
  if not M.isSelected() then
    followParked(registry,v)
    return
  end
  if nativeTeleport then
    return
  end
  if commands.isFreeCamera() and targetKind=='gelua' then
    local pos=core_camera.getPosition()
    local forward=core_camera.getForward()
    if not freecamPos then freecamPos={};freecamForward={} end
    freecamPos.x,freecamPos.y,freecamPos.z=pos.x,pos.y,pos.z
    freecamForward.x,freecamForward.y,freecamForward.z=forward.x,forward.y,forward.z
    freecamAge=0
  end
  return followPose(registry,fleet,v)
end
function M.parkNear(registry,nativePos)
  local v=object()
  if not v or M.isSelected() then return end
  local entry=parkedEntryId and registry.get(parkedEntryId)
  if not entry and nativePos then entry=registry.nearestTo(nativePos) end
  if not entry then return end
  parkedEntryId=entry.id
  followParked(registry,v)
end
-- Keep the session-lifetime native host loaded between GELua spawns. Only
-- release native focus when the final GELua instance is deleted.
function M.park()
  if targetKind=='traffic' then return end
  M.release()
  parkedEntryId=nil
  if M.isSelected() then
    local replacement=nativeFallback()
    if replacement then be:enterVehicle(0,replacement)
    else be:exitVehicle(0) end
  end
end
function M.targetAck(carrierId,sourceId,token)
  if not M.contains(carrierId) or targetId~=sourceId or epoch~=token then return false end
  targetAckEpoch=token
  lastError=nil
  return true
end
function M.destroy()
  M.setRecoveryInputEnabled(false)
  local v=object()
  if v then
    if M.isSelected() then
      local replacement=nativeFallback()
      if replacement then be:enterVehicle(0,replacement)
      else be:exitVehicle(0) end
    end
    spawn.takeLastSafeTeleportPose(id)
    v:delete();deleted=deleted+1
    log('I',TAG,'Deleted GELua control carrier ID '..id)
  end
  id=nil;previousNativeId=nil;targetEntry=nil;targetId=nil;targetKind=nil;targetHeadlights=0;M._vehicleType=nil;lastTargetId=nil
  nativeOriginPos,nativeOriginRot=nil,nil;clearPlacement();nativeFrozen=false
  lastError=nil
  offsets={};parkedEntryId=nil;lastSubmittedPos.x=nil;lastPresentationPos.x=nil;lastPresentationRotation=nil
  freecamPos=nil;freecamForward=nil;freecamAge=math.huge
  lastSequence=0;lastHomeSequence=0;epoch=epoch+1;entering=false;mirroredSequence=0
  for i=1,#mirroredLast do mirroredLast[i]=-2 end
  hudClock=0;hudKeepalive=0;targetAckEpoch=nil
  targetRetryClock=0;targetRetryDelay=1;targetRetries=0
  return true
end
function M.binding() return id,targetKind,targetId end
function M.status()
  return {id=id,active=object()~=nil,selected=M.isSelected(),targetId=targetId,targetKind=targetKind,
    created=spawned,deleted=deleted,
    targetAcknowledged=targetAckEpoch==epoch,
    inputLimiterActive=inputLimiter.active(),
    targetRetries=targetRetries,error=lastError}
end
return M
