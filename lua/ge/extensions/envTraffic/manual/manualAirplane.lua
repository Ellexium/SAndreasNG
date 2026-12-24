local handlingId=require('envTraffic/manual/handlingId')
-- One instance per GELua airplane. Temporary handling pairs and geometry are
-- injected by separate providers; no model-specific data is stored here.
local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error('GELua airplane ID must be nonnegative') end
  local M={}
local sharedSpawnBasis=require("envTraffic/manual/spawnBasis")
local cameraAttachment=require("envTraffic/manual/cameraAttachment")
local source2DFX=require('envTraffic/presentation/source2DFXLights')
  local P=require('envTraffic/physics/airplanePhysics')
  local washId='plane_'..instanceId
  local rotorWash=require('envTraffic/presentation/heliRotorWash')
  local vtol=require("envTraffic/physics/vtolSolver")
local aircraftWater=require('envTraffic/physics/aircraftWater')
  local waterEffects=require('envTraffic/presentation/waterVehicleEffects')
local stableRest=require('envTraffic/physics/stableRest')
  local landingGear=require('envTraffic/physics/aircraftLandingGear')
  local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
  local keys=require('envTraffic/manual/aircraftInput')
  local aircraftAssets=require('envTraffic/catalog/aircraftAssets')
  local engineRegions=require('envTraffic/physics/aircraftEngineRegions')
  local collisionFactory=require('envTraffic/manual/airplaneCollision')
  local collision=instanceId>0 and collisionFactory.new(instanceId) or collisionFactory
  local visuals=require('envTraffic/presentation/aircraftVisual')
  local terra=require('envTraffic/bridge/terraEnvironment')
  local DT=1/30
  local MAX_STEPS=5
  local state,rendered,geometry,renderPose=nil,nil,nil,nil
  local asset=nil
  local audioPropeller=nil
  local chosenModel=nil
  local baseLine,flightLine=nil,nil
  local errorText=nil
  local accumulator,ticks,dropped=0,0,0
  local held=keys.new('plane')
  local camera={enabled=false,prevFree=false,prevName=nil,error=nil}

  local debug=false
  local driverFocusState={moveSpeed={x=0,y=0,z=0}}
  local driverFocusBody={id='player',isPlayerProxy=true,category='manualAirplane',
    halfWidth=0,frontExtent=0,rearExtent=0,state=driverFocusState}
  local function clamp(x,a,b) return math.max(a,math.min(b,x)) end

  local geluaPose=require('envTraffic/manual/geluaPose')
local function spawnBasis(placement)
  return sharedSpawnBasis.resolve(P,instanceId,terra.getSurfaceHeightBelow,12,7,6,65,2,2.0,placement)
end
  local function restoreCamera(nativeOwnsCamera)

  if not camera.enabled then return end
  cameraAttachment.restore(camera,nativeOwnsCamera)
end
  function M.setCameraEnabled(enabled)
    if not enabled then restoreCamera();camera.error=nil;return true end
    if camera.enabled then return true end
    if not state then camera.error='Spawn an airplane before attaching';return false,camera.error end
  local ok,err=cameraAttachment.attach(camera,'SAndreas Orbit camera support is unavailable','BeamNG camera API is unavailable')
  if not ok then return false,err end

    return true
  end
  function M.setMissionDormant(value)
  if value then
    M.releaseControls()
    M.onPlayerVehicleSwitched(true)
    source2DFX.hide("plane_"..tostring(instanceId))
    waterEffects.suspend('plane',instanceId)
    if state and state.vtolPosition then rotorWash.suspend(washId) end
    collision.suspendForMission()
  end
  require('envTraffic/presentation/sceneFolders').setMissionDormant(rendered.owner,value)
end

