-- Owns custom SFXEmitter lifetime. Audio events only borrow prepared voices.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local discovery=require('envTraffic/catalog/discovery')
local settings=require('envTraffic/config/vehicleRuntimeSettings')
local profiler=require('envTraffic/diagnostics/profiler')
local engineProfiles=require('envTraffic/audio/saEngineProfiles')
local pools={shot={},loop={},horn={},spring={}}
local all={}
local shots={}
local activeShots={}
local ready=false
local serial=0
local created=0
local MAX={shot=3,loop=8,horn=6,spring=8}
M.hovercraftFile='/art/sounds/envtraffic/aircraftEngineSFX/Bank_071/sound_001.wav'
local fixedSpring='/art/sounds/envtraffic/doors/suspension_spring.wav'
local function valid(path)
  if type(path)~='string' or #path>240 then return nil end
  local canonical='/'..path:gsub('^/','')
  if not canonical:match('^/art/sounds/envtraffic/[%w_%-%.%/ ]+%.wav$')
      or canonical:find('..',1,true) then return nil end
  return canonical
end
local function field(o,k,v) o:setField(k,0,tostring(v)) end
local function createEmitter() return createObject('SFXEmitter') end
local function registerEmitter(o,name) return o:registerObject(name) end
local function sampleExists(file) return FS:fileExists(file) end
local function registerSpec(specs,path,kind,cone)
  local file=valid(path)
  if file and specs[kind][file]==nil then specs[kind][file]=cone or true end
end
local function collectSpecs()
  local specs={shot={},loop={},horn={},spring={}}
  registerSpec(specs,fixedSpring,'shot')
  registerSpec(specs,fixedSpring,'spring')
  catalog.ensureScanned()
  for _,entry in ipairs(catalog.getEntryList()) do
    local def=catalog.resolve(entry)
    if def then
      local a=def.audioSFX or def
      registerSpec(specs,a.doorClose,'shot')
      if a.horn then
        local file=valid(a.horn)
        if file and file:find('/horns/',1,true) then
          registerSpec(specs,file:gsub('/horns/','/horn_loops/',1),'horn')
        end
      end
      for _,path in pairs(a.sirens or {}) do registerSpec(specs,path,'loop') end
    end
  end
  -- Aircraft are exported to a separate catalog, not the road-vehicle catalog.
  -- Preload all declared layers so flight never creates emitters mid-frame.
  local helicopters=discovery.helicopters()
  if #helicopters>0 then
    engineProfiles.eachHeliSample(function(path,cone) registerSpec(specs,path,'loop',cone) end)
    for _,entry in ipairs(helicopters) do
      local profile=entry.descriptor.saEngineProfile
      local audio=(entry.descriptor.audioSFX or {}).helicopter
      if engineProfiles.usesLegacyMaverick(entry.descriptor) then
        local legacy=engineProfiles.legacyMaverickAudio
        registerSpec(specs,legacy.engineMain,'loop')
        registerSpec(specs,legacy.engineLayer,'loop')
        registerSpec(specs,legacy.rearRotor,'loop')
      elseif profile and not profile.rc and audio and audio.rotorConfiguration~='tandem_main' then
        registerSpec(specs,audio.rearRotor,'loop')
      end
    end
  end
  if #discovery.hovercrafts()>0 then registerSpec(specs,M.hovercraftFile,'loop') end
  if #discovery.planes()>0 then
    engineProfiles.eachPlaneSample(function(path,cone) registerSpec(specs,path,'loop',cone) end)
  end
  -- Optional audio packs can be mounted independently of the converter.
  local files=FS:findFiles('/art/sounds/envtraffic/','*.wav',-1,true,false)
  for _,path in ipairs(files) do
    local file=valid(path)
    if file then
      if file:find('/horn_loops/',1,true) then registerSpec(specs,file,'horn')
      elseif file:find('/boat and water/',1,true) then
        if file:find('/drop_into_water_',1,true) or file:find('/boat_begin_accel_',1,true) then registerSpec(specs,file,'shot')
        else registerSpec(specs,file,'loop') end
      elseif file:find('/tank/',1,true) then registerSpec(specs,file,file:find('cannon_fire',1,true) and 'shot' or 'loop')
      elseif file:find('/sirens/',1,true) then registerSpec(specs,file,'loop')
      elseif file:find('/doors/',1,true) then registerSpec(specs,file,'shot') end
    end
  end
  return specs
end
local function configureEmitter(o,file,kind,cone)
  field(o,'fileName',file)
  field(o,'playOnAdd','0');field(o,'isLooping',(kind=='shot' or kind=='spring') and '0' or '1')
  field(o,'is3D','1');field(o,'isStreaming','0')
  field(o,'fadeInTime','0');field(o,'fadeOutTime','0')
  local cfg=settings.getAudio()
  field(o,'referenceDistance',cfg.referenceDistance)
  field(o,'maxDistance',cfg.maxDistance)
  field(o,'volume','0');field(o,'pitch','1')
  if cone then
    field(o,'coneInsideAngle',0);field(o,'coneOutsideAngle',360)
    field(o,'coneOutsideVolume',cone.outsideGain)
  end
