-- SA dummy-car engine audio. One shared bank pool, no audio JBeams.
-- GTA Reversed: 0x501480, 0x4FCA10, 0x4F51F0, 0x4F5310, 0x4F53D0, 0x4F54F0.
local M={}
local prepared=require('envTraffic/audio/preparedEmitters')
local engineProfiles=require('envTraffic/audio/saEngineProfiles')
local lod=require('envTraffic/presentation/lod')
local startup=require('envTraffic/diagnostics/ambientStartup')
local profiler=require('envTraffic/diagnostics/profiler')
local TAG='EnvTraffic.SAAmbientEngine'
local ROOT='/art/sounds/envtraffic/ambientEngineSFX/'
local MAX_PER_BANK=16 -- experimental preparation bound, not a GTA limitation
local enabled,radius,capacity,master=true,50,56,.65
local banks,byFolder,active,candidates,views={},{},{},{},{}
local fallback=vec3()
local fallbackValid=false
local ready,errorText=false,nil
local missingModels={}
local bankCount,pairCount,mapped,unmapped,considered,inside,unvoiced,peak=0,0,0,0,0,0,0,0
local selectClock,stepClock=.1,0
local assignments,releases,moves,writes=0,0,0,0
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local function saturate(v) return min(1,max(0,v)) end
local function lerp(a,b,t) return a+(b-a)*t end
local function nativeGain(o,g,p) o:setVolumePitchCT(g,p,0,0) end
local function fieldGain(o,g,p) o:setField('volume',0,tostring(g));o:setField('pitch',0,tostring(p)) end
local function voice(path)
  local v=prepared.createDedicated(path,'Engine')
  if v then v.write=v.obj.setVolumePitchCT and nativeGain or fieldGain end
  return v
