-- Optional GTA SA sound-pack playback. Never owns tire or vehicle physics.
local M={}
local lod=require('envTraffic/presentation/lod')
local profiler=require('envTraffic/diagnostics/profiler')
local settings=require('envTraffic/audio/customSfxSettings')
local prepared=require('envTraffic/audio/preparedEmitters')
local loops={}
local held={}
local seen={}
local ambientScanEpoch=0
local disabledTrafficIds={}
local timedHorns={}
local hornLoops={}
local ambientHornOwners={}
local hornPathCache={}
local heliKeys={}
local planeKeys={}
local boatKeys={}
local waterMotionKeys={}
local windVoices={}
local windMissing=false
local hornReleases={}
local sirenModes={}
local discoveredHorns=nil
local manualHornOn=false
local EMPTY={}
local zeroPosition={x=0,y=0,z=0}
local compression={}
local activeSprings={}
local clock=0
local serial=0
local missingAudio={}
local statistics={played=0,missing=0,filtered=0,errors=0,created=0,destroyed=0,lastError=nil}
local abs,min,max=math.abs,math.min,math.max
local function clamp(x,lo,hi) return max(lo,min(hi,x)) end
local function finite(x) return type(x)=='number' and x==x and abs(x)<1e8 end
local function field(o,k,v) o:setField(k,0,tostring(v)) end
local function report(err)
  statistics.errors=statistics.errors+1
  statistics.lastError=tostring(err)
  if statistics.errors<=5 then log('W','EnvTrafficCustomSFX',statistics.lastError) end
end
local function audioFile(path)
  if type(path)~='string' or #path>240 then return nil end
  local canonical=path:gsub('^/','')
  if not canonical:match('^art/sounds/envtraffic/[%w_%-%.%/ ]+%.wav$')
      or canonical:find('..',1,true) then return nil end
  return '/'..canonical
end
local function near(x,y,z)
  local listener=lod.distanceReference()
  if not listener then return true end
  local cfg=settings.get()
  local dx,dy,dz=x-listener.x,y-listener.y,z-listener.z
  return dx*dx+dy*dy+dz*dz<=cfg.maxDistance*cfg.maxDistance
end
local function source(s)
  if type(s)~='table' then return EMPTY end
  return type(s.audioSFX)=='table' and s.audioSFX or s
end
function M.prepare()
  local ok=prepared.prepare()
  statistics.created=prepared.count()
  return ok
end
local function gain(o,volume,pitch)
  -- Required prepared SFXEmitter API; engine lifecycle is owned by preparedEmitters.
  if o.setVolumePitchCT then o:setVolumePitchCT(volume,pitch or 1,0,0)
  else field(o,'volume',volume);field(o,'pitch',pitch or 1) end
  return true
end

local function stop(v)
  if v then prepared.release(v) end
end
local MAX_SHOTS=20
function M.oneShot(path,x,y,z,volume,pitch,duration,forced)
  local cfg=settings.get()
  if not forced and not cfg.enabled then return false end
  if not (finite(x) and finite(y) and finite(z)) then return false end
  if not near(x,y,z) and not forced then statistics.filtered=statistics.filtered+1;return false end
  local chosen=prepared.shot(path,clock)
  if not chosen then
    statistics.missing=statistics.missing+1
    if path and not missingAudio[path] then
      missingAudio[path]=true
      report('Unprepared optional sound sample: '..path)
    end
    return false
  end
  local tp=profiler.begin(false)
  local ok,err=pcall(function()
    local at=chosen.position
    at.x,at.y,at.z=x,y,z
    chosen.obj:setPosition(at)
    gain(chosen.obj,clamp(volume or 1,0,3),clamp(pitch or 1,0.4,2))
    chosen.obj:play()
  end)
  profiler.finish('audio.oneShot.start',tp,nil,1)
  if not ok then report(err);prepared.release(chosen);return false end
  prepared.trackShot(chosen,clock+clamp(duration or 1.2,0.1,5))
  statistics.played=statistics.played+1
  return true
end
local function loopStop(key)
  local v=loops[key]
  if v then stop(v);loops[key]=nil end
end
local function loopSet(key,path,x,y,z,volume,pitch,deferPosition,forcePosition)
  if not path or not finite(x) or not finite(y) or not finite(z) or volume<=0.001 then
    loopStop(key);return false
  end
  local v=loops[key]
  if v and v.path~=path then loopStop(key);v=nil end
  if not v then
    v=prepared.acquire('loop',path)
    if not v then return false end
    local obj=v.obj
    v.path=path;v.positionAt=clock;v.volume=volume;v.pitch=pitch
    loops[key]=v
    local ok,err=pcall(function()
      local at=v.position
      at.x,at.y,at.z=x,y,z
      obj:setPosition(at)
      gain(obj,volume,pitch)
      obj:play()
    end)
    if not ok then report(err);loopStop(key);return false end
  else
    if not deferPosition and (forcePosition or clock-v.positionAt>=0.08) then
      local at=v.position
      at.x,at.y,at.z=x,y,z
      v.obj:setPosition(at)
      v.positionAt=clock
    end
    if abs(volume-(v.volume or -1))>=0.008 or abs(pitch-(v.pitch or -1))>=0.008 then
      gain(v.obj,volume,pitch)
      v.volume,v.pitch=volume,pitch
    end
  end
  return true
end
-- The authored GTA snippets are too short for frame-timed retriggers. The
-- supplied loop-ready WAVs repeat inside the sound engine, not from GELua.
local HORN_RELEASE=.04
local function loopedHornPath(path)
  local cached=hornPathCache[path]
  if cached then return cached end
  if not audioFile(path) or not path:match('^/?art/sounds/envtraffic/horns/[^/]+%.wav$') then
    return nil
  end
  local loopPath=path:gsub('^/',''):gsub('/horns/','/horn_loops/',1)
  hornPathCache[path]=loopPath
  return loopPath
