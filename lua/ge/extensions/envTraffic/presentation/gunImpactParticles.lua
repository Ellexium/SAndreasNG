local M={}
local config=require('envTraffic/config/aircraftGunImpactEffects')
local particleTime=require('envTraffic/presentation/particleTime')
local CAPACITY=32
local SIZE_LEVELS=24
local prefix='EnvTrafficGunImpactV768'
local nodeData
local particles={}
local nodes={}
local active={}
local ready=false
local time=0
local kinds={
  Spark={min=.02,max=3,period=.012,life=.48,variance=.13,velocity=8,drag=.12,gravity=1,
    sizes={.22,.66,.4,0},colors={'1 .95 .48 0','1 .75 .17 1','1 .35 .04 .7','.5 .1 0 0'},blend='ADDITIVE'},
  Smoke={min=.02,max=4,period=.018,life=1.4,variance=.25,velocity=1.15,drag=.7,gravity=-.15,
    sizes={.35,.8,1.5,2.2},colors={'.2 .2 .2 0','.25 .25 .25 .5','.32 .32 .32 .28','.4 .4 .4 0'},blend='NORMAL'},
  Water={min=.02,max=4,period=.012,life=.65,variance=.12,velocity=3.8,drag=.3,gravity=1.25,thetaMax=38,
    sizes={.25,.7,.95,0},colors={'.7 .86 .94 0','.85 .94 1 .9','.92 .97 1 .52','1 1 1 0'},blend='NORMAL'},
}
local function make(kind,name,fields,arrays)
  local object=assert(createObject(kind),'Gun impact '..kind..' unavailable')
  object.canSave=false
  for key,value in pairs(fields) do object:setField(key,0,tostring(value)) end
  if arrays then
    for key,values in pairs(arrays) do
      for i,value in ipairs(values) do object:setField(key,i-1,tostring(value)) end
    end
  end
  object:registerObject(prefix..name)
  return object
end
local emitters={}
local function prepare()
  if ready then return end
  nodeData=make('ParticleEmitterNodeData','NodeData',{timeMultiple=1})
  particleTime.track(nodeData)
  ready=true
end
M.prepare=prepare
local function emitterFor(kind,level)
  local row=emitters[kind]
  if not row then row={};emitters[kind]=row end
  if row[level] then return row[level] end
  local settings=kinds[kind]
  local size=settings.min+(settings.max-settings.min)*(level-1)/(SIZE_LEVELS-1)
  local sizes={}
  for i,value in ipairs(settings.sizes) do sizes[i]=value*size end
  particles[#particles+1]=make('ParticleData',kind..'Particle'..level,{
    textureName='art/shapes/particles/smoke',animTexName='art/shapes/particles/smoke',
    dragCoefficient=settings.drag,gravityCoefficient=settings.gravity,windCoefficient=.18,
    inheritedVelFactor=0,lifetimeMS=math.floor(settings.life*1000),
    lifetimeVarianceMS=math.floor(settings.variance*1000),spinRandomMin=-90,spinRandomMax=90,
    useInvAlpha='1',
  },{colors=settings.colors,sizes=sizes,times={0,.2,.65,1}})
  local emitter=make('ParticleEmitterData',kind..'Emitter'..level,{
    particles=prefix..kind..'Particle'..level,ejectionPeriodMS=math.floor(settings.period*1000),
    periodVarianceMS=0,ejectionVelocity=settings.velocity,
    velocityVariance=settings.velocity*.35,thetaMin=0,thetaMax=settings.thetaMax or 180,
    phiVariance=360,ejectionOffset=0,blendStyle=settings.blend,
  })
  row[level]=emitter
  return emitter
end
local function emit(kind,pos,count,size)
  if count<=0 then return end
  local settings=kinds[kind]
  local level=math.floor((size-settings.min)/(settings.max-settings.min)*(SIZE_LEVELS-1)+.5)+1
  level=math.max(1,math.min(SIZE_LEVELS,level))
  local pool=nodes[kind]
  if not pool then pool={};nodes[kind]=pool end
  local chosen
  for _,slot in ipairs(pool) do
    if slot.stop<=time then chosen=slot;break end
  end
  if not chosen then
    if #pool>=CAPACITY then return end
    local emitter=emitterFor(kind,level)
    local node=make('ParticleEmitterNode',kind..'Node'..(#pool+1),{
      dataBlock=prefix..'NodeData',emitter=prefix..kind..'Emitter'..level,velocity=0,active='0',
    })
    node:setPosRot(0,0,-10000,0,0,0,1)
    node:setActive(false)
    chosen={node=node,stop=0,emitter=emitter}
    pool[#pool+1]=chosen
  end
  local emitter=emitterFor(kind,level)
  chosen.node:setActive(false)
  if chosen.emitter~=emitter then
    chosen.node:setEmitterDataBlock(emitter)
    chosen.emitter=emitter
  end
  chosen.node:setPosRot(pos.x,pos.y,pos.z,0,0,0,1)
  chosen.node:setActive(particleTime.running())
  chosen.paused=not particleTime.running()
  chosen.stop=time+count*settings.period
  active[#active+1]=chosen
end
function M.impact(pos,model)
  local settings=config.getLive(model)
  if settings.sparkCount==0 and settings.smokeCount==0 then return end
  prepare()
  emit('Spark',pos,settings.sparkCount,settings.sparkSize)
  emit('Smoke',pos,settings.smokeCount,settings.smokeSize)
end
function M.sparks(pos,count,size)
  prepare()
  emit('Spark',pos,count,size)
end
function M.waterSplash(pos)
  prepare()
  emit('Water',pos,16,.55)
end
function M.update(dt)
  if dt<=0 then
    for _,slot in ipairs(active) do
      if not slot.paused then slot.node:setActive(false);slot.paused=true end
    end
    return
  end
  time=time+dt
  for i=#active,1,-1 do
    local slot=active[i]
    if time>=slot.stop then
      slot.node:setActive(false)
      table.remove(active,i)
    elseif slot.paused then
      slot.node:setActive(true)
      slot.paused=false
    end
  end
end
function M.clear()
  for _,slot in ipairs(active) do slot.node:setActive(false) end
  for _,pool in pairs(nodes) do
    for _,slot in ipairs(pool) do slot.node:delete() end
  end
  for _,row in pairs(emitters) do
    for _,emitter in pairs(row) do emitter:delete() end
  end
  for _,data in ipairs(particles) do data:delete() end
  if nodeData then
    particleTime.untrack(nodeData)
    nodeData:delete();nodeData=nil
  end
  nodes={};emitters={};particles={};active={};ready=false;time=0
end
return M