end
local function loadBanks()
  for _,spec in ipairs(engineProfiles.carBanks()) do
    if not byFolder[spec.folder] then
      local bank={name=spec.name,rev=spec.folder..'sound_001.wav',idle=spec.folder..'sound_002.wav',pairs={},free={},demand=0,selected=0}
      byFolder[spec.folder]=bank;banks[#banks+1]=bank
    end
  end
  bankCount=#banks
  return bankCount>0
end
local function stop(v)
  if v.playing then v.obj:stop();v.playing=false end
end
local function release(row)
  local pair=row.pair
  stop(pair.idle);stop(pair.rev)
  pair.bank.free[#pair.bank.free+1]=pair
  row.pair=nil;releases=releases+1
end
function M.releaseAll()
  for i=1,#active do release(active[i]);active[i]=nil end
  for i=1,#candidates do candidates[i]=nil end
  selectClock=.1;stepClock=0
end
local function resetRows()
  M.releaseAll()
  mapped,unmapped=0,0
  for _,bank in ipairs(banks) do bank.demand=0 end
end
local function registerCar(car)
  car._saEngineAudio=nil
  if car.parkedStatus and not car.manualControlled then return end
  local policy=car.vehicleDef.saEngineProfile
  local bank=policy and byFolder[policy.bank]
  local tr=car.state.handling.transmission
  if not bank or not tr or tr.maxVelocity<=0 then
    unmapped=unmapped+1
    if not missingModels[car.vehicleModel] then
      missingModels[car.vehicleModel]=true;log('W',TAG,'No ordinary SA engine mapping: '..car.vehicleModel)
    end
    return
  end
  car._saEngineAudio={car=car,bank=bank,gain=policy.gain,invMax=1/tr.maxVelocity,chosen=false}
  bank.demand=bank.demand+1
  mapped=mapped+1
end
function M.prewarm(forEach)
  resetRows()
  if not enabled then startup.audioEmittersReady(pairCount,mapped,unmapped,false,true);return true end
  if not prepared.ready() or not loadBanks() then
    ready=false;errorText='SA engine assets or prepared SFX unavailable at '..ROOT
    startup.audioEmittersReady(pairCount,mapped,unmapped,enabled,false);return false,errorText
  end
  local timer=hptimer()
  local before=pairCount
  forEach(registerCar)
  for _,bank in ipairs(banks) do
    local target=min(bank.demand,MAX_PER_BANK)
    local previous=#bank.pairs
    local bankStart=startup.active and timer:stop() or nil
    while #bank.pairs<target do
      local idle=voice(bank.idle)
      local rev=voice(bank.rev)
      if not idle or not rev then
        prepared.destroyDedicated(idle);prepared.destroyDedicated(rev)
        ready=false;errorText='Failed preparing bank '..bank.name
        if bankStart then startup.audioBank(bank.name,bank.demand,target,previous,#bank.pairs,timer:stop()-bankStart) end
        startup.audioEmittersReady(pairCount,mapped,unmapped,enabled,false,pairCount-before);return false,errorText
      end
      local pair={bank=bank,idle=idle,rev=rev,pos=vec3()}
      bank.pairs[#bank.pairs+1]=pair;bank.free[#bank.free+1]=pair
      pairCount=pairCount+1
    end
    if bankStart then startup.audioBank(bank.name,bank.demand,target,previous,#bank.pairs,timer:stop()-bankStart) end
  end
  ready=true;errorText=nil
  startup.audioEmittersReady(pairCount,mapped,unmapped,enabled,true,pairCount-before)
  log('I',TAG,string.format('PREWARM banks=%d mappedCars=%d unmappedCars=%d pairs=%d emitters=%d ms=%.3f',bankCount,mapped,unmapped,pairCount,pairCount*2,timer:stop()))
  return true
end
function M.prewarmStatus()
  if not enabled or ready then return 'active' end
  return 'incomplete',errorText
end
local function eligible(car)
  return not (car.dormant or car.disabled or car._ambientFalling or car._ambientEmergencyDormant or car._driverIgnition==false or (car.parkedStatus and not car.manualControlled))
end
local function ratio(row)
  local s=row.car.state
  local v,f=s.moveSpeed,s.forward
  return saturate(abs(v.x*f.x+v.y*f.y+v.z*f.z)*row.invMax)
end
local function pose(row)
  local c=row.car
  return ((not c._offscreenFrozen and c.renderPose) or c.state).pos
end
local function collect(car)
  if not eligible(car) then return end
  considered=considered+1
  local p=car.state.pos
  local d=lod.nearestDistanceSquared(views,p,fallbackValid and fallback or nil)
  if not d then return end
  local row=car._saEngineAudio
  if d<=radius*radius then inside=inside+1 end
  if not row then return end
  local limit=row.pair and radius+3 or radius
  if d>limit*limit then return end
  row.distance=sqrt(d);row.score=row.distance-(row.pair and 5 or 0)
  candidates[#candidates+1]=row
end
local function compare(a,b)
  if a.score==b.score then return a.car.id<b.car.id end
  return a.score<b.score
end
local function position(pair,p)
  pair.pos:set(p.x,p.y,p.z+.35)
end
local function admit(row)
  local bank=row.bank
  local n=#bank.free
  local pair=bank.free[n];bank.free[n]=nil
  row.pair=pair;row.driving=ratio(row)>=.2;row.fade=1;row.gate=0
  position(pair,pose(row))
  active[#active+1]=row;assignments=assignments+1
end
local function selectCars(forEach)
  lod.collectCameras(views)
  fallbackValid=false
  if not views.complete then
    if views.split or views.count>0 then return end
    local ref,kind=lod.distanceReference(fallback)
    if not ref then return end
    if kind~='camera' then fallback:set(ref.x,ref.y,ref.z) end
    fallbackValid=true
  end
  for i=1,#candidates do candidates[i].chosen=false;candidates[i]=nil end
  for i=1,#active do active[i].chosen=false end
  for _,bank in ipairs(banks) do bank.selected=0 end
  considered,inside=0,0
  forEach(collect)
  table.sort(candidates,compare)
  local count,inRange=0,0
  for _,row in ipairs(candidates) do
    local bank=row.bank
    if count<capacity and bank.selected<#bank.pairs then
      row.chosen=true;bank.selected=bank.selected+1;count=count+1
      if row.distance<=radius then inRange=inRange+1 end
    end
  end
  for i=#active,1,-1 do
    local row=active[i]
    if not row.chosen then release(row);active[i]=active[#active];active[#active]=nil end
  end
  for _,row in ipairs(candidates) do if row.chosen and not row.pair then admit(row) end end
  unvoiced=max(0,inside-inRange);peak=max(peak,#active)
end
local function output(v,volume,pitch,p)
  if volume<=.001 then stop(v);return end
  if not v.playing then
    v.obj:setPosition(p);v.write(v.obj,volume,pitch);v.obj:play()
    v.playing=true;v.volume=volume;v.pitch=pitch;writes=writes+1
  elseif abs(volume-v.volume)>=.008 or abs(pitch-v.pitch)>=.008 then
    v.write(v.obj,volume,pitch);v.volume=volume;v.pitch=pitch;writes=writes+1
  end
end
-- SA fade increments are normalized to 30 updates/s for this experiment.
-- Original speed ratio and piecewise idle/rev amplitude and pitch modulation.
local function curves(row,r,dt)
  local driving=r>=(row.driving and .15 or .20)
  if driving~=row.driving then row.driving=driving;row.fade=0
  else row.fade=min(1,row.fade+dt*(driving and 1.5 or 3)) end
  local f=row.fade
  local a,b=saturate(r/.2),saturate((r-.15)/.85)
  local ip,rp=lerp(.85,1.2,a),lerp(.9,1.5,b)
  local ig,rg=10^(lerp(-3,0,a)/20),10^(lerp(-4.5,0,b)/20)
  if driving then
    ig=ig*(f<=.5 and 1 or f<=.7 and lerp(1,.707,(f-.5)/.2) or .707*saturate((1-f)/.3))
    rg=rg*(f<=.3 and 0 or f<=.5 and .707*(f-.3)/.2 or f<=.7 and lerp(.707,1,(f-.5)/.2) or 1)
    ip=ip*lerp(1,.85,saturate((f-.3)/.2))
    if f>.5 and f<.85 then rp=rp*(f<=.7 and lerp(1,1.2,(f-.5)/.2) or lerp(1.2,1,(f-.7)/.15)) end
  else ig=ig*sqrt(f);rg=rg*sqrt(1-f) end
  return ig,rg,ip,rp
end
function M.update(dt,forEach)
  if not enabled or not ready or dt<=0 then return end
  dt=min(dt,.1);selectClock=selectClock+dt;stepClock=stepClock+dt
  if selectClock>=.1 then
    selectClock=selectClock%.1
    local t,g=profiler.begin(false);selectCars(forEach);profiler.finish('audio.candidateSelect',t,g,considered)
  end
  if stepClock<1/30 then return end
  local step=stepClock;stepClock=0
  for i=#active,1,-1 do
    local row=active[i]
    if not eligible(row.car) then release(row);active[i]=active[#active];active[#active]=nil
    else
      local d=lod.nearestDistanceSquared(views,row.car.state.pos,fallbackValid and fallback or nil)
      local target=row.gate
      if d then local x=saturate((radius-sqrt(d))/(radius*.3));target=x*x*(3-2*x) end
      local change=target-row.gate
      row.gate=row.gate+max(-step/.18,min(step/.22,change))
      local ig,rg,ip,rp=curves(row,ratio(row),step)
      local gain=master*row.gain*row.gate
      local pair=row.pair
      output(pair.idle,ig*gain,ip,pair.pos);output(pair.rev,rg*gain,rp,pair.pos)
    end
  end
end
function M.updatePresentation()
  if not enabled or not ready then return end
  local t,g=profiler.begin(false)
  for i=#active,1,-1 do
    local row=active[i];local pair=row.pair;local p=pose(row)
    local dx,dy,dz=p.x-pair.pos.x,p.y-pair.pos.y,p.z+.35-pair.pos.z
    local ds=dx*dx+dy*dy+dz*dz
    if ds>25 then release(row);active[i]=active[#active];active[#active]=nil
    elseif ds>=.000025 then
      position(pair,p)
      if pair.idle.playing then pair.idle.obj:setPosition(pair.pos);moves=moves+1 end
      if pair.rev.playing then pair.rev.obj:setPosition(pair.pos);moves=moves+1 end
    end
  end
  profiler.finish('audio.poolFollow',t,g,#active)
end
function M.setEnabled(v)
  enabled=v==true
  if not enabled then M.releaseAll() end
  return enabled
end
function M.setRadius(v) radius=max(10,min(200,v));return radius end
function M.setCapacity(v) capacity=max(1,min(100,math.floor(v)));return capacity end
function M.setGain(v) master=max(0,min(1.5,v));return master end
function M.destroy()
  resetRows()
  for _,bank in ipairs(banks) do
    for _,pair in ipairs(bank.pairs) do prepared.destroyDedicated(pair.idle);prepared.destroyDedicated(pair.rev) end
  end
  banks,byFolder,missingModels={},{},{};pairCount,bankCount=0,0;ready=false;errorText=nil
  assignments,releases,moves,writes=0,0,0,0;considered,inside,unvoiced,peak=0,0,0,0
end
function M.reset(forEach) M.destroy();return M.prewarm(forEach) end
function M.snapshot()
  local audible,playing=0,0
  for _,row in ipairs(active) do
    local pair=row.pair
    if pair.idle.playing or pair.rev.playing then audible=audible+1 end
    if pair.idle.playing then playing=playing+1 end
    if pair.rev.playing then playing=playing+1 end
  end
  return {enabled=enabled,radius=radius,capacity=capacity,
    banks=bankCount,preparedPairs=pairCount,active=#active,audible=audible,playing=playing,
    mapped=mapped,unmapped=unmapped,unvoiced=unvoiced,
    considered=considered,inside=inside,selected=#active,peakActive=peak,assignments=assignments,releases=releases,
    moves=moves,fadeWrites=writes,gain=master,lastError=errorText,perBankLimit=MAX_PER_BANK}
end
function M._installStartupTiming(C)
  C.wrap(M,'prewarm','audio.saEngine.prewarm',false)
  C.wrap(M,'releaseAll','audio.saEngine.releaseAll',false)
  C.bind('audio.saEngine.resetRows',resetRows,function(f) resetRows=f end)
  C.bind('audio.saEngine.loadBanks',loadBanks,function(f) loadBanks=f end)
  C.bind('audio.saEngine.registerCar',registerCar,function(f) registerCar=f end)
  C.bind('audio.saEngine.voice',voice,function(f) voice=f end,false,function(path) return path:match('Bank_%d+') end)
  C.wrap(M,'updatePresentation','audio.saEngine.presentation',startup.primaryPending)
  C.wrap(M,'update','GE.wait.saEngineUpdate',startup.primaryPending)
end
return M
