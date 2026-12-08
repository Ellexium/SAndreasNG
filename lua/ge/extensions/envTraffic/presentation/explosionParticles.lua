local M={}
local terra=require('envTraffic/bridge/terraEnvironment')
local particleTime=require('envTraffic/presentation/particleTime')
local MAX_NODES=64
local MAX_BURSTS=20
local SIZE_TIERS=8
local prefix='EnvTrafficExplosionClusterV754'
local groups={}
local nodeData
local particles={}
local emitters={}
local ready=false
local clock=0
local kinds={'Fire','Smoke','Spark'}
local particle={
  Fire={lifetimeMS=530,lifetimeVarianceMS=140,dragCoefficient=0.5,gravityCoefficient=-0.12,
    sizes={0.16,0.42,0.57,0.09},colors={'1 0.89 0.25 0.83','1 0.49 0.045 0.78','0.75 0.095 0.015 0.40','0.20 0.025 0.015 0'},
    velocity=3.5,variance=1.8,period=27,blend='ADDITIVE'},
  Smoke={lifetimeMS=2200,lifetimeVarianceMS=480,dragCoefficient=0.75,gravityCoefficient=-0.23,
    sizes={0.23,0.52,0.90,1.45},colors={'0.16 0.14 0.12 0','0.19 0.19 0.19 0.52','0.3 0.3 0.3 0.28','0.45 0.45 0.45 0'},
    velocity=1.7,variance=0.9,period=46,blend='NORMAL'},
  Spark={lifetimeMS=450,lifetimeVarianceMS=170,dragCoefficient=0.15,gravityCoefficient=0.9,
    sizes={0.07,0.12,0.075,0},colors={'1 0.88 0.34 0','1 0.72 0.12 1','1 0.27 0.03 0.70','0.4 0.08 0 0'},
    velocity=7,variance=3,period=22,blend='ADDITIVE'},
}
local function field(o,k,v,index) o:setField(k,index or 0,tostring(v)) end
local function create(kind,name,properties,arrays)
  local o=assert(createObject(kind),'Cannot create '..kind)
  o.canSave=false
  for k,v in pairs(properties) do field(o,k,v) end
  if arrays then
    for k,values in pairs(arrays) do
      for i,v in ipairs(values) do field(o,k,v,i-1) end
    end
  end
  o:registerObject(name)
  return o
end
local function initialize()
  if ready then return end
  nodeData=create('ParticleEmitterNodeData',prefix..'NodeData',{timeMultiple=1})
  particleTime.track(nodeData)
  for i=1,MAX_BURSTS do
    local group={id=i,untilTime=0,lightStop=0}
    for _,kind in ipairs(kinds) do group[kind]={} end
    groups[i]=group
  end
  ready=true
end
local function lightFor(group)
  if group.light then return group.light end
  local o=assert(createObject('PointLight'),'Explosion PointLight unavailable')
  o.canSave=false
  field(o,'intensityUnit','lm')
  field(o,'castShadows','0')
  field(o,'brightness','1')
  field(o,'color','1 0.39 0.08 1')
  field(o,'isEnabled','0')
  o:registerObject(prefix..'Light'..group.id)
  if scenetree and scenetree.MissionGroup then scenetree.MissionGroup:addObject(o.obj) end
  o:setLightEnabled(false)
  group.light=o
  return o
end
local function setLight(group,pos,profile)
  group.lightStop=0
  if group.light then group.light:setLightEnabled(false) end
  if profile.explosionLightEnabled<0.5 or profile.explosionLightIntensity==0 or profile.explosionLightRadius==0 then return end
  local light=lightFor(group)
  field(light,'radius',profile.explosionLightRadius)
  field(light,'intensity',profile.explosionLightIntensity)
  light:setPosition(vec3(pos.x,pos.y,pos.z))
  light:setLightEnabled(true)
  group.lightIntensity=profile.explosionLightIntensity
  group.lightDuration=profile.explosionLightDuration
  group.lightFade=profile.explosionLightFade
  group.lightStart=clock
  group.lightStop=clock+profile.explosionLightDuration
end
-- Rotate the emitter's local +Z ejection axis toward the supplied firing direction.
local function forwardRotation(f)
  local zz=math.sqrt(f.x*f.x+f.y*f.y+f.z*f.z)
  if zz<1e-8 then return 0,0,0,1 end
  local x,y,z=f.x/zz,f.y/zz,f.z/zz
  if z< -0.999999 then return 1,0,0,0 end
  local inv=1/math.sqrt(2*(1+z))
  return -y*inv,x*inv,0,(1+z)*inv
