-- Pooled, positional tire-slip loops driven by the shared wheel solver.
local M={}
local lod=require('envTraffic/presentation/lod')
local settings=require('envTraffic/audio/collisionSettings')
local capacities={asphalt=12,gravel=8,gta25=4,gta26=4}
local pools={asphalt={},gravel={},gta25={},gta26={}}
local allKinds={'asphalt','gravel','gta25','gta26'}
local gtaPaths={gta25='/art/sounds/envtraffic/tire_squeal/tire_squeal_b132_s025.wav',
  gta26='/art/sounds/envtraffic/tire_squeal/tire_squeal_b132_s026.wav'}
local owned={}
local clock=0
local ready=false
local stats={created=0,asphalt=0,gravel=0,gta25=0,gta26=0,accepted=0,observed=0,filtered=0,missing=0,errors=0,lastError=nil,stolen=0}
local abs,min,max=math.abs,math.min,math.max
local function clamp(v,a,b) return max(a,min(b,v)) end
local function finite(x) return type(x)=='number' and x==x and abs(x)<1e7 end
local function field(o,k,v) o:setField(k,0,tostring(v)) end
local function errorRecord(err)
  stats.errors=stats.errors+1
  stats.lastError=tostring(err)
  if stats.errors<=4 then log('W','EnvTrafficSkidSfx',stats.lastError) end
end
local function voiceStop(v)
  if not v or not v.active then return end
  local ok,err=pcall(v.object.stop,v.object)
  if not ok then errorRecord(err) end
  if v.key then owned[v.key]=nil end
  v.active=false;v.key=nil;v.gain=0;v.desired=0
end
function M.prepare()
  if ready then return true end
  if type(createObject)~='function' or type(vec3)~='function' then return false end
  for _,kind in ipairs(allKinds) do
    if not gtaPaths[kind] or (FS and FS.fileExists and FS:fileExists(gtaPaths[kind])) then
    for i=1,capacities[kind] do
      if not pools[kind][i] then
        local ok,err=pcall(function()
          local o=assert(createObject('SFXEmitter'),'SFXEmitter unavailable')
          local path=gtaPaths[kind] or (kind=='gravel' and '/art/sound/skid_gravel.ogg' or '/art/sound/skid_asphalt.ogg')
          field(o,'fileName',path)
          field(o,'playOnAdd','0')
          field(o,'isLooping','1')
          field(o,'is3D','1')
          field(o,'isStreaming','0')
          field(o,'fadeInTime','0')
          field(o,'fadeOutTime','0')
          field(o,'volume','0')
          field(o,'pitch','1')
          o.canSave=false
          o:registerObject('EnvTrafficSkid_'..kind..'_'..i)
          pools[kind][i]={object=o,kind=kind,active=false,gain=0,desired=0}
          stats.created=stats.created+1
        end)
        if not ok then errorRecord(err);return false end
      end
    end
    end
  end
  ready=true
  return true
end
local function nearest(x,y,z,r)
  local p=lod.distanceReference()
  if not p then return true end
  local dx,dy,dz=x-p.x,y-p.y,z-p.z
  return dx*dx+dy*dy+dz*dz<=r*r
end

local function chooseSource(cfg)
  local native=cfg.skidSampleNative~=false
  local a=cfg.skidSampleGta25
  local b=cfg.skidSampleGta26
  local n=(native and 1 or 0)+(a and 1 or 0)+(b and 1 or 0)
  if n==0 then return nil end
  local choice=stats.accepted%n
  if native then
    if choice==0 then return 'asphalt' end
    choice=choice-1
  end
  if a then
    if choice==0 then return 'gta25' end
    choice=choice-1
  end
  return 'gta26'
end
local function allocate(kind)
  local group=pools[kind]
  -- Pools are fixed at mission preparation. Missing optional WAVs stay silent.
  for i=1,#group do if not group[i].active then return group[i] end end
  local quietest
  for i=1,#group do
    local v=group[i]
    if not quietest or v.gain<quietest.gain then quietest=v end
  end
  if quietest then stats.stolen=stats.stolen+1;voiceStop(quietest) end
  return quietest
