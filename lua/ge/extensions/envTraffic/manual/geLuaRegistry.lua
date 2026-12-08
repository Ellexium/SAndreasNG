-- GELua instance authority: ID, lifecycle, selection and collision reply routing.
-- Vehicle-type adapters own their own physics and resource implementation.
local M={}
local grabber=require('envTraffic/ui/vehicleGrabber')
local pose=require('envTraffic/manual/geluaPose')
local health=require('envTraffic/physics/vehicleHealth')
local fuel=require('envTraffic/physics/vehicleFuel')
local healthSettings=require('envTraffic/config/healthSettings')
local entities={}
local order={}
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
      if not e.aircraftImpactAge then
        e.aircraftImpactSpeed=math.max(speed,e.aircraftTickStartSpeed or 0)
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
  e.aircraftTickStartSpeed=nil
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
function M.deselect(nativeOwnsCamera)
  local current=entry(selected)
  if current then
    current.instance.releaseControls()
    if nativeOwnsCamera then current.instance.onPlayerVehicleSwitched(true)
    else current.instance.setCameraEnabled(false) end
  end
  selected=nil
  return true
end
function M.select(id,deferCamera)
  local target=entry(id)
  if not target then return false,'unknown GELua vehicle ID '..tostring(id) end
  if not target.playerSelectable then return false,'Pursuit Manager helicopter is not player-selectable' end
  if lifecycle and lifecycle.beforeSelect then
    local ok,reason=lifecycle.beforeSelect(target)
    if not ok then return false,reason end
  end
  if selected and entities[selected] and selected~=target.id then
    entities[selected].instance.releaseControls()
    if deferCamera then entities[selected].instance.onPlayerVehicleSwitched(true)
    else entities[selected].instance.setCameraEnabled(false) end
  end
  selected=target.id
  if deferCamera then return true end
  return target.instance.setCameraEnabled(true)
end
function M.spawn(kind,selection,placement,audioCarriers,playerSelectable)
  local adapter=kinds[kind]
  if not adapter then return false,'GELua '..tostring(kind)..' has no registered vehicle implementation' end
  local id=nextId
  local rig=adapter.create(id)
  assert(type(rig)=='table' and type(rig.getManagerStatus)=='function' and
    type(rig.getCollisionBridgeState)=='function' and type(rig.setCameraEnabled)=='function' and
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
    home=pose.copy(home),recovery=nil,disabled=false,playerSelectable=playerSelectable~=false,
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
    local prepared,why=lifecycle.afterSpawn(entities[id])
    if not prepared then
      entities[id]=nil;order[#order]=nil;rig.destroy()
      if lifecycle.onEmpty and #order==0 then lifecycle.onEmpty() end
      return false,why
    end
  end
  if placement then return true,id end
  local cameraOk,cameraWhy=M.select(id)
  return true,id,cameraOk and nil or cameraWhy
end
function M.spawnCar(path) return M.spawn('car',path) end
function M.spawnHelicopter(model) return M.spawn('helicopter',model) end
function M.spawnPlane(model) return M.spawn('plane',model) end
function M.spawnHovercraft(model) return M.spawn('hovercraft',model) end
function M.spawnBoat(model) return M.spawn('boat',model) end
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
  e.recovery=nil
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
-- A recovery is independent of both the native Home and the immutable spawn pose.
function M.saveRecovery(id)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  e.recovery=pose.copy(e.instance.getResetPose())
  return true
end
function M.hasRecovery(id)
  local e=entry(id)
  return e and e.recovery~=nil or false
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
function M.resetToRecovery(id)
  local e=entry(id)
  if not e then return false,'unknown GELua vehicle ID '..tostring(id) end
  return M.reset(id,e.recovery or e.home)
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
  if selected==e.id then
    e.instance.setCameraEnabled(false)
    selected=nil
  end
  if lifecycle and lifecycle.beforeRemove then lifecycle.beforeRemove(e) end
  grabber.cancel(e)
  e.instance.destroy()
  entities[e.id]=nil
  for i=#order,1,-1 do
    if order[i]==e.id then table.remove(order,i);break end
  end
  if lifecycle and lifecycle.onEmpty and #order==0 then lifecycle.onEmpty() end
  return true
end
function M.clear() for i=#order,1,-1 do M.remove(order[i]) end end
function M.cancelGrab() grabber.cancel() end
function M.grabOwnsMouse() return grabber.ownsMouse() end
function M.update(dt,grabs,frozenId)
  collisionClock=collisionClock+math.max(0,dt or 0)
  local checkWater=collisionClock>=nextWaterCheck
  if checkWater then nextWaterCheck=collisionClock+0.2 end
  for i=1,#order do
    local e=entities[order[i]]
    if e and e.id~=frozenId then
      local aircraft=e.kind=='plane' or e.kind=='helicopter'
      local before
      if aircraft and not e.explosionLocked then
        before=e.instance.getHudTelemetry()
      end
      e.aircraftTickStartSpeed=before
      if aircraft then updateAircraftPower(e) end
      e.instance.onUpdate(dt,aircraft and e.explosionLocked and not e.aircraftSecondaryExploded,
        e.aircraftSecondaryReady,grabs[e])
      e.aircraftTickStartSpeed=nil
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
      if aircraft then
        if e.disabled then
          e.aircraftSmokeDisabledAt=e.aircraftSmokeDisabledAt or collisionClock
        else
          e.aircraftSmokeDisabledAt=nil
        end
      end
      if aircraft and collisionClock>=e.nextAircraftSmokeAt then
        e.nextAircraftSmokeAt=collisionClock+1
        local cfg=healthSettings.get()
        if cfg.aircraftSmokeEnabled>=0.5 and e.health<=cfg.maximum*cfg.aircraftSmokeBelowHp/100
            and not e.waterLocked and not e.explosionLocked
            and (not e.aircraftSmokeDisabledAt or collisionClock-e.aircraftSmokeDisabledAt<5) then
          if lifecycle and lifecycle.onAircraftSmoke then
            e.aircraftSmoking=lifecycle.onAircraftSmoke(e)==true
          end
        elseif e.aircraftSmoking then
          if lifecycle and lifecycle.onAircraftSmokeStop then lifecycle.onAircraftSmokeStop(e) end
          e.aircraftSmoking=false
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
      local waterDisabled=e.instance.isWaterDisabled()
      if fuel.update(e,dt,e.instance.getFuelLoad(),not (e.disabled or waterDisabled)) then
        e.fuelWasDisabled=e.disabled
        e.disabled=true
        e.instance.setDisabled(true)
      end
      if checkWater and not e.waterLocked and waterDisabled then
        e.waterLocked=true
        M.setDisabled(e.id,true)
      end
    end
  end
end
function M.render(realDt,simDt,showCollision,showPoseComparison,showDummies,frozenId)
  for i=1,#order do
    local e=entities[order[i]]
    if e then e.instance.onPreRender(realDt,e.id==frozenId and 0 or simDt,showCollision,showPoseComparison,showDummies) end
  end
end
function M.collisionBodies()
  local count=0
  for i=1,#order do
    local e=entities[order[i]]
    if e then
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
  return e.instance.applyTrafficCollisionResponse(generation,serial,...)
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
