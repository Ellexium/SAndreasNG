local handlingId=require('envTraffic/manual/handlingId')
-- One instance per GELua hovercraft. Temporary handling pairs and geometry are
-- injected by separate providers; no model-specific data is stored here.
local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error('GELua hovercraft ID must be nonnegative') end
  local M={}
local sharedSpawnBasis=require("envTraffic/manual/spawnBasis")
local cameraAttachment=require("envTraffic/manual/cameraAttachment")
local source2DFX=require('envTraffic/presentation/source2DFXLights')
  local P=require('envTraffic/physics/hovercraftPhysics')
  local keys=require('envTraffic/manual/aircraftInput')
  local aircraftAssets=require('envTraffic/catalog/aircraftAssets')
  local collisionFactory=require('envTraffic/manual/hovercraftCollision')
  local collision=instanceId>0 and collisionFactory.new(instanceId) or collisionFactory
  local visuals=require('envTraffic/presentation/aircraftVisual')
  local terra=require('envTraffic/bridge/terraEnvironment')
  local wash=require('envTraffic/presentation/heliRotorWash')
  local trailKey='hovercraft_'..instanceId
  local waterSfx=require('envTraffic/audio/customVehicleSfx')
  local DT=1/50
  local MAX_STEPS=8
  local state,rendered,geometry,renderPose=nil,nil,nil,nil
  local asset,fan=nil,nil
  local chosenModel=nil
  local baseLine,flightLine=nil,nil
  local errorText=nil
  local accumulator,ticks,dropped=0,0,0
  local held=keys.new('plane')
  local camera={enabled=false,prevFree=false,prevName=nil,error=nil}

  local debug=false
  local driverFocusState={moveSpeed={x=0,y=0,z=0}}
  local driverFocusBody={id='player',isPlayerProxy=true,category='manualHovercraft',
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
    source2DFX.hide(trailKey)
    collision.suspendForMission()
    wash.suspendTrail(trailKey)
    waterSfx.releaseWaterMotion(trailKey)
  end
  require('envTraffic/presentation/sceneFolders').setMissionDormant(rendered.owner,value)
end

function M.destroy()
    restoreCamera()
    source2DFX.release(trailKey)
    wash.releaseTrail(trailKey)
    waterSfx.releaseWaterMotion(trailKey)
    if rendered then visuals.destroy(rendered) end
    rendered=nil;state=nil;geometry=nil;renderPose=nil;asset=nil;fan=nil
    collision.reset()
    accumulator=0;ticks=0;dropped=0;held=keys.new('plane')
    return true
  end
  function M.catalog() return aircraftAssets.catalog('hovercraft') end
  function M.setModel(model)
    model=tostring(model or ''):lower():match('^%s*(.-)%s*$')
    local definition,why=aircraftAssets.resolve('hovercraft',model)
    if not definition then errorText=why;return false,why end
    if state then return false,'Delete or respawn before changing the active model' end
    if chosenModel~=model then baseLine=nil;flightLine=nil end
    chosenModel=model
    errorText=nil
    return true
  end
  function M.getModel() return chosenModel end
  function M.getBaseHandlingLine()
    local a=asset or (chosenModel and aircraftAssets.resolve('hovercraft',chosenModel))
    return baseLine or (a and (a.descriptor.handling or {}).rawLine) or ''
  end
  function M.getFlyingHandlingLine()
    local a=asset or (chosenModel and aircraftAssets.resolve('hovercraft',chosenModel))
    return flightLine or (a and (a.descriptor.flyingHandling or {}).rawLine) or ''
  end
  function M.setHandlingLines(base,flight)
    local b,h,why=P.parsePair(base,flight)
    if not b then errorText=why;return false,why end
    local a=asset or (chosenModel and aircraftAssets.resolve('hovercraft',chosenModel))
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
        errorText='No hovercraft vehicle.json files found in /EnvTraffic_Hovercraft/. Install the converted aircraft assets.'
        return false,errorText
      end
      chosenModel=list[1]
    end
    M.destroy()
    local ok,err=require('envTraffic/presentation/daeVisual').withBuildParts(function()
      local a,why=aircraftAssets.resolve('hovercraft',chosenModel,true)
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
      local obj,visualError=visuals.create(a)
      if not obj then error('Catalog aircraft visual: '..tostring(visualError)) end
      rendered=obj
      visuals.configureSkirt(rendered,g)
      for _,part in ipairs(obj.attachments) do
        if part.role=='propeller' then fan=part;break end
      end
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
      source2DFX.prepare(trailKey,a.descriptor,obj.owner);asset=a;geometry=g
      local pos,forward=spawnBasis(placement)
      state=P.newState(pos,forward,b,h)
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
      visuals.update(rendered,state)
      local trailOK,trailWhy=wash.prepareTrail(trailKey,rendered)
      if not trailOK then log('W','EnvTrafficHovercraft','Surface trail: '..tostring(trailWhy)) end
    end)
    if not ok then
      errorText=tostring(err)
      log('E','EnvTraffichovercraft','Spawn: '..errorText)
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
    renderPose=nil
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
    state.throttle=0
    state.inputs={throttleUp=0,throttleDown=0,pitch=0,roll=0,yaw=0}
    state.filtered={pitch=0,roll=0,yaw=0}
    local ok,err=collision.configure(geometry,state)
    if not ok then return false,err end
    wash.suspendTrail(trailKey)
    waterSfx.releaseWaterMotion(trailKey)
    accumulator=0;renderPose=nil
    if rendered then visuals.resetHovercraftMotion(rendered);visuals.update(rendered,state) end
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
    state.vel=P.v(0,0,0);state.angVel=P.v(0,0,0)
    state.grounded=false
    local ok,why=collision.configure(geometry,state)
    if not ok then return false,why end
    wash.suspendTrail(trailKey)
    waterSfx.releaseWaterMotion(trailKey)
    accumulator=0;renderPose=nil
    visuals.resetHovercraftMotion(rendered)
    visuals.update(rendered,state)
    return true
  end
  function M.getResetPose()
    return geluaPose.capture(state)
  end
  function M.resetPhysics(home)
    if not state or not rendered then return false,'No active hovercraft to reset' end
    local old=state
    keys.clear(held,old,'plane')
    local fresh=P.newState(home.pos,home.forward,old.baseHandling,old.handling)
    geluaPose.apply(P,fresh,home)
    state=fresh
    local ok,why=collision.configure(geometry,state)
    if not ok then
      state=old
      return false,why
    end
    wash.suspendTrail(trailKey)
    waterSfx.releaseWaterMotion(trailKey)
    accumulator=0;renderPose=nil
    visuals.resetHovercraftMotion(rendered)
    visuals.update(rendered,state)
    errorText=nil
    return true
  end
  function M.releaseControls() keys.clear(held,state,'plane') end
  function M.setKey(name,down)
    if not state then return false end
    local amount=down==true and 1 or (tonumber(down) or 0)

    if not keys.set(held,name,amount) then return false end
    return keys.apply(held,state,'plane')
  end
  function M.estimateStraightLinePerformance()
    return require('envTraffic/physics/dragPerformance').estimate(P,state,'hovercraft')
  end
  function M.setInput(name,value) return P.setInput(state,name,value) end
  function M.setDisabled(value)
    if state then
      local disabled=value==true
      if state.disabled~=disabled then
        state.disabled=disabled
        state.powerRampElapsed=0
        state.powerFactor=0
        renderPose=nil
      end
    end
    return true
  end
  function M.setDebug(on) debug=on==true;return debug end
  function M.onUpdate(dt,_,_,grab)
    if not state then return end
    dt=clamp(tonumber(dt) or 0,0,0.5)
    -- Probe only this instantiated hovercraft at low cadence; surface skimming is not flooding.
    state._waterCheckClock=(state._waterCheckClock or 0)+dt
    if state._waterCheckClock>=.2 then
      local elapsed=state._waterCheckClock
      state._waterCheckClock=0
      local p=state.pos
      local top=p.z+math.max(.6,(geometry.upper[3] or 1)*.4)
      local surface=terra.waterSurfaceAt(p.x,p.y,top)
      if surface and surface>top+.35 then
        state._deepWaterSeconds=(state._deepWaterSeconds or 0)+elapsed
        if state._deepWaterSeconds>1.2 then state.waterDisabled=true end
      else
        state._deepWaterSeconds=0
        state.waterDisabled=false
      end
    end
    accumulator=accumulator+dt;renderPose=nil
    local count=0
    while accumulator>=DT and count<MAX_STEPS do
      P.beginStep(state,DT)
      collision.preStep(DT)
      local probe=collision.forensics()
      local preFlightVel=probe and {state.vel.x,state.vel.y,state.vel.z}
      local preFlightAngular=probe and {state.angVel.x,state.angVel.y,state.angVel.z}
      local preFlightPos=probe and {state.pos.x,state.pos.y,state.pos.z}
      if grab then grab.apply(state,grab,DT) end
      P.step(state,DT)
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
            angleOfAttack=state.debug and state.debug.angleOfAttack}}
      end
      collision.postStep(DT)
      local v=state.vel
      waterSfx.waterMotionTick(trailKey,state,math.sqrt(v.x*v.x+v.y*v.y),
        state.waterDisabled and 0 or collision.waterWetFraction(),DT,.25)
      visuals.stepHovercraftMotion(rendered,state,collision.skirtSupports(),DT)
      ticks=ticks+1;count=count+1;accumulator=accumulator-DT
    end
    if accumulator>=DT then
      local missing=math.floor(accumulator/DT)
      dropped=dropped+missing;accumulator=accumulator-missing*DT
    end
  end
  function M.onPreRender(realDt,simDt)
    if not state or not rendered then return end
    renderPose=P.predict(state,accumulator)
    visuals.update(rendered,renderPose,collision.visualWheelState(),simDt)
    collision.presentScrape(renderPose)
    waterSfx.waterMotionPresentation(trailKey,renderPose)
    wash.presentTrail(trailKey,renderPose,simDt,collision.trailSources())
    source2DFX.update(trailKey,renderPose,0,simDt,not (state.disabled or state.waterDisabled),nil)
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
  function M.getPauseHighlightGeometry()
    return renderPose or state,asset and asset.descriptor.geometry
  end
  function M.getCameraTarget(viewOnly)
    if not state or (not viewOnly and not camera.enabled) then return nil end
    local p=renderPose or P.predict(state,accumulator)
    return {active=true,instanceId=instanceId,kind='envTrafficCatalogHovercraft',pos=p.pos,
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
    s.pos=state.pos;s.forward=state.forward;s.right=state.right;s.up=state.up
    s.moveSpeed.x=state.vel.x/50;s.moveSpeed.y=state.vel.y/50;s.moveSpeed.z=state.vel.z/50
    return driverFocusBody
  end
  function M.getFuelLoad() return state and (math.abs(state.throttle or 0)) or 0 end
function M.getHudTelemetry()
    if not state then return 0,0,0,0,0,0,0,0,0,0,0,0 end
    return P.length(state.vel),0,0,0,0,0,0,0,0,0,0,0
  end
  function M.getTrafficDebugCar()
    if not state then return nil end
    local car=collision.getDebugCar(chosenModel,renderPose)
    if car then car.disabled=state.disabled==true or state.waterDisabled==true end
    return car
  end
  function M.getGrabPhysicsState() return state end
function M.getDestructionVfxTarget()
      if not state or not geometry then return nil end
      return renderPose or state,geometry.collision
    end
function M.getCollisionBridgeState()
    if not state then return nil end
    local packet=collision.snapshot()
    if packet then packet.entityId=instanceId end
    return packet
  end
  function M.applyTrafficCollisionResponse(...)
    local ok=collision.applyResponse(...)
    if ok then renderPose=nil end
    return ok
  end
  function M.isWaterDisabled() return state and state.waterDisabled==true end
  function M.getManagerStatus()
    return {model=chosenModel,active=state~=nil,waterDisabled=state and state.waterDisabled==true,cameraEnabled=camera.enabled,
      visualMode=rendered and rendered.mode or 'none',
      visualObjects=rendered and 1 or 0,visualError=errorText}
  end
  function M.getSoundState(useRenderPose)
    -- The renderer owns the fan's actual angular speed. Missing external fan meshes have no animation.
    return (useRenderPose and renderPose) or state,fan and fan.spinRate or 0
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
    s.provisional=true -- native ordinary-path integration candidate
    return s
  end
  return M
end
local singleton=makeInstance(0)
function singleton.new(id)
  if not id or id<1 then error('GELua.new hovercraft requires unique positive ID') end
  return makeInstance(id)
end
return singleton
