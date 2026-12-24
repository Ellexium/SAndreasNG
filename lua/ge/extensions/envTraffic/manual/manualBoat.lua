local handlingId=require('envTraffic/manual/handlingId')
-- One instance per GELua boat. Temporary handling pairs and geometry are
-- injected by separate providers; no model-specific data is stored here.
local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error('GELua boat ID must be nonnegative') end
  local M={}
local sharedSpawnBasis=require("envTraffic/manual/spawnBasis")
local cameraAttachment=require("envTraffic/manual/cameraAttachment")
local source2DFX=require('envTraffic/presentation/source2DFXLights')
  local P=require('envTraffic/physics/boatPhysics')
  local boatSfx=require('envTraffic/audio/customVehicleSfx')
  local keys=require('envTraffic/manual/boatKeyboard')
  local boatAssets=require('envTraffic/catalog/boatAssets')
  local collisionFactory=require('envTraffic/manual/boatCollision')
  local collision=instanceId>0 and collisionFactory.new(instanceId) or collisionFactory
  local visuals=require('envTraffic/presentation/boatVisual')
  local boatParticles=require('envTraffic/presentation/boatParticles')
  local terra=require('envTraffic/bridge/terraEnvironment')
  local DT=1/30
  local MAX_STEPS=5
  local state,rendered,geometry,renderPose=nil,nil,nil,nil
  local asset=nil
  local chosenModel=nil
  local baseLine,boatLine=nil,nil
  local errorText=nil
  local accumulator,ticks,dropped=0,0,0
  local held=keys.new()
  local damageDisabled=false
  local ignitionEnabled=true
  local camera={enabled=false,prevFree=false,prevName=nil,error=nil}
  local debug=false
  local driverFocusState={moveSpeed={x=0,y=0,z=0}}
  local driverFocusBody={id='player',isPlayerProxy=true,category='manualBoat',
    halfWidth=0,frontExtent=0,rearExtent=0,state=driverFocusState}
  local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
  local geluaPose=require('envTraffic/manual/geluaPose')
local function spawnBasis(placement)
  return sharedSpawnBasis.resolve(P,instanceId,terra.getSurfaceHeightBelow,12,7,6,65,2,2.0,placement)
end
  local function restoreCamera(nativeOwnsCamera)
  if not camera.enabled then return end
  keys.clear(held,state)
  cameraAttachment.restore(camera,nativeOwnsCamera)
end
  function M.setCameraEnabled(enabled)
    if not enabled then restoreCamera();camera.error=nil;return true end
    if camera.enabled then return true end
    if not state then camera.error='Spawn a boat before attaching';return false,camera.error end
  local ok,err=cameraAttachment.attach(camera,'SAndreas Orbit camera support is unavailable','BeamNG camera API is unavailable')
  if not ok then return false,err end
    return true
  end
  function M.setMissionDormant(value)
  if value then
    M.releaseControls()
    M.onPlayerVehicleSwitched(true)
    source2DFX.hide("boat_"..tostring(instanceId))
    boatParticles.suspend(instanceId)
    boatSfx.releaseBoat(instanceId)
    boatSfx.releaseWaterMotion('disabled_boat_'..instanceId)
    collision.suspendForMission()
  end
  require('envTraffic/presentation/sceneFolders').setMissionDormant(rendered.owner,value)
end

