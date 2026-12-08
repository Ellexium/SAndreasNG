-- V184: converter-defined fixed native engine voices.
-- Vehicle choices, compatibility, priorities and selected voice roster
-- originate ONLY in /EnvTraffic_Vehicles/*/vehicle.json audio.pool.
-- Reassignment never respawns or rebuilds an audio JBeam.
local M={}
local startup=require("envTraffic/diagnostics/ambientStartup")
local profiler=require('envTraffic/diagnostics/profiler')
local lod=require('envTraffic/presentation/lod')
local carrierRegistry=require('envTraffic/audio/carrierRegistry')
local voiceCatalog=require('envTraffic/audio/voiceCatalog')
local TAG='EnvTraffic.V184MetadataAudio'
local MODEL='envtrafficaudio'
local PARK={x=0,y=0,z=-2000}
local MIN_MOVE_SQ=0.005*0.005
local STARTUP=0.55
local SELECT_DT=0.10
local COMMAND_DT=0.05
local PREWARM_DT=0.35 -- one host per interval, retaining the visible prewarm counter
local FADE_DT=1/30
local REUSE_COOLDOWN=0.20
local RAMP_START=0.70
local FADE_IN_TIME=0.22
local FADE_OUT_TIME=0.18
local MAX_RPM=5300
local MANUAL_OWNER='__envTrafficManualAudioPreview__'
local enabled=true
local radius=50
local radiusSq=2500
local selectClock,commandClock,spawnClock,fadeClock=0,0,0,0
local generation=0
local manualAudition=nil
local manualGetter=nil
local manualRenderGetter=nil
local manualState=nil
local slots={}
local index={}
local configured=false
local metadataModelCount=0
local metadataTotalCount=0
local configurationErrors={}
local candidates={}
local candidateCache={}
local candidateCount=0
local matchingUsed={}
local visiting={}
local matchEpoch=0
local MAX_CANDIDATES=64
local ownerBonus=5
local closestUnvoiced=0
local fallbackAssignments=0
local stats={spawns=0,failedSpawns=0,reassignments=0,releases=0,commands=0,
  moves=0,moveFails=0,teleportGuards=0,fadeWrites=0,fadeFails=0,
  considered=0,within=0,selected=0,peakActive=0,latestStep=0,maxStep=0,moveCalls=0}
local errorText=nil
local volumeApi='unavailable'
local lastSelectionDistance=0
local function clamp(v,lo,hi)
  v=tonumber(v) or lo
  return math.max(lo,math.min(hi,v))
end
local function object(slot)
  return slot.id and be and be.getObjectByID and be:getObjectByID(slot.id) or nil
end
local function queue(slot,code)
  local v=object(slot)
  if not v then return false end
  local ok,err=pcall(function() v:queueLuaCommand(code) end)
  if not ok then errorText='Typed carrier VLUA: '..tostring(err) end
  return ok
end
local function carrierCommand(code)
  return 'local c=controller.getController("envTrafficAudioCarrier"); if c then '..code..' end'
end
local function park(slot)
  if slot.parked then return end
  local v=object(slot)
  if not v then return end
  -- setClusterPosRelRot moves the already-simulated vehicle without reinitializing
  -- its VLUA and native sound state (setPositionRotation can reset the host).
  local ok,err=pcall(function()
    v:setClusterPosRelRot(v:getRefNodeId(),PARK.x,PARK.y,PARK.z,0,0,0,1)
  end)
  if not ok then
    stats.moveFails=stats.moveFails+1
    errorText='Typed audio parking failed: '..tostring(err)
    return
  end
  slot.lastX=nil;slot.lastY=nil;slot.lastZ=nil
  slot.parked=true
end
local function clearOwner(slot)
  if not slot.ownerId then return end
  stats.releases=stats.releases+1
  if slot.car then slot.car._envTrafficAudioOwned=nil;slot.car._envTrafficAudioSlot=nil end
  slot.ownerId=nil;slot.car=nil;slot.manual=false;slot.manualState=nil
  slot.cooldown=REUSE_COOLDOWN
  slot.gainTarget=0
  slot.rpm=850;slot.load=0;slot.throttle=0
  -- Keep the SAME sound host alive; zero RPM targets and fade before parking.
  queue(slot,carrierCommand('c.setAudioTarget(850,0,0,0)'))
  if slot.gain<=0.005 then park(slot) end
end
local function spawn(slot)
  if not core_vehicles or not core_vehicles.spawnNewVehicle then
    errorText='core_vehicles.spawnNewVehicle unavailable';slot.failed=true;return
  end
  local config=voiceCatalog.configPath(slot.preset)
  if not config then errorText='Unsafe audio voice id: '..tostring(slot.preset);slot.failed=true;return end
  local ok,v=pcall(function()
    return core_vehicles.spawnNewVehicle(MODEL,{
      config=config,pos=vec3(PARK.x,PARK.y,PARK.z),rot=quat(0,0,0,1),
      vehicleName=string.format('EnvTrafficAudio_%02d_%s',slot.index,slot.preset),
      autoEnterVehicle=false,canSpawnAnotherVehicleCheck=false,
      removeTraffic=false,safeSpawn=false,cling=false
    })
  end)
  if not ok or not v then
    slot.failed=true;stats.failedSpawns=stats.failedSpawns+1
    errorText='Typed carrier spawn failed '..slot.preset..': '..tostring(v)
    if stats.failedSpawns<=3 and log then log('E',TAG,errorText) end
    return
  end
  v.playerUsable=false
  slot.id=v:getID()
  carrierRegistry.register(slot.id)
  slot.age=0;slot.started=false;slot.parked=true
  slot.gain=0;slot.gainTarget=0;slot.lastX=nil
  stats.spawns=stats.spawns+1
end
-- A normal traffic restart preserves existing sound hosts. The metadata
-- roster is frozen after creation: only explicit Rebuild ALL can replace it.
local function ensureConfigured()
  if configured then return end
  local setup=voiceCatalog.build()
  -- An early manual-UI click before converted assets mount must NOT freeze
  -- an empty catalog permanently; the next actual traffic start can retry.
  if setup.discovered==0 then
    errorText='No EnvTraffic_Vehicles descriptors found; start traffic after mounting the converter assets'
    return
  end
  configured=true
  metadataModelCount=setup.modelCount
  metadataTotalCount=setup.discovered
  configurationErrors=setup.errors
  index=setup.index
  for i,key in ipairs(setup.keys) do
    slots[i]={index=i,preset=key,ownerId=nil,car=nil,manual=false,id=nil,
      age=0,gain=0,gainTarget=0,cooldown=0,started=false,parked=true,
      rpm=850,load=0,throttle=0,wanted=nil,failed=false}
  end
  if #configurationErrors>0 then errorText=configurationErrors[1] end
end

-- Selection costs are bounded by 64 nearby candidates and a maximum of 20
-- sound hosts, independent of the configured fleet size (100-200+).
local function insertCandidate(car,policy,dist,score)
  local n=candidateCount
  if n>=MAX_CANDIDATES and score>=candidates[n].score then return end
  local pos=math.min(n+1,MAX_CANDIDATES)
  while pos>1 and candidates[pos-1].score>score do
    candidates[pos]=candidates[pos-1]
    pos=pos-1
  end
  local record=candidateCache[#candidateCache]
  if record then candidateCache[#candidateCache]=nil else record={} end
  record.car=car;record.policy=policy;record.score=score;record.distance=dist
  candidates[pos]=record
  candidateCount=math.min(MAX_CANDIDATES,n+1)
end

local function chooseCars(forEach)
  local pt,pg=profiler.begin(false)
  local ref=lod.distanceReference()
  -- Wipe previous references, so old fleet objects can be collected.
  for i=1,candidateCount do
    candidateCache[#candidateCache+1]=candidates[i]
    candidates[i]=nil
  end
  candidateCount=0
  local seen,inside=0,0
  if ref and type(forEach)=='function' and #slots>0 then
    local rx,ry,rz=ref.x,ref.y,ref.z
    forEach(function(car)
      if not car or not car.state or not car.state.pos or car.dormant or
         car._ambientFalling or car._ambientEmergencyDormant or car.disabled or car._driverIgnition==false then return end
      seen=seen+1
      local def=car.vehicleDef
      local policy=def and (def.audioPolicy==nil and voiceCatalog.policyFor(def,index) or def.audioPolicy)
      if not policy or #policy.voices==0 then return end
      local p=car.state.pos
      local dx,dy,dz=p.x-rx,p.y-ry,p.z-rz
      local ds=dx*dx+dy*dy+dz*dz
      local owned=car._envTrafficAudioOwned==generation
      if ds>(owned and (radius+3)*(radius+3) or radiusSq) then return end
      if ds<=radiusSq then inside=inside+1 end
      local distance=math.sqrt(ds)
      local score=distance-(owned and ownerBonus or 0)-(policy.priority or 50)*0.035
      insertCandidate(car,policy,distance,score)
    end)
  end
  stats.considered=seen;stats.within=inside;stats.selected=candidateCount
  profiler.finish('audio.candidateSelect',pt,pg,seen)
end

-- Rank preference for a car: sticky current voice FIRST (unless a manual
-- preview owns it), followed by the converter's ordered preferred/fallback
-- list. A previously audible engine does not change just because its ideal
-- sound becomes free momentarily.
local function voiceAt(row,k)
  local car=row.car
  local current=car._envTrafficAudioSlot
  local slot=current and slots[current]
  if slot and slot.car==car and slot.ownerId==car.id and not slot.manual and
     slot.id and k==1 then return current end
  local idx=k
  if slot and slot.car==car and slot.ownerId==car.id and slot.id then idx=k-1 end
  local v=row.policy.voices[idx]
  if v==current then v=row.policy.voices[idx+1] end
  return v
end

-- Augmenting-path matching: a lower-ranked car only gets a voice by finding
-- a COMPATIBLE free alternate for an incumbent. This increases coverage
-- without evicting a closer car into silence or borrowing an incompatible
-- engine. Bounded to 20 voices; performed only at the 10 Hz selection tick.
local function match(rowIdx,used,epoch)
  local row=candidates[rowIdx]
  if not row then return false end
  local max=#row.policy.voices+1
  for k=1,max do
    local voice=voiceAt(row,k)
    local slot=voice and slots[voice]
    if slot and slot.id and not slot.failed and visiting[voice]~=epoch and
       not (manualAudition==slot.preset and manualState and manualState.pos) then
      visiting[voice]=epoch
      local incumbent=used[voice]
      if not incumbent or match(incumbent,used,epoch) then
        used[voice]=rowIdx
        return true
      end
    end
  end
  return false
end

local function assign(slot,car,manual)
  slot.car=car;slot.manual=manual==true
  slot.ownerId=manual and MANUAL_OWNER or car.id
  slot.rpm=850;slot.load=0;slot.throttle=0;slot.gainTarget=0
  slot.started=false;slot.lastX=nil;slot.parked=true
  stats.reassignments=stats.reassignments+1
  if car then car._envTrafficAudioOwned=generation;car._envTrafficAudioSlot=slot.index end
end

local function allocate()
  for i=1,#slots do matchingUsed[i]=nil end
  for n=1,candidateCount do
    -- No per-car sound-class inference. Each candidate carries its converter
    -- descriptor's pre-indexed list of compatible fixed voice indices.
    matchEpoch=matchEpoch+1
    match(n,matchingUsed,matchEpoch)
  end
  -- Phase 1: drop all losing owners.  Prevents a car moving between two
  -- compatible hosts from being cleared *after* the new one is assigned.
  for voiceIdx,slot in ipairs(slots) do
    local hasManual=manualAudition==slot.preset and manualState and manualState.pos
    local rowIndex=not hasManual and matchingUsed[voiceIdx]
    local car=rowIndex and candidates[rowIndex].car
    local newId=hasManual and MANUAL_OWNER or (car and car.id)
    if slot.ownerId and (slot.ownerId~=newId or (car and slot.car~=car)) then clearOwner(slot) end
  end
  -- Phase 2: assign only once each released host has faded/cooldown expired.
  local selected,fallbackCount=0,0
  for voiceIdx,slot in ipairs(slots) do
    local hasManual=manualAudition==slot.preset and manualState and manualState.pos
    local rowIndex=not hasManual and matchingUsed[voiceIdx]
    local car=rowIndex and candidates[rowIndex].car
    local newId=hasManual and MANUAL_OWNER or (car and car.id)
    if newId and not slot.ownerId and slot.id and slot.cooldown<=0 and slot.gain<=0.005 then
      assign(slot,car,hasManual)
    end
    if slot.ownerId then
      selected=selected+1
      if slot.car and slot.car.vehicleDef and slot.car.vehicleDef.audioPolicy and
         slot.car.vehicleDef.audioPolicy.voices[1]~=voiceIdx then fallbackCount=fallbackCount+1 end
    end
  end
  stats.peakActive=math.max(stats.peakActive,selected)
  fallbackAssignments=fallbackCount
  closestUnvoiced=math.max(0,stats.within-selected-(manualAudition and 1 or 0))
end

local function carAudio(slot)
  if slot.manual then
    local s=manualState
    if not s or not s.pos then return nil end
    slot.rpm=clamp(s.rpm or 850,850,MAX_RPM)
    slot.load=clamp(s.load or 0,0,1)
    slot.throttle=clamp(s.throttle or 0,0,1)
    return s.pos
  end
  local car=slot.car
  if not car or not car.state then return nil end
  local s=car.state
  local tr=s.handling and s.handling.transmission
  local gear=math.max(1,tonumber(s.currentGear) or 1)
  local g=tr and tr.gears and tr.gears[gear]
  local mv,f=s.moveSpeed,s.forward
  local speed=(mv and f) and math.abs(mv.x*f.x+mv.y*f.y+mv.z*f.z) or 0
  local ratio=clamp(speed/math.max(0.03,math.abs(g and g.maxVelocity or 0.3)),0,1)
  local gas=clamp(math.abs(s.gasPedal or 0),0,1)
  slot.rpm=clamp(math.max(850+gas*2250,850+ratio*4350+gas*200),850,MAX_RPM)
  slot.load=clamp(gas*0.87+0.09,0,1)
  slot.throttle=gas
  return s.pos
end
local function slotCommand(slot)
  if slot.age<STARTUP then return end
  local p=carAudio(slot)
  if not p then return end
  local v=object(slot)
  if not v then return end
  if not slot.started then
    local ok=pcall(function()
      v:setClusterPosRelRot(v:getRefNodeId(),p.x,p.y,p.z+0.35,0,0,0,1)
    end)
    if not ok then return end
    slot.lastX,slot.lastY,slot.lastZ=p.x,p.y,p.z+0.35
    slot.parked=false
    queue(slot,carrierCommand('c.setTestMode("legacyOverride")'))
    slot.started=true
  end
  if queue(slot,carrierCommand(string.format('c.setAudioTarget(%.1f,%.3f,%.3f,1)',
    slot.rpm,slot.load,slot.throttle))) then stats.commands=stats.commands+1 end
end
local function fadeToDistance(slot,dt,ref)
  local p
  if slot.manual then p=manualRenderGetter and manualRenderGetter() or (manualState and manualState.pos)
  else p=slot.car and slot.car.state and slot.car.state.pos end
  if not p or not ref or not slot.started then
    slot.gainTarget=0
  else
    local dx,dy,dz=p.x-ref.x,p.y-ref.y,p.z-ref.z
    local distance=math.sqrt(dx*dx+dy*dy+dz*dz)
    local start=radius*RAMP_START
    local t=clamp((radius-distance)/math.max(1,radius-start),0,1)
    slot.gainTarget=t*t*(3-2*t)
    lastSelectionDistance=distance
  end
  local rate=(slot.gainTarget>slot.gain) and 1/FADE_IN_TIME or 1/FADE_OUT_TIME
  slot.gain=clamp(slot.gain+clamp(slot.gainTarget-slot.gain,-rate*dt,rate*dt),0,1)
end
function M.prewarm()
  ensureConfigured()
  if startup.active then startup.audioRoster(slots,enabled,configured) end
  if not configured then return false,errorText end
  -- Register the immutable voice roster; the frame update performs the
  -- existing staggered native-JBeam creation with visible progress counters.
  return true
end
-- Menu-only readiness query; the slot roster already owns spawn completion.
function M.prewarmStatus()
  if not enabled then return 'active' end
  if not configured then return 'incomplete',errorText end
  local failed=false
  for i=1,#slots do
    local slot=slots[i]
    if slot.failed then failed=true
    elseif not slot.id then return 'starting' end
  end
  if failed then return 'incomplete','One or more traffic audio carriers failed to spawn.' end
  return 'active'
end
function M.update(dt,forEach,_,manualAudioGetter)
  if not enabled then return end
  dt=clamp(dt or 0,0,0.1)
  if dt<=0 then return end
  manualGetter=manualAudioGetter
  manualState=(manualAudition and type(manualGetter)=='function') and manualGetter() or nil
  selectClock=selectClock+dt;commandClock=commandClock+dt;spawnClock=spawnClock+dt
  if spawnClock>=PREWARM_DT then
    spawnClock=spawnClock%PREWARM_DT
    local preferred=manualAudition and index[manualAudition]
    local priority=preferred and slots[preferred]
    if priority and not priority.id and not priority.failed then
      spawn(priority)
      if startup.active then startup.audioResult(priority) end
    else
      for i=1,#slots do
        local slot=slots[i]
        if not slot.id and not slot.failed then
          spawn(slot)
          if startup.active then startup.audioResult(slot) end
          break
        end
      end
    end
  end
  if selectClock>=SELECT_DT then
    selectClock=selectClock%SELECT_DT
    local selectStart=profiler.begin(false)
    chooseCars(forEach)
    profiler.finish('audio.ambient.selectCandidates',selectStart,nil,candidateCount)
    local allocStart=profiler.begin(false)
    allocate()
    profiler.finish('audio.ambient.assignVoices',allocStart,nil,#slots)
  end
  local send=commandClock>=COMMAND_DT
  if send then commandClock=commandClock%COMMAND_DT end
  local voiceStart=profiler.begin(false)
  for i=1,#slots do
    local slot=slots[i]
    if slot.cooldown>0 then slot.cooldown=math.max(0,slot.cooldown-dt) end
    if slot.id and not object(slot) then
      carrierRegistry.unregister(slot.id)
      slot.id=nil;slot.started=false;slot.failed=true
      clearOwner(slot)
      errorText='Typed audio carrier disappeared: '..slot.preset..' (reset required)'
    end
    if slot.id then slot.age=slot.age+dt end
    if send and slot.ownerId then slotCommand(slot) end
    if not slot.ownerId and slot.gain<=0.005 then park(slot) end
  end
  profiler.finish('audio.ambient.commandAndLifetime',voiceStart,nil,#slots)
end
function M.updatePresentation(dt,_,manualPositionGetter)
  if not enabled then return end
  local t0,pg=profiler.begin(false)
  manualRenderGetter=manualPositionGetter
  local movesBefore=stats.moves
  dt=clamp(dt or 0,0,0.1)
  local ref=lod.distanceReference()
  for i=1,#slots do
    local slot=slots[i]
    local v=object(slot)
    if v then
      fadeToDistance(slot,dt,ref)
      if slot.ownerId and slot.started then
        local p
        if slot.manual then p=manualRenderGetter and manualRenderGetter() or (manualState and manualState.pos)
        else
          local car=slot.car
          local pose=car and ((not car._offscreenFrozen and car.renderPose) or car.state)
          p=pose and pose.pos
        end
        if p then
          local x,y,z=p.x,p.y,p.z+0.35
          local dx,dy,dz=x-(slot.lastX or x),y-(slot.lastY or y),z-(slot.lastZ or z)
          local ds=dx*dx+dy*dy+dz*dz
          if slot.lastX and ds>25 then
            stats.teleportGuards=stats.teleportGuards+1
            clearOwner(slot)
          elseif not slot.lastX or ds>=MIN_MOVE_SQ then
            local ok,err=pcall(function()
              v:setClusterPosRelRot(v:getRefNodeId(),x,y,z,0,0,0,1)
            end)
            if ok then
              local step=math.sqrt(ds)
              stats.latestStep=step;stats.maxStep=math.max(stats.maxStep,step)
              slot.lastX,slot.lastY,slot.lastZ=x,y,z
              stats.moves=stats.moves+1
            else
              stats.moveFails=stats.moveFails+1
              errorText='Typed audio follow: '..tostring(err)
            end
          end
          stats.moveCalls=stats.moveCalls+1
        end
      end
    end
  end
  fadeClock=fadeClock+dt
  if fadeClock>=FADE_DT then
    fadeClock=fadeClock%FADE_DT
    if type(updateEngineSound)=='function' then
      volumeApi='native updateEngineSound'
      for i=1,#slots do
        local slot=slots[i]
        if slot.id and slot.started then
          local ok,err=pcall(updateEngineSound,slot.id,0,slot.rpm or 850,slot.load or 0,slot.gain or 0)
          if ok then stats.fadeWrites=stats.fadeWrites+1
          else
            stats.fadeFails=stats.fadeFails+1
            if stats.fadeFails<=2 then errorText='Native gain update: '..tostring(err) end
          end
        end
        if slot.id and not slot.ownerId and slot.gain<=0.005 then park(slot) end
      end
    else
      volumeApi='not exposed (native 3D attenuation only)'
    end
  end
  profiler.finish('audio.poolFollow',t0,pg,stats.moves-movesBefore)
end
function M.setEnabled(value)
  local nextEnabled=value==true
  if enabled==nextEnabled then return enabled end
  enabled=nextEnabled
  if not enabled then
    if startup.active then startup.audioDisabled() end
    M.releaseAll()
    for i=1,#slots do
      local slot=slots[i]
      slot.gain=0
      slot.gainTarget=0
      if slot.id then
        queue(slot,carrierCommand('c.setAudioTarget(850,0,0,0)'))
        park(slot)
      end
    end
  end
  return enabled
end
function M.setRadius(value)
  radius=clamp(value,10,200);radiusSq=radius*radius
  return radius
end
-- Legacy slider compatibility: fixed 14 engine families cannot be resized
-- without removing a sound family. Do not trigger destructive JBeam churn.
function M.setCapacity(_) return #slots end
function M.setManualAudition(preset)
  if not configured then return false,'Start traffic to preload native sound families' end
  if preset~=nil and not index[preset] then return false,'Voice not found in vehicle.json metadata: '..tostring(preset) end
  if preset~=nil and not slots[index[preset]].id then
    -- A click must never be the cause of a JBeam spawn. Wait for automatic
    -- staged one-time prewarming before permitting a manual sound test.
    return false,'That sound family is still prewarming: '..tostring(preset)
  end
  manualAudition=preset
  -- Next 10 Hz assignment selects a preloaded voice; NO reset or vehicle spawn.
  selectClock=SELECT_DT
  return true
end
function M.getManualAudition() return manualAudition end
function M.isEnabled() return enabled end
function M.releaseAll()
  for i=1,#slots do clearOwner(slots[i]) end
  for i=1,candidateCount do
    candidateCache[#candidateCache+1]=candidates[i]
    candidates[i]=nil
  end
  candidateCount=0
  -- Preserve native hosts across traffic population restarts.
end
function M.destroy()
  for i=#slots,1,-1 do
    local slot=slots[i]
    clearOwner(slot)
    if slot.id then carrierRegistry.unregister(slot.id) end
    local v=object(slot)
    if v then pcall(function() v:delete() end) end
    slots[i]=nil
  end
  for i=1,candidateCount do candidates[i]=nil end
  for i=#candidateCache,1,-1 do candidateCache[i]=nil end
  candidateCount=0
  for k in pairs(matchingUsed) do matchingUsed[k]=nil end
  for k in pairs(visiting) do visiting[k]=nil end
  matchEpoch=0
  index={}
  configured=false
  metadataModelCount=0
  metadataTotalCount=0
  configurationErrors={}
  generation=generation+1
  fallbackAssignments=0;closestUnvoiced=0
  manualAudition=nil;manualGetter=nil;manualRenderGetter=nil;manualState=nil
  selectClock=0;commandClock=0;fadeClock=0
end
function M.reset()
  M.destroy()
  errorText=nil
  for k in pairs(stats) do stats[k]=0 end
end
function M.snapshot(manualOccupied)
  local spawned,assigned,audible=0,0,0
  local familyStates={}
  for i=1,#slots do
    local s=slots[i]
    if object(s) then spawned=spawned+1 end
    if s.ownerId then assigned=assigned+1 end
    if s.ownerId and s.gain>0.01 then audible=audible+1 end
    familyStates[i]={preset=s.preset,spawned=s.id~=nil,ownerId=s.ownerId,manual=s.manual,
      model=s.car and s.car.vehicleModel}
  end
  return {enabled=enabled,capacity=#slots,radius=radius,manualReserved=(manualOccupied and not manualAudition) and 1 or 0,
    ambientCapacity=#slots,spawned=spawned,active=assigned,audible=audible,
    mode='metadata-compatibility',familyCount=#slots,families=familyStates,manualAudition=manualAudition,
    metadataVehicles=metadataModelCount,metadataDiscovered=metadataTotalCount,
    fallbackAssignments=fallbackAssignments,unvoiced=closestUnvoiced,
    volumeApi=volumeApi,lastError=errorText,lastDistance=lastSelectionDistance,
    spawns=stats.spawns,failedSpawns=stats.failedSpawns,assignments=stats.reassignments,
    releases=stats.releases,commands=stats.commands,moves=stats.moves,moveFails=stats.moveFails,
    teleportGuards=stats.teleportGuards,moveCalls=stats.moveCalls,fadeWrites=stats.fadeWrites,
    fadeFails=stats.fadeFails,considered=stats.considered,inside=stats.within,
    selected=stats.selected,peakActive=stats.peakActive,
    lastStepMeters=stats.latestStep,maxStepMeters=stats.maxStep}
end

function M._installStartupTiming(C)
  C.wrap(M,'prewarm','audio.ambientCarrierPool.prewarm',false)
  C.wrap(M,'update','GE.wait.ambientAudioUpdate',startup.primaryPending)
  C.wrap(M,'releaseAll','audio.ambientCarrierPool.releaseAll',false)
  C.bind('audio.ambientCarrierPool.ensureConfigured',ensureConfigured,function(f) ensureConfigured=f end,false)
  C.bind('audio.ambientCarrierPool.spawn',spawn,function(f) spawn=f end,true,function(slot) return slot.preset end)
end
return M