function M.destroy()
    pcall(function() require('envTraffic/diagnostics/aircraftComponents').resetDebris(M,true) end)
    waterEffects.release('plane',instanceId)
    if state and state.vtolPosition then rotorWash.release(washId) end
    restoreCamera()
    source2DFX.release("plane_"..tostring(instanceId))
    if rendered then visuals.destroy(rendered) end
    rendered=nil;state=nil;geometry=nil;renderPose=nil;asset=nil;audioPropeller=nil
    collision.reset()
    accumulator=0;ticks=0;dropped=0;held=keys.new('plane')
    return true
  end
  function M.catalog() return aircraftAssets.catalog('plane') end
  function M.setModel(model)
    model=tostring(model or ''):lower():match('^%s*(.-)%s*$')
    local definition,why=aircraftAssets.resolve('plane',model)
    if not definition then errorText=why;return false,why end
    if state then return false,'Delete or respawn before changing the active model' end
    if chosenModel~=model then baseLine=nil;flightLine=nil end
    chosenModel=model
    errorText=nil
    return true
  end
  function M.getModel() return chosenModel end
  function M.getBaseHandlingLine()
    local a=asset or (chosenModel and aircraftAssets.resolve('plane',chosenModel))
    return baseLine or (a and (a.descriptor.handling or {}).rawLine) or ''
  end
  function M.getFlyingHandlingLine()
    local a=asset or (chosenModel and aircraftAssets.resolve('plane',chosenModel))
    return flightLine or (a and (a.descriptor.flyingHandling or {}).rawLine) or ''
  end
  function M.setHandlingLines(base,flight)
    local b,h,why=P.parsePair(base,flight)
    if not b then errorText=why;return false,why end
    local a=asset or (chosenModel and aircraftAssets.resolve('plane',chosenModel))
    if not chosenModel or not a then return false,'Select an aircraft before setting handling lines' end
    local valid,reason=handlingId.check(b,a.descriptor,chosenModel,'Base handling')
    if not valid then return false,reason end
    valid,reason=handlingId.check(h,a.descriptor,chosenModel,'Flight handling')
    if not valid then return false,reason end
    if state then P.setPair(state,b,h) end
    baseLine,flightLine=base,flight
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
    if not chosenModel then
      local list=M.catalog()
      if #list==0 then
        errorText='No plane vehicle.json files found in /EnvTraffic_Airplanes/. Install the converted aircraft assets.'
        return false,errorText
      end
      chosenModel=list[1]
    end
    M.destroy()
    local ok,err=require('envTraffic/presentation/daeVisual').withBuildParts(function()
      local a,why=aircraftAssets.resolve('plane',chosenModel,true)
      if not a then error(why) end
      a.instanceId=instanceId
      a.customColors=selectedPaintColors
      a.customFinish=selectedPaintFinish
      local b,h,parseWhy=P.parsePair(baseLine or a.descriptor.handling.rawLine,
        flightLine or a.descriptor.flyingHandling.rawLine)
      if not b then error(parseWhy) end
      local valid,idReason=handlingId.check(b,a.descriptor,chosenModel,'Base handling')
      if not valid then error(idReason) end
      valid,idReason=handlingId.check(h,a.descriptor,chosenModel,'Flight handling')
      if not valid then error(idReason) end
      local g,geometryError=aircraftAssets.geometry(a)
      if not g then error(geometryError) end
      local obj,visualError=visuals.create(a,g)
      if not obj then error('Catalog aircraft visual: '..tostring(visualError)) end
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
      source2DFX.prepare("plane_"..tostring(instanceId),a.descriptor,obj.owner);asset=a;geometry=g
      -- Resolve once per model; inference never changes spawn eligibility.
      pcall(engineRegions.ensure,chosenModel)
      -- The existing visual propeller owns its physical playback speed.
      for _,attachment in ipairs(obj.attachments) do
        if attachment.role=='propeller' then audioPropeller=attachment;break end
      end
      local pos,forward=spawnBasis(placement)
      state=P.newState(pos,forward,b,h,a.model:lower()=="hydra")
      if state.vtolPosition then
        local washOK,washWhy=rotorWash.prepare(washId,rendered,g.halfWidth*2,g.frontExtent+g.rearExtent)
        if not washOK then log('W','EnvTrafficplane','VTOL wash: '..tostring(washWhy)) end
      end
      state.waterShape=geometry.collisionHull or geometry.collision
      local fxOk,fxWhy=waterEffects.prepare('plane',instanceId,state.waterShape)
      if not fxOk then log('W','EnvTrafficplane','Water particles: '..tostring(fxWhy)) end
        state.gear=landingGear.create(chosenModel)
      local contactOK,contactWhy=collision.configure(geometry,state)
      if not contactOK then error('Aircraft collision: '..tostring(contactWhy)) end
      local surface=placement and placement.pos.z or terra.getSurfaceHeightBelow(state.pos.x,state.pos.y,state.pos.z+65)
      local bottom=collision.bottomOffset()
      if surface and bottom then
        state.pos.z=math.max(state.pos.z,surface-bottom+0.20)
        state.prevPos.z=state.pos.z
      end
      if placement then
        local pose=M.resolveReplacementPose(state)
        state.pos.z=pose.pos.z
        state.prevPos.z=pose.pos.z
      end
      visuals.update(rendered,state,collision.wheelVisualState())
    local prepared,prepareWhy=require('envTraffic/diagnostics/aircraftComponents').prepare(M,'plane')
    if not prepared then error('Aircraft destruction preparation: '..tostring(prepareWhy)) end
    end)
    if not ok then
      errorText=tostring(err)
      log('E','EnvTrafficplane','Spawn: '..errorText)
      M.destroy()
      return false,errorText
    end
    errorText=nil
    return true
  end
  -- F7 uses the same camera-position and horizontal heading acquisition as cars.
  -- Reinitialize collision history so previous-world pose cannot sweep between
  -- the original and teleported positions and inject a spurious impulse.
  function M.wakePhysics()
  if state then stableRest.wake(state) end
