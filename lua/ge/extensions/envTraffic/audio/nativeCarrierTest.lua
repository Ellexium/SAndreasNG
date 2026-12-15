-- Per-vehicle native audio carrier: independent host per GELua instance.
-- Intentionally isolated: NO EnvTraffic fleet scans, worker modifications, audio assets,
-- or background JBeam pool. Expand only after the sound can be heard in-game.
local function makeInstance(ownerId)
ownerId=math.floor(tonumber(ownerId) or 0)
local M={}
local carrierRegistry=require('envTraffic/audio/carrierRegistry')
local soundPresets=require('envTraffic/audio/soundPresets')
local TAG='EnvTraffic.NativeAudio'
local MODEL='envtrafficaudio'
local VEHICLE_NAME='EnvTrafficAudio_GELua_'..tostring(ownerId)
local TICK=1/20                 -- 20 Hz GE->VLUA command and tracking budget
-- Explicit sound target ceiling, well short of the native 7200 RPM limiter.
local MAX_AUDIO_RPM=5300
local STARTUP_GRACE=0.55       -- allow the new VLUA VM to initialize
local MIN_MOVE_SQ=0.06*0.06  -- legacy 20 Hz movement gate
local CONTINUOUS_MIN_MOVE_SQ=0.005*0.005 -- suppress only sub-centimeter renderer noise
local PARK={x=0,y=0,z=-2000}
local enabled=true
local id=nil
local lostId=nil -- A previously spawned host removed outside our ownership.
local generation=0
local age=0
local accumulator=0
local spawnAttempts=0
local mode='legacyOverride'
local soundPreset=nil           -- vehicle.json decides the dedicated manual engine family
local requestedPreset=nil       -- automatic sound from the manual vehicle descriptor
local previewPreset=nil         -- optional manual-car-only UI audition
local requestedModel=nil
local lastDefinition=nil
local soundSource='none'
local soundWarning=nil
local sweep=false
local previewMuted=false -- pool audition parks this existing manual carrier; NO respawn
local sweepTime=0
local errorText=nil
local packets=0
local moves=0
local moveFails=0
local debugRequests=0
local lastAppliedRPM=850
local filteredRPM=nil
local lastLoad=0
local lastPos=nil
local diagnostic=nil
local recoveryHealthPending=false
local wasActive=false
local trackingMethod='continuous' -- render-predicted manual visual pose every frame; A/B: cluster or teleport
local presentationCalls=0
local continuousMoves=0
local maxStepMeters=0
local lastStepMeters=0

local function clamp(x,a,b)
  x=tonumber(x) or a
  return math.max(a,math.min(b,x))
end
local function object()
  return id and be and be.getObjectByID and be:getObjectByID(id) or nil
end
local function command(veh,cmd)
  local ok,why=pcall(function() veh:queueLuaCommand(cmd) end)
  if not ok then errorText='VLUA command failed: '..tostring(why) end
  return ok
end
local function carrierCommand(str)
  return 'local c=controller.getController("envTrafficAudioCarrier"); if c then '..str..' end'
end
local function trySpawn(p)
  if not soundPreset then return false end
  if not core_vehicles or not core_vehicles.spawnNewVehicle then
    errorText='core_vehicles.spawnNewVehicle missing'
    return false
  end
  spawnAttempts=spawnAttempts+1
  local ok,veh=pcall(function()
    return core_vehicles.spawnNewVehicle(MODEL,{
      config=soundPresets.get(soundPreset).config,
      pos=vec3(p.x,p.y,p.z+0.35),rot=quat(0,0,0,1),
      vehicleName=VEHICLE_NAME,autoEnterVehicle=false,
      canSpawnAnotherVehicleCheck=false,removeTraffic=false,
      safeSpawn=false,cling=false
    })
  end)
  if not ok or not veh then
    errorText=ok and 'spawn returned no vehicle (check V183 JBeam console errors)' or tostring(veh)
    log('E',TAG,errorText)
    return false
  end
  veh.playerUsable=false
  id=veh:getID()
  lostId=nil
  carrierRegistry.register(id)
  generation=generation+1
  age=0
  accumulator=0
  lastPos=nil
  filteredRPM=nil
  diagnostic=nil
  errorText=nil
  wasActive=false
  lastStepMeters=0;maxStepMeters=0
  log('I',TAG,'Spawned native audio carrier '..id..' for GELua '..ownerId..' preset '..soundPreset)
  return true