function M.destroy()
    boatSfx.releaseBoat(instanceId)
    boatSfx.releaseWaterMotion('disabled_boat_'..instanceId)
    boatParticles.release(instanceId)
    restoreCamera()
    source2DFX.release("boat_"..tostring(instanceId))
    if rendered then visuals.destroy(rendered) end
    rendered=nil;state=nil;geometry=nil;renderPose=nil;asset=nil
    collision.reset()
    accumulator=0;ticks=0;dropped=0;held=keys.new();damageDisabled=false;ignitionEnabled=true
    return true
  end
  function M.catalog() return boatAssets.catalog() end
  function M.setModel(model)
    model=tostring(model or ''):lower():match('^%s*(.-)%s*$')
    local definition,why=boatAssets.resolve(model)
    if not definition then errorText=why;return false,why end
    if state then return false,'Delete or respawn before changing the active model' end
    if chosenModel~=model then baseLine=nil;boatLine=nil end
    chosenModel=model
    errorText=nil
    return true
  end
  function M.getModel() return chosenModel end
  function M.getBaseHandlingLine()
    local a=asset or (chosenModel and boatAssets.resolve(chosenModel))
    return baseLine or (a and (a.descriptor.handling or {}).rawLine) or ''
  end
  function M.getBoatHandlingLine()
    local a=asset or (chosenModel and boatAssets.resolve(chosenModel))
    return boatLine or (a and (a.descriptor.boatHandling or {}).rawLine) or ''
  end
  function M.setHandlingLines(base,boat)
    local b,h,why=P.parsePair(base,boat)
    if not b then errorText=why;return false,why end
    local a=asset or (chosenModel and boatAssets.resolve(chosenModel))
    if not chosenModel or not a then return false,'Select a boat before setting handling lines' end
    local valid,reason=handlingId.check(b,a.descriptor,chosenModel,'Base handling')
    if not valid then return false,reason end
    valid,reason=handlingId.check(h,a.descriptor,chosenModel,'Boat handling')
    if not valid then return false,reason end
    if state then P.setPair(state,b,h) end
    baseLine,boatLine=base,boat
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
        errorText='No boat vehicle.json files found in /EnvTraffic_Boats/. Install the converted boat assets.'
        return false,errorText
      end
      chosenModel=list[1]
    end
    M.destroy()
    local ok,err=pcall(function()
      local a,why=boatAssets.resolve(chosenModel,true)
      if not a then error(why) end
      a.instanceId=instanceId
      a.customColors=selectedPaintColors
      a.customFinish=selectedPaintFinish
      local b,h,parseWhy=P.parsePair(baseLine or a.descriptor.handling.rawLine,
        boatLine or a.descriptor.boatHandling.rawLine)
      if not b then error(parseWhy) end
      local valid,idReason=handlingId.check(b,a.descriptor,chosenModel,'Base handling')
      if not valid then error(idReason) end
      valid,idReason=handlingId.check(h,a.descriptor,chosenModel,'Boat handling')
      if not valid then error(idReason) end
      local g,geometryError=boatAssets.geometry(a)
      if not g then error(geometryError) end
      local obj,visualError=visuals.create(a)
      if not obj then error('Catalog boat visual: '..tostring(visualError)) end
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
      source2DFX.prepare("boat_"..tostring(instanceId),a.descriptor,obj.owner);asset=a;geometry=g
      local pos,forward=spawnBasis(placement)
      -- When spawned over water, position the keel near the surface instead
      -- of several metres up. Water detection remains Terra-owned.
      local surface=terra.waterSurfaceAt(pos.x,pos.y,pos.z-(placement and 4 or 6))
      if surface then pos.z=surface+geometry.bottomExtent*.68 end
      state=P.newState(pos,forward,b,h,geometry)
      local particleOK,particleErr=boatParticles.prepare(instanceId,geometry)
      if not particleOK then
        log('W','EnvTrafficBoatParticles',tostring(particleErr))
      end
        local contactOK,contactWhy=collision.configure(geometry,state)
      if not contactOK then error('Boat collision: '..tostring(contactWhy)) end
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
    end)
    if not ok then
      errorText=tostring(err)
      log('E','EnvTrafficboat','Spawn: '..errorText)
      M.destroy()
      return false,errorText
    end
    errorText=nil
    return true
  end
  -- F7 uses the same camera-position and horizontal heading acquisition as cars.
  -- Reinitialize collision history so previous-world pose cannot sweep between
  -- the original and teleported positions and inject a spurious impulse.
  function M.dropAtCamera(position,forward)
    if not state or not geometry then return false,'Spawn a boat first' end
    local p,f,why=require('envTraffic/manual/carCamera').getPlacement(state.forward,position,forward)
    if not p then return false,why end
    keys.clear(held,state)
    state.pos=P.v(p.x,p.y,p.z)
    state.prevPos=P.v(p.x,p.y,p.z)
    state.forward=P.unit(P.v(f.x,f.y,0))
    state.right=P.unit(P.v(state.forward.y,-state.forward.x,0))
    state.up=P.v(0,0,1)
    state.vel=P.v(0,0,0);state.angVel=P.v(0,0,0)
    state.grounded=false;state.lastCollision='none'
    P.resetControls(state)
    state.previousForwardSpeed=nil
    state.capsized=false
    local ok,err=collision.configure(geometry,state)
    if not ok then return false,err end
    accumulator=0;renderPose=nil
    if rendered then visuals.update(rendered,state) end
    state.sleeping=false;state.beachContactSeconds=0
    state.beachIdleSeconds=0;state.beachDamping=0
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
    state.sleeping=false;state.beachContactSeconds=0
    state.beachIdleSeconds=0;state.beachDamping=0
    state.vel=P.v(0,0,0);state.angVel=P.v(0,0,0)
    state.grounded=false
    local ok,why=collision.configure(geometry,state)
    if not ok then return false,why end
    accumulator=0;renderPose=nil
    visuals.update(rendered,state)
    return true
  end
  function M.getResetPose()
    return geluaPose.capture(state)
  end
  function M.resetPhysics(home)
    if not state or not rendered then return false,'No active boat to reset' end
    local old=state
    keys.clear(held,old)
    local fresh=P.newState(home.pos,home.forward,old.baseHandling,old.handling,geometry)
    geluaPose.apply(P,fresh,home)
    state=fresh
    local ok,why=collision.configure(geometry,state)
    if not ok then
      state=old
      return false,why
    end
    accumulator=0;renderPose=nil
    visuals.update(rendered,state)
    errorText=nil
    return true
  end
  function M.releaseControls() keys.clear(held,state) end
  function M.setKey(name,down)
    if not state then return false end
    local pressed=down==true or (tonumber(down) or 0)>0.5
    if pressed and not camera.enabled then return false end
    if not keys.set(held,name,pressed) then return false end
    return keys.apply(held,state)
  end
  function M.estimateStraightLinePerformance()
    return require('envTraffic/physics/dragPerformance').estimate(P,state,'boat')
  end
  function M.setInput(name,value) return P.setInput(state,name,value) end
  function M.getActiveVehicleDefinition() return asset and asset.descriptor end
  function M.getSoundPosition(render)
    local pose=render and renderPose or state
    return pose and pose.pos
  end
  function M.setDisabled(value)
    damageDisabled=value==true
    if state then state.disabled=damageDisabled or not ignitionEnabled end
    return true
  end
  function M.isIgnitionEnabled() return ignitionEnabled end
  function M.setIgnitionEnabled(value)
    ignitionEnabled=value==true
    if state then state.disabled=damageDisabled or not ignitionEnabled end
    return true
  end
  function M.setDebug(on) debug=on==true;return debug end
  function M.onUpdate(dt,_,_,grab)
    if not state then return end
    dt=clamp(tonumber(dt) or 0,0,0.5)
    accumulator=accumulator+dt;renderPose=nil
    local entryStrength=0
    local count=0
    while accumulator>=DT and count<MAX_STEPS do
      -- Capture the actual rising immersion across each physics substep.
      -- A bounce can remain wet, so a dry/wet transition misses its landing.
      local previousImmersion=state.debug.immersion
      local descent=math.max(0,-state.vel.z)
      if grab then
        state.sleeping=false;state.beachContactSeconds=0;state.beachIdleSeconds=0;state.beachDamping=0
      end
      collision.preStep(DT)
      if grab then grab.apply(state,grab,DT) end
      P.step(state,DT)
      local immersed=state.debug.immersion or 0
      if immersed>.96 then
        state._deepWaterSeconds=(state._deepWaterSeconds or 0)+DT
        if state._deepWaterSeconds>1.5 then state.waterDisabled=true end
      elseif immersed<.73 then
        state._deepWaterSeconds=0;state.waterDisabled=false
      end
      collision.postStep(DT)
      boatParticles.physicsObserve(instanceId,state,DT)
      local immersionRise=state.debug.immersion-previousImmersion
      if descent>0.55 and immersionRise>0.003 then
        local impact=math.min(1,descent*0.12+immersionRise*6)
        if impact>entryStrength then entryStrength=impact end
      end
      ticks=ticks+1;count=count+1;accumulator=accumulator-DT
    end
    if count>0 then
      state.audioEntryStrength=entryStrength
      local off=state.disabled or state.waterDisabled
      boatSfx.boatTick(state,instanceId,count*DT)
      boatParticles.observe(instanceId,state,count*DT)
      if off then
        local v=state.vel
        local speed=math.sqrt(v.x*v.x+v.y*v.y+v.z*v.z)
        boatSfx.waterMotionTick('disabled_boat_'..instanceId,state,speed,
          state.debug.immersion or 0,count*DT)
      else
        boatSfx.releaseWaterMotion('disabled_boat_'..instanceId)
      end
    end
    if accumulator>=DT then
      local missing=math.floor(accumulator/DT)
      dropped=dropped+missing;accumulator=accumulator-missing*DT
    end
  end
  function M.onPreRender(realDt,simDt)
    if not state or not rendered then return end
    renderPose=P.predict(state,accumulator)
    visuals.update(rendered,renderPose,simDt)
    source2DFX.update("boat_"..tostring(instanceId),renderPose,0,simDt,not (state.disabled or state.waterDisabled),nil)
    boatSfx.boatPresentation(renderPose,instanceId)
    boatSfx.waterMotionPresentation('disabled_boat_'..instanceId,renderPose)
    boatParticles.present(instanceId,renderPose,simDt)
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
    return {active=true,instanceId=instanceId,kind='envTrafficCatalogBoat',pos=p.pos,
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
    if not asset then return nil,nil,nil end
    local anchors={propellers={},engines={}}
    for _,frame in ipairs(asset.descriptor.boatFrames or {}) do
      local name=tostring(frame.sourceFrame or ''):lower()
      local v=frame.pivotBeam
      if type(v)=='table' and tonumber(v[1]) and tonumber(v[2]) and tonumber(v[3]) then
        if name:match('^fan%d*$') or name:match('^static_fan%d*$') or
            name:match('^static_prop%d*$') or name:match('^propeller%d*$') then
          anchors.propellers[#anchors.propellers+1]={x=tonumber(v[1]),y=tonumber(v[2]),z=tonumber(v[3])}
        end
      end
    end
    return (useRenderPose and renderPose) or state,asset.descriptor,anchors
  end
  function M.getSnapshot()
    local s=P.snapshot(state)
    s.model=chosenModel;s.pair=chosenModel
    s.baseHandlingLine=M.getBaseHandlingLine()
    s.boatHandlingLine=M.getBoatHandlingLine()
    s.cameraEnabled=camera.enabled;s.cameraError=camera.error
    s.visualMode=rendered and rendered.mode or 'none'
    s.contactPhysics=collision.status()
    s.ticks=ticks;s.droppedTicks=dropped;s.debug=debug
    s.error=errorText;s.catalog=M.catalog()
    s.source=asset and asset.base
    s.provisional=true
    return s
  end
  return M
end
local singleton=makeInstance(0)
function singleton.new(id)
  if not id or id<1 then error('GELua.new boat requires unique positive ID') end
  return makeInstance(id)
end
return singleton