end
local function position(v)
  local ok,err=pcall(v.object.setPosition,v.object,vec3(v.x,v.y,v.z))
  if not ok then errorRecord(err);voiceStop(v) end
end
local function start(key,kind,x,y,z,slip,forced)
  if not ready then
    errorRecord('Skid audio pool was not prepared before gameplay')
    stats.missing=stats.missing+1
    return false
  end
  local v=allocate(kind)
  if not v then stats.missing=stats.missing+1;return false end
  local cfg=settings.get()
  local ok,err=pcall(function()
    v.key=key;v.kind=kind;v.x=x;v.y=y;v.z=z;v.slip=slip
    v.gain=0;v.desired=0;v.seen=clock;v.forced=forced
    v.active=true
    field(v.object,'referenceDistance',cfg.skidRefDistance)
    field(v.object,'maxDistance',cfg.skidMaxDistance)
    position(v)
    field(v.object,'volume','0')
    v.object:play()
  end)
  if not ok then v.active=false;v.key=nil;errorRecord(err);return false end
  owned[key]=v
  stats.accepted=stats.accepted+1
  stats[kind]=stats[kind]+1
  return true
end
local function permittedSlip(cfg,combined,locked,lateral,spinning)
  local allowLock=cfg.skidTriggerLockup~=false
  local allowLateral=cfg.skidTriggerLateral~=false
  local allowSpin=cfg.skidTriggerWheelspin~=false
  if not (allowLock or allowLateral or allowSpin) then return 0 end
  if locked==nil and lateral==nil and spinning==nil then
    return allowLock and allowLateral and allowSpin and combined or 0
  end
  local value=0
  if allowLock then value=max(value,finite(locked) and locked or 0) end
  if allowLateral then value=max(value,finite(lateral) and lateral or 0) end
  if allowSpin then value=max(value,finite(spinning) and spinning or 0) end
  if allowLock and allowLateral and allowSpin then
    value=max(value,combined)
  end
  return clamp(value,0,35)
end
function M.observe(key,x,y,z,slip,locked,lateral,spinning)
  if not (finite(x) and finite(y) and finite(z) and finite(slip)) then return false end
  key=tostring(key or '')
  if key=='' then return false end
  local cfg=settings.get()
  slip=permittedSlip(cfg,slip,locked,lateral,spinning)
  local v=owned[key]
  if not cfg.skidEnabled then
    if v then v.desired=0;v.seen=clock-1 end
    return false
  end
  if slip<cfg.skidThresholdMps and not v then return false end
  stats.observed=stats.observed+1
  if not nearest(x,y,z,cfg.skidMaxDistance) then
    stats.filtered=stats.filtered+1
    if v then v.seen=clock-1 end
    return false
  end
  -- A checkbox change must replace the old sample even during a sustained skid.
  if v and ((v.kind=='gta25' and not cfg.skidSampleGta25)
      or (v.kind=='gta26' and not cfg.skidSampleGta26)
      or ((v.kind=='asphalt' or v.kind=='gravel') and cfg.skidSampleNative==false)) then
    voiceStop(v);v=nil
  end
  local kind
  if v and clock<(v.nextMaterialAt or 0) then kind=v.kind
  else kind=chooseSource(cfg) end
  if not kind then if v then voiceStop(v) end;return false end
  if v and kind~=v.kind then voiceStop(v);v=nil end
  if not v and slip>=cfg.skidThresholdMps then
    if not start(key,kind,x,y,z,slip,false) then return false end
    v=owned[key]
  end
  if v then
    v.x,v.y,v.z=x,y,z
    v.seen=clock
    v.slip=slip
    v.nextMaterialAt=clock+1
    return true
  end
  return false