end
local function unassign(veh)
  if not veh then return end
  command(veh,carrierCommand('c.setAudioTarget(0,0,0,0)'))
  -- Parking an existing host must not reinitialize its native sound engine.
  pcall(function()
    veh:setClusterPosRelRot(veh:getRefNodeId(),PARK.x,PARK.y,PARK.z,0,0,0,1)
  end)
  lastPos=nil
  wasActive=false
  filteredRPM=nil
end
local function move(veh,x,y,z,isContinuous)
  local distance=0
  if lastPos then
    local dx,dy,dz=x-lastPos.x,y-lastPos.y,z-lastPos.z
    local distanceSq=dx*dx+dy*dy+dz*dz
    if distanceSq<(isContinuous and CONTINUOUS_MIN_MOVE_SQ or MIN_MOVE_SQ) then return true end
    distance=math.sqrt(distanceSq)
  end
  local ok,err=pcall(function()
    -- Relative cluster transform changes position without restarting/reloading
    -- vehicle Lua every 20 Hz (unlike setPositionRotation).
    if trackingMethod=='cluster' or trackingMethod=='continuous' then
      veh:setClusterPosRelRot(veh:getRefNodeId(),x,y,z,0,0,0,1)
    else
      veh:setPositionRotation(x,y,z,0,0,0,1)
    end
  end)
  if not ok then
    moveFails=moveFails+1
    errorText='Audio carrier follow failed: '..tostring(err)
    if moveFails==1 then log('E',TAG,errorText) end
    return false
  end
  -- Reuse the same position record to avoid per-frame allocation.
  if lastPos then lastPos.x,lastPos.y,lastPos.z=x,y,z
  else lastPos={x=x,y=y,z=z} end
  lastStepMeters=distance
  if distance>maxStepMeters then maxStepMeters=distance end
  moves=moves+1
  if isContinuous then continuousMoves=continuousMoves+1 end
  return true
end

-- Called only from onPreRender, AFTER manualVehicle.onPreRender has computed
-- and displayed its predicted/filtered render pose. No additional spatial
-- queries, physics stepping, engine commands or VLUA traffic jobs here.
-- V183.3 keeps 20 Hz RPM/load commands, but carrier position is refreshed
-- at the graphics frame rate. It is still a cluster transform, not a true
-- kinematic-velocity emitter; listening tests must confirm Doppler behavior.
function M.updatePresentation(_,renderPositionGetter)
  if not enabled or previewMuted or trackingMethod~='continuous' or not wasActive then return end
  local veh=object()
  if not veh then return end
  local p=renderPositionGetter
  if type(p)=='function' then p=p() end
  if not p or not p.x or not p.y or not p.z then return end
  presentationCalls=presentationCalls+1
  move(veh,p.x,p.y,p.z+0.35,true)
end

function M.spawnSelectedPreset(position)
  if not soundPreset or not enabled then return true end
  if not position then
    errorText='GELua spawn has no audio position for '..tostring(requestedModel)
    return false,errorText
  end
  if object() then return true end
  if not trySpawn(position) then return false,errorText end
  return true
end
function M.prepareAtSpawn(def,position)
  M.setVehicleDefinition(def)
  return M.spawnSelectedPreset(position)
