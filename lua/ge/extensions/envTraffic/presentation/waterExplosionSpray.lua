-- Finite outward-travelling water splash rings. Reuses rotor-wash's sea_splash2
-- particle appearance and eight size tiers, but owns independent burst nodes.
local M={}
local settings=require('envTraffic/config/waterExplosionSettings')
local particleTime=require('envTraffic/presentation/particleTime')
local MAX_BURSTS=12
local MAX_NODES=24
local TIERS=8
local PREFIX='EnvTrafficWaterExplosionV779'
local baseSizes={0.4,0.7,0.95,1.2}
local particles,emitters,nodes,bursts={},{},{},{}
local ready=false
local nodeData
local clock=0
local pi,sin,cos,min,max=math.pi,math.sin,math.cos,math.min,math.max
local function make(class,name,fields,arrays)
  local obj=assert(createObject(class),'Water explosion '..class..' unavailable')
  obj.canSave=false
  for key,value in pairs(fields) do obj:setField(key,0,tostring(value)) end
  if arrays then
    for key,values in pairs(arrays) do
      for i,value in ipairs(values) do obj:setField(key,i-1,tostring(value)) end
    end
  end
  obj:registerObject(PREFIX..name)
  return obj
end
local function updateAppearance(cfg)
  for tier=1,TIERS do
    local fraction=(tier-1)/(TIERS-1)
    local scale=cfg.particleSize*(cfg.innerParticleSize+(cfg.outerParticleSize-cfg.innerParticleSize)*fraction)
    local p=particles[tier]
    for j=1,#baseSizes do p:setField('sizes',j-1,tostring(baseSizes[j]*scale)) end
    if p.reload then pcall(p.reload,p) end
    local e=emitters[tier]
    e:setField('ejectionVelocity',0,tostring(cfg.particleVelocity))
    e:setField('velocityVariance',0,tostring(cfg.particleVelocity*0.28))
    e:setField('ejectionPeriodMS',0,tostring(max(8,math.floor(125/cfg.particleDensity))))
    if e.reload then pcall(e.reload,e) end
  end
end
local appearance
local function prepare()
  if ready then return end
  nodeData=make('ParticleEmitterNodeData','NodeData',{timeMultiple=1})
  particleTime.track(nodeData)
  for tier=1,TIERS do
    local particleName=PREFIX..'Particle'..tier
    particles[tier]=make('ParticleData','Particle'..tier,{
      textureName='art/shapes/particles/sea_splash2.dds',
      animTexName='art/shapes/particles/sea_splash2.dds',
      dragCoefficient=1.15,gravityCoefficient=0.85,inheritedVelFactor=0.1,
      lifetimeMS=300,lifetimeVarianceMS=100,spinRandomMin=-708,
      spinRandomMax=833,useInvAlpha='1',
    },{colors={'1 1 1 0','1 1 1 0.47','1 1 1 0.30','1 1 1 0'},sizes=baseSizes,times={0,0.3,0.7,1}})
    emitters[tier]=make('ParticleEmitterData','Emitter'..tier,{
      particles=particleName,ejectionPeriodMS=125,periodVarianceMS=18,
      ejectionVelocity=3.8,velocityVariance=1.1,ejectionOffset=0.12,
      thetaMin=0,thetaMax=25,phiVariance=360,blendStyle='NORMAL',
    })
  end
  for slot=1,MAX_BURSTS do
    bursts[slot]={endAt=0}
  end
  ready=true
end
function M.spawn(pos)
  local cfg=settings.get()
  if not cfg.enabled or cfg.emitterCount==0 then return false end
  prepare()
  local slot
  for i=1,MAX_BURSTS do
    if bursts[i].endAt<=clock then slot=i;break end
  end
  if not slot then return false end
  -- Appearance is authored once per settings revision, not on every render tick.
  local signature=table.concat({cfg.particleSize,cfg.innerParticleSize,cfg.outerParticleSize,cfg.particleVelocity,cfg.particleDensity},':')
  if signature~=appearance then updateAppearance(cfg);appearance=signature end
  local ring=nodes[slot]
  if not ring then ring={};nodes[slot]=ring end
  for i=#ring+1,cfg.emitterCount do
    local node=make('ParticleEmitterNode','Node'..slot..'_'..i,{
      dataBlock=PREFIX..'NodeData',emitter=PREFIX..'Emitter1',
      velocity=0,active='0',
    })
    node:setPosRot(0,0,-10000,0,0,0,1)
    node:setActive(false)
    ring[i]={node=node,tier=1,active=false}
  end
  local b=bursts[slot]
  b.x,b.y,b.z=pos.x,pos.y,pos.z
  b.start=clock
  b.travelDuration=cfg.travelDuration
  b.emissionDuration=cfg.emissionDuration
  b.startRadius=cfg.startRadius
  b.endRadius=max(cfg.startRadius,cfg.endRadius)
  b.count=cfg.emitterCount
  b.endAt=clock+cfg.emissionDuration
  b.phase=math.random()*2*pi
  for _,item in ipairs(ring) do
    item.node:setActive(false)
    item.active=false
    item.tier=1
  end
  return true
end
function M.update(dt)
  if not ready then return end
  if dt<=0 then
    for slot=1,MAX_BURSTS do
      for _,item in ipairs(nodes[slot] or {}) do
        if item.active then item.node:setActive(false);item.active=false end
      end
    end
    return
  end
  clock=clock+dt
  for slot=1,MAX_BURSTS do
    local b=bursts[slot]
    if b.start and b.endAt>clock then
      local travel=min(1,(clock-b.start)/b.travelDuration)
      local radius=b.startRadius+(b.endRadius-b.startRadius)*travel
      local tier=min(TIERS,1+math.floor(travel*(TIERS-1)))
      for i=1,b.count do
        local item=nodes[slot][i]
        local angle=b.phase+(i-1)*2*pi/b.count
        if item.tier~=tier then
          item.node:setEmitterDataBlock(emitters[tier])
          item.tier=tier
        end
        item.node:setPosRot(b.x+cos(angle)*radius,b.y+sin(angle)*radius,b.z+0.055,0,0,0,1)
        if not item.active then item.node:setActive(true);item.active=true end
      end
    elseif b.start then
      for i=1,b.count do
        local item=nodes[slot][i]
        if item.active then item.node:setActive(false);item.active=false end
      end
      b.start=nil
    end
  end
end
function M.clear()
  if not ready then return end
  for slot=1,MAX_BURSTS do
    for _,item in ipairs(nodes[slot] or {}) do
      item.node:setActive(false)
      item.active=false
    end
    bursts[slot].start=nil
    bursts[slot].endAt=0
  end
end
function M.destroy(nativeTeardown)
  if not ready then return end
  M.clear()
  for slot=1,MAX_BURSTS do
    for _,item in ipairs(nodes[slot] or {}) do item.node:delete() end
    nodes[slot]=nil
    bursts[slot]=nil
  end
  for i=1,TIERS do
    if not nativeTeardown then emitters[i]:delete();particles[i]:delete() end
    emitters[i]=nil;particles[i]=nil
  end
  particleTime.untrack(nodeData)
  if not nativeTeardown then nodeData:delete() end
  nodeData=nil
  ready=false
  appearance=nil
  clock=0
end
return M
