-- GELua actor inventory, UI selection, lifecycle and collision reply routing.
-- Vehicle-type adapters own their own physics and resource implementation.
local M={}
local grabber=require('envTraffic/ui/vehicleGrabber')
local pose=require('envTraffic/manual/geluaPose')
local health=require('envTraffic/physics/vehicleHealth')
local fuel=require('envTraffic/physics/vehicleFuel')
local healthSettings=require('envTraffic/config/healthSettings')
local entities={}
local order={}
local dormant={}
local kinds={}
local nextId=1
local selected=nil
local collisionScratch={}
local collisionKinds={car='collisionCar',helicopter='collisionHelicopter',
  plane='collisionPlane',boat='collisionBoat',hovercraft='collisionHovercraft'}
local lifecycle=nil
local collisionClock=0
local nextWaterCheck=0
function M.setLifecycleHooks(hooks)
  assert(hooks==nil or type(hooks)=='table','GELua hooks must be a table or nil')
  lifecycle=hooks
end

local function entry(id) return entities[tonumber(id)] end
local function assertKind(kind)
  if type(kind)~='string' or not kind:match('^[a-z][a-z0-9_]*$') then
    error('Invalid GELua vehicle kind '..tostring(kind))
  end
end
function M.registerType(kind,adapter)
  assertKind(kind)
  assert(type(adapter)=='table' and type(adapter.create)=='function' and
    type(adapter.configure)=='function','GELua type adapter needs create and configure: '..kind)
  if kinds[kind] then error('GELua vehicle kind already registered: '..kind) end
  kinds[kind]=adapter
end
function M.getTypes()
  local out={car=false,helicopter=false,plane=false,hovercraft=false,boat=false}
  for kind in pairs(kinds) do out[kind]=true end
  return out
end
function M.get(id) return entry(id) end
function M.isDormant(id) return dormant[id]~=nil end
function M.selected() return entities[selected] end
function M.selectedId() return selected end
function M.setDisabled(id,value)
  local e=entry(id)
  if not e then return false,'Unknown GELua vehicle' end
  if not value and (e.healthDisabled or e.waterLocked or e.explosionLocked or e.fuelEmpty) then
    return false,'Vehicle must be reset after health damage, flooding, or self-explosion'
  end
  e.disabled=value==true
  e.instance.setDisabled(e.disabled)
  return true
end
local function qualifiesAircraftCrash(e,cfg,incoming,after)
  local sensitivity=e.kind=='helicopter' and 1.5 or 1
  return cfg.aircraftCrashEnabled>=0.5 and incoming*sensitivity>=cfg.aircraftCrashMinSpeed
    and (incoming-after)*sensitivity>=cfg.aircraftCrashMinSpeedLoss
end
function M.armSecondaryCrash(id)
  entities[id].aircraftSecondaryReady=true
end
function M.collisionDamage(id,speed,mass,observedBefore,observedAfter)
  local e=entry(id)
  if not e then return 0 end
  local kind=collisionKinds[e.kind]
  -- Collision qualification is independent from HP damage and its cooldown.
  if (e.kind=='plane' or e.kind=='helicopter') and not e.aircraftSecondaryExploded then
    if not e.explosionLocked then
      if observedBefore and not e.aircraftImpactAge then
        e.aircraftImpactSpeed=observedBefore
        e.aircraftImpactAfter=observedAfter
        e.aircraftImpactAge=0
      end
    elseif e.aircraftSecondaryReady and observedBefore and observedBefore>observedAfter then
      -- Local closing-speed reports can repeat after the first crash. Only
      -- a measured new approach and deceleration can qualify the wreck.
      local cfg=healthSettings.get()
      if not e.aircraftImpactAge or qualifiesAircraftCrash(e,cfg,observedBefore,observedAfter)
          or (not qualifiesAircraftCrash(e,cfg,e.aircraftImpactSpeed,e.aircraftImpactAfter)
              and observedBefore>e.aircraftImpactSpeed) then
        e.aircraftImpactSpeed=observedBefore
        e.aircraftImpactAfter=observedAfter
        e.aircraftImpactAge=0
      end
    end
  end
  local damage=health.collision(e,speed,mass,kind,collisionClock,function() M.setDisabled(id,true) end)
  return damage
