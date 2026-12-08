-- Positional ground-material loops. Consumes the same verified wheel and scrape contacts
-- as terrain grip/VFX; does NOT perform terrain queries or recalculate tire slip.
local M={}
local settings=require('envTraffic/audio/terrainSfxSettings')
local lod=require('envTraffic/presentation/lod')
local paths={
  [1]={rolling='/art/sounds/envtraffic/terrainsfx/grassdirtdust/rolling_on_dirt.wav',
       slip='/art/sounds/envtraffic/terrainsfx/grassdirtdust/tireslip_dirt.wav'},
  [2]={rolling='/art/sounds/envtraffic/terrainsfx/mud/rolling_on_mud.wav',
       slip='/art/sounds/envtraffic/terrainsfx/mud/tireslip_mud.wav'},
  [3]={rolling='/art/sounds/envtraffic/terrainsfx/sand/rolling_on_sand.wav',
       slip='/art/sounds/envtraffic/terrainsfx/sand/tireslip_sand.wav'},
}
local voices={}
local pools={}
local ready=false
local counts={}
local serial=0
local clock=0
local stats={created=0,missing=0,errors=0,lastError=nil,started=0}
local min,max,sqrt=math.min,math.max,math.sqrt
local function clamp(v,a,b) return max(a,min(b,v)) end
local function field(obj,k,v) obj:setField(k,0,tostring(v)) end
local function failure(err)
  stats.errors=stats.errors+1;stats.lastError=tostring(err)
  if stats.errors<=4 then log('W','EnvTrafficTerrainSfx',stats.lastError) end
end
local function stopVoice(id)
  local v=voices[id]
  if not v then return end
  voices[id]=nil
  local ok,err=pcall(v.object.stop,v.object)
  if not ok then v.invalid=true;failure(err) end
  v.key=nil;v.gain=0;v.previewEnd=nil