end
local function emitterFor(kind,size,density,outerScale,tier,timeScale,visualScale,smokeLifetime,forwardBias)
  local p=particle[kind]
  local sizeCode=math.floor(size*visualScale*20+0.5)
  local scaledSize=sizeCode/20
  local outerCode=math.floor(outerScale*100+0.5)
  local particleKey=kind..'Size'..sizeCode..'Outer'..outerCode..'Tier'..tier..'Rate'..math.floor(timeScale*4+0.5)..'Life'..math.floor(smokeLifetime*4+0.5)
  if not particles[particleKey] then
    local sizes={}
    local progress=(tier-1)/(SIZE_TIERS-1)
    local scale=scaledSize*(1+(outerScale-1)*progress)
    for i,v in ipairs(p.sizes) do sizes[i]=v*scale end
    particles[particleKey]=create('ParticleData',prefix..particleKey..'Particle',{
      textureName='art/shapes/particles/smoke',animTexName='art/shapes/particles/smoke',
      dragCoefficient=p.dragCoefficient*timeScale,gravityCoefficient=math.max(-10,math.min(10,p.gravityCoefficient*timeScale*timeScale)),
      windCoefficient=0.2,inheritedVelFactor=0,lifetimeMS=math.max(1,math.floor(p.lifetimeMS*smokeLifetime/timeScale+0.5)),
      lifetimeVarianceMS=math.floor(p.lifetimeVarianceMS*smokeLifetime/timeScale+0.5),spinRandomMin=-160*timeScale,spinRandomMax=160*timeScale,useInvAlpha='1',
    },{colors=p.colors,sizes=sizes,times={0,0.23,0.65,1}})
  end
  local densityCode=math.floor(density*4+0.5)
  local directionCode=math.floor(forwardBias*20+0.5)
  local key=particleKey..'Density'..densityCode..'Velocity'..math.floor(visualScale*20+0.5)..'Direction'..directionCode
  if not emitters[key] then
    local period=math.max(2,math.floor(p.period/((densityCode/4)*timeScale)+0.5))
    emitters[key]=create('ParticleEmitterData',prefix..key..'Emitter',{
      particles=prefix..particleKey..'Particle',ejectionPeriodMS=period,
      periodVarianceMS=math.floor(period*.12),ejectionVelocity=p.velocity*timeScale*visualScale,
      velocityVariance=p.variance*timeScale*visualScale,thetaMin=0,thetaMax=180-168*directionCode/20,
      phiVariance=360,ejectionOffset=0,blendStyle=p.blend,
    })
  end
  return emitters[key]
end
local function slotFor(group,kind,i,emitter)
  local slots=group[kind]
  local slot=slots[i]
  if not slot then
    local name=prefix..kind..'Node'..group.id..'_'..i
    local o=create('ParticleEmitterNode',name,{
      dataBlock=prefix..'NodeData',emitter=emitter:getName(),velocity=0,active='0',
    })
    o:setPosRot(0,0,-10000,0,0,0,1)
    o:setActive(false)
    slot={object=o,emitter=emitter,stopTime=0,tier=1,paused=false}
    slots[i]=slot
  elseif slot.emitter~=emitter then
    slot.object:setEmitterDataBlock(emitter)
    slot.emitter=emitter
  end
  return slot