end
local function updateAircraftPower(e)
  if e.kind~='plane' and e.kind~='helicopter' then return end
  local cfg=healthSettings.get()
  local damaged=cfg.aircraftSmokeEnabled>=0.5 and e.health<=cfg.maximum*cfg.aircraftSmokeBelowHp/100
  local rpmLoss,thrustLoss
  if e.kind=='plane' then
    rpmLoss,thrustLoss=cfg.aircraftPlaneRpmLoss,cfg.aircraftPlaneThrustLoss
  else
    rpmLoss,thrustLoss=cfg.aircraftHeliRpmLoss,cfg.aircraftHeliThrustLoss
  end
  e.instance.setDamagePower(damaged and (1-rpmLoss/100) or 1,
    damaged and (1-thrustLoss/100) or 1)
end
function M.setHealth(id,value)
  local e=entry(id)
  if not e then return false,'Unknown GELua vehicle' end
  health.set(e,value,function() M.setDisabled(id,true) end,function() M.setDisabled(id,false) end)
  updateAircraftPower(e)
  return true
end
local function resetAircraftCrash(e)
  e.aircraftImpactSpeed=nil
  e.aircraftImpactAge=nil
  e.aircraftImpactAfter=nil
  e.aircraftSecondaryExploded=nil
  e.aircraftSecondaryReady=nil
end
-- In-place repair preserves pose and velocity, but retires pre-repair impacts.
function M.restoreHealth(e)
  health.init(e)
  if e.kind=='plane' or e.kind=='helicopter' then
    resetAircraftCrash(e)
    e.instance.clearCrashImpactEvidence(true)
    updateAircraftPower(e)
  end
  M.setDisabled(e.id,false)
end
function M.lockExplosion(e,secondary)
  if secondary then
    e.aircraftSecondaryExploded=true
    e.aircraftSecondaryReady=nil
  elseif not e.explosionLocked and (e.kind=='plane' or e.kind=='helicopter') then
    e.instance.clearCrashImpactEvidence()
  end
  e.explosionLocked=true
  e.aircraftImpactAge=nil
  e.aircraftImpactSpeed=nil
  e.aircraftImpactAfter=nil
end
function M.count() return #order end
-- World-distance selection for native parking and the walking-mode entry boundary.
function M.nearestTo(point,maxDistanceSq)
  local nearest,distSq,nearestPos=nil,maxDistanceSq or math.huge,nil
  for i=1,#order do
    local e=entities[order[i]]
    local current=e.playerSelectable and e.instance.getResetPose()
    if current then
      local p=current.pos
      local dx,dy,dz=p.x-point.x,p.y-point.y,p.z-point.z
      local d=dx*dx+dy*dy+dz*dz
      if d<distSq then nearest=e;distSq=d;nearestPos=p end
    end
  end
  return nearest,distSq,nearestPos
end
function M.each(fn,arg)
  for _,id in ipairs(order) do
    local e=entities[id]
    if e then fn(e,arg) end
  end
end
function M.eachSpinBlurWheel(emit)
  for i=1,#order do
    local e=entities[order[i]]
    if e.kind=='car' then e.instance.eachSpinBlurWheel(e.id,emit) end
  end
end
function M.eachAll(fn,arg)
  M.each(fn,arg)
  for _,e in pairs(dormant) do fn(e,arg) end
end
function M.list()
  local rows={}
  M.each(function(e)
    local status=e.instance.getManagerStatus()
    rows[#rows+1]={id=e.id,kind=e.kind,model=status.model,
      active=status.active,selected=e.id==selected,playerSelectable=e.playerSelectable,
      manualDisabled=e.disabled==true,waterDisabled=status.waterDisabled==true,
      disabled=e.disabled==true or status.waterDisabled==true,health=e.health,
      locked=e.healthDisabled or e.waterLocked or e.explosionLocked or e.fuelEmpty,
      fuelRemaining=e.fuelRemaining,fuelCapacity=e.fuelCapacity,
      cameraEnabled=status.cameraEnabled,
      visualMode=status.visualMode,visualObjects=status.visualObjects,
      visualError=status.visualError}
  end)
  return rows
