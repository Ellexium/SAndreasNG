-- Per-manual-car damage, hinged closures, breakage and detached-fragment ownership.
local closureDynamics=require('envTraffic/manual/closureDynamics')
local platePendulum=require('envTraffic/manual/licensePlatePendulum')
local closureContacts=require('envTraffic/manual/closureContacts')
local closureProcedural=require('envTraffic/presentation/closureProcedural')
local fragments=require('envTraffic/physics/generalFragmentManager')
local damageSensors=require('envTraffic/diagnostics/damageSensors')
local damageImpact=require('envTraffic/diagnostics/damageImpact')
local damagedPartsSettings=require('envTraffic/config/damagedPartsSettings')
local hybridNative=require('envTraffic/presentation/hybridNative')
local glassImpact=require('envTraffic/audio/glassImpact')
local customSfx=require('envTraffic/audio/customVehicleSfx')
local collisionSfx=require('envTraffic/audio/collisionSfx')
local sceneFolders=require('envTraffic/presentation/sceneFolders')
local M={}
local PHYSICS_DT=1/30

function M.new(instanceId,getTick)
  local M={}
  local closureSwing=closureDynamics.new()
  local closureRenderer=closureProcedural.new()
  local sensorDebug=damageSensors.new()
  local impactState=damageImpact.new()
  local closureHeld={}
  local manualHybridCar,state,activeVehicle,activeVisualOffset
  local presentation,scene,visualBuilder,upgrades
  local applyImpactDamage,applyImpactPop
  M.smoke={active=false,geometry=nil,snapshot={}}
  M.swing=closureSwing
  M.renderer=closureRenderer
  M.held=closureHeld
  M.impacts=impactState
  M.sensors=sensorDebug

  local function onClosureClose() customSfx.doorClose(activeVehicle,state.pos) end
  function M.bindPresentation(p,s,builder)
    presentation,scene,visualBuilder=p,s,builder
  end
  function M.bindUpgrades(owner) upgrades=owner end
  function M.bindCar(car)
    manualHybridCar=car
  end
  function M.bindState(s) state=s end
  function M.bindVehicle(vehicle)
    activeVehicle=vehicle
    activeVisualOffset=vehicle and vehicle.originDrop or nil
  end
  function M.hasSensors() return manualHybridCar~=nil and sensorDebug.count>0 end

-- Stable owner token for this individual GELua car instance. Destroy its
-- registered fragments with the parent instead of resetting all aircraft.
local closureFragmentOwner={getInstanceId=function() return instanceId end}
function M.getGrabFragmentOwner() return closureFragmentOwner,activeVisualOffset or 0 end
function closureFragmentOwner.placeFragmentExperimentMesh(mesh,pos,x,y,z)
  presentation.setObjectBasis(mesh,pos,x,y,z)