end
function M.tick(dt,realDt)
  local step=clamp(tonumber(realDt or dt) or 0,0,0.15)
  clock=clock+step
  local cfg=settings.get()
  for _,kind in ipairs(allKinds) do
    for _,v in ipairs(pools[kind]) do
      if v.active then
        local selected=(kind=='gta25' and cfg.skidSampleGta25)
          or (kind=='gta26' and cfg.skidSampleGta26)
          or ((kind=='asphalt' or kind=='gravel') and cfg.skidSampleNative~=false)
        local live=((cfg.skidEnabled and selected) or v.forced) and clock-v.seen<0.26
          and v.slip>=cfg.skidThresholdMps
        local desired=0
        if live then
          local level=clamp((v.slip-cfg.skidThresholdMps)/max(0.1,cfg.skidFullMps-cfg.skidThresholdMps),0,1)
          desired=(cfg.skidMinVolume+(cfg.skidMaxVolume-cfg.skidMinVolume)*level)*cfg.skidGain*cfg.masterGain
        end
        v.desired=clamp(desired,0,3)
        local fade=v.desired>v.gain and cfg.skidFadeIn or cfg.skidFadeOut
        local span=max(0.1,cfg.skidMaxVolume*cfg.skidGain*cfg.masterGain)
        local delta=span*step/max(fade,0.01)
        if v.desired>v.gain then v.gain=min(v.desired,v.gain+delta)
        else v.gain=max(v.desired,v.gain-delta) end
        if v.desired==0 and v.gain<0.003 then
          voiceStop(v)
        else
          local intensity=clamp((v.slip-cfg.skidThresholdMps)/max(0.1,cfg.skidFullMps-cfg.skidThresholdMps),0,1)
          local pitch=clamp(cfg.skidPitchMin+(cfg.skidPitchMax-cfg.skidPitchMin)*intensity,0.35,2)
          if v.object.setVolumePitchCT then
            local ok,err=pcall(v.object.setVolumePitchCT,v.object,v.gain,pitch,0,0)
            if not ok then errorRecord(err);voiceStop(v) end
          else
            local ok,err=pcall(field,v.object,'volume',v.gain)
            if not ok then errorRecord(err);voiceStop(v) end
          end
        end
      end
    end
  end
end
-- Simulation supplies slip and starts/stops the loop. Only onPreRender moves
-- the audio source, using the same predicted pose as the visible vehicle.
function M.presentation(key,renderPose)
  local v=owned[tostring(key or '')]
  if not v or not v.active or v.forced or not renderPose or not renderPose.pos then return end
  local p=renderPose.pos
  v.x,v.y,v.z=p.x,p.y,p.z-0.4
  position(v)
end
function M.remove(key)
  local v=owned[tostring(key or '')]
  if v then voiceStop(v);return true end
  return false
end
function M.preview(kind)
  kind=(kind=='gravel' or kind=='gta25' or kind=='gta26') and kind or 'asphalt'
  local p=lod.distanceReference()
  if not p then return false,'Camera unavailable' end
  local key='__skid_preview__'
  M.remove(key)
  local ok=start(key,kind,p.x,p.y,p.z,settings.get().skidFullMps,true)
  if ok then owned[key].seen=clock+1.2 end
  return ok,ok and 'Skid emitter requested' or 'Skid emitter unavailable'
end
function M.snapshot()
  local active=0
  for _,kind in ipairs(allKinds) do
    for _,v in ipairs(pools[kind]) do if v.active then active=active+1 end end
  end
  return {created=stats.created,active=active,asphalt=stats.asphalt,gravel=stats.gravel,
    gta25=stats.gta25,gta26=stats.gta26,
    accepted=stats.accepted,observed=stats.observed,filtered=stats.filtered,
    missing=stats.missing,errors=stats.errors,lastError=stats.lastError,stolen=stats.stolen}
end
function M.destroy()
  for _,kind in ipairs(allKinds) do
    local pool=pools[kind]
    for i,v in ipairs(pool) do
      voiceStop(v)
      local ok,err=pcall(v.object.delete,v.object)
      if not ok then errorRecord(err) end
      pool[i]=nil
    end
  end
  owned={};clock=0;ready=false;stats.created=0
end
return M