end
local function setGroup(group,kind,pos,profile,ground,forward)
  local nodes=group[kind]
  local n=math.min(MAX_NODES,profile[string.lower(kind)..'Count'])
  for i=1,#nodes do
    nodes[i].object:setActive(false)
    nodes[i].stopTime=0
  end
  if n==0 then return end
  local size=profile[string.lower(kind)..'Size']
  local smokeLife=kind=='Smoke' and profile.smokeLifetime or 1
  local span=profile.particleSpread*profile.particleVisualScale*(kind=='Fire' and .65 or kind=='Spark' and 1 or .8*profile.smokeRadius)
  local initialSpan=span*(1-profile.emitterStartDensity*.95)
  local directionalBias=forward and profile.particleForwardBias or 0
  local qx,qy,qz,qw=0,0,0,1
  if directionalBias>0 then qx,qy,qz,qw=forwardRotation(forward) end
  for i=1,n do
    local theta=i*2.399963229728653+clock*1.7
    local z=1-2*(i-.5)/n
    local radial=math.sqrt(1-z*z)
    local dx,dy,dz=math.cos(theta)*radial,math.sin(theta)*radial,z
    if directionalBias>0 then
      dx,dy,dz=dx*(1-directionalBias)+forward.x*directionalBias,dy*(1-directionalBias)+forward.y*directionalBias,dz*(1-directionalBias)+forward.z*directionalBias
    end
    local q=(i-.5)/n
    local centerBias=kind=='Smoke' and profile.smokeCenterBias or 0
    local radius=initialSpan*q^(1/3+2*centerBias)
    local band=(math.floor(q*4)+0.5)/4
    local slotSize=size*(kind=='Smoke' and (1+centerBias*(1-2*band)*0.5) or 1)
    local slotDensity=profile.particleDensity*(kind=='Smoke' and (1+centerBias*(1-2*band)*0.75) or 1)
    local emitter=emitterFor(kind,slotSize,slotDensity,profile.emitterOuterSize,1,profile.particleTimeScale,profile.particleVisualScale,smokeLife,directionalBias)
    local slot=slotFor(group,kind,i,emitter)
    local x,y,h=pos.x+dx*radius,pos.y+dy*radius,pos.z+dz*radius
    if ground then
      local localGround=terra.getSurfaceHeightBelow(x,y,pos.z+span+profile.emitterTravelSpeed*profile.particleVisualScale*profile.emitterTravelDuration+2)
      if localGround and localGround>h and localGround-h<=0.85 then h=localGround end
    end
    slot.object:setPosRot(x,y,h,qx,qy,qz,qw)
    slot.object:setActive(particleTime.running())
    slot.paused=not particleTime.running()
    local bias=kind=='Smoke' and profile.smokeUpBias or kind=='Fire' and profile.fireUpBias or 0
    local radialScale=kind=='Smoke' and profile.smokeRadius or 1
    slot.dx,slot.dy,slot.dz=dx*(1-bias)*radialScale,dy*(1-bias)*radialScale,dz*(1-bias)+(kind=='Fire' and bias or 0)
    slot.riseSpeed=kind=='Smoke' and profile.smokeRiseHeight*profile.particleVisualScale*bias/profile.emitterTravelDuration or 0
    slot.x,slot.y,slot.z=x,y,h
    slot.qx,slot.qy,slot.qz,slot.qw=qx,qy,qz,qw
    slot.forwardBias=directionalBias
    slot.elapsed=0
    slot.duration=profile.emitterTravelDuration*smokeLife
    slot.timeScale=profile.particleTimeScale
    slot.ease=kind=='Fire' and profile.fireEaseOut or 0
    slot.speed=profile.emitterTravelSpeed*profile.particleVisualScale/smokeLife
    slot.size,slot.density=slotSize,slotDensity
    slot.outerSize,slot.visualScale,slot.smokeLife=profile.emitterOuterSize,profile.particleVisualScale,smokeLife
    slot.ground=ground~=nil
    slot.groundProbeTop=pos.z+span+profile.emitterTravelSpeed*profile.particleVisualScale*profile.emitterTravelDuration+profile.smokeRiseHeight*profile.particleVisualScale+2
    slot.tier=1
    slot.stopTime=clock+slot.duration/slot.timeScale
  end
end
function M.prepare()
  initialize()
end
function M.prepareProfile(profile)
  initialize()
  if profile.explosionLightEnabled>=.5 and profile.explosionLightIntensity>0 and profile.explosionLightRadius>0 then
    for _,group in ipairs(groups) do lightFor(group) end
  end
  if profile.particlesEnabled<.5 then return end
  for _,kind in ipairs(kinds) do
    local key=kind:lower()
    local n=math.min(MAX_NODES,profile[key..'Count'])
    local size=profile[key..'Size']
    local centerBias=kind=='Smoke' and profile.smokeCenterBias or 0
    local smokeLife=kind=='Smoke' and profile.smokeLifetime or 1
    for i=1,n do
      local band=(math.floor((i-.5)/n*4)+.5)/4
      local slotSize=size*(kind=='Smoke' and (1+centerBias*(1-2*band)*.5) or 1)
      local density=profile.particleDensity*(kind=='Smoke' and (1+centerBias*(1-2*band)*.75) or 1)
      local first
      for tier=1,SIZE_TIERS do
        local emitter=emitterFor(kind,slotSize,density,profile.emitterOuterSize,tier,profile.particleTimeScale,profile.particleVisualScale,smokeLife,0)
        if tier==1 then first=emitter end
        if profile.particleForwardBias>0 then
          emitterFor(kind,slotSize,density,profile.emitterOuterSize,tier,profile.particleTimeScale,profile.particleVisualScale,smokeLife,profile.particleForwardBias)
        end
      end
      for _,group in ipairs(groups) do if not group[kind][i] then slotFor(group,kind,i,first) end end
    end
  end
end
function M.emit(slotId,pos,profile,forward)
  local group=groups[slotId]
  local ground=not (forward and profile.particleForwardBias>0) and terra.getSurfaceHeightBelow(pos.x,pos.y,pos.z+profile.particleSpread*profile.particleVisualScale+2) or nil
  if ground and ground<pos.z-profile.particleSpread*profile.particleVisualScale then ground=nil end
  if profile.particlesEnabled>=0.5 then
    for _,kind in ipairs(kinds) do setGroup(group,kind,pos,profile,ground,forward) end
  else
    for _,kind in ipairs(kinds) do
      for _,slot in ipairs(group[kind]) do slot.object:setActive(false);slot.stopTime=0 end
    end
  end
  setLight(group,pos,profile)
  group.untilTime=profile.particlesEnabled>=0.5 and clock+profile.emitterTravelDuration*math.max(1,profile.smokeLifetime)/profile.particleTimeScale or 0
  return true
