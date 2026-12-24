-- Optional GTA SA sound-pack playback. Never owns tire or vehicle physics.
local M={}
local lod=require('envTraffic/presentation/lod')
local profiler=require('envTraffic/diagnostics/profiler')
local settings=require('envTraffic/config/vehicleRuntimeSettings')
local prepared=require('envTraffic/audio/preparedEmitters')
local engineProfiles=require('envTraffic/audio/saEngineProfiles')
local healthSettings=require('envTraffic/config/healthSettings')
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
local function hornNear(x,y,z)
  local listener=lod.distanceReference()
  if not listener then return true end
  local cfg=settings.getAudio()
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
function M.oneShot(path,x,y,z,volume,pitch,duration)
  local cfg=settings.getAudio()
  if not cfg.enabled then return false end
  if not (finite(x) and finite(y) and finite(z)) then return false end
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
-- Aircraft pose has an orthonormal right/forward/up basis. Native cone axis
-- is local +Y; rear uses the same basis rotated 180 degrees about local Z.
local function placeDirectionalVoice(v,pose)
  local r,f,u=pose.right,pose.forward,pose.up
  local m00,m01,m02=r.x,f.x,u.x
  local m10,m11,m12=r.y,f.y,u.y
  local m20,m21,m22=r.z,f.z,u.z
  local x,y,z,w
  local tr=m00+m11+m22
  if tr>0 then
    local t=math.sqrt(tr+1)*2;w=.25*t;x=(m21-m12)/t;y=(m02-m20)/t;z=(m10-m01)/t
  elseif m00>m11 and m00>m22 then
    local t=math.sqrt(1+m00-m11-m22)*2;w=(m21-m12)/t;x=.25*t;y=(m01+m10)/t;z=(m02+m20)/t
  elseif m11>m22 then
    local t=math.sqrt(1+m11-m00-m22)*2;w=(m02-m20)/t;x=(m01+m10)/t;y=.25*t;z=(m12+m21)/t
  else
    local t=math.sqrt(1+m22-m00-m11)*2;w=(m10-m01)/t;x=(m02+m20)/t;y=(m12+m21)/t;z=.25*t
  end
  local p=pose.pos
  if v.coneDirection==1 then v.obj:setPosRot(p.x,p.y,p.z,-x,-y,-z,w)
  else v.obj:setPosRot(p.x,p.y,p.z,-y,x,-w,-z) end
end
local function loopSet(key,path,x,y,z,volume,pitch,deferPosition,forcePosition,aircraftPose)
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
      if v.coneDirection then placeDirectionalVoice(v,aircraftPose)
      else obj:setPosition(at) end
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
  if hornSet('hornPreview',path,at.x,at.y,at.z,settings.getAudio().hornGain) then
    hornPreviewPath=path
    return true
  end
  return false
end
function M.isHornPreviewing(path) return hornPreviewPath==path end
function M.refreshDistance()
  local cfg=settings.getAudio()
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
  local cfg=settings.getAudio()
  local path=source(def).horn
  if not cfg.enabled or not cfg.hornEnabled or not pos or not path then return false end
  if not hornSet('manualHorn',path,pos.x,pos.y,pos.z,cfg.hornGain) then return false end
  manualHornOn=true
  statistics.played=statistics.played+1
  return true
end
function M.hornTick(def,pos)
  local cfg=settings.getAudio()
  if not manualHornOn or not cfg.enabled or not cfg.hornEnabled or not pos then
    manualHornOn=false;hornStop('manualHorn');return
  end
  local path=source(def).horn
  if not hornSet('manualHorn',path,pos.x,pos.y,pos.z,cfg.hornGain) then
    manualHornOn=false;hornStop('manualHorn')
  end
