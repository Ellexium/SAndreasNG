local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error("GELua instance ID must be nonnegative") end
  local instanceSuffix=instanceId==0 and "" or "_"..tostring(instanceId)
-- V409 helicopter manual flight with authored shared EnvTraffic COL contact physics.
local M={}
local sharedSpawnBasis=require("envTraffic/manual/spawnBasis")
local cameraAttachment=require("envTraffic/manual/cameraAttachment")
local source2DFX=require('envTraffic/presentation/source2DFXLights')
local searchlight=require('envTraffic/presentation/heliSearchlight')
local policeGun=require('envTraffic/presentation/polmavGun')
local searchlightSlot,policeGunSlot
local P=require('envTraffic/physics/heliPhysics')
local customSfx=require('envTraffic/audio/customVehicleSfx')
local aircraftWater=require('envTraffic/physics/aircraftWater')
local waterEffects=require('envTraffic/presentation/waterVehicleEffects')
local stableRest=require('envTraffic/physics/stableRest')
local rotorWash=require('envTraffic/presentation/heliRotorWash')
local rotorDisc=require('envTraffic/physics/rotorDisc')
local vehicleRuntimeSettings=require('envTraffic/config/vehicleRuntimeSettings')
  local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
local pilot=require('envTraffic/ai/heliPilot')
local terraEnvironment=require('envTraffic/bridge/terraEnvironment')
local keyboard=require('envTraffic/manual/aircraftInput')
local visuals=require('envTraffic/presentation/heliVisual')
local collisionFactory=require('envTraffic/manual/heliCollision')
local collision=instanceId>0 and collisionFactory.new(instanceId) or collisionFactory
local PI=math.pi
local TAG='EnvTrafficHelicopter'
local DT=1/30
local MAX_STEPS=5
local state,rendered,asset=nil,nil,nil
local chosenModel=nil
local selectionDescriptor=nil
local chosenLine=nil
local chosenBaseLine=nil
local resolvedFlightLine=nil
local errorText=nil
local visualWarning=nil
local ticks,dropped=0,0
local accumulator=0
local camera={enabled=false,prevFree=false,prevName=nil,error=nil}

local debug=false
local contacts={}
local collisionShell={halfWidth=0,frontExtent=0,rearExtent=0,chassisBottomExtent=0,chassisTopExtent=0,
  _retainSphereWorld=true}
local shellHeight=0
local shellCenterHeight=0
-- Camera-owned player focus for fleet LOD/AI. Flight state stays in SI units;
-- the traffic proxy's speed is in 1/50 m/s as every other EnvTraffic car.
local driverFocusState={moveSpeed={x=0,y=0,z=0}}
local driverFocusBody={id='player',isPlayerProxy=true,category='manualHelicopter',
  halfWidth=collisionShell.halfWidth,frontExtent=collisionShell.frontExtent,
  rearExtent=collisionShell.rearExtent,state=driverFocusState}
local renderPose=nil
local predictionPose,predictionScratch
local ai=pilot.new()
local heldKeys=keyboard.new('heli')
local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
local function surfaceHeight(x,y,z)
  return terraEnvironment.getSurfaceHeightBelow(x,y,z)
end
local geluaPose=require('envTraffic/manual/geluaPose')
local function spawnBasis(placement)
  return sharedSpawnBasis.resolve(P,instanceId,surfaceHeight,9.0,5,5,40,2.5,1.9,placement)
end
local function restoreCamera(nativeOwnsCamera)

  if not camera.enabled then return end
  cameraAttachment.restore(camera,nativeOwnsCamera)
end
function M.setCameraEnabled(value)
  if not value then restoreCamera();camera.error=nil;return true end
  if camera.enabled then return true end
  if not state then camera.error='Spawn a helicopter before attaching its camera';return false,camera.error end
  local ok,err=cameraAttachment.attach(camera,'SAndreas Orbit camera support not installed','BeamNG camera API unavailable')
  if not ok then return false,err end

  return true
end
function M.setMissionDormant(value)
  if value then
    M.releaseControls()
    M.onPlayerVehicleSwitched(true)
    source2DFX.hide("heli_"..tostring(instanceId))
    if searchlightSlot then searchlight.present(searchlightSlot,renderPose,nil,false,0) end
    rotorWash.suspend(instanceId)
    waterEffects.suspend('heli',instanceId)
    collision.suspendForMission()
  end
  require('envTraffic/presentation/sceneFolders').setMissionDormant(rendered.owner,value)
end

function M.destroy()
    pcall(function() require('envTraffic/diagnostics/aircraftComponents').resetDebris(M,true) end)
  rotorWash.release(instanceId)
  waterEffects.release('heli',instanceId)
  restoreCamera()
  source2DFX.release("heli_"..tostring(instanceId))
    if rendered then visuals.destroy(rendered) end
  rendered=nil;state=nil;asset=nil;searchlightSlot=nil;policeGunSlot=nil
  collision.reset()
  accumulator=0;ticks=0;dropped=0;contacts={}
  renderPose=nil;predictionPose=nil;predictionScratch=nil;ai=pilot.new();heldKeys=keyboard.new('heli');resolvedFlightLine=nil
  return true
end
-- GTA IDE maps a visual model ID to its handling.dat ID. They need not match.
-- Keep the legacy model-name fallback for descriptors without an IDE entry.
local handlingId=require('envTraffic/manual/handlingId')
local function expectedHandlingId(descriptor)
  return handlingId.expected(descriptor,chosenModel)
end
local function ensureChosenModel()
  if chosenModel then return chosenModel end
  local list=visuals.catalog()
  if #list==0 then return nil,'No helicopter vehicle.json descriptors found in /EnvTraffic_Helicopters/ or /EnvTraffic_Vehicles/' end
  local ok,why=M.setModel(list[1])
  if not ok then return nil,why end
  return chosenModel
end
function M.setModel(model)
  model=tostring(model or ''):lower():match('^%s*(.-)%s*$')
  if not model:match('^[%w_%-]+$') then return false,'Model must be a safe GTA model ID' end
  local definition,why=visuals.resolve(model)
  if not definition or not definition.descriptor then return false,why or 'Missing helicopter descriptor' end
  if model~=chosenModel then chosenLine=nil;chosenBaseLine=nil;resolvedFlightLine=nil end
  chosenModel=model
  selectionDescriptor=definition.descriptor
  return true