end
function M.duration(profile)
  local duration=profile.explosionLightEnabled>=0.5 and profile.explosionLightDuration or 0
  if profile.particlesEnabled>=0.5 then
    local motion=profile.emitterTravelDuration*math.max(1,profile.smokeLifetime)/profile.particleTimeScale
    for _,kind in ipairs(kinds) do
      if profile[string.lower(kind)..'Count']>0 then
        local p=particle[kind]
        local lifetime=(p.lifetimeMS+p.lifetimeVarianceMS)*(kind=='Smoke' and profile.smokeLifetime or 1)/profile.particleTimeScale/1000
        duration=math.max(duration,motion+lifetime)
      end
    end
  end
  return duration
end
function M.update(dt)
  if not ready then return end
  if dt<=0 then
    for _,group in ipairs(groups) do
      if group.untilTime>0 then
        for _,kind in ipairs(kinds) do
          for _,slot in ipairs(group[kind]) do
            if slot.stopTime>0 and not slot.paused then
              slot.object:setActive(false)
              slot.paused=true
            end
          end
        end
      end
    end
    return
  end
  clock=clock+dt
  for _,group in ipairs(groups) do
    if group.lightStop>0 then
      if clock>=group.lightStop then
        group.light:setLightEnabled(false)
        group.lightStop=0
      else
        local elapsed=(clock-group.lightStart)/group.lightDuration
        local fadeStart=1-group.lightFade
        if elapsed>fadeStart then
          local level=(1-elapsed)/group.lightFade
          field(group.light,'intensity',group.lightIntensity*level)
        end
      end
    end
    if group.untilTime>0 then
      for _,kind in ipairs(kinds) do
        for _,slot in ipairs(group[kind]) do
          if slot.stopTime>0 then
            if slot.paused then slot.object:setActive(true);slot.paused=false end
            local ending=clock>=slot.stopTime
            local scaledDt=math.min(dt,math.max(0,slot.stopTime-(clock-dt)))*slot.timeScale
            local previous=slot.elapsed/slot.duration
            slot.elapsed=math.min(slot.duration,slot.elapsed+scaledDt)
            local progress=slot.elapsed/slot.duration
            local distance=slot.speed*slot.duration*((progress-previous)*(1+slot.ease*(1-progress-previous)))
            slot.x=slot.x+slot.dx*distance
            slot.y=slot.y+slot.dy*distance
            slot.z=slot.z+slot.dz*distance+slot.riseSpeed*scaledDt/slot.smokeLife
            local h=slot.z
            if slot.ground then
              local surface=terra.getSurfaceHeightBelow(slot.x,slot.y,slot.groundProbeTop)
              if surface and surface>h and surface-h<=0.85 then h=surface end
            end
            slot.object:setPosRot(slot.x,slot.y,h,slot.qx,slot.qy,slot.qz,slot.qw)
            if ending then
              slot.object:setActive(false)
              slot.stopTime=0
            else
              local tier=math.min(SIZE_TIERS,1+math.floor(progress*SIZE_TIERS))
              if tier~=slot.tier then
                local emitter=emitterFor(kind,slot.size,slot.density,slot.outerSize,tier,slot.timeScale,slot.visualScale,slot.smokeLife,slot.forwardBias)
                slot.object:setEmitterDataBlock(emitter)
                slot.emitter=emitter
                slot.tier=tier
              end
            end
          end
        end
      end
      if clock>=group.untilTime then group.untilTime=0 end
    end
  end
end
function M.stop()
  if not ready then return end
  for _,group in ipairs(groups) do
    group.untilTime=0
    group.lightStop=0
    if group.light then group.light:setLightEnabled(false) end
    for _,kind in ipairs(kinds) do
      for _,slot in ipairs(group[kind]) do
        slot.object:setActive(false)
        slot.stopTime=0
      end
    end
  end
end
function M.destroy(nativeTeardown)
  if not ready then return end
  M.stop()
  -- Nodes can reference datablocks created after them, including previous emission tiers.
  for _,group in ipairs(groups) do
    for _,kind in ipairs(kinds) do
      for _,slot in ipairs(group[kind]) do slot.object:delete() end
    end
    if group.light then group.light:delete() end
  end
  if not nativeTeardown then
    for _,emitter in pairs(emitters) do emitter:delete() end
    for _,data in pairs(particles) do data:delete() end
  end
  particleTime.untrack(nodeData)
  if not nativeTeardown then nodeData:delete() end
  nodeData=nil
  groups={}
  particles={}
  emitters={}
  ready=false
  clock=0
end
return M