end
function M.honk(def,pos,forced,timedKey)
  local cfg=settings.getAudio()
  if not cfg.enabled or not cfg.hornEnabled then return false end
  local sound=source(def).horn
  if not (pos and sound) then return false end
  if timedKey then
    if not forced and not hornNear(pos.x,pos.y,pos.z) then
      statistics.filtered=statistics.filtered+1
      return false
    end
    local key='ambientHorn:'..tostring(timedKey)
    if not hornSet(key,sound,pos.x,pos.y,pos.z,cfg.hornGain) then return false end
    timedHorns[key]=clock+settings.hornDuration(sound)
    statistics.played=statistics.played+1
    return true
  end
  if not forced and not hornNear(pos.x,pos.y,pos.z) then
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
  local cfg=settings.getAudio()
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
  local cfg=settings.getAudio()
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
  local cfg=settings.getAudio()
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
  local cfg=settings.getAudio()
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
  local cfg=settings.getAudio()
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
  local cfg=settings.getAudio()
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
local tankEnvelopes={}
local tankMotorFrame=0
function M.beginTankMotorFrame() tankMotorFrame=tankMotorFrame+1 end
local function tankLayer(state,axis,path,velocity,maximum,pos,dt)
  local cfg=tankAudioConfig.get()
  local desired=math.min(1,math.abs(velocity)/math.max(1,maximum))
  local old=state[axis]
  local duration=desired>old and cfg[axis..'FadeIn'] or cfg[axis..'FadeOut']
  local delta=dt/math.max(duration,0.01)
  local level=old+math.max(-delta,math.min(delta,desired-old))
  state[axis]=level
  local key=state.prefix..axis
  if pos and level>0.001 then
    loopSet(key,path,pos.x,pos.y,pos.z,cfg[axis..'Gain']*level,cfg[axis..'Pitch'])
  else loopStop(key) end
end
function M.tankMotorTick(owner,turret,pos,dt,limits)
  local state=tankEnvelopes[owner]
  local enabled=settings.getAudio().enabled
  local yaw=enabled and turret.yawVelocity or 0
  local pitch=enabled and turret.pitchVelocity or 0
  if not state then
    if yaw==0 and pitch==0 then return end
    state={yaw=0,pitch=0,prefix='tankMotor:'..tostring(owner)..':'}
    tankEnvelopes[owner]=state
  end
  state.frame=tankMotorFrame
  tankLayer(state,'yaw',TANK_YAW,yaw,limits.yawSpeed,pos,dt)
  tankLayer(state,'pitch',TANK_PITCH,pitch,limits.pitchSpeed,pos,dt)
end
function M.endTankMotorFrame()
  for owner,state in pairs(tankEnvelopes) do
    if state.frame~=tankMotorFrame or (state.yaw==0 and state.pitch==0) then
      loopStop(state.prefix..'yaw');loopStop(state.prefix..'pitch');tankEnvelopes[owner]=nil
    end
  end
end
function M.tankFire(pos)
  if not pos then return false end
  local cfg=tankAudioConfig.get()
  return M.oneShot(TANK_FIRE,pos.x,pos.y,pos.z,cfg.fireGain,cfg.firePitch,cfg.fireDuration)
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
-- SA rotor curves: 0x8CBE18 / 0x8CBE40. Physics owns normalized rotorRPM.
local function heliFactors(rpm)
  if rpm<=.15 then return 0,0 end
  if rpm<=.38 then
    local t=(rpm-.15)/.23
    return .6*t,.4*t
  end
  if rpm<=.63 then
    local t=(rpm-.38)/.25
    return .6+.4*t,.4+.3*t
  end
  return 1,.7+.3*(rpm-.63)/.37
end
local aircraftViews={}
local aircraftViewFrame=false
local aircraftFallback
function M.beginAircraftAudioFrame() aircraftViewFrame=false end
-- Shared camera distance still owns admission and the SA distant-layer fade.
-- Native 3D audio now owns front/rear angular attenuation.
local function aircraftDistance(p)
  if not aircraftViewFrame then
    lod.collectCameras(aircraftViews)
    aircraftFallback=aircraftViews.count==0 and lod.distanceReference() or nil
    aircraftViewFrame=true
  end
  local best=math.huge
  for i=1,aircraftViews.count do
    local c=aircraftViews[i].pos
    local x,y,z=p.x-c.x,p.y-c.y,p.z-c.z
    local d=x*x+y*y+z*z
    if d<best then best=d end
  end
  if aircraftFallback then
    local dx,dy,dz=p.x-aircraftFallback.x,p.y-aircraftFallback.y,p.z-aircraftFallback.z
    best=dx*dx+dy*dy+dz*dz
  end
  if best==math.huge then return nil end
  return math.sqrt(best)