end
local function noteMissingCarrier()
  lostId=id
  carrierRegistry.unregister(id)
  id=nil;lastPos=nil;wasActive=false
  errorText='Audio carrier disappeared (awaiting explicit recovery)'
  log('W',TAG,string.format('HOST_LOST owner=%d carrier=%d preset=%s',ownerId,lostId,soundPreset))
end
-- Called only after native split-screen transactions, never from the audio tick.
function M.recoverLostCarrier(positionGetter)
  if id and not object() then noteMissingCarrier() end
  if not lostId or not enabled or not soundPreset then return false end
  local previous=lostId
  lostId=nil -- One attempt per confirmed loss, not per frame or layout event.
  local ok,why=M.spawnSelectedPreset(positionGetter())
  recoveryHealthPending=ok
  log(ok and 'I' or 'E',TAG,string.format('HOST_RECOVERY owner=%d old=%d new=%s result=%s',ownerId,previous,tostring(id),tostring(ok and 'ok' or why)))
  return ok
end
function M.update(dt,audioGetter)
  if not enabled or not soundPreset then return end
  dt=clamp(dt or 0,0,0.1)
  if dt<=0 then return end
  -- Data collection, sound target encoding and vehicle presence checks are all
  -- rate-limited. This method is cheap even when EnvTraffic runs at high FPS.
  accumulator=accumulator+dt
  if accumulator<TICK then return end
  local elapsedStep=accumulator
  accumulator=accumulator%TICK
  local audioState
  if type(audioGetter)=='function' then audioState=audioGetter()
  else audioState=audioGetter end
  local veh=object()
  if id and not veh then
    noteMissingCarrier()
    return
  end
  if previewMuted or not audioState or not audioState.pos then
    if veh and wasActive then unassign(veh) end
    return
  end
  if not veh then return end -- Creation belongs to explicit spawn or transition recovery.
  age=age+elapsedStep
  if age<STARTUP_GRACE then return end
  sweepTime=sweepTime+elapsedStep
  local rpm=clamp(audioState.rpm or 0,0,MAX_AUDIO_RPM)
  local load=clamp(audioState.load or 0,0,1)
  local throttle=clamp(audioState.throttle or 0,0,1)
  if sweep then
    -- Audible repeatable test even when the manual car is stationary.
    -- One sweep every 6 seconds: 0->high->0.
    local phase=(sweepTime%6)/6
    local mix=(phase<0.5) and phase*2 or (2-phase*2)
    rpm=850+mix*4150
    load=mix*0.62
    throttle=mix
  end
  -- Filter the 20 Hz input before it reaches VLUA: reduce abrupt gear-ratio
  -- jumps and low-frequency control jitter without changing handling physics.
  -- RPM slew limiting is performed again in VLUA for consistent audio frames.
  local alpha=1-math.exp(-elapsedStep*10)
  filteredRPM=audioState.starting and 0 or audioState.stopping and rpm
    or (filteredRPM and (filteredRPM+(rpm-filteredRPM)*alpha) or rpm)
  rpm=audioState.starting and 0 or clamp(filteredRPM,0,MAX_AUDIO_RPM)
  -- Only legacy modes reposition the carrier at the 20 Hz command rate.
  -- Continuous mode makes ONE initial alignment, then follows the *same*
  -- render-predicted pose as the manual car on every rendered frame.
  if trackingMethod~='continuous' or not wasActive then
    if not move(veh,audioState.pos.x,audioState.pos.y,audioState.pos.z+0.35,false) then return end
  end
  if not wasActive then
    command(veh,carrierCommand(string.format('c.setTestMode(%q)',mode)))
  end
  if command(veh,carrierCommand(string.format('c.setAudioTarget(%.1f,%.3f,%.3f,1)',rpm,load,throttle))) then
    packets=packets+1
    lastAppliedRPM=rpm
    lastLoad=load
    wasActive=true
  end
  -- Sample inexpensive VLUA health info every 2 seconds. No console spam.
  if packets>0 and packets%40==0 then
    debugRequests=debugRequests+1
    command(veh,'local c=controller.getController("envTrafficAudioCarrier"); '..
      'if c and c.getAudioStatus then local s=c.getAudioStatus(); '..
      'obj:queueGameEngineLua(string.format("extensions.envTraffic.saAudioReceiveDebug('..id..','..generation..',%s,%s,%.1f,%.1f,%.1f,%.1f,%d,%.3f,%.1f,%.3f)",tostring(s.engineFound),tostring(s.active),s.appliedRPM,s.nativeEngineRPM,s.preOverrideRPM,s.maxNativeDrift,s.nativeOverrideWrites,s.feedbackThrottle or 0,s.feedbackError or 0,s.feedbackIntegral or 0)) end')
  end
