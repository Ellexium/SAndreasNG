-- Shared positional OGG emitters with active-only gain envelopes and saved tuning.
local M={}
local lod=require('envTraffic/presentation/lod')
local settings=require('envTraffic/audio/collisionSettings')
local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
local IMPACT_COUNT,GLASS_COUNT=12,10
local pool={{},{}}
local cursor={0,0}
local pending={}
local pendingFree={}
local PENDING_CAPACITY=32
for i=1,PENDING_CAPACITY do pendingFree[i]={} end
local function scheduleLayer(x,y,z,due,gain,pitch,hold,release)
  local n=#pendingFree
  if n==0 then return end
  local p=pendingFree[n]
  pendingFree[n]=nil
  p.x,p.y,p.z,p.due=x,y,z,due
  p.gain,p.pitch,p.hold,p.release=gain,pitch,hold,release
  pending[#pending+1]=p
end
local cooldown={}
local recentVehicleSound=setmetatable({},{__mode="k"})
local DETACH_SOUND_WINDOW=.25
local clock=0
local nextCleanup=5
local secondStart=0
local eventsThisSecond=0
local glassSerial=0
local lastPos={x=0,y=0,z=0,time=0,underside=false}
local lastPosValid=false
local ready=false
local stats={crash=0,underside=0,glass=0,variant=0,detached=0,layers=0,below=0,debounced=0,missing=0,
  errors=0,created=0,requested=0,voiceStolen=0,lastError=nil}
local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
-- Capture-only decision log. Never changes playback or creates emitters.
local function trace(source,stage,details)
  if not worldCapture.active() then return end
  if not worldCapture.audioMatches(source) then return end
  details=details or {}
  details.source=source
  details.stage=stage
  worldCapture.record('AUDIO','collision_sfx_'..stage,details)
end

local function finite(x) return type(x)=='number' and x==x and math.abs(x)<1e7 end
local function field(o,key,val) o:setField(key,0,tostring(val)) end
local function errorRecord(err)
  stats.errors=stats.errors+1
  stats.lastError=tostring(err)
  if stats.errors<=5 then log('W','EnvTrafficCollisionSfx',stats.lastError) end
end
local function applyGain(v,gain)
  if not v.object then return end
  local ok,err=pcall(function()
    if v.object.setVolumePitchCT then
      v.object:setVolumePitchCT(gain,v.pitch,0,0)
    else
      field(v.object,'volume',gain)
    end
  end)
  if not ok then errorRecord(err);v.active=false end
end
function M.prepare()
  if ready then return true end
  if type(createObject)~='function' or type(vec3)~='function' then return false end
  local cfg=settings.get()
  for group=1,2 do
    local count=group==1 and IMPACT_COUNT or GLASS_COUNT
    for i=1,count do
      if not pool[group][i] then
        local ok,err=pcall(function()
          local o=createObject('SFXEmitter')
          assert(o,'SFXEmitter unavailable')
          local path=group==1 and '/art/sound/crash.ogg'
            or ('/art/sound/glass_shatter_'..string.format('%02d.ogg',i))
          field(o,'fileName',path)
          field(o,'playOnAdd','0')
          field(o,'isLooping','0')
          field(o,'is3D','1')
          field(o,'isStreaming','0')
          -- The software attack/hold/release envelope is authoritative.
          field(o,'fadeInTime','0')
          field(o,'fadeOutTime','0')
          field(o,'referenceDistance',group==1 and cfg.refDistance or cfg.glassRefDistance)
          field(o,'maxDistance',group==1 and cfg.maxDistance or cfg.glassMaxDistance)
          field(o,'volume','0')
          field(o,'pitch','1')
          o.canSave=false
          o:registerObject('EnvTrafficSfx_'..group..'_'..i)
          pool[group][i]={object=o,active=false,position=vec3(0,0,0)}
          stats.created=stats.created+1
        end)
        if not ok then errorRecord(err);return false end
      end
    end
  end
  ready=true
  return true
end
local function choose(group,index)
  local count=group==1 and IMPACT_COUNT or GLASS_COUNT
  if index then return pool[group][index] end
  for n=1,count do
    local i=(cursor[group]+n-1)%count+1
    if not pool[group][i].active then
      cursor[group]=i
      return pool[group][i]
    end
  end
  cursor[group]=(cursor[group]%count)+1
  stats.voiceStolen=stats.voiceStolen+1
  return pool[group][cursor[group]]
end
local function envelope(v,t)
  if t<=0 then return 0 end
  if v.attack>0 and t<v.attack then return t/v.attack end
  local holdEnd=v.attack+v.hold
  if t<=holdEnd then return 1 end
  if t<holdEnd+v.release then return 1-(t-holdEnd)/v.release end
  return 0
end
local function play(group,x,y,z,gain,pitch,attack,hold,release,index,force,source)
  if not (finite(x) and finite(y) and finite(z)) then trace(source,"rejected",{reason="invalid_position",group=group});return false end
  local cfg=settings.get()
  if not force and not cfg.enabled then trace(source,"rejected",{reason="audio_disabled",group=group});return false end
  local range=group==1 and cfg.maxDistance or cfg.glassMaxDistance
  if clock-secondStart>=1 then secondStart=clock;eventsThisSecond=0 end
  if eventsThisSecond>=cfg.maxEventsPerSecond and not force then
    stats.debounced=stats.debounced+1;trace(source,"rejected",{reason="global_event_rate_limit",group=group,eventsThisSecond=eventsThisSecond,maxEventsPerSecond=cfg.maxEventsPerSecond});return false
  end
  if not ready then
    errorRecord('Crash audio pool was not prepared before gameplay')
    stats.missing=stats.missing+1
    trace(source,'rejected',{reason='emitter_pool_not_prepared',group=group})
    return false
  end
  local v=choose(group,index)
  if not v then stats.missing=stats.missing+1;trace(source,"rejected",{reason="no_emitter_available",group=group});return false end
  local ok,err=pcall(function()
    local o=v.object
    if v.active then o:stop() end
    local at=v.position
    at.x,at.y,at.z=x,y,z
    o:setPosition(at)
    field(o,'referenceDistance',group==1 and cfg.refDistance or cfg.glassRefDistance)
    field(o,'maxDistance',range)
    field(o,'pitch',pitch)
    v.gain=clamp(gain,0,3)
    v.pitch=clamp(pitch,0.35,2)
    v.attack=attack;v.hold=hold;v.release=release
    v.started=clock
    v.active=true
    -- SFXEmitter's native stop/fade semantics vary by version; the explicit
    -- envelope handles attenuation and scheduled stop independently.
    local initial=attack>0 and 0.001 or v.gain
    field(o,'volume',initial)
    if o.setVolumePitchCT then o:setVolumePitchCT(initial,v.pitch,0,0) end
    o:play()
  end)
  if not ok then v.active=false;errorRecord(err);trace(source,"rejected",{reason="emitter_exception",error=tostring(err),group=group});return false end
  eventsThisSecond=eventsThisSecond+1
  stats.requested=stats.requested+1
  trace(source,"play_requested",{group=group,fileName=group==1 and "/art/sound/crash.ogg" or ("/art/sound/glass_shatter_"..string.format("%02d.ogg",index or 1)),positionM={x,y,z},gain=clamp(gain,0,3),pitch=clamp(pitch,0.35,2),attackS=attack,holdS=hold,releaseS=release,voiceStolen=stats.voiceStolen})
  return true
end
function M.tick(dt,realDt)
  local audioDt=clamp(tonumber(realDt or dt) or 0,0,0.15)
  clock=clock+audioDt
  settings.tick(audioDt)
  for group=1,2 do
    for _,v in ipairs(pool[group]) do
      if v.active then
        local t=clock-v.started
        if t>=v.attack+v.hold+v.release then
          local ok,err=pcall(function() v.object:stop() end)
          if not ok then errorRecord(err) end
          v.active=false
        else
          applyGain(v,v.gain*envelope(v,t))
        end
      end
    end
  end
  if #pending>0 then
    for i=#pending,1,-1 do
      local p=pending[i]
      if clock>=p.due then
        table.remove(pending,i)
        if play(1,p.x,p.y,p.z,p.gain,p.pitch,0,p.hold,p.release) then
          stats.layers=stats.layers+1
        end
        pendingFree[#pendingFree+1]=p
      end
    end
  end
  if clock>=nextCleanup then
    for key,at in pairs(cooldown) do if clock-at>4 then cooldown[key]=nil end end
    nextCleanup=clock+5
  end
end
function M.hit(source,x,y,z,impulseNs,speedMps,contactKind,vehicle,peer)
  local cfg=settings.get()
  local underside=contactKind=='underside' or contactKind==1
  if not cfg.enabled then trace(source,"rejected",{reason="audio_disabled"});return false end
  local impulse,speed=tonumber(impulseNs) or 0,tonumber(speedMps) or 0
  if not finite(impulse) or not finite(speed) or
      impulse<cfg.minImpulseNs or speed<cfg.minClosingSpeed then
    stats.below=stats.below+1;trace(source,"rejected",{reason="below_impulse_or_speed_threshold",impulseNs=impulse,speedMps=speed,minImpulseNs=cfg.minImpulseNs,minClosingSpeedMps=cfg.minClosingSpeed,invalidValues=not (finite(impulse) and finite(speed))});return false
  end
  if not (finite(x) and finite(y) and finite(z)) then trace(source,"rejected",{reason="invalid_position"});return false end
  local key=tostring(source or 'unknown')..(underside and ':underside' or ':body')
  if clock-(cooldown[key] or -1e9)<cfg.cooldown then
    stats.debounced=stats.debounced+1;trace(source,"rejected",{reason="source_cooldown",remainingS=cfg.cooldown-(clock-(cooldown[key] or -1e9)),key=key});return false
  end
  if lastPosValid and clock-lastPos.time<cfg.positionCooldown then
    local dx,dy,dz=x-lastPos.x,y-lastPos.y,z-lastPos.z
    if lastPos.underside==underside and dx*dx+dy*dy+dz*dz<0.18 then
      stats.debounced=stats.debounced+1;trace(source,"rejected",{reason="position_cooldown",positionM={x,y,z},positionCooldownS=cfg.positionCooldown});return false
    end
  end
  local severity=clamp(math.max(impulse/math.max(cfg.fullImpulseNs,1),speed/20),0,1)
  local shaped=severity^0.70
  local floor=underside and cfg.undersideVolumeFloor or cfg.volumeFloor
  local ceiling=underside and cfg.undersideVolumeCeiling or cfg.volumeCeiling
  local gain=(floor+(ceiling-floor)*shaped)*cfg.masterGain
  local fraction=math.abs(x*9+y*13+z*5+clock*123)%19/19
  local pitch=cfg.impactPitchLow+(cfg.impactPitchHigh-cfg.impactPitchLow)*fraction
  local hold=(underside and cfg.undersideHold or cfg.hold)
    +severity*(underside and cfg.undersideHoldSeverity or cfg.holdSeverity)
  local attack=underside and cfg.undersideAttack or cfg.attack
  local release=underside and cfg.undersideRelease or cfg.release
  trace(source,"evaluated",{kind=underside and "underside" or "body",fileName="/art/sound/crash.ogg",impulseNs=impulse,speedMps=speed,severity=severity,shapedSeverity=shaped,gain=gain,pitch=pitch,attackS=attack,holdS=hold,releaseS=release,positionM={x,y,z},masterGain=cfg.masterGain})
  local ok=play(1,x,y,z,gain,pitch,attack,hold,release,nil,false,source)
  if not ok then return false end
  if underside then stats.underside=stats.underside+1 else stats.crash=stats.crash+1 end
  cooldown[key]=clock
  if vehicle then recentVehicleSound[vehicle]=clock end
  if peer then recentVehicleSound[peer]=clock end
  lastPos.x,lastPos.y,lastPos.z=x,y,z
  lastPos.time,lastPos.underside=clock,underside
  lastPosValid=true
  if cfg.layered and (not underside or cfg.undersideLayered) and impulse>=cfg.layerThresholdNs and cfg.layerGain>0 and #pendingFree>0 then
    scheduleLayer(x,y,z,clock+cfg.layerDelay,
      math.min(3,gain*cfg.layerGain),clamp(pitch*cfg.layerPitch,0.35,2),
      cfg.layerHold,cfg.layerRelease)
  end
  trace(source,"accepted",{kind=underside and "underside" or "body",layerScheduled=cfg.layered and (not underside or cfg.undersideLayered) and impulse>=cfg.layerThresholdNs and cfg.layerGain>0 and #pendingFree>0})
  return true
end
-- A detached assembly is a real sound event, not a fabricated contact impulse.
-- Only successfully submitted audio on this exact vehicle suppresses it.
function M.detached(vehicle,x,y,z)
  local last=recentVehicleSound[vehicle]
  if last and clock-last<DETACH_SOUND_WINDOW then return false end
  local cfg=settings.get()
  local severity=.35
  local gain=(cfg.volumeFloor+(cfg.volumeCeiling-cfg.volumeFloor)*severity^.70)*cfg.masterGain
  if not play(1,x,y,z,gain,.94,cfg.attack,cfg.hold+severity*cfg.holdSeverity,cfg.release,nil,false,'fragment-detachment') then return false end
  recentVehicleSound[vehicle]=clock
  stats.detached=stats.detached+1
  return true
end
-- User-requested visual variant changes play the crash sample without inventing contact impulses.
function M.variantDamage(x,y,z,restored)
  local cfg=settings.get()
  if not cfg.enabled then trace("manual-variant","rejected",{reason="audio_disabled"});return false end
  local severity=restored and 0.25 or 0.6
  local shaped=severity^0.70
  local gain=(cfg.volumeFloor+(cfg.volumeCeiling-cfg.volumeFloor)*shaped)*cfg.masterGain
  if play(1,x,y,z,gain,0.94,cfg.attack,cfg.hold+severity*cfg.holdSeverity,cfg.release,nil,false,"manual-variant") then
    stats.variant=stats.variant+1
    return true
  end
  return false
end
function M.elapsed() return clock end
function M.glass(windowKey,x,y,z,impulseNs,speedMps)
  local cfg=settings.get()
  if not cfg.enabled then return false end
  local impulse,speed=tonumber(impulseNs) or 0,tonumber(speedMps) or 0
  if not finite(impulse) or not finite(speed) then return false end
  windowKey=tostring(windowKey or 'glass')
  local hash=0
  for i=1,#windowKey do hash=hash+windowKey:byte(i)*i end
  glassSerial=glassSerial+1
  local index=(hash+glassSerial)%GLASS_COUNT+1
  local severity=clamp(math.max(impulse/3000,speed/17),0,1)
  local gain=(cfg.glassVolumeFloor+(cfg.glassVolumeCeiling-cfg.glassVolumeFloor)*severity^0.65)
    *cfg.glassGain*cfg.masterGain
  local pitch=cfg.glassPitchLow+(cfg.glassPitchHigh-cfg.glassPitchLow)*(index/GLASS_COUNT)
  if play(2,x,y,z,gain,pitch,cfg.glassAttack,cfg.glassHold,cfg.glassRelease,index) then
    stats.glass=stats.glass+1;return true
  end
  return false
end
function M.preview(kind,player)
  local pos
  if player~=nil then
    local ctx=core_camera.getContextIdForPlayer(player)
    if player~=0 and not ctx then return false,'Player has no independent camera context' end
    pos=core_camera.getPosition(ctx)
  else pos=lod.distanceReference() end
  if not pos then return false,'Camera position unavailable' end
  local cfg=settings.get()
  local ok
  if kind=='glass' or kind=='windshield' then
    ok=play(2,pos.x,pos.y,pos.z,cfg.glassGain*cfg.masterGain,1,
      cfg.glassAttack,cfg.glassHold,cfg.glassRelease,((glassSerial%GLASS_COUNT)+1),true)
  else
    local soft=kind=='soft'
    local underside=kind=='underside'
    local severity=soft and 0.08 or 0.92
    local floor=underside and cfg.undersideVolumeFloor or cfg.volumeFloor
    local ceiling=underside and cfg.undersideVolumeCeiling or cfg.volumeCeiling
    local gain=(floor+(ceiling-floor)*severity)*cfg.masterGain
    ok=play(1,pos.x,pos.y,pos.z,gain,soft and 1.02 or 0.9,
      underside and cfg.undersideAttack or cfg.attack,
      (underside and cfg.undersideHold or cfg.hold)
        +severity*(underside and cfg.undersideHoldSeverity or cfg.holdSeverity),
      underside and cfg.undersideRelease or cfg.release,nil,true)
    if player==nil and ok and not soft and (not underside or cfg.undersideLayered) and cfg.layered and cfg.layerGain>0 then
      scheduleLayer(pos.x,pos.y,pos.z,clock+cfg.layerDelay,
        math.min(3,gain*cfg.layerGain),cfg.layerPitch,cfg.layerHold,cfg.layerRelease)
    end
  end
  if player~=nil then
    local distance=(pos-core_camera.getPosition(core_camera.getContextIdForPlayer(0))):length()
    log(ok and 'I' or 'E','EnvTraffic.AudioProbe',string.format('POSITIONAL_CRASH player=%d primaryDistance=%.2f maxDistance=%.2f requested=%s',player,distance,cfg.maxDistance,tostring(ok)))
    return ok,string.format('P%d: %.0fm from P1 (range %.0fm); %s',player+1,distance,cfg.maxDistance,ok and 'play requested' or 'play failed')
  end
  return ok,ok and 'Emitter play requested' or (stats.lastError or 'Emitter unavailable/filtered')
end
function M.snapshot()
  local active=0
  for g=1,2 do for _,v in ipairs(pool[g]) do if v.active then active=active+1 end end end
  return {created=stats.created,crash=stats.crash,underside=stats.underside,glass=stats.glass,variant=stats.variant,detached=stats.detached,layers=stats.layers,
    below=stats.below,debounced=stats.debounced,missing=stats.missing,
    errors=stats.errors,lastError=stats.lastError,requested=stats.requested,
    voiceStolen=stats.voiceStolen,active=active,pending=#pending}
end
function M.destroy()
  settings.flush()
  for group=1,2 do
    for i,v in ipairs(pool[group]) do
      pcall(function() v.object:stop();v.object:delete() end)
      pool[group][i]=nil
    end
    cursor[group]=0
  end
  for i=#pending,1,-1 do
    pendingFree[#pendingFree+1]=pending[i]
    pending[i]=nil
  end
  cooldown={};recentVehicleSound=setmetatable({},{__mode="k"});clock=0;nextCleanup=5;secondStart=0;eventsThisSecond=0
  glassSerial=0;lastPosValid=false;ready=false;stats.created=0
end
return M