end
function M.prepare()
  if ready then return end
  if not (FS and FS.fileExists and type(createObject)=='function') then return end
  ready=true
  local cfg=settings.get()
  for source,row in ipairs(paths) do
    pools[source]={}
    for _,mode in ipairs({'rolling','slip'}) do
      local path=row[mode]
      local group={};pools[source][mode]=group
      if FS:fileExists(path) then
        for i=1,(mode=='rolling' and 4 or 8) do
          local obj
          local ok,err=pcall(function()
            obj=assert(createObject('SFXEmitter'),'SFXEmitter unavailable')
            field(obj,'fileName',path)
            field(obj,'referenceDistance',cfg.referenceDistance);field(obj,'maxDistance',cfg.maxDistance)
            field(obj,'playOnAdd','0');field(obj,'isLooping','1');field(obj,'is3D','1');field(obj,'isStreaming','0')
            field(obj,'fadeInTime','0');field(obj,'fadeOutTime','0');field(obj,'volume','0');field(obj,'pitch','1')
            obj.canSave=false
            serial=serial+1;obj:registerObject('EnvTrafficTerrainAudio_'..serial)
            group[#group+1]={object=obj,source=source,position=vec3(0,0,0),refDistance=cfg.referenceDistance,maxDistance=cfg.maxDistance}
            stats.created=stats.created+1
          end)
          if not ok then if obj then pcall(obj.delete,obj) end;failure(err);break end
        end
      else
        stats.missing=stats.missing+1;stats.lastError='Optional terrain WAV missing: '..path
      end
    end
  end
end
local function position(v,x,y,z)
  local p=v.position
  if p.x==x and p.y==y and p.z==z then return end
  p.x,p.y,p.z=x,y,z
  v.object:setPosition(p)
end
local function acquireVoice(id,source,mode,x,y,z)
  if not ready then return nil end
  local group=pools[source][mode=='rolling' and 'rolling' or 'slip']
  local v
  for _,candidate in ipairs(group) do if not candidate.key and not candidate.invalid then v=candidate;break end end
  if not v then return nil end
  local ok,err=pcall(function()
    field(v.object,'volume','0');position(v,x,y,z);v.object:play()
  end)
  if not ok then v.invalid=true;failure(err);return nil end
  v.key=id;v.mode=mode
  v.gain=0;v.seen=clock;v.level=0;v.surfaceId=0;v.previewEnd=nil
  v.lastGain,v.lastPitch=nil,nil
  voices[id]=v;stats.started=stats.started+1
  return v
end
local function observed(id,mode,surfaceId,x,y,z,speed)
  local cfg=settings.get()
  local row=cfg.profiles[surfaceId]
  local src=row and row.source or 0
  local enabled=cfg.enabled and src>0 and row and
    ((mode=='scrape' and cfg.scrapeEnabled and row.slipEnabled) or
     (mode=='rolling' and cfg.rollingEnabled and row.rollingEnabled) or
     (mode=='slip' and cfg.slipEnabled and row.slipEnabled))
  local minSpeed=mode=='rolling' and (row and row.rollingStartMps or 1) or (row and row.slipStartMps or 1)
  local v=voices[id]
  if not enabled or speed<minSpeed then
    if v then v.seen=clock-1 end
    return false
  end
  local camera=lod.distanceReference()
  if camera then
    local dx,dy,dz=x-camera.x,y-camera.y,z-camera.z
    if dx*dx+dy*dy+dz*dz>cfg.maxDistance*cfg.maxDistance then
      if v then v.seen=clock-1 end
      return false
    end
  end
  if v and v.source~=src then stopVoice(id);v=nil end
  if not v then v=acquireVoice(id,src,mode,x,y,z) end
  if v then
    v.seen=clock;v.level=speed;v.surfaceId=surfaceId
    return true
  end
  return false
end
-- Only one rolling and one slip loop per vehicle, chosen from actual grounded
-- wheel materials. Most represented nonroad surface owns rolling. Highest
-- per-wheel slip owns slipping, independent of pavement squeal.
function M.observeWheels(owner,state,contacts)
  local k=tostring(owner)
  local rollingKey='roll:'..k
  local slipKey='slip:'..k
  local bestId,bestCount=0,0
  for id=2,9 do counts[id]=0 end
  local slipId,slipMax=0,0
  for i=1,#contacts do
    local c=contacts[i]
    if c and c.hit and c.surfaceId and c.surfaceId>1 then
      local id=c.surfaceId
      counts[id]=counts[id]+1
      if counts[id]>bestCount then bestCount=counts[id];bestId=id end
      local slip=c.audioSlipMps or 0
      if slip>slipMax then slipMax=slip;slipId=id end
    end
  end
  if bestId==0 then
    local a,b=voices[rollingKey],voices[slipKey]
    if a then a.seen=clock-1 end
    if b then b.seen=clock-1 end
    return
  end
  local p=state.pos
  local vx,vy=state.moveSpeed.x,state.moveSpeed.y
  local speed=sqrt(vx*vx+vy*vy)*50
  observed(rollingKey,'rolling',bestId,p.x,p.y,p.z-.5,speed)
  if slipId>1 then observed(slipKey,'slip',slipId,p.x,p.y,p.z-.5,slipMax)
  else local v=voices[slipKey];if v then v.seen=clock-1 end end
end
function M.observeScrape(owner,contacts)
  local id='scrape:'..tostring(owner)
  local best,velocity
  for i=1,#contacts do
    local c=contacts[i]
    if c.surfaceId and c.surfaceId>1 and (not velocity or c.speed>velocity) then
      best=c;velocity=c.speed
    end
  end
  if best then observed(id,'scrape',best.surfaceId,best.x,best.y,best.z,best.speed)
  else local v=voices[id];if v then v.seen=clock-1 end end
end
function M.presentation(owner,pose)
  if not pose or not pose.pos then return end
  local p=pose.pos
  for i=1,2 do
    local mode=i==1 and 'roll' or 'slip'
    local v=voices[mode..':'..tostring(owner)]
    if v then
      local ok,err=pcall(position,v,p.x,p.y,p.z-.5)
      if not ok then failure(err);stopVoice(mode..':'..tostring(owner)) end
    end
  end
end
function M.scrapePresentation(owner,contacts)
  local id='scrape:'..tostring(owner)
  local v=voices[id]
  if not v then return end
  for i=1,#contacts do
    local c=contacts[i]
    if c.surfaceId==v.surfaceId then
      local ok,err=pcall(position,v,c.x,c.y,c.z)
      if not ok then failure(err);stopVoice(id) end
      return
    end
  end
end
function M.removeWheel(owner)
  stopVoice('roll:'..tostring(owner));stopVoice('slip:'..tostring(owner))
end
function M.removeScrape(owner) stopVoice('scrape:'..tostring(owner)) end
function M.tick(dt,realDt)
  local step=clamp(tonumber(realDt or dt) or 0,0,.15)
  clock=clock+step
  local cfg=settings.get()
  for id,v in pairs(voices) do
    if v.refDistance~=cfg.referenceDistance or v.maxDistance~=cfg.maxDistance then
      local ok,err=pcall(function()
        field(v.object,'referenceDistance',cfg.referenceDistance)
        field(v.object,'maxDistance',cfg.maxDistance)
      end)
      if ok then v.refDistance=cfg.referenceDistance;v.maxDistance=cfg.maxDistance
      else failure(err);stopVoice(id) end
    end
    if v.key then
    local row=cfg.profiles[v.surfaceId]
    local active=(v.previewEnd and clock<v.previewEnd) or
      (clock-v.seen<.25 and cfg.enabled and row and row.source==v.source
        and ((v.mode=='rolling' and cfg.rollingEnabled and row.rollingEnabled) or
         (v.mode=='slip' and cfg.slipEnabled and row.slipEnabled) or
         (v.mode=='scrape' and cfg.scrapeEnabled and row.slipEnabled)))
    local minV=(v.mode=='rolling') and (row and row.rollingStartMps or 1) or (row and row.slipStartMps or 1)
    local fullV=(v.mode=='rolling') and (row and row.rollingFullMps or 22) or (row and row.slipFullMps or 13)
    local gain=(v.mode=='rolling') and (row and row.rollingGain or 0) or (row and row.slipGain or 0)
    local alpha=clamp((v.level-minV)/max(.01,fullV-minV),0,1)
    local desired=active and clamp((.2+.8*alpha)*gain*cfg.masterGain*(v.mode=='scrape' and cfg.scrapeGain or 1),0,4) or 0
    local fade=desired>v.gain and (row and row.fadeIn or .13) or (row and row.fadeOut or .28)
    local maxStep=step*max(1,gain*cfg.masterGain)/max(.01,fade)
    v.gain=desired>v.gain and min(desired,v.gain+maxStep) or max(desired,v.gain-maxStep)
    if desired==0 and v.gain<.003 then
      stopVoice(id)
    else
      local lo=(v.mode=='rolling') and row.rollingPitchLow or row.slipPitchLow
      local hi=(v.mode=='rolling') and row.rollingPitchHigh or row.slipPitchHigh
      local pitch=clamp(lo+(hi-lo)*alpha,.25,3)
      if not v.lastGain or math.abs(v.gain-v.lastGain)>.005 or math.abs(pitch-v.lastPitch)>.005 then
      local ok,err=pcall(function()
        if v.object.setVolumePitchCT then v.object:setVolumePitchCT(v.gain,pitch,0,0)
        else field(v.object,'volume',v.gain);field(v.object,'pitch',pitch) end
      end)
      if not ok then failure(err);stopVoice(id) else v.lastGain,v.lastPitch=v.gain,pitch end
      end
    end
    end
  end
end
function M.preview(mode,source)
  M.prepare()
  if not paths[source] then return false,'Unknown audio source' end
  mode=(mode=='rolling' or mode=='slip') and mode or 'rolling'
  local p=lod.distanceReference();if not p then return false,'Camera unavailable' end
  local id='preview:'..mode
  stopVoice(id)
  local v=acquireVoice(id,source,mode,p.x,p.y,p.z)
  if not v then return false,'Optional sound WAV unavailable' end
  v.surfaceId=({[1]=3,[2]=6,[3]=4})[source]
  v.level=25;v.previewEnd=clock+1.5;v.seen=clock
  return true,'Terrain sound preview started'
end
function M.snapshot()
  local active,rolling,slipping,scraping=0,0,0,0
  for _,v in pairs(voices) do
    active=active+1
    if v.mode=='rolling' then rolling=rolling+1
    elseif v.mode=='slip' then slipping=slipping+1 else scraping=scraping+1 end
  end
  return {active=active,rolling=rolling,slipping=slipping,scraping=scraping,
    created=stats.created,started=stats.started,missing=stats.missing,errors=stats.errors,lastError=stats.lastError}
end
function M.destroy()
  for key in pairs(voices) do stopVoice(key) end
  for _,families in pairs(pools) do
    for _,group in pairs(families) do
      for _,v in ipairs(group) do pcall(v.object.delete,v.object) end
    end
  end
  pools={};ready=false;clock=0;stats.created=0
end
return M