end
function M.receiveDebug(vid,epoch,hasEngine,active,appliedRPM,nativeRPM,preOverrideRPM,maxNativeDrift,overrideWrites,feedbackThrottle,feedbackError,feedbackIntegral)
  if vid~=id or epoch~=generation then return end
  diagnostic={engineFound=hasEngine==true,active=active==true,
    appliedRPM=appliedRPM,nativeRPM=nativeRPM,
    preOverrideRPM=preOverrideRPM,maxNativeDrift=maxNativeDrift,
    overrideWrites=overrideWrites,feedbackThrottle=feedbackThrottle,feedbackError=feedbackError,feedbackIntegral=feedbackIntegral}
  if recoveryHealthPending then
    recoveryHealthPending=false
    log('I',TAG,string.format('HOST_RECOVERY_HEALTH owner=%d carrier=%d engine=%s active=%s targetRPM=%.1f nativeRPM=%.1f writes=%d',ownerId,id,tostring(hasEngine),tostring(active),appliedRPM,nativeRPM,overrideWrites))
  end
end
function M.setEnabled(value)
  local nextEnabled=value==true
  if enabled==nextEnabled then return enabled end
  enabled=nextEnabled
  if not enabled then
    local veh=object()
    if veh then unassign(veh) end
  end
  return enabled
end
-- Optional compatibility mute for the dedicated manual carrier only.
-- V186 UI never borrows or mutes any ambient pool host.
function M.setPreviewMuted(value)
  previewMuted=value==true
  local veh=object()
  if previewMuted and veh and wasActive then unassign(veh) end
  return previewMuted
end
function M.isPreviewMuted() return previewMuted end
function M.setSweep(value)
  sweep=value==true
  sweepTime=0
  filteredRPM=nil
  return sweep
end
function M.setTracking(value)
  if value~='continuous' then return false end
  trackingMethod=value
  lastPos=nil
  return true
end
-- V186 manual-only source selection. These are general BeamNG sound parts,
-- never a GTA-model lookup table. Full engine+exhaust names in vehicle.json
-- take precedence over the pool's compatible/approximate preferred voice.
local function resolveVehiclePreset(def)
  local audio=def and def.audio
  if type(audio)~='table' then return nil,'missing audio metadata' end
  if audio.mode~='combustion' and audio.mode~='electric' then
    return nil,'unsupported or pending audio'
  end
  local eng=type(audio.soundConfig)=='table' and audio.soundConfig.sampleName
  local exh=type(audio.soundConfigExhaust)=='table' and audio.soundConfigExhaust.sampleName
  if type(eng)=='string' and eng~='' then
    for _,entry in ipairs(soundPresets.list) do
      if entry.engine==eng and (not exh or exh=='' or entry.exhaust==exh) then
        return entry.id,'exact engine/exhaust metadata'
      end
    end
  end
  -- Older JSONs can omit the detailed sample pair. The converter's preset
  -- still identifies the sound; the pool voice is a last-resort approximation.
  local key=audio.preset
  if type(key)=='string' and soundPresets.get(key) then
    return key,'audio.preset'
  end
  local pool=audio.pool
  key=type(pool)=='table' and pool.preferredVoice
  if type(key)=='string' and soundPresets.get(key) then
    return key,'audio.pool.preferredVoice (approximate)'
  end
  return nil,'no supported native engine configuration for metadata'
