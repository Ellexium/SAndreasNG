local M={}
local particleTime=require('envTraffic/presentation/particleTime')
local CAPACITY=40
local prefix='EnvTrafficMissileTrailV763'
local definitions={}
local slots={}
local prepared=false
local nodeData
local function make(kind,name,fields,arrays)
  local obj=assert(createObject(kind),'Missile trail '..kind..' unavailable')
  obj.canSave=false
  for key,value in pairs(fields) do obj:setField(key,0,tostring(value)) end
  if arrays then
    for key,values in pairs(arrays) do
      for i,value in ipairs(values) do obj:setField(key,i-1,tostring(value)) end
    end
  end
  obj:registerObject(prefix..name)
  definitions[#definitions+1]=obj
  return obj
end
function M.prepare()
  if prepared then return end
  make('ParticleData','SmokeParticle',{
    textureName='art/shapes/particles/smoke',animTexName='art/shapes/particles/smoke',
    dragCoefficient=.8,gravityCoefficient=-.12,windCoefficient=.18,inheritedVelFactor=0,
    lifetimeMS=1300,lifetimeVarianceMS=260,spinRandomMin=-90,spinRandomMax=90,useInvAlpha='1',
  },{colors={'0.19 0.18 0.16 0.03','0.26 0.25 0.24 0.55','0.30 0.30 0.30 0.32','0.40 0.40 0.40 0'},
    sizes={.12,.3,.55,.85},times={0,.18,.64,1}})
  make('ParticleData','FlameParticle',{
    textureName='art/shapes/particles/smoke',animTexName='art/shapes/particles/smoke',
    dragCoefficient=.5,gravityCoefficient=-.03,windCoefficient=0,inheritedVelFactor=0,
    lifetimeMS=185,lifetimeVarianceMS=50,spinRandomMin=-70,spinRandomMax=70,useInvAlpha='1',
  },{colors={'1 .90 .35 .85','1 .48 .05 .95','1 .16 .01 .45','0.3 .03 0 0'},
    sizes={.12,.23,.18,0},times={0,.25,.7,1}})
  make('ParticleEmitterData','SmokeEmitter',{
    particles=prefix..'SmokeParticle',ejectionPeriodMS=19,periodVarianceMS=4,
    ejectionVelocity=.25,velocityVariance=.25,thetaMin=0,thetaMax=180,phiVariance=360,
    ejectionOffset=0,blendStyle='NORMAL',
  })
  make('ParticleEmitterData','FlameEmitter',{
    particles=prefix..'FlameParticle',ejectionPeriodMS=11,periodVarianceMS=2,
    ejectionVelocity=.35,velocityVariance=.2,thetaMin=0,thetaMax=180,phiVariance=360,
    ejectionOffset=0,blendStyle='ADDITIVE',
  })
  nodeData=make('ParticleEmitterNodeData','NodeData',{timeMultiple=1})
  particleTime.track(nodeData)
  prepared=true
end
local function makeSlot(i)
  local slot={busy=false}
  for _,kind in ipairs({'Smoke','Flame'}) do
    local node=make('ParticleEmitterNode',kind..'Node'..i,{
      dataBlock=prefix..'NodeData',emitter=prefix..kind..'Emitter',velocity=0,active='0',
    })
    node:setPosRot(0,0,-10000,0,0,0,1)
    node:setActive(false)
    slot[kind]=node
  end
  slots[i]=slot
  return slot
end
function M.setPaused(paused)
  for _,slot in ipairs(slots) do
    if slot.busy and slot.paused~=paused then
      slot.Smoke:setActive(not paused)
      slot.Flame:setActive(not paused)
      slot.paused=paused
    end
  end
end
function M.acquire()
  M.prepare()
  for i=1,#slots do
    local slot=slots[i]
    if not slot.busy then
      slot.busy=true
      slot.paused=not particleTime.running()
      slot.Smoke:setActive(not slot.paused)
      slot.Flame:setActive(not slot.paused)
      return slot
    end
  end
  if #slots>=CAPACITY then return nil end
  local slot=makeSlot(#slots+1)
  slot.busy=true
  slot.paused=not particleTime.running()
  slot.Smoke:setActive(not slot.paused)
  slot.Flame:setActive(not slot.paused)
  return slot
end
function M.place(slot,state,length)
  if not slot then return end
  local p,f=state.pos,state.forward
  local rear=length*.5
  local x,y,z=p.x-f.x*rear,p.y-f.y*rear,p.z-f.z*rear
  slot.Smoke:setPosRot(x,y,z,0,0,0,1)
  slot.Flame:setPosRot(x,y,z,0,0,0,1)
end
function M.release(slot)
  if not slot or not slot.busy then return end
  slot.Smoke:setActive(false)
  slot.Flame:setActive(false)
  slot.busy=false
  slot.paused=false
end
function M.clear()
  for _,slot in ipairs(slots) do
    M.release(slot)
  end
  if nodeData then particleTime.untrack(nodeData);nodeData=nil end
  for i=#definitions,1,-1 do definitions[i]:delete();definitions[i]=nil end
  slots={}
  prepared=false
end
return M