end
-- Selection is an inventory/UI fact. Player entry and camera transitions are
-- explicitly orchestrated by envTraffic, not by actor creation or selection.
local function setSelection(id)
  if selected~=id then
    log('I','EnvTraffic.OwnershipTrace','SELECTION_CHANGED old='..tostring(selected)..' new='..tostring(id))
    selected=id
    guihooks.trigger('EnvTrafficManageRosterChanged')
  end
end
function M.deselect() setSelection(nil);return true end
function M.select(id)
  local target=entry(id)
  if not target then return false,'unknown GELua vehicle ID '..tostring(id) end
  if not target.playerSelectable then return false,'Pursuit Manager helicopter is not player-selectable' end
  setSelection(target.id)
  return true
end
function M.stashForMission(retainId,onlyId)
  local count=0
  for i=#order,1,-1 do
    local id=order[i]
    if id~=retainId and (not onlyId or id==onlyId) then
      local e=entities[id]
      grabber.cancel(e)
      if selected==id then setSelection(nil) end
      if lifecycle and lifecycle.onDormant then lifecycle.onDormant(e) end
      e.instance.setMissionDormant(true)
      dormant[id]=e
      entities[id]=nil
      table.remove(order,i)
      count=count+1
    end
  end
  return count
end
function M.restoreMissionActor(id)
  local e=dormant[id]
  if not e then return false end
  dormant[id]=nil
  entities[id]=e
  order[#order+1]=id
  table.sort(order)
  e.instance.setMissionDormant(false)
  if lifecycle and lifecycle.onWake then lifecycle.onWake(e) end
  return true
end
function M.restoreMissionActors()
  local ids={}
  for id in pairs(dormant) do ids[#ids+1]=id end
  table.sort(ids)
  for _,id in ipairs(ids) do M.restoreMissionActor(id) end
  return #ids
end
function M.spawn(kind,selection,placement,audioCarriers,playerSelectable,skipPrimaryCarrier)
  local adapter=kinds[kind]
  if not adapter then return false,'GELua '..tostring(kind)..' has no registered vehicle implementation' end
  local id=nextId
  local rig=adapter.create(id)
  assert(type(rig)=='table' and type(rig.getManagerStatus)=='function' and
    type(rig.getModel)=='function' and type(rig.getCollisionBridgeState)=='function' and type(rig.setCameraEnabled)=='function' and
    type(rig.releaseControls)=='function' and
    type(rig.getResetPose)=='function' and type(rig.resetPhysics)=='function' and
    type(rig.getHudTelemetry)=='function' and type(rig.isWaterDisabled)=='function' and
    ((kind~='car' and kind~='boat') or type(rig.isIgnitionEnabled)=='function'),
    'GELua '..kind..' instance is missing required lifecycle methods')
  local ok,reason=adapter.configure(rig,selection,placement)
  if not ok then rig.destroy();return false,reason end
  nextId=id+1
  local home=rig.getResetPose()
  assert(home,'GELua vehicle must publish a spawn pose')
  entities[id]={id=id,kind=kind,instance=rig,spawn=pose.copy(home),
    home=pose.copy(home),disabled=false,playerSelectable=playerSelectable~=false,
    audioCarrierDisabled=kind=='car' and audioCarriers==false or nil}
  local e=entities[id]
  if kind=='car' then
    local def=rig.getActiveVehicleDefinition()
    e.isTank=def and (def.tankRoadwheels or (def.ide and
      (def.ide.animations=='tank' or def.ide.vehicle_type=='tank'))) and true or false
  end
  health.init(e)
  fuel.init(e)
  e.nextAircraftSmokeAt=0
  e.nextCarSmokeAt=0
  e.carSmoking=false
  e.aircraftSmoking=false
  e.aircraftSmokeDisabledAt=nil
  updateAircraftPower(e)
  order[#order+1]=id
  if lifecycle and lifecycle.afterSpawn then
    local prepared,why=lifecycle.afterSpawn(entities[id],skipPrimaryCarrier)
    if not prepared then
      entities[id]=nil;order[#order]=nil;rig.destroy()
      if lifecycle.onEmpty and #order==0 and next(dormant)==nil then lifecycle.onEmpty() end
      return false,why
    end
  end
  if e.playerSelectable then guihooks.trigger('EnvTrafficManageRosterChanged') end
  log('I','EnvTraffic.OwnershipTrace','ACTOR_CREATED id='..id..' class='..kind..' selectable='..tostring(e.playerSelectable))
  return true,id
end
-- Final selector placement is the initial spawn anchor, before any recovery or Home save.
function M.placeAt(id,targetPose)
  local e=entry(id)
  if not e then return false,'Unknown GELua vehicle' end
  local placedPose=e.instance.resolveReplacementPose(targetPose)
  local ok,reason=e.instance.resetPhysics(placedPose)
  if not ok then return false,reason end
  local initial=pose.copy(e.instance.getResetPose())
  e.spawn=initial
  e.home=pose.copy(initial)
  e.nativeResetAnchor=nil
  return true
end
function M.saveHome(id)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  local current=e.instance.getResetPose()
  if not current then return false,'GELua vehicle has no active transform' end
  e.home=pose.copy(current)
  return true
end
function M.reset(id,destination)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  grabber.cancel(e)
  e.disabled=false
  health.init(e)
  fuel.init(e)
  resetAircraftCrash(e)
  e.aircraftSmoking=false
  e.aircraftSmokeDisabledAt=nil
  e.nextAircraftSmokeAt=0
  e.nextCarSmokeAt=0
  updateAircraftPower(e)
  if lifecycle and lifecycle.onReset then lifecycle.onReset(e) end
  e.instance.setDisabled(false)
  return e.instance.resetPhysics(pose.copy(destination or e.home))
end
function M.recoverInPlace(id)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  local current=e.instance.getResetPose()
  if not current then return false,'GELua vehicle has no active transform' end
  if current.up.z<0.5 then
    local fx,fy=current.forward.x,current.forward.y
    local length=math.sqrt(fx*fx+fy*fy)
    if length<1e-4 then fx,fy,length=0,1,1 end
    current=e.instance.resolveReplacementPose({pos=current.pos,
      forward={x=fx/length,y=fy/length,z=0},up={x=0,y=0,z=1}})
  end
  -- All five rig types rebuild their state from zero linear/angular velocity.
  return M.reset(id,current)
end
function M.dropAtCamera(id,position,forward)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  grabber.cancel(e)
  return e.instance.dropAtCamera(position,forward)
end
function M.teleport(id,targetPose,repair)
  local e=entry(id)
  if not e then return false,'Unknown GELua vehicle' end
  local destination=e.instance.resolveReplacementPose(targetPose)
  if repair or not e.instance.teleport then return M.reset(id,destination) end
  grabber.cancel(e)
  return e.instance.teleport(destination)
end
function M.refuel(id)
  local e=entry(id)
  if not e then return false,'Unknown GELua vehicle' end
  if fuel.refuel(e) and not e.fuelWasDisabled and not (e.healthDisabled or e.waterLocked or e.explosionLocked) then
    e.disabled=false
    e.instance.setDisabled(false)
  end
  e.fuelWasDisabled=false
  return true
end
function M.remove(id)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  local wasSelected=selected==e.id
  if wasSelected then setSelection(nil) end
  if lifecycle and lifecycle.beforeRemove then lifecycle.beforeRemove(e,wasSelected) end
  grabber.cancel(e)
  e.instance.destroy()
  entities[e.id]=nil
  log('I','EnvTraffic.OwnershipTrace','ACTOR_REMOVED id='..e.id..' class='..e.kind)
  for i=#order,1,-1 do
    if order[i]==e.id then table.remove(order,i);break end
  end
  if lifecycle and lifecycle.onEmpty and #order==0 and next(dormant)==nil then lifecycle.onEmpty() end
  if e.playerSelectable then guihooks.trigger('EnvTrafficManageRosterChanged') end
  return true
end
function M.clear()
  -- Teardown owns both inventories. Do not wake actors just to destroy them.
  for id,e in pairs(dormant) do
    entities[id]=e;order[#order+1]=id;dormant[id]=nil
  end
  for i=#order,1,-1 do M.remove(order[i]) end
end
function M.cancelGrab() grabber.cancel() end
function M.grabOwnsMouse() return grabber.ownsMouse() end
function M.update(dt,grabs,frozenId,additionalFrozenIds)
  collisionClock=collisionClock+math.max(0,dt or 0)
  local checkWater=collisionClock>=nextWaterCheck
  if checkWater then nextWaterCheck=collisionClock+0.2 end
  for i=1,#order do
    local e=entities[order[i]]
    if e and e.id~=frozenId and not (additionalFrozenIds and additionalFrozenIds[e.id]) then
      local aircraft=e.kind=='plane' or e.kind=='helicopter'
      if aircraft then updateAircraftPower(e) end
      e.instance.onUpdate(dt,aircraft and e.explosionLocked and not e.aircraftSecondaryExploded,
        e.aircraftSecondaryReady,grabs[e])
      if aircraft and e.aircraftImpactAge and not e.aircraftSecondaryExploded then
        local cfg=healthSettings.get()
        local incoming=e.aircraftImpactSpeed
        local after=e.instance.getHudTelemetry()
        if e.aircraftImpactAfter then after=math.min(after,e.aircraftImpactAfter) end
        if qualifiesAircraftCrash(e,cfg,incoming,after) then
          e.aircraftImpactAge=nil
          e.aircraftImpactSpeed=nil
          e.aircraftImpactAfter=nil
          if lifecycle and lifecycle.onAircraftCrash then lifecycle.onAircraftCrash(e,e.explosionLocked) end
        else
          e.aircraftImpactAge=e.aircraftImpactAge+dt
          if e.aircraftImpactAge>=0.25 then
            e.aircraftImpactAge=nil
            e.aircraftImpactSpeed=nil
            e.aircraftImpactAfter=nil
          end
        end
      end
      local waterDisabled=e.instance.isWaterDisabled()
      if aircraft then
        local rotorLost=e.kind=='helicopter' and e.instance.getGrabPhysicsState().mainRotorDetached
        if e.disabled or waterDisabled or rotorLost then
          e.aircraftSmokeDisabledAt=e.aircraftSmokeDisabledAt or collisionClock
        else
          e.aircraftSmokeDisabledAt=nil
        end
        if collisionClock>=e.nextAircraftSmokeAt then
          e.nextAircraftSmokeAt=collisionClock+1
          local cfg=healthSettings.get()
          if cfg.aircraftSmokeEnabled>=0.5 and (rotorLost or e.health<=cfg.maximum*cfg.aircraftSmokeBelowHp/100)
              and not waterDisabled and not e.waterLocked and not e.explosionLocked
              and (not e.aircraftSmokeDisabledAt or collisionClock-e.aircraftSmokeDisabledAt<5) then
            if lifecycle and lifecycle.onAircraftSmoke then
              e.aircraftSmoking=lifecycle.onAircraftSmoke(e)==true
            end
          elseif e.aircraftSmoking then
            if lifecycle and lifecycle.onAircraftSmokeStop then lifecycle.onAircraftSmokeStop(e) end
            e.aircraftSmoking=false
          end
        end
      end
      if e.kind=='car' and collisionClock>=e.nextCarSmokeAt then
        e.nextCarSmokeAt=collisionClock+0.5
        local cfg=healthSettings.get()
        local smoking=cfg.carSmokeEnabled>=0.5 and e.health<=cfg.maximum*cfg.carSmokeBelowHp/100
          and not e.waterLocked and not e.explosionLocked
        if smoking~=e.carSmoking then
          e.carSmoking=smoking
          e.instance.setCarSmokeActive(smoking)
          if not smoking and lifecycle and lifecycle.onCarSmokeStop then
            lifecycle.onCarSmokeStop(e)
          end
        end
        if smoking and lifecycle and lifecycle.onCarSmoke then lifecycle.onCarSmoke(e) end
      end
      if fuel.update(e,dt,e.instance.getFuelLoad(),not (e.disabled or waterDisabled)) then
        e.fuelWasDisabled=e.disabled
        e.disabled=true
        e.instance.setDisabled(true)
      end
      -- Amphibious aircraft already own reversible flooding in aircraftWater.
      -- Only ordinary vehicles acquire the permanent registry lock.
      if checkWater and not e.waterLocked and waterDisabled
          and not (aircraft and e.instance.getGrabPhysicsState().waterAmphibious) then
        e.waterLocked=true
        M.setDisabled(e.id,true)
      end
    end
  end
end
function M.render(realDt,simDt,showCollision,showPoseComparison,showDummies,frozenId,additionalFrozenIds)
  for i=1,#order do
    local e=entities[order[i]]
    if e then
      local actorFrozen=e.id==frozenId or (additionalFrozenIds and additionalFrozenIds[e.id])
      e.instance.onPreRender(realDt,actorFrozen and 0 or simDt,showCollision,showPoseComparison,showDummies,actorFrozen)
    end
  end
end
function M.collisionBodies(excludedId)
  local count=0
  for i=1,#order do
    local e=entities[order[i]]
    if e and e.id~=excludedId then
      local b=e.instance.getCollisionBridgeState()
      if b then
        b.entityId=e.id
        count=count+1;collisionScratch[count]=b
      end
    end
  end
  for i=count+1,#collisionScratch do collisionScratch[i]=nil end
  return collisionScratch
end
function M.response(id,generation,serial,...)
  local e=entry(id)
  if not e then return false end
  local accepted=e.instance.applyTrafficCollisionResponse(generation,serial,...)
  if accepted and (e.kind=='plane' or e.kind=='helicopter') and not e.explosionLocked then
    local impacts=select(11,...)
    if impacts then
      -- One authoritative contact per explosive projectile, not one per manifold point.
      local bestByProjectile
      for _,hit in ipairs(impacts) do
        if (hit[12] or 0)~=0 then
          bestByProjectile=bestByProjectile or {}
          local best=bestByProjectile[hit[9]]
          local strength=hit[4]^2+hit[5]^2+hit[6]^2
          if not best or strength>best[4]^2+best[5]^2+best[6]^2 then
            bestByProjectile[hit[9]]=hit
          end
        end
      end
      if bestByProjectile then
        local components=require('envTraffic/diagnostics/aircraftComponents')
        for _,hit in pairs(bestByProjectile) do
          local ok,kind=components.onExplosiveProjectileImpact(e.instance,e.kind,hit[12])
          if ok and kind=='body' then
            if lifecycle and lifecycle.onAircraftCrash then lifecycle.onAircraftCrash(e,false) end
            break
          end
        end
      end
    end
  end
  return accepted
end

local carFactory=require('envTraffic/manual/manualVehicle')
local heliFactory=require('envTraffic/manual/manualHelicopter')
local planeFactory=require('envTraffic/manual/manualAirplane')
local hovercraftFactory=require('envTraffic/manual/manualHovercraft')
local boatFactory=require('envTraffic/manual/manualBoat')
M.registerType('car',{
  create=carFactory.new,
  configure=function(rig,selection,placement)
    if type(selection)=='table' then return rig.useVehicle(selection.path,selection.paintIndex,selection.customColors,selection.customFinish,selection.variant,selection.extras,placement) end
    if selection then return rig.useVehicle(selection,nil,nil,nil,nil,nil,placement) end
    return rig.spawn(placement)
  end,
})
M.registerType('helicopter',{
  create=heliFactory.new,
  configure=function(rig,selection,placement)
    local model=type(selection)=='table' and selection.model or selection
    if type(selection)=='table' then rig.setPaintSelection(selection.customColors,selection.customFinish) end
    if model then
      local ok,reason=rig.setModel(model)
      if not ok then return false,reason end
    end
    return rig.spawn(placement)
  end,
})
M.registerType('plane',{
  create=planeFactory.new,
  configure=function(rig,selection,placement)
    local model=type(selection)=='table' and selection.model or selection
    if type(selection)=='table' then rig.setPaintSelection(selection.customColors,selection.customFinish) end
    if model then
      local ok,reason=rig.setModel(model)
      if not ok then return false,reason end
    end
    return rig.spawn(placement)
  end,
})
M.registerType('hovercraft',{
  create=hovercraftFactory.new,
  configure=function(rig,selection,placement)
    local model=type(selection)=='table' and selection.model or selection
    if type(selection)=='table' then rig.setPaintSelection(selection.customColors,selection.customFinish) end
    if model then
      local ok,reason=rig.setModel(model)
      if not ok then return false,reason end
    end
    return rig.spawn(placement)
  end,
})
M.registerType('boat',{
  create=boatFactory.new,
  configure=function(rig,selection,placement)
    local model=type(selection)=='table' and selection.model or selection
    if type(selection)=='table' then rig.setPaintSelection(selection.customColors,selection.customFinish) end
    if model then local ok,reason=rig.setModel(model);if not ok then return false,reason end end
    return rig.spawn(placement)
  end,
})
return M