end
function M.dropAtCamera(position,forward)
    if not state or not geometry then return false,'Spawn the aircraft first' end
    local p,f,why=require('envTraffic/manual/carCamera').getPlacement(state.forward,position,forward)
    if not p then return false,why end
    keys.clear(held,state,'plane')
    state.pos=P.v(p.x,p.y,p.z)
    state.prevPos=P.v(p.x,p.y,p.z)
    state.forward=P.unit(P.v(f.x,f.y,0))
    state.right=P.unit(P.v(state.forward.y,-state.forward.x,0))
    state.up=P.v(0,0,1)
    state.vel=P.v(0,0,0);state.angVel=P.v(0,0,0)
    state.grounded=false;state.lastCollision='none'
    landingGear.reset(state.gear)
    state.throttle=0
    state.inputs={throttleUp=0,throttleDown=0,pitch=0,roll=0,yaw=0}
    if state.vtolPosition then
      state.vtolPosition=vtol.initialPosition();state.inputs.vector=0
    end
    state.filtered={pitch=0,roll=0,yaw=0}
    local ok,err=collision.configure(geometry,state)
    if not ok then return false,err end
    require('envTraffic/diagnostics/aircraftComponents').reapplyDebrisCollision(M)
    accumulator=0;renderPose=nil
    if rendered then visuals.update(rendered,state,collision.wheelVisualState()) end
    return true
  end
  function M.resolveReplacementPose(targetPose)
    return require('envTraffic/manual/replacementClearance').resolve(
      targetPose,collision.replacementSupports(),0.2)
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
    local ok,why=collision.configure(geometry,state)
    if not ok then return false,why end
    require('envTraffic/diagnostics/aircraftComponents').reapplyDebrisCollision(M)
    accumulator=0;renderPose=nil
    visuals.update(rendered,state,collision.wheelVisualState())
    return true
  end
  function M.getResetPose()
    return geluaPose.capture(state)
  end
  function M.resetPhysics(home)
    if not state or not rendered then return false,'No active plane to reset' end
    local resetOK,resetWhy=require('envTraffic/diagnostics/aircraftComponents').resetDebris(M)
    if not resetOK then return false,resetWhy end
    local old=state
    keys.clear(held,old,'plane')
    local fresh=P.newState(home.pos,home.forward,old.baseHandling,old.handling,old.vtolPosition~=nil)
    fresh.gear=old.gear
    if fresh.gear then landingGear.reset(fresh.gear) end
    fresh.waterShape=old.waterShape
    geluaPose.apply(P,fresh,home)
    state=fresh
    local ok,why=collision.configure(geometry,state)
    if not ok then
      state=old
      return false,why
    end
    local activeWater=collision.getActiveWaterCollision()
    if activeWater then state.waterShape=activeWater;waterEffects.setShape('plane',instanceId,activeWater) end
    accumulator=0;renderPose=nil
    visuals.update(rendered,state,collision.wheelVisualState())
    errorText=nil
    return true
  end
  -- Insert repairs in place. Keep the running flight state, pose and velocity;
  -- release every owned detached body, then reconstruct intact collision.
  function M.repair()
    if not state or not rendered then return false,'No active plane to repair' end
    local ok,why=require('envTraffic/diagnostics/aircraftComponents').resetDebris(M)
    if not ok then return false,why end
    if state.gear then landingGear.reset(state.gear) end
    ok,why=collision.configure(geometry,state)
    if not ok then return false,why end
    local shape=collision.getActiveWaterCollision()
    if shape then state.waterShape=shape;waterEffects.setShape('plane',instanceId,shape) end
    state.waterLandingSupportLost=false
    aircraftWater.repair(state)
    renderPose=nil
    visuals.update(rendered,state,collision.wheelVisualState())
    errorText=nil
    return true
  end
  function M.releaseControls() keys.clear(held,state,'plane') end
  function M.setKey(name,down)
    if not state then return false end
    if (name=="vectorForward" or name=="vectorVertical") and not state.vtolPosition then return false end
    local amount=down==true and 1 or (tonumber(down) or 0)

    if not keys.set(held,name,amount) then return false end
    return keys.apply(held,state,'plane')
  end
  function M.estimateStraightLinePerformance()
    return require('envTraffic/physics/dragPerformance').estimate(P,state,'plane')
  end
  function M.setInput(name,value) return P.setInput(state,name,value) end
  function M.gearOrVector(down)
    if not state then return false end
    if state.vtolPosition then return M.setKey("vectorForward",down) end
    if down then return M.toggleGear() end
    return false
  end
  function M.setGearDown(down)
    if not state or not state.gear then return false,'Spawn an airplane first' end
    if not state.gear.retractable then return false,'This aircraft has fixed gear' end
    if state.vtolPosition then return false,'VTOL landing gear is automatic' end
    landingGear.setAutomatic(state.gear,false)
    landingGear.request(state.gear,down==true)
    return true
  end
  function M.toggleGear()
    if not state or not state.gear or not state.gear.retractable then return false end
    return M.setGearDown(state.gear.desiredUp)
  end
  function M.setGearAutomatic(on)
    if not state or not state.gear then return false,'Spawn an airplane first' end
    if not state.gear.retractable then return false,'This aircraft has fixed gear' end
    if state.vtolPosition and on==false then return false,'VTOL landing gear is automatic' end
    return landingGear.setAutomatic(state.gear,on~=false)
  end
  function M.getGearStatus()
    return state and landingGear.snapshot(state.gear) or nil
  end
  local function updateLandingGear(dt)
    local g=state and state.gear
    if not g or not g.retractable then return end
    g.decisionClock=g.decisionClock+dt
    if g.decisionClock>=0.25 then
      g.decisionClock=g.decisionClock-0.25
      local height=terra.getSurfaceHeightBelow(state.pos.x,state.pos.y,state.pos.z+250)
      if type(height)=='number' then
        g.aboveGround=math.max(0,state.pos.z-height+(collision.bottomOffset() or 0))
      end
    end
    landingGear.autoStep(g,state,g.aboveGround,dt)
    landingGear.step(g,dt)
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
  function M.setDebug(on) debug=on==true;return debug end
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
    local commanded=(inp.throttleUp or 0)>.04 or (inp.throttleDown or 0)>.04
      or math.abs(inp.pitch or 0)>.08 or math.abs(inp.roll or 0)>.08
      or math.abs(inp.yaw or 0)>.08 or (state.throttle or 0)>.12
      or (state.vtolPosition~=nil and math.abs(inp.vector)>.08)
      or state.pendingStructuralImpact~=nil or state.pendingGearBreaks~=nil
    if state.disabled or state.waterDisabled then
      commanded=math.abs(inp.pitch or 0)>.08 or math.abs(inp.roll or 0)>.08
        or math.abs(inp.yaw or 0)>.08
        or state.pendingStructuralImpact~=nil or state.pendingGearBreaks~=nil
    end
    if stableRest.keep(state,grab or commanded or (state.waterImmersion or 0)>.01,terra.waterWaveSurfaceAt,dt) then
      if secondaryCrash and not secondaryReady then
        require('envTraffic/manual/geLuaRegistry').armSecondaryCrash(instanceId)
      end
      accumulator=0
      return
    end
    accumulator=accumulator+dt;renderPose=nil
    local count=0
    while accumulator>=DT and count<MAX_STEPS do
      updateLandingGear(DT)
      local pending=state.pendingStructuralImpact
      if pending then
        state.pendingStructuralImpact=nil
        require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,pending.speed,pending.mass,pending.crashBefore,pending.crashAfter)
        local components=require('envTraffic/diagnostics/aircraftComponents')
        components.onImpact(M,'plane',pending)
      end
      local crashBefore=(not secondaryCrash or secondaryReady) and P.length(state.vel)
      collision.preStep(DT)
      local capturing=worldCapture.matches('aircraft',instanceId)
      local preFlightVel,preFlightAngular,preFlightPos
      if capturing then
        preFlightVel={state.vel.x,state.vel.y,state.vel.z}
        preFlightAngular={state.angVel.x,state.angVel.y,state.angVel.z}
        preFlightPos={state.pos.x,state.pos.y,state.pos.z}
      end
      if capturing then collision.captureFlightMarker('before_plane_flight_integrator',state) end
      if grab then grab.apply(state,grab,DT) end
      P.step(state,DT)
      if capturing then collision.captureFlightMarker('after_plane_flight_integrator',state) end
      aircraftWater.apply(state,DT,'plane')
      if capturing then collision.captureFlightMarker('after_aircraft_water',state) end
      waterEffects.physics('plane',instanceId,state,DT)
      if capturing then collision.captureFlightMarker('after_water_effects',state) end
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
          flightDebug={lift=state.debug and state.debug.lift,
            thrust=state.debug and state.debug.thrust,
            drag=state.debug and state.debug.drag,
            angleOfAttack=state.debug and state.debug.angleOfAttack,
            stallFactor=state.debug and state.debug.stallFactor}}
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
      stableRest.step(state,DT,collision.groundSupportCount()>0,1,
        grab or commanded or (state.waterImmersion or 0)>=.01)

      if state.pendingGearBreaks then
        local pending=state.pendingGearBreaks
        state.pendingGearBreaks=nil
        local components=require('envTraffic/diagnostics/aircraftComponents')
        for slot in pairs(pending) do
          components.breakGear(M,'plane',slot)
        end
      end
      ticks=ticks+1;count=count+1;accumulator=accumulator-DT
    end
    if accumulator>=DT then
      local missing=math.floor(accumulator/DT)
      dropped=dropped+missing;accumulator=accumulator-missing*DT
    end
  end
  function M.onPreRender(realDt,simDt)
    -- The surviving aircraft stays GELua-owned and updates every render.
    if not state or not rendered then return end
    renderPose=P.predict(state,accumulator)
    visuals.update(rendered,renderPose,collision.wheelVisualState(),simDt)
    -- hidden state is applied only when toggled
    source2DFX.update("plane_"..tostring(instanceId),renderPose,0,simDt,not (state.disabled or state.waterDisabled),nil)
    waterEffects.present('plane',instanceId,renderPose,simDt)
    if state.vtolPosition then
      local x,y,z=vtol.direction(state.vtolPosition,renderPose.forward,renderPose.up)
      local power=state.powerFactor*state.damageEngineThrustFactor*(state.damagePropThrustFactor or 1)
      if state.disabled or state.waterDisabled or power<=0 then
        rotorWash.suspend(washId)
      else
        local throttle=state.inputs.throttleUp-state.inputs.throttleDown
        rotorWash.present(washId,renderPose,simDt,power*(.45+.1375*throttle)/.5875,-x,-y,-z)
      end
    end
    if debug and debugDrawer then
      local p=state.pos
      debugDrawer:drawLine(vec3(p.x,p.y,p.z),
        vec3(p.x+state.forward.x*5,p.y+state.forward.y*5,p.z+state.forward.z*5),
        ColorF(0.2,1,0.8,1),3)
    end
  end
  function M.onPlayerVehicleSwitched(nativeOwnsCamera) restoreCamera(nativeOwnsCamera) end
  function M.isCameraAttached() return state~=nil and camera.enabled end
  function M.isActive() return state~=nil end
  function M.getInstanceId() return instanceId end
  local missileMounts=require('envTraffic/manual/aircraftMissileMounts')
  local missileMountIndex=0
  function M.getMissileAimTransform()
    if not state or not asset then return nil end
    return missileMounts.resolve(asset.descriptor,renderPose or state,missileMountIndex,state)
  end
  function M.getMissileFiringTransform()
    if not state or not asset then return nil end
    local pos,dir,index,mirrored=missileMounts.resolve(asset.descriptor,renderPose or state,missileMountIndex,state)
    if pos then missileMountIndex=index end
    return pos,dir,state.vel,mirrored
  end
  local gunMountIndex=0
  function M.getMachineGunFiringTransform()
    if not state or not asset then return nil end
    local pos,dir,index,mirrored=missileMounts.resolve(asset.descriptor,renderPose or state,gunMountIndex,state,'machine_gun')
    if pos then gunMountIndex=index end
    return pos,dir,state.vel,mirrored
  end
  function M.hasMachineGunWeapon()
    if not state or not asset then return false end
    return missileMounts.resolve(asset.descriptor,renderPose or state,0,state,'machine_gun')~=nil
  end
  function M.hasMissileWeapon()
    if not state or not asset then return false end
    return missileMounts.resolve(asset.descriptor,renderPose or state,0,state,'missile')~=nil
  end

  
  function M.getPauseHighlightGeometry()
    return renderPose or state,asset and asset.descriptor.geometry
  end
  function M.getCameraTarget(viewOnly)
    if not state or (not viewOnly and not camera.enabled) then return nil end
    local p=renderPose or P.predict(state,accumulator)
    return {active=true,instanceId=instanceId,kind='envTrafficCatalogAirplane',pos=p.pos,
      vel=p.vel,speed=P.length(p.vel),right=p.right,forward=p.forward,up=p.up,
      width=geometry.halfWidth*2,length=geometry.frontExtent+geometry.rearExtent,
      height=geometry.upper[3]-geometry.lower[3],centerHeight=0,
      jbeam=chosenModel}
  end
  function M.getDriverFocus()
    if not M.isCameraAttached() then return nil end
    driverFocusBody.halfWidth=geometry.halfWidth
    driverFocusBody.frontExtent=geometry.frontExtent
    driverFocusBody.rearExtent=geometry.rearExtent
    local s=driverFocusState
    local focus=state
    s.pos=focus.pos;s.forward=focus.forward;s.right=focus.right;s.up=focus.up
    local velocity=focus.vel or state.vel
    s.moveSpeed.x=velocity.x/50;s.moveSpeed.y=velocity.y/50;s.moveSpeed.z=velocity.z/50
    return driverFocusBody
  end
  function M.getFuelLoad() return state and (math.abs(state.throttle or 0)) or 0 end