end
local function make(file,kind,count,spec)
  local group={}
  local cone=spec~=true and spec or nil
  for i=1,count do
    local o=assert(createEmitter(),'SFXEmitter unavailable during preload')
    configureEmitter(o,file,kind,cone)
    o.canSave=false
    serial=serial+1
    registerEmitter(o,'EnvTrafficPreparedSFX_'..serial)
    local v={obj=o,samplePath=file,kind=kind,busy=false,untilTime=-1,
      stopped=true,positionAt=-1,position=vec3(0,0,0),coneDirection=cone and cone.direction}
    group[i]=v
    all[#all+1]=v
    if kind=='shot' then shots[#shots+1]=v end
    created=created+1
  end
  pools[kind][file]=group
end
function M.prepare()
  if ready then return true end
  assert(FS and FS.findFiles and FS.fileExists,'EnvTraffic audio preload requires mounted asset filesystem')
  assert(createObject and vec3,'EnvTraffic SFXEmitter preload requires game scene')
  local specs=collectSpecs()
  local t,g=profiler.begin(true)
  for _,kind in ipairs({'shot','loop','horn','spring'}) do
    for file,spec in pairs(specs[kind]) do
      if sampleExists(file) then
        local count=MAX[kind]
        if file:find('/boat and water/',1,true) then count=5 end
        make(file,kind,count,spec)
      elseif log then
        log('W','EnvTrafficPreparedSFX','Sound asset unavailable during preload: '..file)
      end
    end
  end
  ready=true
  profiler.finish('audio.emitter.prewarm',t,g,created)
  return true
end
-- Dedicated vehicle-follow loop. Created at vehicle admission, not at audio tick.
function M.createDedicated(path,label)
  local file=valid(path)
  if not ready or not file or not sampleExists(file) then return nil end
  local o=assert(createEmitter(),'SFXEmitter unavailable')
  configureEmitter(o,file,'dedicated')
  o.canSave=false;serial=serial+1
  registerEmitter(o,'EnvTrafficPrepared'..(label or 'Wind')..'_'..serial)
  local v={obj=o,samplePath=file,kind='dedicated',busy=true,
    position=vec3(0,0,0),playing=false}
  all[#all+1]=v;created=created+1
  return v
end
function M.destroyDedicated(v)
  if not v then return end
  v.obj:stop();v.obj:delete()
  for i=#all,1,-1 do
    if all[i]==v then all[i]=all[#all];all[#all]=nil;break end
  end
  created=created-1
end
function M.ready() return ready end
function M.acquire(kind,path)
  local file=valid(path)
  if not ready or not file then return nil end
  local group=pools[kind][file]
  if not group then return nil end
  for i=1,#group do
    local v=group[i]
    if not v.busy then v.busy=true;return v end
  end
  return nil
end
function M.shot(path,now)
  local file=valid(path)
  local group=file and pools.shot[file]
  if not group then return nil end
  local oldest
  for i=1,#group do
    local v=group[i]
    if v.untilTime<=now then
      v.busy=true
      return v
    end
    if not oldest or v.untilTime<oldest.untilTime then oldest=v end
  end
  -- Voice stealing still reuses the same emitter and sample.
  oldest.obj:stop()
  oldest.busy=true
  return oldest
end
function M.release(v)
  if not v or not v.busy then return end
  v.obj:stop()
  v.busy=false
  v.stopped=true
  v.untilTime=-1
  v.positionAt=-1
end
function M.trackShot(v,untilTime)
  v.untilTime=untilTime
  v.stopped=false
  if not v.activeTracked then
    v.activeTracked=true
    activeShots[#activeShots+1]=v
  end
end
function M.tickShots(now)
  local i=1
  while i<=#activeShots do
    local v=activeShots[i]
    if v.untilTime<=now then
      v.obj:stop()
      v.stopped=true
      v.busy=false
      v.activeTracked=false
      activeShots[i]=activeShots[#activeShots]
      activeShots[#activeShots]=nil
    else
      i=i+1
    end
  end
end
function M.shots() return shots end
function M.each(fn)
  for i=1,#all do fn(all[i].obj) end
end
function M.count() return created end
function M.destroy()
  for i=1,#all do all[i].obj:stop();all[i].obj:delete() end
  all={};shots={};activeShots={}
  pools={shot={},loop={},horn={},spring={}}
  ready=false;created=0
end
function M._installStartupTiming(C)
  C.wrap(M,'prepare','audio.prepared.prepare',false)
  C.wrap(M,'createDedicated','audio.prepared.createDedicated',false)
  C.wrap(M,'destroyDedicated','audio.prepared.destroyDedicated',false)
  C.bind('audio.prepared.collectSpecs',collectSpecs,function(f) collectSpecs=f end)
  C.bind('audio.prepared.makePool',make,function(f) make=f end,false,function(file) return file end)
  C.bind('audio.native.createEmitter',createEmitter,function(f) createEmitter=f end)
  C.bind('audio.native.registerEmitter',registerEmitter,function(f) registerEmitter=f end)
  C.bind('audio.native.configureEmitter',configureEmitter,function(f) configureEmitter=f end)
  C.bind('audio.asset.exists',sampleExists,function(f) sampleExists=f end)
end
return M