end
local DB8=10^(.4)
local RC_GAIN=10^(-.3)
local function stopHeli(k)
  for i=1,#k.ids do loopStop(k.ids[i]) end
end
-- Diagnostic F: V1281 mixer and original default gains for the Maverick family.
-- Descriptor paths are resolved by the existing mounted audio pack.
local function legacyMaverickTick(k,state,cfg,dt,x,y,z)
  if state.disabled or state.waterDisabled or state.rotorObstructed or state.tailBoomGroundShutdown then
    shutdownVoices(k,k.ids,dt,2.3900001,2.4000001,.5)
    k.startup=0
    return
  end
  k.shutdown=nil
  k.startup=k.startup+max(0,min(dt,.2))
  local startGain=min(1,k.startup/2.69000006)
  local startPitch=.65+.35*startGain
  local rpm=clamp(state.rotorRPM,0,1)
  local collective=clamp(state.collective,0,1)
  local amp=clamp((rpm-.025)/.26,0,1)
  local pitch=clamp((.85+(1.15-.85)*rpm)*startPitch,.35,2)
  local p,a=state.pos,k.audio
  loopSet(k.front,a.engineMain,p.x,p.y,p.z,.310000002*amp*startGain,pitch,true)
  loopSet(k.rear,a.engineLayer,p.x,p.y,p.z,.75*(.65+.35*collective)*amp*startGain,pitch,true)
  loopSet(k.distant,a.extraLayer,p.x,p.y,p.z,.25*amp*startGain,pitch,true)
  if k.tail and not state.damageTailRotorLost then
    loopSet(k.tail,k.tailPath,x,y,z,.0599999987*amp*startGain,pitch,true)
  end