function M.getHudTelemetry()
    if not state then return 0,0,0,0,0,0,0,0,0,0,0,0 end
    local rpm=(state.disabled or state.waterDisabled) and 0
      or (850+4450*math.max(0,math.min(1,state.throttle or 0)))*math.max(0,math.min(1,state.powerFactor or 0))*state.damageEngineRpmFactor
    return P.length(state.vel),0,0,0,0,0,0,rpm,0,0,0
  end
  function M.getTrafficDebugCar()
    if not state then return nil end
    local car=collision.getDebugCar(chosenModel,renderPose)
    if car then car.disabled=state.disabled==true or state.waterDisabled==true end
    return car
  end
  M.eachGrabSupport=collision.eachGrabSupport
function M.getGrabPhysicsState() return state end
function M.getDestructionVfxTarget()
      if not state or not geometry then return nil end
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
    local ok=collision.applyResponse(...)
    if ok then stableRest.wake(state);renderPose=nil end
    return ok
  end
  function M.isWaterDisabled() return state and state.waterDisabled==true end
  function M.getManagerStatus()
    return {model=chosenModel,active=state~=nil,waterDisabled=state and state.waterDisabled==true,disabled=state and state.disabled==true,cameraEnabled=camera.enabled,
      visualMode=rendered and rendered.mode or 'none',
      visualObjects=rendered and 1 or 0,visualError=errorText}
  end
  function M.isAircraftAileronPart(name)
    return rendered and visuals.isAileronPart(rendered,name) or false
  end
  function M.canDetachAircraftPart(name)
    return rendered and visuals.canDetachStructuralPart(rendered,name) or false
  end
  local function syncWaterCollision()
    local shape=collision.getActiveWaterCollision()
    if state and shape then
      state.waterShape=shape
      waterEffects.setShape('plane',instanceId,shape)
    end
  end
  function M.setDisabledRockstarPrimitives(sphereMask,faceMask)
    local ok=collision.setDisabledRockstarPrimitives(sphereMask,faceMask)
    if ok then syncWaterCollision() end
    return ok
  end
  function M.setDisabledRockstarSphereIndices(mask)
    local ok=collision.setDisabledRockstarSphereIndices(mask)
    if ok then syncWaterCollision() end
    return ok
  end
  function M.setDetachedAircraftParts(parts)
    if not rendered or not state then return false end
    visuals.setDetachedStructuralParts(rendered,parts)
    state.waterLandingSupportLost=collision.setDetachedRigidParts(parts)
    local count=0
    for _ in pairs(parts or {}) do count=count+1 end
    -- Progressive generic loss of lifting/control effectiveness; flight state and
    -- original mass and collision response remain GELua-owned.
    local detachedWingCount=0
    for name in pairs(parts or {}) do
      if tostring(name):lower():find('wing',1,true) then
        detachedWingCount=detachedWingCount+1
      end
    end
    state.detachedStructuralCount=detachedWingCount
    local leftWing,rightWing,tail=false,false,false
    local rudderLost=false
    local leftAileron,rightAileron=false,false
    for name in pairs(parts or {}) do
      local lower=tostring(name):lower()
      local row=rendered.structuralMeshes and rendered.structuralMeshes[name]
      local x=row and row.pivot and row.pivot.x
      if x==nil then
        for _,a in ipairs(rendered.attachments or {}) do
          if a.name==lower and a.pivot then x=a.pivot.x;break end
        end
      end
      x=x or 0
      if lower:find('wing',1,true) then
        if x>.35 then leftWing=true elseif x<-.35 then rightWing=true end
      end
      if lower:find('aileron',1,true) or (rendered and visuals.isAileronPart(rendered,name)) then
        if x>.35 then leftAileron=true elseif x<-.35 then rightAileron=true end
      end
      if lower:find('tail',1,true) or lower:find('elevator',1,true)
          or lower:find('horiz',1,true) then tail=true end
      if lower:find('tail',1,true) or lower:find('rudder',1,true)
          or lower:find('vertical',1,true) or lower:find('fin',1,true) then rudderLost=true end
    end
    state.damageLeftWing=leftWing
    state.damageRightWing=rightWing
    state.damagePitchControlLost=tail
    state.damageYawControlLost=rudderLost
    -- Both wheel visuals and the tire solver derive detachment from the same
    -- authored structural parent. Only restore wheel contacts that were broken
    -- by structural detachment, never previously damaged landing gear.
    local newGear=visuals.getDetachedGearSlots(rendered,parts)
    state.brokenLandingWheels=state.brokenLandingWheels or {}
    state.structuralWingGearBreaks=state.structuralWingGearBreaks or {}
    for slot in pairs(newGear) do
      if not state.structuralWingGearBreaks[slot] then
        state.structuralWingGearBreaks[slot]=state.brokenLandingWheels[slot] and 'prebroken' or 'structure'
      end
      state.brokenLandingWheels[slot]=true
    end
    for slot,reason in pairs(state.structuralWingGearBreaks) do
      if not newGear[slot] then
        if reason=='structure' and not (state.structuralTailWheelBreaks and state.structuralTailWheelBreaks[slot]) then state.brokenLandingWheels[slot]=nil end
        state.structuralWingGearBreaks[slot]=nil
      end
    end
    -- Some GTA aircraft have more than one aileron-shaped section per wing.
    -- Stunt's misc_a/misc_b and the named aileron_l/r are separate physical
    -- meshes. Damage to one surface must not erase the other surface's
    -- remaining aerodynamic authority.
    local totals={0,0};local lost={0,0};local seen={}
    for _,a in ipairs(rendered.attachments or {}) do
      if a.role=='aileron' and not seen[a.name] then
        seen[a.name]=true
        local side=(a.pivot and a.pivot.x or 0)>.35 and 1 or 2
        totals[side]=totals[side]+1
        if parts and (parts[a.name] or (a.fragmentParent and parts[a.fragmentParent])) then
          lost[side]=lost[side]+1
        end
      end
    end
    local leftFraction=leftWing and 1 or (totals[1]>0 and lost[1]/totals[1] or (leftAileron and 1 or 0))
    local rightFraction=rightWing and 1 or (totals[2]>0 and lost[2]/totals[2] or (rightAileron and 1 or 0))
    state.damageAileronFractionLeft=leftFraction
    state.damageAileronFractionRight=rightFraction
    state.damageAileronLeft=leftFraction>=.999
    state.damageAileronRight=rightFraction>=.999
    -- Extra Beagle wing control surfaces are not undercarriage. Their loss
    -- removes the corresponding supplementary pitch-control contribution,
    -- without treating the whole tail as missing or affecting taxi steering.
    local auxTotal,auxLost=0,0
    local auxSeen={}
    for _,a in ipairs(rendered.attachments or {}) do
      if a.role=='auxiliaryPitch' and not auxSeen[a.name] then
        auxSeen[a.name]=true
        auxTotal=auxTotal+1
        if parts and (parts[a.name] or (a.fragmentParent and parts[a.fragmentParent])) then
          auxLost=auxLost+1
        end
      end
    end
    state.damageAuxPitchFraction=auxTotal>0 and auxLost/auxTotal or 0
    state.hasAuxPitchSurfaces=auxTotal>0
    -- Powered propeller meshes are uniquely named DFF parts. Moving_prop is
    -- only a blur/LOD representation, never a second engine. The static
    -- source is considered lost when its own piece or structural parent goes.
    local props,alive,left,right,liveLeft,liveRight={},{},0,0,0,0
    local nozzleLost=false
    for _,a in ipairs(rendered.attachments or {}) do
      if a.role=='vtolNozzle' and parts and (parts[a.name] or (a.fragmentParent and parts[a.fragmentParent])) then
        nozzleLost=true
      end
      if a.role=='propeller' and a.name and not props[a.name] then
        local x=a.pivot and a.pivot.x or 0
        local exists=not (parts and (parts[a.name] or (a.fragmentParent and parts[a.fragmentParent])))
        props[a.name]=true
        alive[a.name]=exists
        if x>.30 then left=left+1;if exists then liveLeft=liveLeft+1 end
        elseif x<-.30 then right=right+1;if exists then liveRight=liveRight+1 end end
      end
    end
    local total=0;local surviving=0
    for name in pairs(props) do total=total+1;if alive[name] then surviving=surviving+1 end end
    -- Jet engines or models without a powered static prop keep their normal
    -- power source. No generic loss-of-thrust penalty is applied to jets.
    -- Either detached VTOL nozzle cuts all propulsion, including vertical assistance.
    state.damagePropThrustFactor=nozzleLost and 0 or (total>0 and surviving/total or 1)
    state.damagePropYawBias=(total>1 and left>0 and right>0)
      and (liveRight/total-liveLeft/total) or 0
    state.damagePropellerCount=total-surviving
    -- Tailwheel steering is classified from the original DFF wheel layout.
    -- Its structural rear supports fail with rear tail, not with elevators.
    state.structuralTailWheelBreaks=state.structuralTailWheelBreaks or {}
    if rudderLost then
      for _,slot in ipairs(collision.getTailGearSlots()) do
        if state.structuralTailWheelBreaks[slot]==nil then
          state.brokenLandingWheels=state.brokenLandingWheels or {}
          state.structuralTailWheelBreaks[slot]=state.brokenLandingWheels[slot] and 'prebroken' or 'tail'
        end
        state.brokenLandingWheels[slot]=true
      end
    else
      for slot,source in pairs(state.structuralTailWheelBreaks) do
        if source=='tail' and state.brokenLandingWheels and not (state.structuralWingGearBreaks and state.structuralWingGearBreaks[slot]) then state.brokenLandingWheels[slot]=nil end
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
  if state then state.brokenLandingWheels={};state.structuralTailWheelBreaks={};state.structuralWingGearBreaks={} end
  return true