end
function M.setFlyingHandlingLine(line)
  if type(line)~='string' or #line>400 then
    return false,'Flying handling must be a line shorter than 401 characters'
  end
  local handling,err=P.parse(line)
  if not handling then errorText=err;return false,err end
  local expected=expectedHandlingId(selectionDescriptor)
  if handling.name~=expected then return false,'Flight handling ID '..handling.name..' does not match IDE handling ID '..expected end
  chosenLine=line;resolvedFlightLine=line
  if state then state.handling=handling end
  errorText=nil
  return true
end
function M.getFlyingHandlingLine()
  ensureChosenModel()
  local d=selectionDescriptor or {}
  return resolvedFlightLine or chosenLine or (d.flyingHandling or {}).rawLine
      or (d.flightHandling or {}).rawLine or (d.handling or {}).flyingRawLine or ''
end
function M.getBaseHandlingLine()
  ensureChosenModel()
  return chosenBaseLine or ((selectionDescriptor or {}).handling or {}).rawLine or ''
end
function M.setBaseHandlingLine(line)
  if type(line)~='string' or #line>650 then return false,'Base handling line is too long' end
  local b,err=P.parseBase(line)
  if not b then errorText=err;return false,err end
  local expected=expectedHandlingId(selectionDescriptor)
  if b.name~=expected then return false,'Base handling ID '..b.name..' does not match IDE handling ID '..expected end
  chosenBaseLine=line
  if state then
    state.baseHandling=b;state.mass=b.mass;state.turnMass=b.turnMass
    state.inertia=P.v(b.turnMass*.85,b.turnMass,b.turnMass*1.25)
    state.centreOfMass=P.v(b.centreOfMass.x,b.centreOfMass.y,b.centreOfMass.z)
  end
  errorText=nil
  return true