end
function M.hornFiles(refresh)
  if refresh then discoveredHorns=nil end
  if not discoveredHorns then
    assert(FS and type(FS.findFiles)=='function','FS.findFiles is required for horn enumeration')
    local files=FS:findFiles('/art/sounds/envtraffic/horn_loops/','*.wav',-1,true,false)
    assert(type(files)=='table','Horn WAV enumeration did not return a table')
    local discovered={}
    for _,path in ipairs(files) do
      path=tostring(path):gsub('^/','')
      local original=path:gsub('/horn_loops/','/horns/',1)
      if loopedHornPath(original) then discovered[original]=true end
    end
    discoveredHorns=discovered
  end
  local list={}
  for path in pairs(discoveredHorns) do list[#list+1]=path end
  table.sort(list)
  return list
end
local function hornStop(key,immediate)
  ambientHornOwners[key]=nil
  local v=hornLoops[key]
  if not v then return end
  hornLoops[key]=nil
  if immediate then
    stop(v)
  else
    v.releaseAt=clock
    hornReleases[#hornReleases+1]=v
  end
end
local function hornSet(key,path,x,y,z,volume)
  if not path or not finite(x) or not finite(y) or not finite(z) or volume<=.001 then
    hornStop(key);return false
  end
  local loopPath=loopedHornPath(path)
  if not loopPath then
    report('Invalid horn recording path: '..tostring(path))
    hornStop(key);return false
  end
  local v=hornLoops[key]
  if v and v.path~=path then hornStop(key);v=nil end
  if not v then
    v=prepared.acquire('horn',loopPath)
    if not v then return false end
    local obj=v.obj
    v.path=path;v.volume=volume
    hornLoops[key]=v
    local ok,err=pcall(function()
      field(obj,'fadeInTime','0.025')
      local at=v.position
      at.x,at.y,at.z=x,y,z
      obj:setPosition(at)
      assert(gain(obj,volume,1),'Horn volume update failed')
      obj:play()
    end)
    if not ok then report(err);hornStop(key,true);return false end
  else
    local at=v.position
    at.x,at.y,at.z=x,y,z
    local ok,err=pcall(v.obj.setPosition,v.obj,at)
    if not ok then report(err);hornStop(key,true);return false end
    if abs(volume-v.volume)>=.008 then
      if not gain(v.obj,volume,1) then hornStop(key,true);return false end
      v.volume=volume
    end
  end
  return true
end
local function hornTickReleases()
  for i=#hornReleases,1,-1 do
    local v=hornReleases[i]
    local elapsed=clock-v.releaseAt
    if elapsed>=HORN_RELEASE then
      stop(v)
      table.remove(hornReleases,i)
    else
      gain(v.obj,v.volume*(1-elapsed/HORN_RELEASE),1)
    end
  end
end
local hornPreviewPath=nil
function M.previewHorn(path)
  if hornPreviewPath==path then
    hornStop('hornPreview');hornPreviewPath=nil
    return false
  end
  hornStop('hornPreview');hornPreviewPath=nil
  if not path or not path:match('^art/sounds/envtraffic/horns/') or not audioFile(path) then return false end
  local at=lod.distanceReference() or zeroPosition
  if hornSet('hornPreview',path,at.x,at.y,at.z,settings.get().hornGain) then
    hornPreviewPath=path
    return true
  end
  return false
end
function M.isHornPreviewing(path) return hornPreviewPath==path end
function M.refreshDistance()
  local cfg=settings.get()
  local function update(o)
    if o then
      local ok,err=pcall(function()
        field(o,'referenceDistance',cfg.referenceDistance)
        field(o,'maxDistance',cfg.maxDistance)
      end)
      if not ok then report(err) end
    end
  end
  prepared.each(update)

end
function M.toggleHorn(def,pos)
  if manualHornOn then
    manualHornOn=false
    hornStop('manualHorn')
    return false
  end
  local cfg=settings.get()
  local path=source(def).horn
  if not cfg.enabled or not cfg.hornEnabled or not pos or not path then return false end
  if not hornSet('manualHorn',path,pos.x,pos.y,pos.z,cfg.hornGain) then return false end
  manualHornOn=true
  statistics.played=statistics.played+1
  return true
end
function M.hornTick(def,pos)
  local cfg=settings.get()
  if not manualHornOn or not cfg.enabled or not cfg.hornEnabled or not pos then
    manualHornOn=false;hornStop('manualHorn');return
  end
  local path=source(def).horn
  if not hornSet('manualHorn',path,pos.x,pos.y,pos.z,cfg.hornGain) then
    manualHornOn=false;hornStop('manualHorn')
  end
end
function M.honk(def,pos,forced,timedKey)
  local cfg=settings.get()
  if not cfg.enabled or not cfg.hornEnabled then return false end
  local sound=source(def).horn
  if not (pos and sound) then return false end
  if timedKey then
    if not forced and not near(pos.x,pos.y,pos.z) then
      statistics.filtered=statistics.filtered+1
      return false
    end
    local key='ambientHorn:'..tostring(timedKey)
    if not hornSet(key,sound,pos.x,pos.y,pos.z,cfg.hornGain) then return false end
    timedHorns[key]=clock+settings.hornDuration(sound)
    statistics.played=statistics.played+1
    return true
  end
  if not forced and not near(pos.x,pos.y,pos.z) then
    statistics.filtered=statistics.filtered+1;return false
  end
  serial=serial+1
  local key='standaloneHorn:'..serial
  if not hornSet(key,sound,pos.x,pos.y,pos.z,cfg.hornGain) then return false end
  timedHorns[key]=clock+settings.hornDuration(sound)
  statistics.played=statistics.played+1
  return true
end
function M.doorClose(def,pos)
  local cfg=settings.get()
  if not cfg.enabled or not cfg.doorEnabled or not pos then return false end
  return M.oneShot(source(def).doorClose,pos.x,pos.y,pos.z,cfg.doorGain,1,1.25)
end
-- A spring is a movement event, not a held-compression state. The prepared
-- SFXEmitter is nonlooping. BeamNG pitch changes also change WAV playback rate;
-- genuine pitch-preserving time stretch is not available on this emitter.
local SPRING_PATH='art/sounds/envtraffic/doors/suspension_spring.wav'
local function springStop(key,owner)
  if owner.event then
    prepared.release(owner.event.voice)
    owner.event=nil
  end
  activeSprings[key]=nil
end
local function springRelease(event,at)
  if not event.releaseAt or at<event.releaseAt then event.releaseAt=at end
end
local function springParams(event,cfg)
  local intensity=clamp(max(event.rate/cfg.springFullRate,
    (event.initial-event.deepest)/cfg.springFullTravel),0,1)
  local tone=cfg.springSoftPitch+(cfg.springHardPitch-cfg.springSoftPitch)*intensity
  -- Reducing pitch here is a true reduction in playback rate and hence extends
  -- the one-shot's duration. It does not preserve the WAV's original timbre.
  local moving=clamp(event.motionRate/cfg.springFullRate,0,1)
  local speed=(1-cfg.springPlaybackResponse*(1-moving))/cfg.springDurationScale
  return clamp(cfg.springGain*(0.35+0.65*intensity),0,3),clamp(tone*speed,0.2,3)
end
local function springVoiceUpdate(key,owner,cfg)
  local event=owner.event
  if not event then return end
  if clock-event.lastMotionAt>=cfg.springIdleCutoff then
    springRelease(event,event.lastMotionAt+cfg.springIdleCutoff)
  end
  if clock-event.lastContactAt>0.35 then springRelease(event,clock) end
  if clock>=event.startedAt+cfg.springMaxDuration then
    springRelease(event,event.startedAt+cfg.springMaxDuration)
  end
  local fade=1
  if event.releaseAt then
    fade=1-(clock-event.releaseAt)/cfg.springReleaseFade
    if fade<=0 then springStop(key,owner);return end
  end
  local volume,pitch=springParams(event,cfg)
  volume=volume*clamp(fade,0,1)
  if abs(volume-event.volume)>0.007 or abs(pitch-event.pitch)>0.007 then
    gain(event.voice.obj,volume,pitch)
    event.volume,event.pitch=volume,pitch
  end
end
local function springStart(key,owner,pos,point,wheel,initial,first,rate,cfg)
  if not near(pos.x,pos.y,pos.z) then return end
  local voice=prepared.acquire('spring',SPRING_PATH)
  if not voice then return end
  local at=voice.position
  local p=point or pos
  at.x,at.y,at.z=p.x,p.y,p.z
  local event={voice=voice,wheel=wheel,initial=initial,deepest=first,
    rate=rate,startedAt=clock,lastMotionAt=clock,lastContactAt=clock,
    motionRate=rate,positionAt=clock,volume=-1,pitch=-1}
  local volume,pitch=springParams(event,cfg)
  local ok,err=pcall(function()
    voice.obj:setPosition(at)
    gain(voice.obj,volume,pitch)
    voice.obj:play()
  end)
  if not ok then report(err);prepared.release(voice);return end
  event.volume,event.pitch=volume,pitch
  owner.event=event
  activeSprings[key]=owner
  owner.cooldown=clock+cfg.springCooldown
  statistics.played=statistics.played+1
end
function M.suspension(contacts,pos,dt,sourceKey)
  sourceKey=sourceKey or 'manualCar'
  assert(type(sourceKey)=='string' and sourceKey~='', 'Suspension SFX source key required')
  local owner=compression[sourceKey]
  local cfg=settings.get()
  if not cfg.enabled or not cfg.springEnabled or not pos or not contacts then
    if owner then springStop(sourceKey,owner);compression[sourceKey]=nil end
    return
  end
  if dt<=0 then return end
  if not owner then owner={wheels={},cooldown=-1};compression[sourceKey]=owner end
  if not cfg.springRecoveryAudio and owner.event then springStop(sourceKey,owner) end
  local bestRate,bestWheel,bestInitial,bestCurrent,bestPoint=0,nil,nil,nil,nil
  for i=1,4 do
    local c=contacts[i]
    local prev=owner.wheels[i]
    if not prev then prev={cooldown=-1};owner.wheels[i]=prev end
    local value=c and c.hit and c.compression or nil
    local rate=(value and prev.value) and (prev.value-value)/dt or 0
    if value and prev.value then
      if cfg.springRecoveryAudio then
        if rate>bestRate then
          bestRate,bestWheel,bestInitial,bestCurrent,bestPoint=rate,i,prev.value,value,c.point
        end
      elseif rate>=cfg.springCompressionRate and clock>=prev.cooldown then
        local power=clamp(rate/cfg.springCompressionRate,1,2)
        local p=c.point or pos
        M.oneShot(SPRING_PATH,p.x,p.y,p.z,cfg.springGain*power,1,0.65)
        prev.cooldown=clock+cfg.springCooldown
      end
    end
    prev.rate=rate
    prev.value=value
  end
  if not cfg.springRecoveryAudio then return end
  local event=owner.event
  if event then
    local c=contacts[event.wheel]
    local value=c and c.hit and c.compression or nil
    if value then
      event.lastContactAt=clock
      local currentRate=owner.wheels[event.wheel].rate or 0
      if abs(currentRate)>=cfg.springMotionRate then event.lastMotionAt=clock end
      local alpha=clamp(dt/cfg.springPlaybackSmoothing,0,1)
      event.motionRate=event.motionRate+(abs(currentRate)-event.motionRate)*alpha
      event.deepest=min(event.deepest,value)
      event.rate=max(event.rate,bestRate)
      if not event.releaseAt then
        local travel=event.initial-event.deepest
        if travel>0 and (value-event.deepest)/travel>=cfg.springRecoveryFraction then
          springRelease(event,max(clock,event.startedAt+cfg.springMinDuration))
        end
      end
      if c.point and clock-event.positionAt>=0.08 then
        local p=c.point
        local at=event.voice.position
        at.x,at.y,at.z=p.x,p.y,p.z
        event.voice.obj:setPosition(at)
        event.positionAt=clock
      end
    else
      springRelease(event,clock)
    end
    springVoiceUpdate(sourceKey,owner,cfg)
  elseif bestWheel and bestRate>=cfg.springCompressionRate and clock>=owner.cooldown then
    springStart(sourceKey,owner,pos,bestPoint,bestWheel,bestInitial,bestCurrent,bestRate,cfg)
  end
end
function M.resetSuspension(sourceKey)
  assert(type(sourceKey)=='string' and sourceKey~='', 'Suspension SFX source key required')
  local owner=compression[sourceKey]
  if owner then springStop(sourceKey,owner);compression[sourceKey]=nil end
end
local blockedStatus={
  ['OBSTACLE']=true,['ADAPTIVE BLOCKED']=true,['REROUTE PENDING']=true,
  ['JUNCTION YIELD']=true,['NO ROUTE']=true,['GROUND WAIT']=true,
  ['QUEUE FOLLOW']=true,['PREDICTION']=true,
}
local blockedDecision={[18]=true,[28]=true}
function M.ambient(carsIterator,dt)
  local tp=profiler.begin(false)
  local cfg=settings.get()
  if not cfg.enabled or not cfg.hornEnabled or not cfg.trafficHornEnabled then return end
  if type(carsIterator)~='function' then return end
  ambientScanEpoch=ambientScanEpoch+1
  -- Reuse the traffic roster, not the blocked driver's status, as the
  -- authority for whether its reported obstacle is disabled.
  for id in pairs(disabledTrafficIds) do disabledTrafficIds[id]=nil end
  carsIterator(function(car)
    if car.disabled then disabledTrafficIds[car.id]=true end
  end)
  carsIterator(function(car)
    if not car or car.dormant or car.paused or car.disabled or car.manualControlled or not car.state then return end
    local sound=source(car.vehicleDef).horn
    if not sound then return end
    local ai=car.ai
    if not ai then return end
    local blocked=blockedStatus[ai.workerStatus]==true or blockedDecision[ai.passDecisionCode]==true
    local speed=abs(car.externalSpeedKmh or 0)
    local epoch=car._populationEpoch or 0
    if car._customHornEpoch~=epoch then
      car._customHornEpoch=epoch
      car._customHornKey=car.id..':'..epoch
      car._customHornActiveKey='ambientHorn:'..car._customHornKey
    end
    local key=car._customHornKey
    local activeKey=car._customHornActiveKey
    if disabledTrafficIds[ai.workerBlocker] then
      held[key]=nil
      if activeKey then hornStop(activeKey,true);timedHorns[activeKey]=nil end
      return
    end
    if not blocked or speed>2.5 then held[key]=nil;return end
    seen[key]=ambientScanEpoch
    local rec=held[key]
    if not rec then rec={since=clock,nextAt=clock+cfg.hornWaitSeconds,tries=0};held[key]=rec end
    if clock>=rec.nextAt and clock-rec.since>=cfg.hornWaitSeconds then
      local pos=car.state.pos
      if pos and M.honk(car.vehicleDef,pos,false,key) then
        rec.tries=rec.tries+1;ambientHornOwners[activeKey]=car
      end
      rec.nextAt=clock+cfg.hornCooldownSeconds+car.id%4
    end
  end)
  for key in pairs(held) do if seen[key]~=ambientScanEpoch then held[key]=nil end end
  for key in pairs(seen) do if seen[key]~=ambientScanEpoch then seen[key]=nil end end
  profiler.finish('audio.trafficHornSelection',tp,nil,1)
end
function M.ambientHornPresentation()
  local cfg=settings.get()
  for key,car in pairs(ambientHornOwners) do
    if car.dormant or car.paused or car.disabled or not cfg.enabled or not cfg.hornEnabled or not cfg.trafficHornEnabled then
      hornStop(key,true);timedHorns[key]=nil
    else
      local p=(car.renderPose or car.state).pos
      local v=hornLoops[key]
      hornSet(key,v.path,p.x,p.y,p.z,cfg.hornGain)
    end
  end
end
-- Native held horn and siren keys are attached to an individual procedural driver.
function M.driverHorn(key,def,pos,held)
  local id='driverHorn:'..key
  if not held then hornStop(id);return true end
  local cfg=settings.get()
  local path=source(def).horn
  if not cfg.enabled or not cfg.hornEnabled or not path or not pos then return false end
  return hornSet(id,path,pos.x,pos.y,pos.z,cfg.hornGain)
end
function M.stopSiren(id)
  if not sirenModes[id] then return end
  sirenModes[id]=nil
  loopStop('carSiren:'..id)
end
function M.isSirenOn(id) return id~=nil and sirenModes[id]~=nil end
function M.sirenTick(id,def,pos,disabled)
  local mode=sirenModes[id]
  if not mode then return false end
  if disabled then M.stopSiren(id);return false end
  local key='carSiren:'..id
  local cfg=settings.get()
  local path=(source(def).sirens or EMPTY)[mode]
  if not cfg.enabled or not cfg.sirenEnabled or not pos then
    loopStop(key);return false
  end
  return loopSet(key,path,pos.x,pos.y,pos.z,cfg.sirenGain,1,false,true)
end
function M.toggleSiren(id,def,pos)
  if sirenModes[id] then M.stopSiren(id);return false end
  local tones=source(def).sirens or EMPTY
  local mode=tones.primary and 'primary' or tones.secondary and 'secondary'
  if not mode then return false end
  sirenModes[id]=mode
  if M.sirenTick(id,def,pos,false) then return true end
  M.stopSiren(id)
  return false
end
function M.changeSirenTone(id,def)
  local mode=sirenModes[id]
  local tones=source(def).sirens
  if not mode or not tones or not tones.primary or not tones.secondary then return false end
  mode=mode=='primary' and 'secondary' or 'primary'
  sirenModes[id]=mode
  loopStop('carSiren:'..id)
  return mode
end
-- Tank movement audio follows achieved motor velocity, not the Ctrl key.
-- Uses the exact same positional SFXEmitter pool and loopSet as other vehicles.
local tankAudioConfig=require('envTraffic/audio/tankAudioSettings')
local TANK_YAW='/art/sounds/envtraffic/tank/turret_rotate.wav'
local TANK_PITCH='/art/sounds/envtraffic/tank/turret_rotate.wav' -- independent playback layer until a second WAV is supplied
local TANK_FIRE='/art/sounds/envtraffic/tank/cannon_fire_edited.wav'
local tankEnvelopes={yaw=0,pitch=0}
local function tankLayer(axis,path,velocity,maximum,pos,dt)
  local cfg=tankAudioConfig.get()
  local volumeKey=axis..'Gain'
  local desired=math.min(1,math.abs(tonumber(velocity) or 0)/math.max(1,maximum))
  local old=tankEnvelopes[axis] or 0
  local duration=desired>old and cfg[axis..'FadeIn'] or cfg[axis..'FadeOut']
  local delta=(tonumber(dt) or 0)/math.max(duration,0.01)
  local level=old+math.max(-delta,math.min(delta,desired-old))
  tankEnvelopes[axis]=level
  local key='tankMotor_'..axis
  if pos and level>0.001 then
    loopSet(key,path,pos.x,pos.y,pos.z,cfg[volumeKey]*level,cfg[axis..'Pitch'])
  else loopStop(key) end
end
function M.tankMotorTick(turret,pos,dt,limits)
  local enabled=settings.get().enabled
  tankLayer('yaw',TANK_YAW,enabled and turret and turret.yawVelocity or 0,
    limits and limits.yawSpeed or 45,pos,dt)
  tankLayer('pitch',TANK_PITCH,enabled and turret and turret.pitchVelocity or 0,
    limits and limits.pitchSpeed or 25,pos,dt)
end
function M.tankFire(pos)
  if not pos then return false end
  local cfg=tankAudioConfig.get()
  return M.oneShot(TANK_FIRE,pos.x,pos.y,pos.z,cfg.fireGain,cfg.firePitch,cfg.fireDuration)
end
local function startupEnvelope(age,fade,pitchTime,ratio)
  local volume=fade==0 and 1 or min(1,age/fade)
  local pitch=pitchTime==0 and 1 or min(1,age/pitchTime)
  return volume,ratio+(1-ratio)*pitch
end
-- Snapshot each active engine voice once at shutdown; no new sound is started.
local function shutdownVoices(owner,ids,dt,fade,pitchTime,ratio)
  if not owner.shutdown then
    owner.shutdown={age=0,voices={}}
    for i=1,#ids do
      local id=ids[i]
      local voice=loops[id]
      if voice then
        owner.shutdown.voices[#owner.shutdown.voices+1]={id=id,volume=voice.volume,pitch=voice.pitch}
      end
    end
  end
  local state=owner.shutdown
  state.age=state.age+max(0,min(dt or 0,.2))
  local volumeFactor=fade<=0 and 0 or max(0,1-state.age/fade)
  local pitchFactor=pitchTime<=0 and ratio or 1-(1-ratio)*min(1,state.age/pitchTime)
  for i=1,#state.voices do
    local voice=state.voices[i]
    local active=loops[voice.id]
    if active and volumeFactor>0.001 then
      local vol=voice.volume*volumeFactor
      local pitch=max(.2,voice.pitch*pitchFactor)
      gain(active.obj,vol,pitch)
      active.volume,active.pitch=vol,pitch
    else
      loopStop(voice.id)
    end
  end
end
function M.helitick(state,descriptor,entityId,dt,rearX,rearY,rearZ)
  local keys=heliKeys[entityId or 0]
  if not state and not keys then return end
  if not keys then
    local prefix=entityId and ('heli_'..entityId..'_') or 'heli_'
    keys={main=prefix..'main',layer=prefix..'layer',rear=prefix..'rear',extra=prefix..'extra',startup=0}
    heliKeys[entityId or 0]=keys
  end
  local cfg=settings.get()
  local audio=source(descriptor).helicopter or EMPTY
  local pos=state and state.pos
  if not cfg.enabled or not cfg.heliEnabled or not pos then
    loopStop(keys.main);loopStop(keys.layer);loopStop(keys.rear);loopStop(keys.extra)
    keys.shutdown=nil;keys.startup=0
    return
  end
  if state.disabled or state.waterDisabled or state.rotorObstructed or state.tailBoomGroundShutdown then
    shutdownVoices(keys,{keys.main,keys.layer,keys.rear,keys.extra},dt,
      cfg.heliStopFadeSeconds,cfg.heliStopPitchSeconds,cfg.heliStopPitchRatio)
    keys.startup=0
    return
  end
  keys.shutdown=nil
  keys.startup=keys.startup+max(0,min(dt or 0,.2))
  local startGain,startPitch=startupEnvelope(keys.startup,cfg.heliStartFadeSeconds,
    cfg.heliStartPitchSeconds,cfg.heliStartPitchRatio)
  local rpm=clamp(tonumber(state.rotorRPM) or 0,0,1)
  local collective=clamp(tonumber(state.collective) or 0,0,1)
  local amp=clamp((rpm-0.025)/0.26,0,1)
  local pitch=clamp((cfg.heliMinPitch+(cfg.heliMaxPitch-cfg.heliMinPitch)*rpm)*startPitch,.35,2)
  loopSet(keys.main,audio.engineMain,pos.x,pos.y,pos.z,cfg.heliMainGain*amp*startGain,pitch,true)
  loopSet(keys.layer,audio.engineLayer,pos.x,pos.y,pos.z,
    cfg.heliLayerGain*(0.65+0.35*collective)*amp*startGain,pitch,true)
  local rearPath=audio.rotorConfiguration=='tandem_main' and nil or audio.rearRotor
  loopSet(keys.rear,rearPath,rearX,rearY,rearZ,cfg.heliRearGain*amp*startGain,pitch,true)
  loopSet(keys.extra,audio.extraLayer,pos.x,pos.y,pos.z,cfg.heliExtraGain*amp*startGain,pitch,true)
end
local function presentHeliLoop(id,x,y,z)
  local v=loops[id]
  if not v then return end
  local at=v.position
  at.x,at.y,at.z=x,y,z
  local ok,err=pcall(v.obj.setPosition,v.obj,at)
  if not ok then report(err);loopStop(id) end
end
-- Mixing owns lifetime; the rendered airframe owns spatial positioning.
function M.heliPresentation(pose,entityId,rearX,rearY,rearZ)
  local k=heliKeys[entityId]
  if not k or not pose then return end
  local p=pose.pos
  presentHeliLoop(k.main,p.x,p.y,p.z)
  presentHeliLoop(k.layer,p.x,p.y,p.z)
  presentHeliLoop(k.rear,rearX,rearY,rearZ)
  presentHeliLoop(k.extra,p.x,p.y,p.z)
end
function M.releaseHelicopter(entityId)
  local keys=heliKeys[entityId]
  if not keys then return end
  loopStop(keys.main)
  loopStop(keys.layer)
  loopStop(keys.rear)
  loopStop(keys.extra)
  heliKeys[entityId]=nil
  compression['manualHelicopter:'..entityId]=nil
end
-- Independent GTA SA boat and water audio. Uses only boat physics state and
-- the prepared 3D emitter pool, never airplane sound or wheel/contact logic.
local BOAT_SOUND='art/sounds/envtraffic/boat and water/'
local BOAT={
  start=BOAT_SOUND..'boat_begin_accel_from_nothing_sound_001.wav',
  engine=BOAT_SOUND..'boat_continuous_engine_sound_001.wav',
  idle=BOAT_SOUND..'boat_idle_sound_002.wav',
  skim=BOAT_SOUND..'continuous_go_through_water_sound_004.wav',
  impact=BOAT_SOUND..'drop_into_water_begin_sound_068.wav',
  displacement=BOAT_SOUND..'drop_into_water_end_displacement.wav',
}
-- Water movement loops for non-boat COL vehicles. Unlike boat propulsion
-- audio, this layer depends solely on wet geometry and water-relative motion.
function M.releaseWaterMotion(id)
  local k=waterMotionKeys[id]
  if k then loopStop(k.key);waterMotionKeys[id]=nil end
end
-- Water loops keep their acquired emitter until the release envelope finishes.
-- The voice target may reach zero when a vehicle slows, dries or turns off
-- its water-SFX option; none of these transitions immediately stops playback.
function M.waterMotionTick(id,state,speed,wetFraction,dt)
  local cfg=settings.get()
  local k=waterMotionKeys[id]
  if not state or not state.pos or not cfg.enabled or
      not near(state.pos.x,state.pos.y,state.pos.z) then
    if k then M.releaseWaterMotion(id) end
    return
  end
  local target=0
  if cfg.waterMotionEnabled and (wetFraction or 0)>0 then
    target=clamp((speed-.5)/14,0,.78)*clamp(wetFraction*5,.15,1)*cfg.waterMotionGain
  end
  if not k then
    if target<=.002 then return end
    k={age=0,gain=0,pitch=.83,key='water_motion_'..tostring(id)}
    waterMotionKeys[id]=k
  end
  local step=clamp(dt or 0,0,.25)
  local old=k.gain
  if target>old then
    k.gain=min(target,old+step*2.5)
  else
    k.gain=max(target,old-step*.78*max(.01,cfg.waterMotionGain)/max(.1,cfg.waterMotionFadeOut))
  end
  k.age=k.age+step
  if k.age<.08 and k.gain>.003 then return end
  k.age=0
  if k.gain<=.003 and target<=.002 then
    M.releaseWaterMotion(id)
    return
  end
  local pos=state.pos
  if target>.002 then k.pitch=clamp(.83+speed*.013,.83,1.32) end
  loopSet(k.key,BOAT.skim,pos.x,pos.y,pos.z,k.gain,k.pitch,true)
end
function M.waterMotionPresentation(id,pose)
  local k=waterMotionKeys[id]
  local v=k and loops[k.key]
  if v and pose and pose.pos then
    local p=pose.pos
    local at=v.position
    at.x,at.y,at.z=p.x,p.y,p.z
    v.obj:setPosition(at)
  end
end
function M.releaseBoat(entityId)
  local k=boatKeys[entityId]
  if not k then return end
  for _,id in pairs(k.loops) do loopStop(id) end
  boatKeys[entityId]=nil
end
function M.boatTick(state,entityId,dt)
  if entityId==nil then return end
  local k=boatKeys[entityId]
  local cfg=settings.get()
  local disabled=state and (state.disabled or state.waterDisabled)
  if disabled and not k then return end
  if not state or not state.pos or not cfg.enabled or
      not near(state.pos.x,state.pos.y,state.pos.z) then
    if k then M.releaseBoat(entityId) end
    return
  end
  if not k then
    local prefix='boat_'..tostring(entityId)..'_'
    k={loops={idle=prefix..'idle',engine=prefix..'engine',skim=prefix..'skim'},
       rpm=0,prevThrottle=0,age=0,pendingImpactAt=nil,pendingImpactStrength=0,lastImpact=-10,
       startCooldown=0,nextVoiceUpdate=0,skimGain=0,engineFade=0,enginePitchFade=0,wasDisabled=false}
    boatKeys[entityId]=k
  end
  local step=clamp(dt,0,0.25)
  if disabled~=k.wasDisabled then k.wasDisabled=disabled end
  local fadeSeconds=disabled and cfg.boatStopFadeSeconds or cfg.boatStartFadeSeconds
  local pitchSeconds=disabled and cfg.boatStopPitchSeconds or cfg.boatStartPitchSeconds
  local endFactor=disabled and 0 or 1
  local increment=fadeSeconds<=0 and 1 or step/fadeSeconds
  local pitchIncrement=pitchSeconds<=0 and 1 or step/pitchSeconds
  k.engineFade=clamp(k.engineFade+ (endFactor>k.engineFade and increment or -increment),0,1)
  k.enginePitchFade=clamp(k.enginePitchFade+(endFactor>k.enginePitchFade and pitchIncrement or -pitchIncrement),0,1)
  if disabled and k.engineFade<=0 and k.enginePitchFade<=0 then
    M.releaseBoat(entityId)
    return
  end
  k.age=k.age+step
  k.startCooldown=max(0,k.startCooldown-step)
  local throttle=clamp(state.throttle or 0,-1,1)
  local effort=abs(throttle)
  local immersed=clamp(state.debug.immersion or 0,0,1)
  local pos=state.pos
  local v=state.vel or zeroPosition
  local speed=math.sqrt((v.x or 0)^2+(v.y or 0)^2+(v.z or 0)^2)
  local forward=max(0,abs((v.x or 0)*(state.forward and state.forward.x or 0)+
                            (v.y or 0)*(state.forward and state.forward.y or 0)+
                            (v.z or 0)*(state.forward and state.forward.z or 0)))
  -- Engine-speed producer at GTA SA 0x6F1B1F..0x6F1B35 is a
  -- target-following integrator. Exact ROM constants are not yet recovered;
  -- keep this approximate, self-contained signal independent of boat thrust.
  local target=disabled and 0 or (throttle>=0 and 1 or -1)*(0.16+0.84*effort)
  local response=(effort>0.04 and 3.2 or 1.7)
  k.rpm=k.rpm+(target-k.rpm)*clamp(step*response,0,1)
  local rpm=clamp(abs(k.rpm),0,1)
  local pitch=clamp(0.80+rpm*0.48,0.55,1.55)
  local pitchRatio=disabled and cfg.boatStopPitchRatio or cfg.boatStartPitchRatio
  pitch=pitch*(pitchRatio+(1-pitchRatio)*k.enginePitchFade)
  if not disabled and effort>0.24 and abs(k.prevThrottle)<0.08 and k.startCooldown<=0 then
    M.oneShot(BOAT.start,pos.x,pos.y,pos.z,0.58,clamp(0.9+rpm*0.2,0.5,2),1.7)
    k.startCooldown=1.8
  end
  -- Mixer updates run at 10 Hz. Render-frame presentation owns emitter positions.
  if k.age>=k.nextVoiceUpdate then
  k.nextVoiceUpdate=k.age+0.1
  loopSet(k.loops.idle,BOAT.idle,pos.x,pos.y,pos.z,
    k.engineFade*0.38*(1-clamp(rpm*1.25,0,0.88)),(0.9+0.13*rpm)*(pitchRatio+(1-pitchRatio)*k.enginePitchFade),true)
  loopSet(k.loops.engine,BOAT.engine,pos.x,pos.y,pos.z,
    k.engineFade*(0.15+0.70*rpm),pitch,true)
  local skim=clamp(forward/13.0,0,1)*clamp(immersed*4,0,1)
  if disabled or cfg.waterMotionEnabled==false then skim=0 end
  local requested=0.78*skim*(cfg.waterMotionGain or 1)
  local previous=k.skimGain or 0
  if requested>previous then
    k.skimGain=min(requested,previous+0.25)
  else
    k.skimGain=max(requested,previous-.1*.78*max(.01,cfg.waterMotionGain or 1)/max(.1,cfg.waterMotionFadeOut or .85))
  end
  loopSet(k.loops.skim,BOAT.skim,pos.x,pos.y,pos.z,
    k.skimGain,clamp(0.85+0.40*clamp(speed/17,0,1),0.5,2),true)
  end
  -- Substep immersion gain and downward velocity measure impact strength.
  -- This also detects bounces where the hull never becomes completely dry.
  local strength=state.audioEntryStrength or 0
  if strength>0 and k.age>0.25 and k.age-k.lastImpact>1.0 then
    M.oneShot(BOAT.impact,pos.x,pos.y,pos.z,0.12+1.08*strength,1,2.0)
    k.pendingImpactAt=k.age+0.26
    k.pendingImpactStrength=strength
    k.lastImpact=k.age
  end
  if k.pendingImpactAt and k.age>=k.pendingImpactAt then
    M.oneShot(BOAT.displacement,pos.x,pos.y,pos.z,
      0.10+1.08*k.pendingImpactStrength,1,2.1)
    k.pendingImpactAt=nil
  end
  k.prevThrottle=throttle
end
-- Follow the render-predicted hull pose every graphics frame. Loop lifecycle
-- and gain/pitch remain owned by boatTick; no render-time emitter acquisition.
function M.boatPresentation(pose,entityId)
  local k=boatKeys[entityId]
  if not k or not pose then return end
  local pos=pose.pos
  local ids=k.loops
  local v=loops[ids.idle]
  if v then
    local at=v.position
    at.x,at.y,at.z=pos.x,pos.y,pos.z
    v.obj:setPosition(at)
  end
  v=loops[ids.engine]
  if v then
    local at=v.position
    at.x,at.y,at.z=pos.x,pos.y,pos.z
    v.obj:setPosition(at)
  end
  v=loops[ids.skim]
  if v then
    local at=v.position
    at.x,at.y,at.z=pos.x,pos.y,pos.z
    v.obj:setPosition(at)
  end
end
-- Aircraft audio is driven by converter-authored vehicle.json.audioSFX.airplane.
-- Source frame points are local GTA/Beam converted coordinates, matching the
-- procedural aircraft renderer. No mid-flight emitter creation is allowed.
local function aircraftWorld(s,p)
  local x,y,z=p.x or 0,p.y or 0,p.z or 0
  local q=s.pos
  local r,f,u=s.right,s.forward,s.up
  return q.x+r.x*x+f.x*y+u.x*z,
    q.y+r.y*x+f.y*y+u.y*z,
    q.z+r.z*x+f.z*y+u.z*z
end
local ORIGIN={x=0,y=0,z=0}
local function aircraftStop(k)
  for _,id in ipairs(k.ids) do loopStop(id) end
  -- Cancel deferred voice starts so an out-of-range aircraft does not retain
  -- stale phase deadlines when it becomes audible again.
  k.pendingStarts={}
  k.startup=0
end
-- Identical WAVs starting on the same audio sample can phase-lock and create
-- comb filtering across engines. Offset the START of each engine's loops,
-- never their transforms or their throttle/volume updates. This avoids
-- relying on unsupported SFXEmitter sample-seek APIs.
local AIRCRAFT_ENGINE_PHASE_STEP=0.137 -- seconds between engine voice starts
local function aircraftLoopSet(k,key,path,x,y,z,volume,pitch,engineIndex)
  if not path or volume<=0.001 then
    k.pendingStarts[key]=nil
    return loopSet(key,path,x,y,z,volume,pitch,true)
  end
  if not loops[key] then
    local deadline=k.pendingStarts[key]
    if deadline==nil then
      deadline=clock+(engineIndex-1)*AIRCRAFT_ENGINE_PHASE_STEP
      k.pendingStarts[key]=deadline
    end
    if clock+1e-6<deadline then return false end
  end
  k.pendingStarts[key]=nil
  return loopSet(key,path,x,y,z,volume,pitch,true)
end
function M.releaseAirplane(entityId)
  local k=planeKeys[entityId]
  if k then aircraftStop(k);planeKeys[entityId]=nil end
end
function M.planeTick(state,descriptor,anchors,entityId,dt,kind)
  if entityId==nil then return end
  local cfg=settings.get()
  local audio=source(descriptor).airplane
  local k=planeKeys[entityId]
  if not state or not state.pos or type(audio)~='table' or
      not cfg.enabled or not cfg.planeEnabled or not near(state.pos.x,state.pos.y,state.pos.z) then
    if k then aircraftStop(k) end
    return
  end
  local mode=audio.emitterMode
  local off=state.disabled or state.waterDisabled
  if off then
    if k then
      local prefix=kind=='hovercraft' and 'hovercraft' or 'plane'
      shutdownVoices(k,k.ids,dt,cfg[prefix..'StopFadeSeconds'],
        cfg[prefix..'StopPitchSeconds'],cfg[prefix..'StopPitchRatio'])
      k.startup=0
    end
    return
  end
  if k then k.shutdown=nil end
  local points=nil
  if mode=='per_propeller' or mode=='single_fan' then points=anchors and anchors.propellers
  elseif mode=='per_engine' then points=anchors and anchors.engines end
  if type(points)~='table' or #points==0 then points={ORIGIN} end
  -- Cap malformed descriptors and avoid unbounded emitter growth.
  local count=mode=='single_fan' and 1 or min(#points,4)
  local signature=tostring(mode)..':'..tostring(count)
  if k and k.signature~=signature then M.releaseAirplane(entityId);k=nil end
  if not k then
    k={signature=signature,mode=mode,count=count,ids={},lastThrottle=0,demand=0,speedDemand=0,throttleEnvelope=0,throttleBoost=0,propSpeedDemand=0,propThrottleEnvelope=0,pendingStarts={},startup=0}
    for i=1,count do
      for _,layer in ipairs({'prop','main','layer','exhaust','rumble','whoosh'}) do
        local id='plane_'..tostring(entityId)..'_'..i..'_'..layer
        k[layer..i]=id;k.ids[#k.ids+1]=id
      end
    end
    planeKeys[entityId]=k
  end
  local throttle=clamp(tonumber(state.throttle) or 0,0,1)
  local step=clamp(tonumber(dt) or 0,0,0.2)
  k.startup=k.startup+step
  kind=kind=='hovercraft' and 'hovercraft' or 'plane'
  local startGain,startPitch=startupEnvelope(k.startup,
    cfg[kind..'StartFadeSeconds'],cfg[kind..'StartPitchSeconds'],cfg[kind..'StartPitchRatio'])
  -- Keep the acceleration/takeoff loop playing even with throttle released.
  -- Its baseline loudness follows actual aircraft speed, not engine input;
  -- pressing throttle adds a smaller boost on top of that speed layer.
  -- Ground-speed telemetry is in km/h; the fallback uses physics velocity in m/s.
  local speedKmh=tonumber(state.speedKmh)
  if speedKmh==nil and type(state.vel)=='table' then
    local v=state.vel
    speedKmh=math.sqrt((v.x or 0)^2+(v.y or 0)^2+(v.z or 0)^2)*3.6
  end
  local speedFraction=clamp(max(0,speedKmh or 0)/240,0,1)
  -- Preserve the speed-driven layer independently of throttle input.
  local speedTarget=0.06+0.74*speedFraction
  k.speedDemand=k.speedDemand+(speedTarget-k.speedDemand)*(1-math.exp(-step*4.5))
  -- Smooth the actual throttle input ONCE and use that envelope for every
  -- jet sound path that responds to throttle, including the normal engine,
  -- takeoff layer, exhaust, rumble, whoosh, and pitch. This avoids the abrupt
  -- unsmoothed throttle spikes that bypassed the UI fade control.
  -- Fade duration approximates the time to complete 95% of each change.
  local fade=cfg.planeThrottleBoostFadeSeconds
  if fade<=0.001 then
    k.throttleEnvelope=throttle
  else
    local response=1-math.exp(-step*3.0/fade)
    k.throttleEnvelope=k.throttleEnvelope+(throttle-k.throttleEnvelope)*response
  end
  local smoothThrottle=clamp(k.throttleEnvelope,0,1)
  -- The UI boost percentage is specifically the increase to the continuous
  -- acceleration/takeoff sample, NOT a second sample and not a global gain.
  k.throttleBoost=clamp(cfg.planeThrottleBoostPercent/100,0,1)*smoothThrottle
  local layerVolume=(0.12+0.88*k.speedDemand)*(1+k.throttleBoost)
  -- Other jet layers retain their original independent mixing percentages,
  -- but the throttle contribution now uses the same smooth envelope.
  local overlayDemand=clamp(k.speedDemand+0.20*smoothThrottle,0,1)
  k.demand=overlayDemand
  local running=0.42+0.58*smoothThrottle
  local pitch=cfg.planeMinPitch+(cfg.planeMaxPitch-cfg.planeMinPitch)*smoothThrottle
  -- Propeller/fan loops are independent from the jet mixer. Their WAV plays
  -- continuously; speed supplies baseline volume and throttle only increases
  -- the SAME loop's gain. Separate controls preserve existing jet settings.
  local propSpeedFraction=clamp(max(0,speedKmh or 0)/cfg.planePropSpeedFullKmh,0,1)
  local propSpeedTarget=0.06+0.74*propSpeedFraction
  k.propSpeedDemand=k.propSpeedDemand+(propSpeedTarget-k.propSpeedDemand)*(1-math.exp(-step*4.5))
  local propFade=cfg.planePropBoostFadeSeconds
  if propFade<=0.001 then
    k.propThrottleEnvelope=throttle
  else
    local response=1-math.exp(-step*3.0/propFade)
    k.propThrottleEnvelope=k.propThrottleEnvelope+(throttle-k.propThrottleEnvelope)*response
  end
  local propThrottle=clamp(k.propThrottleEnvelope,0,1)
  local propBoost=clamp(cfg.planePropBoostPercent/100,0,1)*propThrottle
  local propVolume=(0.12+0.88*k.propSpeedDemand)*(1+propBoost)
  local propMin=kind=='hovercraft' and cfg.hovercraftMinPitch or cfg.planePropMinPitch
  local propMax=kind=='hovercraft' and cfg.hovercraftMaxPitch or cfg.planePropMaxPitch
  local propPitch=propMin+(propMax-propMin)*propThrottle
  local rpmFactor=kind=='plane' and state.damageEngineRpmFactor or 1
  pitch=clamp(pitch*startPitch*rpmFactor,.2,2)
  propPitch=clamp(propPitch*startPitch*rpmFactor,.2,2)
  propVolume=propVolume*startGain
  layerVolume=layerVolume*startGain
  running=running*startGain
  local overlays=type(audio.overlays)=='table' and audio.overlays or EMPTY
  local gains=type(audio.overlayGains)=='table' and audio.overlayGains or EMPTY
  local divisor=count>1 and (1/math.sqrt(count)) or 1
  for i=1,count do
    local p=points[i]
    local x,y,z=aircraftWorld(state,p)
    local scale=divisor
    if mode=='per_propeller' or mode=='single_fan' then
      aircraftLoopSet(k,k['prop'..i],audio.propeller,x,y,z,
        cfg.planePropGain*scale*propVolume,propPitch,i)
    else
      aircraftLoopSet(k,k['main'..i],audio.engineMain,x,y,z,
        cfg.planeJetMainGain*scale*running,pitch,i)
      aircraftLoopSet(k,k['layer'..i],audio.engineLayer,x,y,z,
        cfg.planeJetLayerGain*scale*layerVolume,pitch,i)
      local over=0.04+0.96*overlayDemand
      aircraftLoopSet(k,k['exhaust'..i],overlays.exhaust,x,y,z,
        cfg.planeExhaustGain*scale*clamp(tonumber(gains.exhaust) or 0,0,3)*over*startGain,pitch,i)
      aircraftLoopSet(k,k['rumble'..i],overlays.rumble,x,y,z,
        cfg.planeRumbleGain*scale*clamp(tonumber(gains.rumble) or 0,0,3)*over*startGain,pitch,i)
      aircraftLoopSet(k,k['whoosh'..i],overlays.whoosh,x,y,z,
        cfg.planeWhooshGain*scale*clamp(tonumber(gains.whoosh) or 0,0,3)*over*startGain,pitch,i)
    end
  end
end
-- Position airplane emitters in the SAME onPreRender phase as the procedural
-- aircraft meshes, using their render-predicted pose. Never apply a catch-up
-- interval or interpolate the emitter independently of the displayed model.
-- The onUpdate planeTick still owns loop creation, mixing, and lifetime.
function M.planePresentation(state,anchors,entityId)
  local k=planeKeys[entityId]
  if not k or not state or not state.pos then return end
  local mode=k.mode
  local points=(mode=='per_propeller' or mode=='single_fan') and
    (anchors and anchors.propellers) or (anchors and anchors.engines)
  if type(points)~='table' or #points==0 then points={ORIGIN} end
  for i=1,k.count do
    local p=points[i] or ORIGIN
    local x,y,z=aircraftWorld(state,p)
    for _,layer in ipairs({'prop','main','layer','exhaust','rumble','whoosh'}) do
      local id=k[layer..i]
      local v=id and loops[id]
      if v then
        local at=v.position
        at.x,at.y,at.z=x,y,z
        local ok,err=pcall(v.obj.setPosition,v.obj,at)
        if not ok then report(err);loopStop(id) end
      end
    end
  end
end
local WIND_FILE='/art/sounds/envtraffic/impactsfx/wind_sound_001.wav'
local WIND_PREFIX={car='windCar',helicopter='windHeli',
  plane='windPlane',hovercraft='windHovercraft',boat='windBoat'}
local function windKey(kind,id)
  return id
end
function M.windInit(kind,id)
  local key=windKey(kind,id)
  if windVoices[key] then return end
  local voice=prepared.createDedicated(WIND_FILE)
  if not voice and not windMissing then
    windMissing=true
    log('W','EnvTrafficCustomSFX','Optional wind loop missing: '..WIND_FILE)
  end
  windVoices[key]={voice=voice,level=0,elapsed=0,prefix=WIND_PREFIX[kind]}
end
function M.windRelease(kind,id)
  local key=windKey(kind,id)
  local w=windVoices[key]
  if w then
    prepared.destroyDedicated(w.voice)
    windVoices[key]=nil
  end
end
function M.windStep(kind,id,state,dt)
  local w=windVoices[windKey(kind,id)]
  if not w or not w.voice or not state then return end
  w.elapsed=w.elapsed+dt
  if w.elapsed<.08 then return end
  local step=w.elapsed;w.elapsed=0
  local cfg=settings.get()
  local prefix=w.prefix
  local moving=state.vel or state.moveSpeed
  if not moving then return end
  local vx,vy,vz=moving.x,moving.y,moving.z
  local speed=math.sqrt(vx*vx+vy*vy+vz*vz)*
    (kind=='car' and 180 or 3.6)
  local start=cfg[prefix..'StartKmh']
  local target=cfg[prefix..'Enabled'] and
    cfg[prefix..'Gain']*clamp((speed-start)/max(1,cfg[prefix..'FullKmh']-start),0,1) or 0
  local fade=target>w.level and cfg[prefix..'FadeIn'] or cfg[prefix..'FadeOut']
  local factor=fade<=0 and 1 or min(1,step/fade)
  w.level=w.level+(target-w.level)*factor
  local v=w.voice
  if w.level<=.001 then
    w.level=0
    if v.playing then v.obj:stop();v.playing=false end
    return
  end
  local speedRatio=clamp((speed-start)/max(1,cfg[prefix..'FullKmh']-start),0,1)
  local pitch=cfg[prefix..'PitchMin']+(cfg[prefix..'PitchMax']-cfg[prefix..'PitchMin'])*speedRatio
  gain(v.obj,w.level,pitch)
  if not v.playing then
    local p=state.pos
    if p then
      local at=v.position
      at.x,at.y,at.z=p.x,p.y,p.z
      v.obj:setPosition(at)
    end
    v.obj:play();v.playing=true
  end
end
function M.windPresentation(kind,id,pose)
  local w=windVoices[windKey(kind,id)]
  if not w or not w.voice or not w.voice.playing or not pose then return end
  local p=pose.pos or pose
  if not p then return end
  local v=w.voice
  local at=v.position
  at.x,at.y,at.z=p.x,p.y,p.z
  v.obj:setPosition(at)
end
function M.tick(dt,realDt)
  local tp=profiler.begin(false)
  local step=clamp(tonumber(realDt or dt) or 0,0,0.5)
  clock=clock+step
  settings.tick(step)
  for key,untilTime in pairs(timedHorns) do
    if clock>=untilTime or not settings.get().enabled or not settings.get().hornEnabled then
      hornStop(key);timedHorns[key]=nil
    end
  end
  hornTickReleases()
  if hornPreviewPath then
    local at=lod.distanceReference() or zeroPosition
    if not hornSet('hornPreview',hornPreviewPath,at.x,at.y,at.z,settings.get().hornGain) then
      hornPreviewPath=nil
    end
  end
  prepared.tickShots(clock)
  local springCfg=settings.get()
  for key,owner in pairs(activeSprings) do
    local event=owner.event
    if not springCfg.enabled or not springCfg.springEnabled or not springCfg.springRecoveryAudio then
      springStop(key,owner)
    else
      if clock-event.lastContactAt>0.35 then springRelease(event,clock) end
      springVoiceUpdate(key,owner,springCfg)
    end
  end
  profiler.finish('audio.emitter.maintenance',tp,nil,prepared.count())
end
function M.resetAmbient(id)
  local prefix=tostring(id)..':'
  for key in pairs(compression) do
    if key:sub(1,#prefix)==prefix then M.resetSuspension(key) end
  end
  for key in pairs(held) do
    if key:sub(1,#prefix)==prefix then held[key]=nil end
  end
  local hornPrefix='ambientHorn:'..prefix
  for key in pairs(timedHorns) do
    if key:sub(1,#hornPrefix)==hornPrefix then
      hornStop(key);timedHorns[key]=nil
    end
  end
end
function M.resetManual()
  tankEnvelopes.yaw=0;tankEnvelopes.pitch=0
  loopStop('tankMotor_yaw');loopStop('tankMotor_pitch')
  manualHornOn=false
  hornStop('manualHorn')
  M.resetSuspension('manualCar')
end
function M.destroy()
  M.resetManual()
  for key in pairs(hornLoops) do hornStop(key,true) end
  for _,v in ipairs(hornReleases) do stop(v) end
  hornReleases={}
  for key in pairs(loops) do loopStop(key) end
  held={};seen={};ambientScanEpoch=0;timedHorns={};discoveredHorns=nil
  hornPathCache={};heliKeys={};planeKeys={};boatKeys={};waterMotionKeys={};missingAudio={};windVoices={};windMissing=false
  for key,owner in pairs(activeSprings) do springStop(key,owner) end
  compression={};activeSprings={};sirenModes={}
  hornPreviewPath=nil;clock=0
  prepared.destroy()
  statistics.destroyed=statistics.created
end
function M.snapshot(selectedCarId)
  local loopCount=0
  for _ in pairs(loops) do loopCount=loopCount+1 end
  for _ in pairs(hornLoops) do loopCount=loopCount+1 end
  local springCount=0
  for _ in pairs(activeSprings) do springCount=springCount+1 end
  return {played=statistics.played,missing=statistics.missing,filtered=statistics.filtered,
    errors=statistics.errors,lastError=statistics.lastError,springVoices=springCount,
    created=statistics.created,destroyed=statistics.destroyed,
    liveEmitters=statistics.created-statistics.destroyed,activeLoops=loopCount,
    sirenOn=M.isSirenOn(selectedCarId),hornOn=manualHornOn}
end
return M