end
local closureFragmentIds={}
local closureBreak={counts={},times={}}
local function detachmentHandoff(id,p,extraVelocity)
  if not manualHybridCar or closureFragmentIds[id] or not state then return false end
  local plan=fragments.closurePlan(closureFragmentOwner,id)
  if not plan or not closureRenderer.parts[id] then return false end
  local staticPanel=plan.part.fixed
  p=staticPanel and closureRenderer.bouncing[id] or p
  local wasDamaged=manualHybridCar._hybridDamage[id]==true
  if not wasDamaged then hybridNative.setDamage(manualHybridCar,id,true) end
  local mesh=closureProcedural.detach(closureRenderer,manualHybridCar,id,true)
  if not mesh then
    if not wasDamaged then hybridNative.setDamage(manualHybridCar,id,false) end
    return false
  end
  local overlays=plan.root.overlays
  local center,piv=plan.center,plan.pivot
  if upgrades then upgrades:fragmentOverlays(id,piv,center,overlays) end
  local plateRecord=not manualHybridCar._hybridUpgradeReplacements[id]
    and hybridNative.fragmentPlateRecord(manualHybridCar,id)
  if plateRecord then
    local correction=plateRecord.cosmeticTransform
    local bias=correction and correction.bias
    local row=plan.plateOverlay
    row.plateRecord=plateRecord
    row.offset.x=-center.x+(bias and bias[1] or 0)
    row.offset.y=-center.y+(bias and bias[2] or 0)
    row.offset.z=-center.z+(bias and bias[3] or 0)
    if correction then
      local axes=row.axesStorage
      axes[1],axes[2],axes[3]=correction.x,correction.y,correction.z
      row.axes=axes
    else row.axes=nil end
    overlays[#overlays+1]=row
  end
  local bodyId=fragments.activateClosure(closureFragmentOwner,id,mesh,presentation.renderPose or state,state,
    activeVisualOffset or 0,p and p.angle or 0,p and p.direction or 1,p and p.axis or 'z',
    p and p.omega or 0,p and p.bounceAxis==0 and p.tilt or nil,extraVelocity)
  closureFragmentIds[id]=bodyId
  if plateRecord then hybridNative.handoffFragmentPlate(plateRecord) end
  if upgrades then upgrades:onDetached(id) end
  if manualHybridCar._hybridUpgradeReplacements[id] then mesh:setHidden(true) end
  closureBreak.counts[id]=nil;closureBreak.times[id]=nil
  closureHeld[id]=nil
  closureDynamics.stop(closureSwing,id)
  if staticPanel then hybridNative.setPanelExternal(manualHybridCar,id,true) end
  return true
end
local function updateClosureFailures(dt)
  if not manualHybridCar then return end
  for id,p in pairs(closureSwing.parts) do
    p.hingeStrain=math.max(0,(p.hingeStrain or 0)-dt*0.85)
    local kind=damagedPartsSettings.closureType(id)
    local cfg=damagedPartsSettings.get()
    local strainLimit=cfg['closure_'..kind..'_hingeStrain'] or 3.5
    if p.hingeStrain>=strainLimit then
      p.hingeStrain=0
      if closureBreak.report then
        closureBreak.report(id,0,0,getTick()*PHYSICS_DT,false,true)
      end
    end
  end
end

applyImpactDamage=function(id)
  if closureFragmentIds[id] then return false end
  local ok=hybridNative.setDamage(manualHybridCar,id,true)
  if ok then
    closureProcedural.startBumperBounce(closureRenderer,manualHybridCar,id,impactState.lastImpulseNs)
    glassImpact.onPartDamage(manualHybridCar,state,sensorDebug,id,activeVisualOffset,
      impactState.lastImpulseNs,impactState.lastSpeedMps)
  end
  return ok
end
applyImpactPop=function(id,omega)
  local h=manualHybridCar.vehicleDef.hybrid
  local hinge=(h.closureHinges or h.doorHinges or {})[id]
  if not hinge or closureFragmentIds[id] then return false end
  if not closureRenderer.parts[id] then return false end
  closureHeld[id]=nil
  return closureDynamics.releaseOne(closureSwing,manualHybridCar,state,id,omega,
    hybridNative.setClosureContinuousAngle)
end

-- Cache the authored bonnet lip once; hinge motion and smoke emitters share the
-- same component basis as the damage-hull debug visualization.
function M.prepareCarSmokeGeometry()
  local hybrid=manualHybridCar.vehicleDef.hybrid
  local hinges=hybrid.closureHinges or hybrid.doorHinges or {}
  local hinge=hinges.bonnet
  local entry=sensorDebug.parts.bonnet
  local edge
  if hinge and entry and entry.states and entry.states.ok then
    local shape=entry.states.ok
    local minY,maxY=math.huge,-math.huge
    for _,hull in ipairs(shape.hulls or {}) do
      for _,v in ipairs(hull.vertices) do
        if v[2]<minY then minY=v[2] end
        if v[2]>maxY then maxY=v[2] end
      end
    end
    local c=shape.center
    if minY==math.huge and c and shape.halfExtents then
      minY=c[2]-shape.halfExtents[2];maxY=c[2]+shape.halfExtents[2]
    end
    if minY<maxY then
      local pivot=hinge.pivot
      local front=math.abs(minY-pivot[2])>math.abs(maxY-pivot[2]) and minY or maxY
      local low,high,top=math.huge,-math.huge,-math.huge
      local band=math.max(0.08,(maxY-minY)*0.12)
      for _,hull in ipairs(shape.hulls or {}) do
        for _,v in ipairs(hull.vertices) do
          if math.abs(v[2]-front)<=band then
            low=math.min(low,v[1]);high=math.max(high,v[1]);top=math.max(top,v[3])
          end
        end
      end
      if low==math.huge and c and shape.halfExtents then
        low=c[1]-shape.halfExtents[1];high=c[1]+shape.halfExtents[1]
        top=c[3]+shape.halfExtents[3]
      end
      if low<high then edge={low=low,high=high,y=front,z=top,
        px=pivot[1],py=pivot[2],pz=pivot[3],axis=hinge.axis or 'x',
        direction=hinge.direction or 1} end
    end
  end
  local engine
  for _,dummy in ipairs((manualHybridCar.vehicleDef.dummies or {}).entries or {}) do
    if dummy.name=='engine' and dummy.position then
      engine=dummy.position;break
    end
  end
  M.smoke.geometry={edge=edge,engine=engine}
end

function M.setCarSmokeActive(enabled)
  enabled=enabled==true
  if M.smoke.active==enabled then return true end
  M.smoke.active=enabled
  if not manualHybridCar or not state then return false end
  if enabled then
    if M.smoke.geometry and M.smoke.geometry.edge and not closureFragmentIds.bonnet then
      -- The existing unlatched 2.5-degree stop provides the smoke gap without a kick.
      applyImpactPop('bonnet',0)
    end
  end
  local p=closureSwing.parts.bonnet
  if p then p.noRelatch=enabled end
  return true
end

function M.getCarSmokePlacement()
  if not M.smoke.active or not manualHybridCar or not state then return nil end
  local g=M.smoke.geometry
  if not g then return nil end
  local part=closureSwing.parts.bonnet or closureHeld.bonnet
  local angle=part and part.angle or math.rad(manualHybridCar._hybridClosureAngles and manualHybridCar._hybridClosureAngles.bonnet or 0)
  local target=M.smoke.snapshot
  target.pose=presentation.renderPose or state
  target.edge=g.edge
  target.engine=g.engine
  target.detached=closureFragmentIds.bonnet~=nil or not g.edge
  target.angle=angle
  target.originDrop=activeVehicle.originDrop or 0
  return target
end

-- One qualified hit per panel per contact episode. The shared impact worker
-- already groups contacts by authored damage sensor, so several contact points
-- do not count as separate impacts. Natural hinge strain remains independent.
closureBreak.report=function(id,impulse,speed,now,projectile,hingeOverload,kick,source,damageEvent)
  if closureFragmentIds[id] or not manualHybridCar or not sensorDebug.parts[id] then return false end
  local hybrid=manualHybridCar.vehicleDef and manualHybridCar.vehicleDef.hybrid or {}
  local hinge=(hybrid.closureHinges or hybrid.doorHinges or {})[id]
  if not hinge and (not (hybrid.damageParts or {})[id] or
      not closureProcedural.isRemovableFixedPanel(id)) then return false end
  local kind=damagedPartsSettings.closureType(id)
  local cfg=damagedPartsSettings.get()
  if cfg['closure_'..kind..'_enabled']<0.5 then return false end
  -- Only a real shell event may bypass normal impact thresholds. Lua treats
  -- both numeric zero and nonzero source IDs as truthy.
  projectile=projectile==true
  hingeOverload=hingeOverload==true
  local chanceDetach=false
  if projectile then
    if cfg['closure_'..kind..'_tank']<0.5 then return false end
  elseif hingeOverload then
    if cfg['closure_'..kind..'_hinge']<0.5 then return false end
  else
    local name=source==1 and 'native' or source==2 and 'gelua' or
      source==3 and 'ambient' or 'world'
    if cfg['closure_'..kind..'_'..name]<0.5 then return false end
    local chance=cfg['closure_'..kind..'_damageDetachChance'] or 0
    chanceDetach=damageEvent==true and chance>0 and (chance>=1 or math.random()<chance)
    if not chanceDetach and not damagedPartsSettings.qualifies(kind,impulse,speed) then return false end
  end
  if not projectile and (now or 0)-(closureBreak.times[id] or -1000)<0.35 then return false end
  closureBreak.times[id]=now or 0
  local count=(closureBreak.counts[id] or 0)+1
  closureBreak.counts[id]=count
  if not chanceDetach and not (projectile and cfg.closure_tankInstant>=0.5) and
      count<cfg['closure_'..kind..'_hits'] then return false end
  if not closureRenderer.parts[id] then return false end
  local part=closureSwing.parts[id] or closureHeld[id]
  return detachmentHandoff(id,part,kick)
end

-- Tank worker already resolves the actual shell/body contact. Only the target
-- GELua car receives this event; no blast-radius scan of unrelated vehicles.
function M.onTankProjectileImpact(worldPos,shotVelocity,isGun)
  if not activeVehicle or not state or not manualHybridCar or not worldPos then return 0 end
  local hybrid=manualHybridCar.vehicleDef and manualHybridCar.vehicleDef.hybrid or {}
  local hinges=hybrid.closureHinges or hybrid.doorHinges or {}
  local cfg=damagedPartsSettings.get()
  local near={}
  local maxDistance=isGun and require('envTraffic/config/healthSettings').get().gunPanelRadius or cfg.closure_tankRadius
  for _,id in ipairs(sensorDebug.order) do
    if not closureFragmentIds[id] and (hinges[id] or
        ((hybrid.damageParts or {})[id] and closureProcedural.isRemovableFixedPanel(id))) then
      local entry=sensorDebug.parts[id]
      local part=closureSwing.parts[id] or closureHeld[id]
      local angle=part and part.angle*180/math.pi or
        (manualHybridCar._hybridContinuousClosureAngles or {})[id] or
        (manualHybridCar._hybridClosureAngles or {})[id] or 0
      local box=damageSensors.worldBox(entry,hinges[id],angle,presentation.renderPose or state,
        activeVisualOffset,(manualHybridCar._hybridDamage or {})[id]==true)
      if box then
        local delta={x=worldPos.x-box.center.x,y=worldPos.y-box.center.y,z=worldPos.z-box.center.z}
        local ex=box.halfExtents
        local function face(axis,half)
          local d=math.abs(delta.x*axis.x+delta.y*axis.y+delta.z*axis.z)-half
          return math.max(0,d)
        end
        local dx,dy,dz=face(box.x,ex[1]),face(box.y,ex[2]),face(box.z,ex[3])
        local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
        if dist<=maxDistance then near[#near+1]={id=id,distance=dist} end
      end
    end
  end
  table.sort(near,function(a,b) return a.distance==b.distance and a.id<b.id or a.distance<b.distance end)
  if isGun then
    local hp=require('envTraffic/config/healthSettings').get()
    local row=near[1]
    if hp.gunPanelEnabled<0.5 or not row or row.distance>hp.gunPanelRadius then return 0 end
    applyImpactDamage(row.id)
    local count=(closureBreak.counts[row.id] or 0)+1
    closureBreak.counts[row.id]=count
    if count>=hp.gunPanelHits then
      return M.detachClosure(row.id) and 1 or 0
    end
    return 1
  end
  local changed=0
  local kick=nil
  if shotVelocity and cfg.closure_tankKick>0 then
    local vx,vy,vz=shotVelocity.x or 0,shotVelocity.y or 0,shotVelocity.z or 0
    local magnitude=math.sqrt(vx*vx+vy*vy+vz*vz)
    if magnitude>0.001 then
      local s=cfg.closure_tankKick/magnitude
      kick={x=vx*s,y=vy*s,z=vz*s}
    end
  end
  for i=1,math.min(#near,math.floor(cfg.closure_tankMaxParts+0.5)) do
    if closureBreak.report(near[i].id,0,0,getTick()*PHYSICS_DT,true,false,kick) then changed=changed+1 end
  end
  return changed
end

function M.onExplosionDamage(blast)
  if not manualHybridCar or sensorDebug.count==0 then return 0 end
  local partDamage=require('envTraffic/physics/explosionPartDamage')
  local h=manualHybridCar.vehicleDef.hybrid
  local affected=0
  partDamage.each(blast,manualHybridCar,sensorDebug,presentation.renderPose or state,activeVisualOffset,
    function(id)
      local part=closureSwing.parts[id] or closureHeld[id]
      return part and part.angle*180/math.pi or
        (manualHybridCar._hybridContinuousClosureAngles or {})[id] or
        (manualHybridCar._hybridClosureAngles or {})[id] or 0
    end,
    function(id) return (manualHybridCar._hybridDamage or {})[id]==true end,
    function(id,tier,hinge)
      if not closureFragmentIds[id] then
        local ok
        if tier==1 then
          ok=M.detachClosure(id)
          if not ok then ok=M.setDamagePart(id,true) end
        elseif tier==2 and hinge then
          ok=applyImpactPop(id,2)
        else
          ok=M.setDamagePart(id,true)
        end
        if ok then affected=affected+1 end
      end
    end)
  return affected
end

function M.setClosureAngle(id,angle)
  if not manualHybridCar then return false,'Spawn a manual hybrid car first' end
  local h=manualHybridCar.vehicleDef.hybrid
  local rec=(h.closureHinges or h.doorHinges or {})[id]
  if not rec then return false,'No closure hinge for '..tostring(id) end
  if closureFragmentIds[id] then return false,'Closure is detached' end
  local degrees=tonumber(angle)
  if not degrees or degrees~=degrees then return false,'Invalid closure angle' end
  degrees=math.max(0,math.min(rec.maxAngle or 75,degrees))
  local wasHeld=closureHeld[id]
  local prior=(manualHybridCar._hybridClosureAngles or {})[id] or 0
  if degrees>0 then
    local hold=wasHeld or {angle=0,omega=0,limit=(rec.maxAngle or 75)*math.pi/180,axis=rec.axis or 'z',direction=tonumber(rec.direction) or 1}
    hold.angle=degrees*math.pi/180
    closureHeld[id]=hold
    if not closureRenderer.parts[id] then closureHeld[id]=nil;return false,'Closure mesh not prepared' end
  else
    closureHeld[id]=nil
  end
  local ok,reason=hybridNative.setClosureContinuousAngle(manualHybridCar,id,degrees)
  if ok then
    closureDynamics.stop(closureSwing,id)
    if degrees<=0 and prior>2.5 then customSfx.doorClose(activeVehicle,state and state.pos) end
  end
  return ok,reason
end

-- Deterministic test/diagnostic entry point; natural impacts use the
-- strain threshold in updateClosureFailures instead.
function M.detachClosure(id)
  if not manualHybridCar or not state then return false,'No GELua car spawned' end
  if closureFragmentIds[id] then return false,'Closure already detached' end
  local part=closureSwing.parts[id]
  if not part and closureHeld[id] then
    local angle=closureHeld[id].angle
    if not closureDynamics.releaseOne(closureSwing,manualHybridCar,state,id,0,
        hybridNative.setClosureContinuousAngle) then
      return false,'Cannot activate attached hinge'
    end
    part=closureSwing.parts[id]
    if part then part.angle=math.max(part.minAngle,math.min(part.limit,angle)) end
  end
  if not part then
    local h=manualHybridCar.vehicleDef.hybrid
    if not (h.closureHinges or h.doorHinges or {})[id] and
        (h.damageParts or {})[id] and closureProcedural.isRemovableFixedPanel(id) then
      if not closureRenderer.parts[id] then return false,'Panel mesh not prepared' end
      if detachmentHandoff(id,nil) then return true,closureFragmentIds[id] end
      return false,'Panel geometry/physics handoff unavailable'
    end
    if not applyImpactPop(id,0) then return false,'Closure cannot be released' end
    part=closureSwing.parts[id]
  end
  if not part then return false,'No detached-capable closure hinge' end
  if detachmentHandoff(id,part) then return true,closureFragmentIds[id] end
  return false,'Closure physics/mesh handoff unavailable'
end

function M.rebindMeshes(replacements)
  closureProcedural.rebindMeshes(closureRenderer,replacements)
end

function M.rebindCollisionMeshes(replacements)
  closureProcedural.rebindCollisionMeshes(closureRenderer,replacements)
end

function M.rearmPaintWarmup()
  local warm=closureRenderer.warmup
  if not warm or not next(warm.parts) or next(closureFragmentIds)
      or next(closureSwing.parts) or next(closureHeld) or next(closureRenderer.bouncing) then return end
  warm.status='pending'
  warm.phase='intact'
  warm.frames=0
  warm.phaseFrame=0
end

function M.releaseClosures()
  if not manualHybridCar or not state then return false,'Spawn a manual vehicle first' end
  local ok,result=closureDynamics.releaseAll(closureSwing,manualHybridCar,state,hybridNative.setClosureContinuousAngle,closureFragmentIds)
  if ok then for id in pairs(closureHeld) do closureHeld[id]=nil end end
  return ok,result
end
M.setDoorAngle=M.setClosureAngle

function M.setDamagePart(part,damaged)
  if closureFragmentIds[part] then return false,'Part is physically detached' end
  local want=damaged==true
  if not manualHybridCar then return false end
  local old=(manualHybridCar._hybridDamage or {})[part]==true
  local ok=hybridNative.setDamage(manualHybridCar,part,want)
  if not ok or old==want then return ok end
  if state and state.pos then
    collisionSfx.variantDamage(state.pos.x,state.pos.y,state.pos.z,not want)
  end
  if want then
    if state then
      glassImpact.onPartDamage(manualHybridCar,state,sensorDebug,part,activeVisualOffset,1200,5)
    end
  elseif manualHybridCar and manualHybridCar._envGlassBroken then
    local key=(part=='windscreen' or part=='windshield') and 'windshield'
      or ((part=='rear_windscreen' or part=='rear_window') and 'rear_glass' or part)
    manualHybridCar._envGlassBroken[key]=nil
    if key=='windshield' then manualHybridCar._envWindshieldFrontalLastAt=nil end
  end
  return ok
end
-- Deterministic panel test, bypasses the normal first-damage 50:50 lottery.
-- It uses the existing prepared PM and does not create a fragment or new mesh.
function M.damageAndShakeBumper(id)
  if not manualHybridCar or not state then return false,'Spawn a GELua car first' end
  if closureFragmentIds[id] then return false,'Bumper already detached' end
  local h=manualHybridCar.vehicleDef and manualHybridCar.vehicleDef.hybrid or {}
  local rec=(h.damageParts or {})[id]
  local n=tostring(id or ''):lower()
  if not rec or not (n:find('bump_front',1,true)==1 or n:find('bump_rear',1,true)==1
      or n:find('bumper',1,true)) then return false,'Bumper not available' end
  if not closureRenderer.parts[id] then return false,'Bumper mesh not prepared' end
  local ok=hybridNative.setDamage(manualHybridCar,id,true)
  if not ok then return false,'Damaged bumper variant unavailable' end
  if closureProcedural.forceBumperBounce(closureRenderer,manualHybridCar,id,1100) then
    return true
  end
  return false,'Bumper spring unavailable'
end

function M.clearDamage()
  if not manualHybridCar then return false end
  closureProcedural.clearBumperBounce(closureRenderer)
  closureProcedural.reset(closureRenderer,manualHybridCar)
  for id in pairs(manualHybridCar.vehicleDef.hybrid.damageParts or {}) do
    hybridNative.setDamage(manualHybridCar,id,false)
  end
  glassImpact.reset(manualHybridCar)
  return true
end

function M.closeAllClosuresForRepair()
  for id in pairs(closureBreak.counts) do
    closureBreak.counts[id]=nil;closureBreak.times[id]=nil
  end
  fragments.reset(closureFragmentOwner)
  if manualHybridCar then hybridNative.resetFragmentPlates(manualHybridCar) end
  for id in pairs(closureFragmentIds) do
    closureFragmentIds[id]=nil
    closureProcedural.reclaim(closureRenderer,manualHybridCar,id)
    if manualHybridCar then hybridNative.setPanelExternal(manualHybridCar,id,false) end
  end
  closureDynamics.clear(closureSwing)
  for id in pairs(closureHeld) do closureHeld[id]=nil end
  if upgrades then upgrades:reattachAll() end
  closureProcedural.reset(closureRenderer,manualHybridCar)
  closureProcedural.clearBumperBounce(closureRenderer)
  if manualHybridCar then
    for id in pairs(manualHybridCar.vehicleDef.hybrid.closureHinges or {}) do
      hybridNative.setClosureContinuousAngle(manualHybridCar,id,0)
    end
  end
end

  -- Closure and impact state belongs to this car. Called before parent visual teardown.
  function M.clearVisual(model,dae,preserveDetached)
    if preserveDetached then
      closureProcedural.stashDetached(closureRenderer,model,dae,scene.objects,sceneFolders,scene.safeDelete)
    else
      closureProcedural.discardDetachedPool(closureRenderer,scene.safeDelete)
    end
    fragments.reset(closureFragmentOwner,true)
    for id in pairs(closureFragmentIds) do closureFragmentIds[id]=nil end
    for id in pairs(closureBreak.counts) do closureBreak.counts[id]=nil;closureBreak.times[id]=nil end
    for id in pairs(closureHeld) do closureHeld[id]=nil end
    closureDynamics.clear(closureSwing,true)
    M.smoke.active=false;M.smoke.geometry=nil
    closureProcedural.clear(closureRenderer,manualHybridCar)
    damageSensors.clear(sensorDebug)
    damageImpact.reset(impactState)
  end

  function M.configureSensors(hybrid)
    damageSensors.configure(sensorDebug,hybrid)
    damageImpact.reset(impactState)
    glassImpact.reset(manualHybridCar)
  end

  function M.prepareSpawn(model,dae)
    closureProcedural.adoptDetached(closureRenderer,model,dae,manualHybridCar,
      scene.folder,scene.objects,sceneFolders,scene.safeDelete)
    local ready,result=pcall(closureProcedural.prepareAll,closureRenderer,manualHybridCar,
      {data=manualHybridCar._compiledPM,
        sections=visualBuilder.sections,create=scene.newMesh},true)
    if not ready or not result then
      log('W','EnvTrafficSACar','Closure PM spawn preparation unavailable: '..tostring(ready and closureRenderer.error or result))
    end
    closureDynamics.prepare(closureSwing,manualHybridCar,closureRenderer.parts)
    fragments.prepareCar(closureFragmentOwner,manualHybridCar,closureRenderer,sensorDebug,true,closureSwing,function(id)
      if not closureDynamics.releaseGrab(closureSwing,manualHybridCar,state,id,hybridNative.setClosureContinuousAngle) then return false end
      closureHeld[id]=nil
      return true
    end,M.detachClosure)
    M.prepareCarSmokeGeometry()
  end

  function M.resetPhysicsDamage()
    M.smoke.active=false
    glassImpact.reset(manualHybridCar)
    damageImpact.reset(impactState)
    M.closeAllClosuresForRepair()
  end

  function M.processWorldImpacts(worldDamage,now)
    if worldDamage and worldDamage[1] and manualHybridCar and state then
      closureContacts.impacts(closureSwing,manualHybridCar,state,sensorDebug,activeVisualOffset,worldDamage)
      glassImpact.onBodyContacts(manualHybridCar,state,worldDamage,now,true)
    end
    if worldDamage and worldDamage[1] and M.hasSensors() then
      damageImpact.process(impactState,sensorDebug,manualHybridCar,state,activeVisualOffset,
        worldDamage,now,applyImpactDamage,applyImpactPop,closureBreak.report)
    end
  end

  function M.processWheelLanding(shock,speed,now)
    if shock then damageImpact.popWheelLanding(impactState,manualHybridCar,shock,speed,now,applyImpactPop) end
  end

  function M.processPairImpacts(impacts,now)
    if impacts and impacts[1] and manualHybridCar then
      glassImpact.onBodyContacts(manualHybridCar,state,impacts,now,true)
    end
    if impacts and impacts[1] and M.hasSensors() then
      closureContacts.impacts(closureSwing,manualHybridCar,state,sensorDebug,activeVisualOffset,impacts)
      damageImpact.process(impactState,sensorDebug,manualHybridCar,state,activeVisualOffset,
        impacts,now,applyImpactDamage,applyImpactPop,closureBreak.report)
    end
  end

  -- The chassis may sleep before independently swinging doors and damaged
  -- bumper springs settle. Continue only their existing 30 Hz dynamics until
  -- those attachments finish; do not wake or integrate the chassis.
  function M.needsSleepAdvance()
    if not manualHybridCar then return false end
    if platePendulum.needsAdvance(manualHybridCar) then return true end
    -- A bumper spring has no independent sleep flag. Stop ticking it during
    -- chassis sleep once its angle and residual velocities are sub-visible;
    -- normal chassis wake resumes the existing bounce simulation as before.
    for _,part in pairs(closureRenderer.bouncing) do
      local velocity=part.velocity
      if math.abs(part.angle)>0.0001 or math.abs(part.tilt)>0.0001
          or math.abs(velocity.y)>0.0001 or math.abs(velocity.z)>0.0001 then
        return true
      end
    end
    for _,part in pairs(closureSwing.parts) do
      if not part.sleeping then return true end
    end
    return false
  end

  function M.advance(dt)
    if manualHybridCar then
      platePendulum.step(manualHybridCar,state,dt)
      closureProcedural.advanceBumperBounce(closureRenderer,state,dt)
    end
    if manualHybridCar and closureSwing.count>0 then
      closureContacts.ground(closureSwing,manualHybridCar,state,sensorDebug,activeVisualOffset,dt)
      closureContacts.vehicles(closureSwing,manualHybridCar,state,sensorDebug,activeVisualOffset,dt,instanceId)
      updateClosureFailures(dt)
      closureDynamics.update(closureSwing,manualHybridCar,state,dt,
        hybridNative.setClosureContinuousAngle,onClosureClose)
    end
  end

  function M.drawSensors(pose)
    damageSensors.draw(sensorDebug,manualHybridCar,pose,activeVisualOffset)
  end
  function M.setDamageSensorBounds(value) return damageSensors.setShowBounds(sensorDebug,value) end
  function M.setDamageSensorDebug(value) return damageSensors.setEnabled(sensorDebug,value) end
  function M.detachedMeshes()
    return closureProcedural.detachedMeshes(closureRenderer)
  end
  function M.snapshot()
    local parts=hybridNative.closureStatus(manualHybridCar)
    for _,row in ipairs(parts) do
      local moving=closureSwing.parts[row.id]
      local held=closureHeld[row.id]
      row.detached=closureFragmentIds[row.id]~=nil
      row.swinging=moving~=nil
      row.sleeping=moving and moving.sleeping or false
      if moving then row.angle=moving.angle*180/math.pi
      elseif held then row.angle=held.angle*180/math.pi end
    end
    local breakables={}
    local h=manualHybridCar and manualHybridCar.vehicleDef.hybrid or {}
    local hinges=h.closureHinges or h.doorHinges or {}
    for id in pairs(h.damageParts or {}) do
      if not hinges[id] and closureProcedural.isRemovableFixedPanel(id) and sensorDebug.parts[id] then
        breakables[#breakables+1]={id=id,detached=closureFragmentIds[id]~=nil}
      end
    end
    table.sort(breakables,function(a,b) return a.id<b.id end)
    local damage
    if manualHybridCar then
      local items={}
      local damagedCount=0
      for id in pairs(activeVehicle.hybrid.damageParts or {}) do
        local damaged=manualHybridCar._hybridDamage[id]==true
        if damaged then damagedCount=damagedCount+1 end
        items[#items+1]={id=id,label=id,damaged=damaged}
      end
      table.sort(items,function(a,b) return a.id<b.id end)
      damage={available=true,mode='native',damagedCount=damagedCount,parts=items,
        meshObjects=0,visibilityChanges=0,transformWrites=0}
    else
      damage={available=false,reason='No damage geometry installed'}
    end
    return {closureHinges=parts,closureBreakables=breakables,
      closureSwingingCount=closureDynamics.count(closureSwing),
      closureSleepingCount=closureDynamics.sleepCount(closureSwing),
      closureRendering=closureProcedural.snapshot(closureRenderer),
      damageSensors=damageSensors.snapshot(sensorDebug),
      damageImpacts=damageImpact.snapshot(impactState),damage=damage}
  end
  return M
end
return M