end
local selectedPaintColors,selectedPaintFinish=nil,nil
function M.getEditablePaintSlots()
  local found,slots={},{}
  for _,def in pairs(rendered and rendered.paintBindings or {}) do
    local slot=require('envTraffic/presentation/materials').paintSlot(def)
    if slot then found[slot]=true end
  end
  for i=1,4 do if found[i] then slots[#slots+1]=i end end
  return slots
end
function M.getOriginalPaintFinish()
  local result={}
  local names={}
  for name in pairs(rendered and rendered.paintOriginals or {}) do names[#names+1]=name end
  table.sort(names)
  for _,name in ipairs(names) do
    for i=1,4 do
      for key,value in pairs(rendered.paintOriginals[name][i] or {}) do
        if result[key]==nil then result[key]=value end
      end
    end
  end
  return result
end
function M.getPaintSelection()
  return {colors=rendered and rendered.paintColors or selectedPaintColors,
    finish=rendered and rendered.asset and rendered.asset.customFinish or selectedPaintFinish}
end
function M.setPaintSelection(colors,finish)
  selectedPaintColors,selectedPaintFinish=colors,finish
end

function M.rebuildProceduralVisuals()
  if not rendered then return false,'No active vehicle visuals to rebuild' end
  return require('envTraffic/presentation/pmMaterialFirst').refreshOwned(rendered.owner)
end
function M.applyPaintSelection(colors,finish)
  if not rendered then return false,'No active vehicle visuals' end
  local ok,reason=visuals.applyPaint(rendered,colors,finish)
  if not ok then return false,reason end
  selectedPaintColors,selectedPaintFinish=colors,finish
  return true
end
function M.spawn(placement)
  local selected,selectionError=ensureChosenModel()
  if not selected then errorText=selectionError;return false,errorText end
  M.destroy()
  errorText=nil;visualWarning=nil
  local ok,err=require('envTraffic/presentation/daeVisual').withBuildParts(function()
    local a,reason=visuals.resolve(chosenModel,true)
    if not a then error(reason) end
    local desc=a.descriptor or {}
    local fromDescriptor=(desc.flyingHandling or {}).rawLine or
      (desc.flightHandling or {}).rawLine or
      (desc.handling or {}).flyingRawLine
    local line=chosenLine or fromDescriptor
    if not line then error('No GTA $ flight handling for '..chosenModel..'; apply the original $ line in the Helicopter tab') end
    local h,herr=P.parse(line)
    if not h then error(herr) end
    local expected=expectedHandlingId(desc)
    if h.name~=expected then error('Flight handling ID '..h.name..' does not match IDE handling ID '..expected..' for '..chosenModel) end
    -- Validate the selected model's own line first, then apply the deployment-only donor.
    if placement and placement.pursuitFlyingHandling then
      line=placement.pursuitFlyingHandling
      h,herr=P.parse(line)
      if not h then error(herr) end
      if h.name~='HUNTER' then error('Invalid pursuit flying handling donor: '..h.name) end
    end
    resolvedFlightLine=line
    a.instanceId=instanceId
    a.customColors=selectedPaintColors
    a.customFinish=selectedPaintFinish
    asset=a;visualWarning=reason
    local obj,why=visuals.create(a)
    if not obj then error('Helicopter visual build failed: '..tostring(why)) end
    rendered=obj
      if obj.paintColors then
        local rows={}
        for i=1,4 do
          local c=obj.paintColors[i] or obj.paintColors[1]
          if c then rows[i]={c[1],c[2],c[3]} end
        end
        obj.paintColors=rows
      end
      if not M.originalPaintColors then
        M.originalPaintColors={}
        for i,c in pairs(obj.paintColors or {}) do M.originalPaintColors[i]={c[1],c[2],c[3]} end
      end
    if a.model=='polmav' then
      searchlightSlot=searchlight.create(obj.owner,obj.runtimeMaterials)
      policeGunSlot=policeGun.create(obj.owner,obj.runtimeMaterials)
    end
      source2DFX.prepare("heli_"..tostring(instanceId),a.descriptor,obj.owner)
    if obj.warn then visualWarning=(visualWarning and visualWarning..'; ' or '')..obj.warn end
    local p,f=spawnBasis(placement)
    local nativeBase=chosenBaseLine or ((a.descriptor or {}).handling or {}).rawLine
    local base,baseErr=nil,nil
    if type(nativeBase)=='string' and nativeBase~='' then
      base,baseErr=P.parseBase(nativeBase)
      if base and base.name~=expected then
        baseErr='base handling ID '..base.name..' does not match IDE handling ID '..expected..' for '..chosenModel
        base=nil
      end
    end
    if not base then
      error('Missing/invalid GTA base handling for '..chosenModel..': '..tostring(baseErr or 'vehicle.json handling.rawLine absent'))
    end
    state=P.newState(p,f,h,base)
    predictionPose,predictionScratch=P.newPrediction()
    state.mainRotorCollision=obj.mainRotorCollision
    -- Converter bounds are the only source of aircraft collision dimensions.
    local geometry=desc.geometry or {}
    local bounds=geometry.chassisBounds or geometry.bounds or {}
    local lo,hi=bounds.minimum,bounds.maximum
    if type(lo)~='table' or type(hi)~='table' then
      error('Helicopter descriptor lacks geometry bounds; no generic aircraft dimensions')
    end
    local minx,maxx=tonumber(lo[1]),tonumber(hi[1])
    local miny,maxy=tonumber(lo[2]),tonumber(hi[2])
    local minz,maxz=tonumber(lo[3]),tonumber(hi[3])
    if not minx or not maxx or not miny or not maxy or not minz or not maxz
       or maxx<=minx or maxy<=miny or maxz<=minz then
      error('Helicopter descriptor has invalid geometry bounds')
    end
    local w,l=maxx-minx,maxy-miny
    if w<0.1 or w>30 or l<0.1 or l>50 then error('Helicopter geometry dimensions out of range') end
    collisionShell.halfWidth=w*0.5
    collisionShell.frontExtent=math.max(0.1,-miny)
    collisionShell.rearExtent=math.max(0.1,maxy)
    collisionShell.chassisBottomExtent=math.max(0.1,-minz)
    collisionShell.chassisTopExtent=math.max(0.1,maxz)
    shellHeight=maxz-minz
    shellCenterHeight=(minz+maxz)*0.5
    local collisionOK,collisionReason=collision.configure(a,lo,hi,state,obj.mainRotorCollision)
    if not collisionOK then error(collisionReason) end
    if placement and placement.airborne then
      -- A replacement begins in powered hover, without a ground correction.
      state.rotorRPM=1
      state.powerFactor=1
      state.powerRampElapsed=vehicleRuntimeSettings.getPower().heliPowerRampSeconds
      state.collective=clamp(pilot.hoverCollective(state),0,1)
      state.collectiveSource='ai'
    elseif placement and placement.resolveGround then
      local pos,why=placement.resolveGround(state,collisionShell,collision.bottomOffset(),M.resolveReplacementPose)
      if not pos then error(why,0) end
      state.pos=P.v(pos.x,pos.y,pos.z)
      state.prevPos=P.v(pos.x,pos.y,pos.z)
    end
    local fxOk,fxWhy=waterEffects.prepare('heli',instanceId,state.waterShape)
    if not fxOk then log('W',TAG,'Helicopter water particles: '..tostring(fxWhy)) end
    if fxOk and state.rcAgility==0 then
      local washOK,washReason=rotorWash.prepare(instanceId,rendered,w,l)
      if not washOK then log('W',TAG,'Helicopter rotor wash: '..tostring(washReason)) end
    end
    if not (placement and (placement.resolveGround or placement.airborne)) then
      -- Spawn entirely above the ground using the authored physical COL,
      -- not a fixed clearance based on the visual shell or landing skids.
      local h=placement and placement.pos.z or surfaceHeight(state.pos.x,state.pos.y,state.pos.z+40)
      local bottom=collision.bottomOffset()
      if h and bottom then
        state.pos.z=math.max(state.pos.z,h-bottom+0.45)
        state.prevPos.z=state.pos.z
      end
      if placement then
        local pose=M.resolveReplacementPose(state)
        state.pos.z=pose.pos.z
        state.prevPos.z=pose.pos.z
      end
    end
    visuals.update(rendered,state)
    local prepared,prepareWhy=require('envTraffic/diagnostics/aircraftComponents').prepare(M,'helicopter')
    if not prepared then error('Aircraft destruction preparation: '..tostring(prepareWhy)) end
  end)
  if not ok then
    errorText=tostring(err)
    log('E',TAG,'Manual helicopter spawn: '..errorText)
    M.destroy()
    return false,errorText
  end
  log('I',TAG,'Spawned '..chosenModel..' physically simulated helicopter / '..tostring(rendered.mode))
  local cameraOk,cameraErr=true,nil
  if instanceId==0 then cameraOk,cameraErr=M.setCameraEnabled(true) end
  if not cameraOk then log('W',TAG,tostring(cameraErr)) end
  return true
end
function M.wakePhysics()
  if state then stableRest.wake(state) end
end
function M.dropAtCamera(position,forward)
  if not state or not asset then return false,'Spawn the helicopter first' end
  local p,f,why=require('envTraffic/manual/carCamera').getPlacement(state.forward,position,forward)
  if not p then return false,why end
  keyboard.clear(heldKeys,state,'heli')
  pilot.cancel(ai,state)
  local descriptor=asset.descriptor or {}
  local dims=(descriptor.geometry or {}).chassisBounds or (descriptor.geometry or {}).bounds or {}
  if not dims.minimum or not dims.maximum then return false,'Missing helicopter collision bounds' end
  state.pos=P.v(p.x,p.y,p.z);state.prevPos=P.v(p.x,p.y,p.z)
  state.forward=P.unit(P.v(f.x,f.y,0))
  state.right=P.unit(P.v(state.forward.y,-state.forward.x,0))
  state.up=P.v(0,0,1)
  state.vel=P.v(0,0,0);state.angVel=P.v(0,0,0)
  state.grounded=false;state.lastCollision='none'
  local ok,err=collision.configure(asset,dims.minimum,dims.maximum,state,rendered.mainRotorCollision)
  if not ok then return false,err end
  require('envTraffic/diagnostics/aircraftComponents').reapplyDebrisCollision(M)
  accumulator=0;renderPose=nil
  if rendered then visuals.update(rendered,state) end
  return true
end
function M.resolveReplacementPose(targetPose)
  return require('envTraffic/manual/replacementClearance').resolve(
    targetPose,collision.replacementSupports(),0.45)
end
function M.getManagedMotion()
  if not state then return nil end
  local v=state.vel
  return state.pos,state.forward,v.x,v.y,v.z
end
function M.editorChassis() return require('envTraffic/presentation/editorPrimaryMesh').primary(rendered) end
  function M.editorTeleport(target)
    geluaPose.apply(P,state,target)
    stableRest.wake(state)
    state.vel=P.v(0,0,0);state.angVel=P.v(0,0,0)
    state.grounded=false
    local dims=(asset.descriptor.geometry or {})
    dims=dims.chassisBounds or dims.bounds
    local ok,why=collision.configure(asset,dims.minimum,dims.maximum,state,rendered.mainRotorCollision)
    if not ok then return false,why end
    require('envTraffic/diagnostics/aircraftComponents').reapplyDebrisCollision(M)
    accumulator=0;renderPose=nil
    visuals.update(rendered,state)
    return true
  end
  function M.getResetPose()
  return geluaPose.capture(state)
end
function M.resetPhysics(home)
    if not state or not rendered then return false,'No active helicopter to reset' end
    local resetOK,resetWhy=require('envTraffic/diagnostics/aircraftComponents').resetDebris(M)
    if not resetOK then return false,resetWhy end
    local old=state
    keyboard.clear(heldKeys,old,'heli')
    pilot.cancel(ai,old)
    local descriptor=asset.descriptor or {}
    local dims=(descriptor.geometry or {}).chassisBounds or (descriptor.geometry or {}).bounds or {}
    if not dims.minimum or not dims.maximum then return false,'Missing helicopter collision bounds' end
    local fresh=P.newState(home.pos,home.forward,old.handling,old.baseHandling)
    geluaPose.apply(P,fresh,home)
    state=fresh
    state.mainRotorCollision=rendered.mainRotorCollision
    visuals.setMainRotorDetached(rendered,false)
    local ok,why=collision.configure(asset,dims.minimum,dims.maximum,state,rendered.mainRotorCollision)
    if not ok then
      state=old
      return false,why
    end
    local activeWater=collision.getActiveVfxCollision()
    if activeWater then state.waterShape=activeWater;waterEffects.setShape('heli',instanceId,activeWater) end
    accumulator=0;renderPose=nil
    visuals.update(rendered,state)
    errorText=nil
    return true
  end
-- Insert restores the physical and visual airframe without teleporting or
-- replacing the current position, rotation, or flight velocities.
function M.repair()
  if not state or not rendered then return false,'No active helicopter to repair' end
  local ok,why=require('envTraffic/diagnostics/aircraftComponents').resetDebris(M)
  if not ok then return false,why end
  local descriptor=asset.descriptor or {}
  local dims=(descriptor.geometry or {}).chassisBounds or (descriptor.geometry or {}).bounds or {}
  if not dims.minimum or not dims.maximum then return false,'Missing helicopter collision bounds' end
  ok,why=collision.configure(asset,dims.minimum,dims.maximum,state,rendered.mainRotorCollision)
  if not ok then return false,why end
  state.mainRotorCollision=rendered.mainRotorCollision
  state.mainRotorDetached=false
  visuals.setMainRotorDetached(rendered,false)
  local shape=collision.getActiveVfxCollision()
  if shape then state.waterShape=shape;waterEffects.setShape('heli',instanceId,shape) end
  state.waterLandingSupportLost=false
  aircraftWater.repair(state)
  renderPose=nil
  visuals.update(rendered,state)
  errorText=nil
  return true
end
function M.estimateStraightLinePerformance()
    return require('envTraffic/physics/dragPerformance').estimate(P,state,'heli')
  end
  function M.setInput(name,value)
  if M.managedControl then return true end
  if ai.active and tonumber(value) and math.abs(tonumber(value))>0.01 then pilot.cancel(ai,state) end
  return P.setInput(state,name,value)
end
function M.setKey(name,value)
  if M.managedControl then return true end
  if not state then return false end
  local amount=value==true and 1 or (tonumber(value) or 0)

  if not keyboard.set(heldKeys,name,amount) then return false end
  if heldKeys[name]~=0 and ai.active then pilot.cancel(ai,state) end
  return keyboard.apply(heldKeys,state,'heli')
end
function M.flyAhead()
  if M.managedControl then return false,'Stop managed AI first' end
  if not state then return false,'Spawn helicopter first' end
  -- A deterministic user-triggered test target, not ambient traffic routing.
  keyboard.clear(heldKeys,state,'heli')
  return pilot.setTarget(ai,P.add(state.pos,P.add(P.mul(state.forward,120),P.v(0,0,28))))
end
function M.drawManagedNavigation()
  if ai.active and ai.nav then
    local n=ai.nav
    local debug=require('envTraffic/ai/navigationDebug')
    debug.drawRays(n.trace)
    local p=state.pos
    if n.rotor then debug.rotor(vec3(p.x+n.hubX,p.y+n.hubY,p.z+n.hubZ),state.right,state.forward,n.rotor.radius) end
    debugDrawer:drawLine(vec3(p.x,p.y,p.z),vec3(p.x+n.vx,p.y+n.vy,p.z+n.vz),ColorF(.1,.8,1,1),3)
    debug.drawFlightRoute(n,p)
    local label=n.mode..string.format(' %.1f m/s',math.sqrt(n.vx*n.vx+n.vy*n.vy))
    if n.cruiseZ then label=label..string.format(' | cruise %.1f m | samples %d/18',n.cruiseZ,n.sampleCount) end
    if n.blockReason then label=label..' | '..n.blockReason end
    if n.takeoffZ then label=label..string.format(' | climb %.1f m/s | %.1f m remaining | power %.0f%%',n.vz,n.takeoffZ-p.z,state.powerFactor*100) end
    debugDrawer:drawText(vec3(p.x,p.y,p.z+4),label,ColorF(1,.8,.15,1))
  end
end
function M.trackManagedTarget(mode,x,y,z,vx,vy,vz,airTarget,trackedPosition)
  if not state then return false end
  if state.tailBoomGroundShutdown then return true end
  if not ai.active then keyboard.clear(heldKeys,state,'heli') end
  pilot.track(ai,mode,x,y,z,vx,vy,vz,airTarget,trackedPosition)
  return true
end
-- Sparse physical probes intentionally reject nearby solid scenery, not just buildings.
local function openRocketArea(p,height,reach)
  local x,y,z=p.x,p.y,p.z+height
  if terraEnvironment.castStaticRay(x,y,z,0,0,1,reach) then return false end
  local diagonal=0.7071067811865476
  for i=-1,1,2 do
    if terraEnvironment.castStaticRay(x,y,z,i,0,0,reach) or
       terraEnvironment.castStaticRay(x,y,z,0,i,0,reach) or
       terraEnvironment.castStaticRay(x,y,z,i*diagonal,diagonal,0,reach) or
       terraEnvironment.castStaticRay(x,y,z,i*diagonal,-diagonal,0,reach) then return false end
  end
  return true
end
local function policeOperational()
  return not (state.disabled or state.waterDisabled or state.mainRotorDetached
    or state.damageTailRotorLost or state.damageTailBoomLost or state.tailBoomGroundShutdown)
end
function M.tryManagedWeapons(target,probeRockets)
  if state.grounded or state.disabled or state.waterDisabled or state.tailBoomGroundShutdown or not ai.nav or not ai.nav.launchChecked or ai.nav.takeoffZ then return end
  if policeGunSlot then
    local v=ai.targetVelocity
    if v.x*v.x+v.y*v.y+v.z*v.z>(25/3.6)^2 then return end
    if policeGun.get().enabled and policeOperational() then
      require('envTraffic/physics/tankShell').fireAircraftWeapon(M,false,target)
    end
    return
  end
  local p,f=state.pos,state.forward
  local x,y,z=target.x-p.x,target.y-p.y,target.z-p.z
  local d2=x*x+y*y+z*z
  if d2<1 or d2>250*250 then return end
  local d=math.sqrt(d2)
  -- 30-degree forward cone, using the real aircraft attitude in three dimensions.
  if f.x*x+f.y*y+f.z*z<d*0.8660254037844386 then return end
  if not terraEnvironment.hasStaticRays() or terraEnvironment.castStaticRay(p.x,p.y,p.z,x/d,y/d,z/d,d) then return end
  -- Resolve lazily: projectile physics depends on the managed vehicle registry.
  local weapons=require('envTraffic/physics/tankShell')
  if probeRockets and weapons.canFireMissile(M) and openRocketArea(p,0,25) and openRocketArea(target,2,35) then
    weapons.fireAircraftWeapon(M,true,target)
  end
  weapons.fireAircraftWeapon(M,false,target)
end
function M.setManagedControl(value)
  if M.managedControl==value then return end
  M.managedControl=value
  keyboard.clear(heldKeys,state,'heli')
  if value then
    pilot.cancel(ai)
  else
    M.cancelAutopilot()
  end
end
function M.cancelAutopilot()
  if M.managedControl then return false end
  pilot.cancel(ai,state)
  keyboard.apply(heldKeys,state,'heli')
  return true
end
function M.releaseControls()
  if not M.managedControl then keyboard.clear(heldKeys,state,'heli') end
end
function M.setCollective(value)
  if M.managedControl then return true end
  if not state then return false end
  state.collective=clamp(tonumber(value) or 0,0,1)
  return true
end
  function M.setDisabled(value)
    if state then
      local disabled=value==true
      if state.disabled~=disabled then
        state.disabled=disabled
        state.powerRampElapsed=0
        state.powerFactor=0
        stableRest.wake(state)
        renderPose=nil
      end
    end
    return true
  end
function M.setDamagePower(rpmFactor,thrustFactor)
  state.damageEngineRpmFactor=rpmFactor
  state.damageEngineThrustFactor=thrustFactor
end
function M.setDebug(value) debug=value==true;return debug end
function M.clearCrashImpactEvidence(discard)
  if discard then
    state.pendingStructuralImpact=nil
  else
    local pending=state.pendingStructuralImpact
    if pending then pending.crashBefore=nil;pending.crashAfter=nil end
  end
end
function M.onUpdate(dt,secondaryCrash,secondaryReady,grab)
  if not state then return end
  dt=clamp(tonumber(dt) or 0,0,0.5)
  local inp=state.inputs or {}
  local commanded=(inp.collectiveUp or 0)>.04 or (inp.collectiveDown or 0)>.04
    or math.abs(inp.pitch or 0)>.08 or math.abs(inp.roll or 0)>.08
    or math.abs(inp.yaw or 0)>.08 or ai.active or (state.collective or 0)>.12
    or state.pendingStructuralImpact~=nil or state.pendingGearBreaks~=nil
  if state.disabled or state.waterDisabled or state.tailBoomGroundShutdown then
    commanded=state.pendingStructuralImpact~=nil or state.pendingGearBreaks~=nil or state.rotorRPM>0
  end
  commanded=commanded or state.rotary.main.omega~=0 or state.rotary.tail.omega~=0
  if stableRest.keep(state,grab or commanded or (state.waterImmersion or 0)>.01,terraEnvironment.waterWaveSurfaceAt,dt) then
    if secondaryCrash and not secondaryReady then
      require('envTraffic/manual/geLuaRegistry').armSecondaryCrash(instanceId)
    end
    accumulator=0
    return
  end
  accumulator=accumulator+dt
  renderPose=nil
  local n=0
  while accumulator>=DT and n<MAX_STEPS do
    if not (state.disabled or state.waterDisabled or state.tailBoomGroundShutdown) then pilot.update(ai,state,DT,collisionShell) end
      local pending=state.pendingStructuralImpact
      if pending then
        state.pendingStructuralImpact=nil
        require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,pending.speed,pending.mass,pending.crashBefore,pending.crashAfter)
        local components=require('envTraffic/diagnostics/aircraftComponents')
        components.onImpact(M,'helicopter',pending)
      end
      local crashBefore=(not secondaryCrash or secondaryReady) and P.length(state.vel)
      collision.preStep(DT,ai.active and ai.nav.takeoffZ~=nil and not (state.disabled or state.waterDisabled or state.tailBoomGroundShutdown))
      if state.pendingMainRotorDetachment then
        state.pendingMainRotorDetachment=nil
        M.detachMainRotor(false)
      end
      local capturing=worldCapture.matches('aircraft',instanceId)
      local preFlightVel,preFlightAngular,preFlightPos
      if capturing then
        preFlightVel={state.vel.x,state.vel.y,state.vel.z}
        preFlightAngular={state.angVel.x,state.angVel.y,state.angVel.z}
        preFlightPos={state.pos.x,state.pos.y,state.pos.z}
      end
      if grab then grab.apply(state,grab,DT) end
      P.step(state,DT)
      aircraftWater.apply(state,DT,'heli')
      waterEffects.physics('heli',instanceId,state,DT)
      if capturing then
        local probe=collision.status().fullForensics
        if probe then
        probe.flightStep={dt=DT,
          deltaVelocityMps={state.vel.x-preFlightVel[1],state.vel.y-preFlightVel[2],state.vel.z-preFlightVel[3]},
          deltaAngularRadS={state.angVel.x-preFlightAngular[1],state.angVel.y-preFlightAngular[2],state.angVel.z-preFlightAngular[3]},
          deltaPositionM={state.pos.x-preFlightPos[1],state.pos.y-preFlightPos[2],state.pos.z-preFlightPos[3]},
          inputs={throttleUp=state.inputs and state.inputs.throttleUp,
            throttleDown=state.inputs and state.inputs.throttleDown,
            yaw=state.inputs and state.inputs.yaw,
            pitch=state.inputs and state.inputs.pitch,roll=state.inputs and state.inputs.roll},
          flightDebug={lift=state.liftAcceleration}}
        end
      end
      collision.postStep(DT)
      local impact=state.pendingStructuralImpact
      if crashBefore and impact then
        impact.crashBefore=crashBefore
        impact.crashAfter=P.length(state.vel)
      elseif secondaryCrash and not secondaryReady and not impact then
        -- A completed contact-free physics step separates the two crashes.
        require('envTraffic/manual/geLuaRegistry').armSecondaryCrash(instanceId)
        secondaryReady=true
      end
      if state.damageTailBoomLost and state.grounded and P.length(state.vel)<2 then
        state.tailBoomGroundShutdown=true
      end
      stableRest.step(state,DT,collision.groundSupportCount()>0,1,
        grab or commanded or (state.waterImmersion or 0)>=.01)

      if state.pendingGearBreaks then
        local pending=state.pendingGearBreaks
        state.pendingGearBreaks=nil
        local components=require('envTraffic/diagnostics/aircraftComponents')
        for slot in pairs(pending) do
          components.breakGear(M,'helicopter',slot)
        end
      end
    n=n+1;ticks=ticks+1
    accumulator=accumulator-DT
  end
  if accumulator>=DT then
    local skip=math.floor(accumulator/DT)
    accumulator=accumulator-skip*DT;dropped=dropped+skip
  end
end
function M.onPreRender(realDt,simDt)
  -- Keep presenting the GELua chassis; detached meshes are skipped individually.
  if not state then return end
  -- Predict only the fractional physics tick; avoid 30Hz transform snapping.
  renderPose=P.predict(state,accumulator,predictionPose,predictionScratch)
  visuals.update(rendered,renderPose,math.min(tonumber(simDt) or 0,0.2),collision.visualWheels())
  -- hidden state is applied only when toggled
    source2DFX.update("heli_"..tostring(instanceId),renderPose,0,simDt,not (state.disabled or state.waterDisabled),nil)
  if policeGunSlot then
    local operational=policeOperational()
    if searchlightSlot then
      searchlight.present(searchlightSlot,renderPose,ai.trackedPosition,operational,simDt)
    end
    policeGun.present(policeGunSlot,renderPose,ai.tracking=='pursue' and ai.trackedPosition or nil,operational)
  end
  waterEffects.present('heli',instanceId,renderPose,simDt)
  if state.rcAgility==0 then
    rotorWash.present(instanceId,renderPose,simDt,state.rotorRPM)
  end
  if debug and debugDrawer then
    local pos=state.pos
    debugDrawer:drawLine(vec3(pos.x,pos.y,pos.z),
      vec3(pos.x+state.up.x*2,pos.y+state.up.y*2,pos.z+state.up.z*2),ColorF(0.2,1,0.8,1),3)
  end
end
function M.getPauseHighlightGeometry()
  return renderPose or state,asset and asset.descriptor.geometry
end
function M.getCameraTarget(viewOnly)
  if not state or (not viewOnly and not camera.enabled) then return nil end
  local s=renderPose or P.predict(state,accumulator,predictionPose,predictionScratch)
  -- Camera targets may outlive the presentation frame; retain independent axes.
  return {active=true,instanceId=instanceId,kind='envTrafficProceduralHelicopter',
    pos=P.v(s.pos.x,s.pos.y,s.pos.z),
    vel=s.vel,speed=P.length(s.vel),
    right=P.v(s.right.x,s.right.y,s.right.z),forward=P.v(s.forward.x,s.forward.y,s.forward.z),up=P.v(s.up.x,s.up.y,s.up.z),
    width=collisionShell.halfWidth*2,
    length=collisionShell.frontExtent+collisionShell.rearExtent,
    height=shellHeight,centerHeight=shellCenterHeight,jbeam='envTrafficProceduralHelicopter'}
end
-- A helicopter reports world airspeed; wheel and car-electrics fields are zero.
function M.getFuelLoad() return state and not state.tailBoomGroundShutdown and (math.max(0,math.min(1,(state.collective or 0)*0.8+(state.rotorRPM or 0)*0.2))) or 0 end
function M.getHudTelemetry()
  return state and P.length(state.vel) or 0,0,0,0,0,0,0,
    state and math.max(0,math.min(1,state.rotorRPM or 0))*5300 or 0,0,0,0
end
function M.isActive() return state~=nil end
function M.getInstanceId() return instanceId end
function M.getModel() return chosenModel end
  local missileMounts=require('envTraffic/manual/aircraftMissileMounts')
  local missileMountIndex=0
  function M.getMissileAimTransform()
    if not state or not asset then return nil end
    return missileMounts.resolve(asset.descriptor,renderPose or state,missileMountIndex)
  end
  function M.getMissileFiringTransform()
    if not state or not asset then return nil end
    local pos,dir,index,mirrored=missileMounts.resolve(asset.descriptor,renderPose or state,missileMountIndex)
    if pos then missileMountIndex=index end
    return pos,dir,state.vel,mirrored
  end
  local gunMountIndex=0
  function M.getMachineGunFiringTransform(aiTarget)
    if not state or not asset then return nil end
    if policeGunSlot then
      if not aiTarget or not M.managedControl or ai.tracking~='pursue' or not policeGun.get().enabled or not policeOperational() then return nil end
      local pos,dir=policeGun.firingTransform(policeGunSlot,renderPose or state,aiTarget)
      if not pos then return nil end
      local dx,dy,dz=aiTarget.x-pos.x,aiTarget.y-pos.y,aiTarget.z-pos.z
      local distance=math.sqrt(dx*dx+dy*dy+dz*dz)
      if not terraEnvironment.hasStaticRays() or terraEnvironment.castStaticRay(pos.x,pos.y,pos.z,dir.x,dir.y,dir.z,distance) then return nil end
      return pos,policeGun.spreadDirection(dir),state.vel,nil,true
    end
    local pos,dir,index,mirrored=missileMounts.resolve(asset.descriptor,renderPose or state,gunMountIndex,nil,'machine_gun')
    if pos then gunMountIndex=index end
    return pos,dir,state.vel,mirrored
  end
  function M.hasMachineGunWeapon()
    if not state or not asset or policeGunSlot then return false end
    return missileMounts.resolve(asset.descriptor,renderPose or state,0,nil,'machine_gun')~=nil
  end
  function M.hasMissileWeapon()
    if not state or not asset then return false end
    return missileMounts.resolve(asset.descriptor,renderPose or state,0,nil,'missile')~=nil
  end

  
function M.nearNativePlayer()
  if not state then return false end
  local v=be and be:getPlayerVehicle(0)
  if not v then return false end
  local ok,p=pcall(function() return v:getPosition() end)
  if not ok or not p then return false end
  local dx,dy,dz=state.pos.x-p.x,state.pos.y-p.y,state.pos.z-p.z
  return dx*dx+dy*dy+dz*dz<100*100
end
function M.isCameraAttached() return state~=nil and camera.enabled end
function M.getDriverFocus()
  if not M.isCameraAttached() then return nil end
  local dst=driverFocusState
  driverFocusBody.halfWidth=collisionShell.halfWidth
  driverFocusBody.frontExtent=collisionShell.frontExtent
  driverFocusBody.rearExtent=collisionShell.rearExtent
  local focus=state
  dst.pos=focus.pos;dst.forward=focus.forward;dst.right=focus.right;dst.up=focus.up
  local vel=focus.vel or state.vel or {}
  dst.moveSpeed.x=(vel.x or 0)/50
  dst.moveSpeed.y=(vel.y or 0)/50
  dst.moveSpeed.z=(vel.z or 0)/50
  return driverFocusBody
end
function M.onPlayerVehicleSwitched(nativeOwnsCamera) restoreCamera(nativeOwnsCamera) end
function M.getTrafficDebugCar()
  local car=collision.getDebugCar(chosenModel)
  if car then car.disabled=state and (state.disabled==true or state.waterDisabled==true) end
  return car
end
M.eachGrabSupport=collision.eachGrabSupport
function M.getGrabPhysicsState() return state end
function M.getPursuitSpawnEnvelope()
  return require('envTraffic/ai/heliNavigation').spawnEnvelope(state,collisionShell,rendered.mainRotorCollision)
end
function M.getDestructionVfxTarget()
  if not state or not asset then return nil end
  local shape,revision=collision.getActiveVfxCollision()
      return renderPose or state,shape,revision
end
function M.getCollisionBridgeState()
  if not state then return nil end
  local packet=collision.snapshot()
  if packet then packet.entityId=instanceId end
  return packet
end
function M.applyTrafficCollisionResponse(...)
  local accepted=collision.applyResponse(...)
  if accepted then stableRest.wake(state);renderPose=nil end
  return accepted
end
function M.canDetachAircraftPart(name)
  return rendered and visuals.canDetachStructuralPart(rendered,name) or false
end
function M.setDisabledRockstarSphereIndices(mask)
  return M.setDisabledRockstarPrimitives(mask,nil)
end
local function syncWaterCollision()
  local shape=collision.getActiveVfxCollision()
  if state and shape then
    state.waterShape=shape
    waterEffects.setShape('heli',instanceId,shape)
  end
end
function M.setDisabledRockstarPrimitives(sphereMask,faceMask)
  local ok=collision.setDisabledRockstarPrimitives(sphereMask,faceMask)
  if ok then syncWaterCollision() end
  return ok
end
function M.setDetachedAircraftParts(parts)
  if not rendered or not state then return false end
  visuals.setDetachedStructuralParts(rendered,parts)
  if not parts.mainRotor and state.mainRotorDetached then M.setMainRotorDetached(false) end
  state.waterLandingSupportLost=collision.setDetachedRigidParts(parts)
  local count=0
  for name in pairs(parts or {}) do if name~='mainRotor' then count=count+1 end end
  -- Progressive generic loss of lifting/control effectiveness; flight state and
  -- original mass and collision response remain GELua-owned.
  state.detachedStructuralCount=count
  local tailMissing=false
  for name in pairs(parts or {}) do
    local lower=tostring(name):lower()
    if lower:find('tail',1,true) then
      tailMissing=true;break
    end
  end
  state.damageTailRotorLost=tailMissing
  local boom=rendered.tailFragmentParent
  state.damageTailBoomLost=(boom and parts[boom]) and true or false
  if not state.damageTailBoomLost then
    for name in pairs(parts) do
      local lower=name:lower()
      if lower=='rear_tail' or lower=='tail_boom' or lower=='tailboom' or lower=='tail'
          or require('envTraffic/presentation/aircraftComponentRegistry').resolve(asset.descriptor,name).role=='tailBoom' then
        state.damageTailBoomLost=true;break
      end
    end
  end
  if state.damageTailBoomLost then state.damageTailRotorLost=true
  else state.tailBoomGroundShutdown=false end
  if state.damageTailRotorLost then customSfx.stopHelicopterTail(instanceId) end
  -- Disconnect the rear wheel's actual ground constraint along with the tail.
  -- An unchanged wheel shape would otherwise support the detached boom in air.
  state.structuralTailWheelBreaks=state.structuralTailWheelBreaks or {}
  if tailMissing and rendered.tailPivot then
    -- Use ALL FOUR original DFF dummy positions, not the de-duplicated
    -- rendered wheels. Hunter has two coincident rear contacts (RL/RR),
    -- but only one visible wheel mesh, so filtering rendered wheels alone
    -- left the fourth physical support active after tail detachment.
    local centers=asset and asset.descriptor and asset.descriptor.wheels
      and asset.descriptor.wheels.centers or {}
    local slots={'FL','FR','RL','RR'}
    local minY,maxY=math.huge,-math.huge
    for _,label in ipairs(slots) do
      local v=centers[label]
      if v and tonumber(v[2]) then
        minY=math.min(minY,tonumber(v[2]));maxY=math.max(maxY,tonumber(v[2]))
      end
    end
    local rearThreshold=minY+(maxY-minY)*.60
    if maxY-minY>.6 then
      for slot,label in ipairs(slots) do
        local v=centers[label]
        if v and tonumber(v[2]) and tonumber(v[2])>=rearThreshold then
          state.brokenLandingWheels=state.brokenLandingWheels or {}
          if state.structuralTailWheelBreaks[slot]==nil then
            state.structuralTailWheelBreaks[slot]=state.brokenLandingWheels[slot]
              and 'prebroken' or 'tail'
          end
          state.brokenLandingWheels[slot]=true
        end
      end
    end
  else
    for slot in pairs(state.structuralTailWheelBreaks) do
      if state.brokenLandingWheels and state.structuralTailWheelBreaks[slot]=='tail' then
        state.brokenLandingWheels[slot]=nil
      end
      state.structuralTailWheelBreaks[slot]=nil
    end
  end
  return true
end
function M.getAircraftGearFragmentMeshes(slot)
  return rendered and visuals.getGearFragmentMeshes(rendered,slot,collision.getLandingSupport(slot)) or {}
end
function M.getRigidUndersideSupports(name)
  return collision.getRigidUndersideSupports(name)
end
function M.restoreBrokenAircraftGear()
  if state then state.brokenLandingWheels={} end
  return true
end
function M.getMainRotorFragment()
  return visuals.getMainRotorFragment(rendered)
end
function M.getTailRotorFragment()
  return visuals.getTailRotorFragment(rendered)
end
function M.setMainRotorDetached(value)
  visuals.setMainRotorDetached(rendered,value)
  state.mainRotorDetached=value
  state.mainRotorCollision=not value and rendered.mainRotorCollision or nil
  if value then
    state.rotorRPM=0;state.rotary.main.omega=0
    customSfx.releaseHelicopter(instanceId)
  end
end
function M.detachMainRotor(violent)
  if not state or state.mainRotorDetached then return false end
  local fragments=require('envTraffic/physics/generalFragmentManager')
  return fragments.detachRotor(M,'main',violent,false)
end
function M.getFragmentDependentMeshes(name)
  return rendered and visuals.getFragmentDependentMeshes(rendered,name) or {}
end
function M.createFragmentExperimentMesh(part,pivot)
  if not rendered then return nil,false end
  -- Preserve mesh, prebuilt flag, and pivot across the no-rebuild handoff.
  return visuals.createDebrisMesh(rendered,part,pivot)
end
function M.placeFragmentExperimentMesh(mesh,pos,right,forward,up)
  return visuals.placeDebrisMesh(mesh,pos,right,forward,up)
end
function M.getStructuralDebugSource(physicsOnly)
  if not state or not asset then return nil end
  return {path=asset.dae,descriptor=asset.descriptor,pose=renderPose or state,spheres=collision.getStructuralSpheres(),faces=collision.getStructuralFaces(),velocity=state.vel,angularVelocity=state.angVel,
    rotorCollision=state.mainRotorCollision,rotorRPM=state.rotorRPM,rotorAngle=state.rotorAngle,
    rotorSpheres=not physicsOnly and rotorDisc.build(state.mainRotorCollision,state.rotorRPM,state.rotorAngle,
      vehicleRuntimeSettings.getPower().heliRotorTipGrid,vehicleRuntimeSettings.getPower().heliRotorTipCubeSize)}
end
function M.getScrapeRenderPose() return renderPose or state end
function M.getSoundState(useRenderPose)
  local s=(useRenderPose and renderPose) or state
  if not s then return nil end
  local p=rendered and rendered.tailPivot
  local x,y,z=0,-collisionShell.rearExtent,(shellCenterHeight+collisionShell.chassisTopExtent)*.5
  if p and rendered.tail then x,y,z=-p.x,-p.y,p.z end
  local pos,r,f,u=s.pos,s.right,s.forward,s.up
  return s,asset.descriptor,
    pos.x+r.x*x+f.x*y+u.x*z,
    pos.y+r.y*x+f.y*y+u.y*z,
    pos.z+r.z*x+f.z*y+u.z*z
end
function M.isWaterDisabled() return state and state.waterDisabled==true end
  function M.getManagerStatus()
  return {model=chosenModel or 'none',active=state~=nil,waterDisabled=state and state.waterDisabled==true,disabled=state and state.disabled==true,
    cameraEnabled=camera.enabled,visualMode=rendered and rendered.mode or 'none',
    visualObjects=rendered and 1 or 0,visualError=visualWarning}
end

function M.getSnapshot()
  local s=P.snapshot(state)
  s.model=chosenModel;s.spawnedModel=state and asset and asset.model
  s.catalog=visuals.catalog();s.cameraEnabled=camera.enabled;s.cameraError=camera.error
  s.visualMode=rendered and rendered.mode or 'none'
  s.visualWarning=visualWarning;s.error=errorText
  s.ticks=ticks;s.droppedTicks=dropped;s.contacts=#contacts
  s.contactPhysics=collision.status()
  s.workerCollision=collision.status()
  s.debug=debug;s.handlingLine=M.getFlyingHandlingLine()
  s.baseHandlingLine=M.getBaseHandlingLine()
  s.input=state and state.inputs or {}
  s.heldKeys=heldKeys
  s.pilot=pilot.snapshot(ai)
  s.flightModel='Dual GTA base+$ handling, direct signed W/S lift pedal; flight forces not yet exact GTA equations'
  return s
end
return M
end
local singleton=makeInstance(0)
function singleton.new(instanceId)
  if not instanceId or instanceId<1 then error("GELua.new requires unique positive ID") end
  return makeInstance(instanceId)
end
return singleton