end

-- A model/preset change can replace this specific entity's carrier only.
-- Changing the selected GELua vehicle never calls this path.
local function selectPreset(key)
  if key==soundPreset then return true end
  M.destroy() -- deliberate non-hot-path switch only
  soundPreset=key
  spawnAttempts=0
  errorText=nil
  return true
end
function M.setVehicleDefinition(def)
  -- A new catalog selection must stop any audition of the previous car.
  if def~=lastDefinition then previewPreset=nil end
  lastDefinition=def
  requestedModel=def and def.model
  if not def then
    requestedPreset=nil;previewPreset=nil
    soundSource='none';soundWarning=nil
    selectPreset(nil)
    return true
  end
  requestedPreset,soundSource=resolveVehiclePreset(def)
  soundWarning=(soundSource~='exact engine/exhaust metadata') and soundSource
  return selectPreset(previewPreset or requestedPreset)
end
function M.setSoundPreset(key)
  if key=='' then key=nil end
  if key~=nil and not soundPresets.get(key) then
    return false,'Unknown native sound: '..tostring(key)
  end
  if not requestedModel then return false,'Spawn a manual vehicle first' end
  previewPreset=key
  selectPreset(key or requestedPreset)
  return true
end
function M.stopPreview() return M.setSoundPreset(nil) end
function M.getSoundPreset() return soundPreset end
function M.setMode(value)
  if value~='legacyOverride' then return false end
  mode=value
  local v=object()
  if v then command(v,carrierCommand(string.format('c.setTestMode(%q)',mode))) end
  return true
end
function M.destroy()
  local veh=object()
  if veh then
    log('I',TAG,string.format('HOST_DELETE owner=%d carrier=%d',ownerId,id))
    pcall(function() veh:delete() end)
  end
  lostId=nil;recoveryHealthPending=false
  carrierRegistry.unregister(id)
  id=nil;age=0;accumulator=0;lastPos=nil;filteredRPM=nil;wasActive=false
  presentationCalls=0;continuousMoves=0;lastStepMeters=0;maxStepMeters=0
  diagnostic=nil
  previewMuted=false
end
function M.reset()
  M.destroy()
  spawnAttempts=0;errorText=nil;moveFails=0
end
function M.carrierId() return id end
function M.hasActiveCarrier() return object()~=nil end
function M.snapshot()
  local selected=soundPreset and soundPresets.get(soundPreset)
  return {enabled=enabled,active=object()~=nil,carrierId=id,lostCarrierId=lostId,model=MODEL,
    mode=mode,sweep=sweep,tracking=trackingMethod,previewMuted=previewMuted,carrierCount=id and 1 or 0,poolCapacity=1,
    preset=soundPreset,presetLabel=selected and selected.label or 'No manual engine assigned',
    engineSample=selected and selected.engine,exhaustSample=selected and selected.exhaust,
    requestedPreset=requestedPreset,requestedModel=requestedModel,previewPreset=previewPreset,
    soundSource=soundSource,soundWarning=soundWarning,choices=soundPresets.list,
    spawnAttempts=spawnAttempts,commands=packets,moves=moves,moveFails=moveFails,
    presentationCalls=presentationCalls,continuousMoves=continuousMoves,
    lastStepMeters=lastStepMeters,maxStepMeters=maxStepMeters,
    rpm=lastAppliedRPM,load=lastLoad,lastError=errorText,health=diagnostic,
    ownerId=ownerId,warning='Dedicated GELua carrier owned by its spawned vehicle; selecting cars never rebuilds this voice' }
end
return M
end

local legacy=makeInstance(0)
legacy.new=makeInstance
return legacy