end
function M.helitick(state,descriptor,entityId,dt,health,tailX,tailY,tailZ)
  local k=heliKeys[entityId]
  local cfg=settings.getAudio()
  if not state or state.mainRotorDetached or not cfg.enabled or not cfg.heliEnabled then
    if k then stopHeli(k);k.shutdown=nil;k.pitch=nil;k.elapsed=0;k.startup=0 end
    return
  end
  if not (k and k.legacy) and not engineProfiles.usesLegacyMaverick(descriptor) and (state.disabled or state.waterDisabled or state.tailBoomGroundShutdown) then
    if k then
      shutdownVoices(k,k.ids,dt,cfg.heliStopFadeSeconds,cfg.heliStopPitchSeconds,cfg.heliStopPitchRatio)
      k.pitch=nil;k.elapsed=0
    end
    return
  end
  if not k then
    local prefix='heli_'..entityId..'_'
    local profile=descriptor.saEngineProfile
    k={profile=profile,front=prefix..'front',rear=prefix..'rear',distant=prefix..'distant',elapsed=0}
    k.ids={k.front,k.rear,k.distant}
    if engineProfiles.usesLegacyMaverick(descriptor) then
      k.legacy=true;k.startup=0;k.audio=engineProfiles.legacyMaverickAudio
      log('I','EnvTrafficHeliAudioG','Legacy Maverick audio: '..entityId..' main='..tostring(k.audio.engineMain)..' layer='..tostring(k.audio.engineLayer)..' extra='..tostring(k.audio.extraLayer)..' tail='..tostring(k.audio.rearRotor))
    end
    if profile and not profile.rc then
      local audio=k.legacy and k.audio or source(descriptor).helicopter or EMPTY
      if audio.rotorConfiguration~='tandem_main' and audio.rearRotor then
        k.tail=prefix..'tail'
        k.tailPath=audio.rearRotor
        k.ids[#k.ids+1]=k.tail
      end
    end
    heliKeys[entityId]=k
  end
  if k.legacy then legacyMaverickTick(k,state,cfg,dt,tailX,tailY,tailZ);return end
  if not k.profile then return end
  k.shutdown=nil
  k.elapsed=k.elapsed+dt
  if k.pitch and k.elapsed<1/30 then return end
  local stepTime=k.elapsed;k.elapsed=0
  local profile=k.profile
  local rpm=clamp(state.rotorRPM,0,1)
  local tilt=(1-clamp(state.up.z,-1,1))*.5
  local accel=state.inputs.collectiveUp>0 and .1 or 0
  local brake=state.inputs.collectiveDown>0 and .05 or 0
  local target,amp,step
  if profile.rc then
    amp=max(.2,(rpm-.2)*1.25)
    target=.8+.2*amp+.2*min(1,tilt/.07)+(brake>0 and -brake or accel)
    step=1/187.5
  else
    local factor
    factor,amp=heliFactors(rpm)
    target=(1+.2*tilt)*factor*(1+accel-brake)
    if health<healthSettings.get().maximum*.39 then target=target*(.65+.2*math.random()) end
    step=rpm<=.63 and .03 or .005
  end
  -- SA steps at nominal 30 Hz; scale by elapsed simulation time.
  local delta=step*30*stepTime
  k.pitch=k.pitch and k.pitch+clamp(target-k.pitch,-delta,delta) or target
  local p=state.pos
  local distance=aircraftDistance(p)
  if distance and distance>cfg.maxDistance then stopHeli(k);return end
  local volume=cfg.heliGain*amp
  local pitch=max(.05,k.pitch) -- native playback cannot use zero pitch
  local front,rear,distant=0,0,0
  local far=distance and clamp((distance-48)/80,0,1) or 0
  if profile.rc then
    front=volume*RC_GAIN
  else
    front=volume*DB8
    rear=front;distant=front*far
  end
  loopSet(k.front,profile.front,p.x,p.y,p.z,front,pitch,true,nil,state)
  loopSet(k.rear,profile.rear,p.x,p.y,p.z,rear,pitch,true,nil,state)
  loopSet(k.distant,profile.distant,p.x,p.y,p.z,distant,1,true)
  -- Established tail rotor loop: physical rotor RPM drives gain and pitch.
  -- No extra startup envelope on the recovered engine mixer.
  if k.tail and not state.damageTailRotorLost then
    local tailAmp=clamp((rpm-.025)/.26,0,1)
    local tailPitch=cfg.heliMinPitch+(cfg.heliMaxPitch-cfg.heliMinPitch)*rpm
    loopSet(k.tail,k.tailPath,tailX,tailY,tailZ,cfg.heliRearGain*tailAmp,tailPitch,true)
  end
end
local function presentAircraftLoop(id,pose)
  local v=loops[id]
  if not v then return end
  if v.coneDirection then placeDirectionalVoice(v,pose)
  else
    local p,at=pose.pos,v.position
    at.x,at.y,at.z=p.x,p.y,p.z
    v.obj:setPosition(at)
  end
end
-- SA aircraft layers are spatialized at the vehicle origin. Render pose owns placement.
function M.heliPresentation(pose,entityId,tailX,tailY,tailZ)
  local k=heliKeys[entityId]
  if not k or not pose then return end
  presentAircraftLoop(k.front,pose);presentAircraftLoop(k.rear,pose)
  presentAircraftLoop(k.distant,pose)
  local tail=k.tail and loops[k.tail]
  if tail then
    local at=tail.position
    at.x,at.y,at.z=tailX,tailY,tailZ
    tail.obj:setPosition(at)
  end
end
function M.stopHelicopterTail(entityId)
  local k=heliKeys[entityId]
  if k and k.tail then loopStop(k.tail) end
end
function M.releaseHelicopter(entityId)
  local k=heliKeys[entityId]
  if not k then return end
  stopHeli(k);heliKeys[entityId]=nil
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
function M.waterMotionTick(id,state,speed,wetFraction,dt,gainScale)
  local cfg=settings.getAudio()
  local k=waterMotionKeys[id]
  if not state or not state.pos or not cfg.enabled then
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
  loopSet(k.key,BOAT.skim,pos.x,pos.y,pos.z,k.gain*(gainScale or 1),k.pitch,true)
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
  local cfg=settings.getAudio()
  local disabled=state and (state.disabled or state.waterDisabled)
  if disabled and not k then return end
  if not state or not state.pos or not cfg.enabled then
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
local function aircraftStop(k)
  for i=1,#k.ids do loopStop(k.ids[i]) end
  k.rpm=0;k.pitch=nil;k.elapsed=0;k.thrustDb=nil;k.stallAt=nil;k.stallSilent=nil;k.shutdown=nil
end
function M.releaseAirplane(entityId)
  local k=planeKeys[entityId]
  if k then
    if k.hovercraft then loopStop(k.id) else aircraftStop(k) end
    planeKeys[entityId]=nil
  end
end
-- SA 1.0 ProcessDummyHovercraft (0x500F50). Adapt normalized fan speed
-- from the existing 35 rad/s animation, and filtered yaw for SA's skid input.
-- The original pitch step is applied at a nominal 30 Hz, independent of render FPS.
function M.hovercraftTick(state,fanRate,entityId,dt,playerControlled)
  local cfg=settings.getAudio()
  local k=planeKeys[entityId]
  if not state or state.disabled or state.waterDisabled or not cfg.enabled or not cfg.planeEnabled then
    if k then M.releaseAirplane(entityId) end
    return
  end
  local rotor=clamp(fanRate/35,0,1)
  local skid=clamp(abs(state.filtered.yaw)*2/3,0,1)
  local accel,brake=0,0
  if playerControlled then
    accel,brake=state.inputs.throttleUp,state.inputs.throttleDown
    local v,f=state.vel,state.forward
    if v.x*f.x+v.y*f.y+v.z*f.z<0.05 then accel,brake=accel-brake,0 end
  end
  local offset=brake>0 and -0.05 or accel>0 and 0.1 or skid
  local target=0.8+0.35*rotor+0.15*skid+offset
  if not k then
    k={hovercraft=true,id='hovercraft_engine_'..entityId,pitch=target}
    planeKeys[entityId]=k
  end
  local step=0.0053333323*30*dt
  k.pitch=k.pitch+clamp(target-k.pitch,-step,step)
  local volume=cfg.hovercraftGain*10^((-12+6*rotor)/20)
  local p=state.pos
  loopSet(k.id,prepared.hovercraftFile,p.x,p.y,p.z,volume,k.pitch,true)
end
-- SA propeller / jet curves. The visual prop speed supplies normalized RPM.
-- Jets have no prop mesh, so their spool follows the established prop-speed target.
local function planeStall(k,health,dt)
  if health>=.65 then k.stallAt=nil;k.stallSilent=nil;return 1,1 end
  local db,pitch
  if health>=.46 then db,pitch=-6,.95
  elseif health>=.39 then db,pitch=-9,.90
  elseif health>=.25 then db,pitch=-12,.85
  else db,pitch=-18,.80 end
  k.stallAt=(k.stallAt or 0)-dt
  if k.stallAt<=0 then
    k.stallSilent=not k.stallSilent
    if k.stallSilent then
      k.stallAt=(math.random()<.95 and math.random(75,175) or math.random(400,420))*.001
    else
      k.stallAt=(math.random()<.85 and math.random(25,75) or math.random(175,250))*.001
    end
  end
  return k.stallSilent and 1 or 10^(db/20),pitch
end
function M.planeTick(state,descriptor,entityId,dt,health,propRate)
  local cfg=settings.getAudio()
  local k=planeKeys[entityId]
  if not state or not cfg.enabled or not cfg.planeEnabled then
    if k then aircraftStop(k) end
    return
  end
  if state.disabled or state.waterDisabled then
    if k then
      shutdownVoices(k,k.ids,dt,cfg.planeStopFadeSeconds,cfg.planeStopPitchSeconds,cfg.planeStopPitchRatio)
      k.rpm=0;k.pitch=nil;k.elapsed=0;k.thrustDb=nil;k.stallAt=nil;k.stallSilent=nil
    end
    return
  end
  if not k then
    local profile=descriptor.saEngineProfile
    k={profile=profile,ids={},rpm=0,elapsed=0}
    for i,layer in ipairs(engineProfiles.planeLayers) do
      k.ids[i]='plane_'..entityId..'_'..layer
    end
    planeKeys[entityId]=k
  end
  if not k.profile then return end
  k.shutdown=nil
  k.elapsed=k.elapsed+dt
  if k.elapsed<1/30 then return end
  local stepTime=min(k.elapsed,.2);k.elapsed=0
  local profile=k.profile
  local kind=profile.kind
  if propRate and kind~='jet' then
    k.rpm=clamp(propRate/35,0,1)
  else
    local v=state.vel
    local target=(15+20*state.throttle)/35
    if v.x*v.x+v.y*v.y+v.z*v.z>(40/3.6)^2 then target=max(target,30/35) end
    local spinUp=settings.getPower().planeSpinUpSeconds
    local delta=spinUp==0 and 1 or stepTime/spinUp
    k.rpm=k.rpm+clamp(target-k.rpm,-delta,delta)
  end
  local accel,brake=state.inputs.throttleUp,state.inputs.throttleDown
  local pitchOffset=0
  if kind=='rc' then
    pitchOffset=brake>0 and -.05 or accel>0 and .1 or 0
  else
    pitchOffset=(accel>0 and .1 or 0)-(brake>0 and .05 or 0)
  end
  local stallGain,stallPitch=1,1
  if kind~='rc' then stallGain,stallPitch=planeStall(k,health/healthSettings.get().maximum,stepTime) end
  local pitchTarget=(1+.1*abs(state.right.z)-.15*state.forward.z+pitchOffset)*stallPitch
  local pitchStep=stepTime*30/187.5
  k.pitch=k.pitch and k.pitch+clamp(pitchTarget-k.pitch,-pitchStep,pitchStep) or pitchTarget
  local p=state.pos
  local distance=aircraftDistance(p)
  local far=distance and clamp((distance-48)/80,0,1) or 0
  local front,rear,near,distant,thrust=0,0,0,0,0
  local rpm=k.rpm
  if kind=='rc' then
    front=cfg.planeGain*max(.2,(rpm-.2)*1.25)
  elseif kind=='jet' then
    local speed=max(.2,(rpm-.2)*1.25)
    local base=cfg.planeJetGain*profile.base*speed
    front=base;rear=base
    k.thrustDb=accel>0 and profile.thrustDb or max(-100,(k.thrustDb or -100)-stepTime*30)
    thrust=cfg.planeJetGain*speed*10^(k.thrustDb/20)*stallGain
    distant=cfg.planeJetGain*profile.distantGain
  else
    local amp=cfg.planeGain*DB8*(rpm<=.15 and 2*rpm or .3+.7*(rpm-.15)/.85)
    amp=amp*stallGain
    front=amp;rear=amp;near=amp
    distant=amp*far
  end
  if distance and distance>cfg.maxDistance then
    for i=1,#k.ids do loopStop(k.ids[i]) end
    return
  end
  local pitch=max(.2,k.pitch)
  loopSet(k.ids[1],profile.front,p.x,p.y,p.z,front,pitch,true,nil,state)
  loopSet(k.ids[2],profile.rear,p.x,p.y,p.z,rear,pitch,true,nil,state)
  loopSet(k.ids[3],profile.near,p.x,p.y,p.z,near,1,true)
  loopSet(k.ids[4],profile.distant,p.x,p.y,p.z,distant,1,true)
  loopSet(k.ids[5],profile.thrust,p.x,p.y,p.z,thrust,1,true)
end
-- SA's engine layers share the aircraft origin; use the render-predicted pose.
function M.planePresentation(state,entityId)
  local k=planeKeys[entityId]
  if not k or not state then return end
  local p=state.pos
  if k.hovercraft then
    local v=loops[k.id]
    if v then
      local at=v.position
      at.x,at.y,at.z=p.x,p.y,p.z
      v.obj:setPosition(at)
    end
    return
  end
  for i=1,#k.ids do presentAircraftLoop(k.ids[i],state) end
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
  local cfg=settings.getAudio()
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
  for key,untilTime in pairs(timedHorns) do
    if clock>=untilTime or not settings.getAudio().enabled or not settings.getAudio().hornEnabled then
      hornStop(key);timedHorns[key]=nil
    end
  end
  hornTickReleases()
  if hornPreviewPath then
    local at=lod.distanceReference() or zeroPosition
    if not hornSet('hornPreview',hornPreviewPath,at.x,at.y,at.z,settings.getAudio().hornGain) then
      hornPreviewPath=nil
    end
  end
  prepared.tickShots(clock)
  local springCfg=settings.getAudio()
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
  manualHornOn=false
  hornStop('manualHorn')
  M.resetSuspension('manualCar')
end
function M.destroy()
  M.resetManual()
  tankEnvelopes={};tankMotorFrame=0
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