end
function M.getFragmentDependentMeshes(name)
    local children=rendered and visuals.getFragmentDependentMeshes(rendered,name) or {}
    local lower=tostring(name or ''):lower()
    if lower=='rear_tail' or lower=='tail_boom' then
      local tailSlots={}
      for _,slot in ipairs(collision.getTailGearSlots()) do tailSlots[slot]=true end
      for _,a in ipairs(rendered and rendered.attachments or {}) do
        if a.wheelSlot and tailSlots[a.wheelSlot] and a.mesh then
          children[#children+1]={mesh=a.mesh,pivot=a.pivot,name='tail_gear_'..tostring(a.name)}
        end
      end
    end
    return children
  end
function M.createFragmentExperimentMesh(part,pivot)
    if not rendered then return nil,false end
    -- Preserve the full tuple (existing mesh, prebuilt flag, original pivot).
    -- `return rendered and fn()` truncates multiple return values in Lua.
    return visuals.createDebrisMesh(rendered,part,pivot)
  end
  function M.placeFragmentExperimentMesh(mesh,pos,right,forward,up)
    return visuals.placeDebrisMesh(mesh,pos,right,forward,up)
  end
  function M.getStructuralDebugSource()
    if not state or not asset then return nil end
    return {path=asset.dae,descriptor=asset.descriptor,pose=renderPose or state,spheres=geometry and geometry.collision and geometry.collision.spheres,faces=geometry and geometry.collision and geometry.collision.faces,velocity=state.vel,angularVelocity=state.angVel}
  end
  function M.getEngineRegionPose() return renderPose or state end
  function M.getSoundState(useRenderPose)
    return (useRenderPose and renderPose) or state,asset and asset.descriptor,audioPropeller and audioPropeller.spinRate
  end
  function M.getSnapshot()
    local s=P.snapshot(state)
    s.model=chosenModel;s.pair=chosenModel
    s.baseHandlingLine=M.getBaseHandlingLine()
    s.flyingHandlingLine=M.getFlyingHandlingLine()
    s.cameraEnabled=camera.enabled;s.cameraError=camera.error
    s.visualMode=rendered and rendered.mode or 'none'
    s.contactPhysics=collision.status()
    s.ticks=ticks;s.droppedTicks=dropped;s.debug=debug
    s.error=errorText;s.catalog=M.catalog()
    s.source=asset and asset.base
    s.wheelCount=geometry and geometry.wheelCount or 0
    s.sourceWheelCount=geometry and geometry.sourceWheelCount or 0
    s.provisional=true
    return s
  end
  return M
end
local singleton=makeInstance(0)
function singleton.new(id)
  if not id or id<1 then error('GELua.new airplane requires unique positive ID') end
  return makeInstance(id)
end
return singleton
