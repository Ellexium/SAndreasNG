local M={}
local particleTime=require('envTraffic/presentation/particleTime')
local config=require('envTraffic/config/tireSmokeSettings')
local wheelSlip=require('envTraffic/presentation/skidmarks')
local terra=require('envTraffic/bridge/terraEnvironment')
local max,min=math.max,math.min
local particleName='EnvTrafficTireSmokeParticleV406'
local emitterPrefix='EnvTrafficTireSmokeRateV406_'
local scrapeParticleName='EnvTrafficScrapeSmokeParticleV1075'
local scrapeEmitterPrefix='EnvTrafficScrapeSmokeRateV1075_'
local texture='art/shapes/particles/smoke'
local periods={200,150,110,85,65,52,44,37,30,26}
local baseSizes={0.17,0.36,0.60,0.92}
local baseColors={{0.64,0.64,0.64,0.36},{0.66,0.66,0.66,0.42},{0.59,0.59,0.59,0.20},{0.55,0.55,0.55,0}}
local sizeApplied,sizeError,tintApplied,tintError
local nodes,rates,particle,nodeData={}, {},nil,nil
local scrapeRates,scrapeParticle={},nil
local function colorKeys(r,g,b)
  local colors={}
  for i,c in ipairs(baseColors) do
    colors[i]=string.format('%.4f %.4f %.4f %.4f',c[1]*r,c[2]*g,c[3]*b,c[4])
  end
  return colors
end
local wheels={}
local initialized,failed=false,nil
local prepareRetryAt,prepareAttemptCount,prepareStage=0,0,'not_attempted'
local clock,previewUntil=0,0
local lastContact,previewError
local telemetry={active=0,created=0,updates=0,peak=0}
local groups={[0]={nodes=nodes,wheels=wheels,lastContact=nil,contactScratch={x=0,y=0,z=0}}}
for i=1,6 do wheels[i]={x=0,y=0,z=0,intensity=0,valid=false,level=0} end
local function groupFor(owner)
  local id=tonumber(owner) or 0
  if id<0 or id~=math.floor(id) then error('invalid GELua smoke owner '..tostring(owner)) end
  if not groups[id] then
    local group={nodes={},wheels={},lastContact=nil,contactScratch={x=0,y=0,z=0}}
    for i=1,6 do group.wheels[i]={x=0,y=0,z=0,intensity=0,valid=false,level=0} end
    groups[id]=group
  end
  return id,groups[id]
end

local function field(object,name,value,index)
  object:setField(name,index or 0,tostring(value))
end
local function stopGroup(group)
  for _,node in ipairs(group.nodes) do
    if node.active then node.object:setActive(false);node.active=false end
  end
end
local function stop()
  for _,group in pairs(groups) do stopGroup(group) end
  telemetry.active=0
end
local function destroyObject(object)
  if object then pcall(function() object:delete() end) end
end
function M.reset(owner,preserveNodes)
  if owner==nil then
    stop()
    for id,group in pairs(groups) do
      for _,w in ipairs(group.wheels) do w.valid=false;w.intensity=0;w.level=0 end
      group.lastContact=nil
      if id~=0 then
        for _,node in ipairs(group.nodes) do destroyObject(node.object) end
        groups[id]=nil
      end
    end
    wheels=groups[0].wheels
    nodes=groups[0].nodes
    lastContact=nil
    previewUntil=0
    previewError=nil
    return
  end
  local id=tonumber(owner) or 0
  local group=groups[id]
  if not group then return end
  stopGroup(group)
  for _,w in ipairs(group.wheels) do w.valid=false;w.intensity=0;w.level=0 end
  group.lastContact=nil
  if id~=0 and not preserveNodes then
    for _,node in ipairs(group.nodes) do destroyObject(node.object) end
    groups[id]=nil
  end
  if id==0 then lastContact=nil end
end
function M.destroy(nativeTeardown)
  M.reset()
  for i=1,#groups[0].nodes do destroyObject(groups[0].nodes[i].object) end
  if nodeData then particleTime.untrack(nodeData) end
  if not nativeTeardown then
    for i=1,#rates do destroyObject(rates[i]) end
    for i=1,#scrapeRates do destroyObject(scrapeRates[i]) end
    destroyObject(scrapeParticle)
    destroyObject(particle)
    destroyObject(nodeData)
  end
  nodes,rates,particle,nodeData={}, {},nil,nil
  scrapeRates,scrapeParticle={},nil
  wheels={}
  for i=1,6 do wheels[i]={x=0,y=0,z=0,intensity=0,valid=false,level=0} end
  groups={[0]={nodes=nodes,wheels=wheels,lastContact=nil,contactScratch={x=0,y=0,z=0}}}
  initialized,failed=false,nil
  prepareRetryAt,prepareAttemptCount,prepareStage=0,0,'not_attempted'
  sizeApplied,sizeError,tintApplied,tintError=nil,nil,nil,nil
  telemetry.created,telemetry.updates,telemetry.peak=0,0,0
end
local function createData(kind,name,fields,arrays)
  local o=assert(createObject(kind),'Cannot construct '..kind)
  o.canSave=false
  for k,v in pairs(fields) do field(o,k,v) end
  if arrays then
    for k,values in pairs(arrays) do
      for i,v in ipairs(values) do field(o,k,v,i-1) end
    end
  end
  o:registerObject(name)
  return o
end
local function createSmokeParticle(name,scale,r,g,b)
  return createData('ParticleData',name,{
    textureName=texture,animTexName=texture,dragCoefficient=1.15,gravityCoefficient=-0.22,
    windCoefficient=0.45,inheritedVelFactor=0.12,
    lifetimeMS=1750,lifetimeVarianceMS=400,
    spinRandomMin=-90,spinRandomMax=90,useInvAlpha='1',
  },{
    colors=colorKeys(r,g,b),
    sizes={baseSizes[1]*scale,baseSizes[2]*scale,baseSizes[3]*scale,baseSizes[4]*scale},
    times={0,0.24,0.62,1},
  })
end
local function updateTint(cfg)
  if not initialized then return end
  local r,g,b=cfg.tintR,cfg.tintG,cfg.tintB
  if tintApplied and tintApplied[1]==r and tintApplied[2]==g and tintApplied[3]==b then return end
  local keys=colorKeys(r,g,b)
  for i,v in ipairs(keys) do field(particle,'colors',v,i-1) end
  local ok,result=pcall(particle.reload,particle)
  if ok and result~=false then
    tintApplied={r,g,b};tintError=nil
  else
    tintError='Tire smoke color reload failed: '..tostring(result)
  end
end
local function updateSize(scale)
  if not initialized or sizeApplied==scale then return end
  sizeApplied=scale
  for i,size in ipairs(baseSizes) do
    field(particle,'sizes',size*scale,i-1)
    field(scrapeParticle,'sizes',size*scale,i-1)
  end
  if type(particle.reload)~='function' then
    sizeError='ParticleData.reload is unavailable; saved size will apply next time the effect is initialized.'
    return
  end
  local ok,result=pcall(particle.reload,particle)
  local scrapeOk,scrapeResult=pcall(scrapeParticle.reload,scrapeParticle)
  if ok and result~=false and scrapeOk and scrapeResult~=false then
    sizeError=nil
  else
    sizeError='ParticleData.reload failed: '..tostring(ok and result or result)..' / scrape '..tostring(scrapeResult)
  end
end
local function createEmitterNodes(owner,group)
    for i=1,6 do
      prepareStage='node_'..i
      local obj=assert(createObject('ParticleEmitterNode'),'Cannot construct ParticleEmitterNode')
      obj.canSave=false
      field(obj,'dataBlock','EnvTrafficTireSmokeNodeDataV406')
      field(obj,'emitter',emitterPrefix..1)
      field(obj,'velocity',0.4)
      field(obj,'active','0')
      obj:registerObject('EnvTrafficTireSmokeWheel_'..(owner==0 and '' or tostring(owner)..'_')..i)
      -- Ownership begins at registration, even if a subsequent engine call fails.
      group.nodes[i]={object=obj,active=false,rate=1,x=nil,y=nil,z=nil}
      assert(type(obj.setActive)=='function' and type(obj.setEmitterDataBlock)=='function',
        'ParticleEmitterNode runtime controls unavailable')
      obj:setPosRot(0,0,-10000,0,0,0,1)
      obj:setEmitterDataBlock(rates[#periods])
      obj:setEmitterDataBlock(rates[1])
      obj:setActive(false)
    end
  telemetry.created=telemetry.created+6
end
function M.prepare(force)
  if initialized then return true end
  if not force and clock<prepareRetryAt then return false,failed or 'Particle preparation retry pending' end
  prepareAttemptCount=prepareAttemptCount+1
  prepareRetryAt=clock+2
  if type(createObject)~='function' then
    failed='BeamNG scene object API unavailable'
    prepareStage='createObject_unavailable'
    return false,failed
  end
  -- Drop partial objects before retrying after an interrupted initialization.
  for _,node in ipairs(nodes) do destroyObject(node.object) end
  for _,rate in ipairs(rates) do destroyObject(rate) end
  for _,rate in ipairs(scrapeRates) do destroyObject(rate) end
  if nodeData then particleTime.untrack(nodeData) end
  destroyObject(particle);destroyObject(scrapeParticle);destroyObject(nodeData)
  nodes,rates,particle,nodeData={}, {},nil,nil
  scrapeRates,scrapeParticle={},nil
  groups[0].nodes=nodes
  prepareStage='particle_data'
  local ok,err=pcall(function()
    local cfg=config.get()
    local size=cfg.puffSizeScale
    particle=createSmokeParticle(particleName,size,cfg.tintR,cfg.tintG,cfg.tintB)
    -- Scrape smoke keeps the original grey color and reuses the same size setting.
    scrapeParticle=createSmokeParticle(scrapeParticleName,size,1,1,1)
    for i,period in ipairs(periods) do
      prepareStage='rate_'..i
      local fields={
        particles=particleName,ejectionPeriodMS=period,periodVarianceMS=math.floor(period*0.12),
        ejectionVelocity=0.38,velocityVariance=0.24,ejectionOffset=0,
        thetaMin=0,thetaMax=58,phiVariance=180,blendStyle='NORMAL',
      }
      rates[i]=createData('ParticleEmitterData',emitterPrefix..i,fields)
      fields.particles=scrapeParticleName
      scrapeRates[i]=createData('ParticleEmitterData',scrapeEmitterPrefix..i,fields)
    end
    prepareStage='node_datablock'
    nodeData=createData('ParticleEmitterNodeData','EnvTrafficTireSmokeNodeDataV406', {timeMultiple=1})
    particleTime.track(nodeData)
    prepareStage='create_nodes'
    createEmitterNodes(0,groups[0])
  end)
  if not ok then
    failed='['..prepareStage..'] '..tostring(err)
    for i=1,#nodes do destroyObject(nodes[i].object) end
    for i=1,#rates do destroyObject(rates[i]) end
    for i=1,#scrapeRates do destroyObject(scrapeRates[i]) end
    destroyObject(scrapeParticle)
    destroyObject(particle)
    if nodeData then particleTime.untrack(nodeData) end
    destroyObject(nodeData)
    nodes,rates,particle,nodeData={}, {},nil,nil
    scrapeRates,scrapeParticle={},nil
    groups[0].nodes=nodes
    return false,failed
  end
  initialized=true
  failed=nil
  prepareStage='ready'
  local cfg=config.get()
  sizeApplied=cfg.puffSizeScale
  tintApplied={cfg.tintR,cfg.tintG,cfg.tintB}
  sizeError,tintError=nil,nil
  telemetry.created=#groups[0].nodes
  return true
end
function M.prepareOwner(owner)
  local ok,err=M.prepare()
  if not ok then return false,err end
  local id,group=groupFor(owner)
  if #group.nodes==0 then
    -- The scene-object boundary can fail in a partially initialized map.
    -- Report the exact error and dispose of every registered partial node.
    local created,reason=pcall(createEmitterNodes,id,group)
    if not created then
      for i=1,#group.nodes do destroyObject(group.nodes[i].object) end
      groups[id]=nil
      return false,'vehicle '..id..': '..tostring(reason)
    end
  end
  return true
end
local function place(group,i,p,offsetX,offsetY,offsetZ,intensity)
  local w=group.wheels[i]
  w.x=p.x+(offsetX or 0)
  w.y=p.y+(offsetY or 0)
  w.z=p.z+(offsetZ or 0)+0.07
  w.intensity=intensity
  w.valid=true
end
function M.observe(state,contacts,dualRearOffsets,owner)
  local _,group=groupFor(owner)
  local wheels=group.wheels
  local lastContact=group.lastContact
  local cfg=config.get()
  for i=1,4 do
    local c=contacts and contacts[i]
    if c and c.hit and c.point and c.normal and c.normal.z>0.45 then
      if not lastContact then lastContact=group.contactScratch end
      lastContact.x,lastContact.y,lastContact.z=c.point.x,c.point.y,c.point.z
    end
  end
  if not cfg.enabled or not (cfg.lockup or cfg.lateral or cfg.wheelspin) or not state then
    for _,w in ipairs(wheels) do w.valid=false;w.intensity=0;w.level=0 end
    group.lastContact=lastContact
    return
  end
  local delta=max(0.01,cfg.fullSlipMps-cfg.minSlipMps)
  for i=1,4 do
    local c=contacts and contacts[i]
    local slip=wheelSlip.selectSlip(state,c,i,cfg)
    local w=wheels[i]
    if slip>cfg.minSlipMps then
      local strength=min(1,max(0,(slip-cfg.minSlipMps)/delta))
      place(group,i,c.point,nil,nil,nil,strength)
    else
      w.valid=false;w.intensity=0
    end
    if i==2 or i==4 then
      local innerId=i==2 and 5 or 6
      local inward=dualRearOffsets and dualRearOffsets[i]
      local inner=wheels[innerId]
      if w.valid and inward and c.normal.z>0.45 then
        local dx,dy=state.right.x*inward,state.right.y*inward
        local dz=-(c.normal.x*dx+c.normal.y*dy)/c.normal.z
        place(group,innerId,c.point,dx,dy,dz,w.intensity)
      else
        inner.valid=false;inner.intensity=0
      end
    end
  end
  group.lastContact=lastContact
  -- Preview takes its reference from the latest observed grounded wheel.
  if lastContact then groups[0].lastContact=lastContact end
end
local function change(node,level)
  if node.rate~=level then
    node.object:setEmitterDataBlock(rates[level])
    node.rate=level
  end
  if not node.active then
    node.object:setActive(true)
    node.active=true
  end
end
local function tickGroup(owner,group,cfg,camera,preview,maxDistSq)
  local wheels=group.wheels
  local nodes=group.nodes
  local lastContact=group.lastContact
  local hasSlip=false
  for i=1,6 do
    local w=wheels[i]
    if (w.valid and w.intensity>0) or (preview and owner==0 and i==1 and lastContact) then
      hasSlip=true
      break
    end
  end
  if not hasSlip then stopGroup(group);return 0 end
  assert(#nodes==6,'GELua tire smoke emitter pool was not prepared for owner '..owner)
  local active=0
  for i=1,6 do
    local w=wheels[i]
    local level=0
    local px,py,pz=w.x,w.y,w.z
    local intensity=w.valid and w.intensity or 0
    if preview and owner==0 and i==1 and lastContact then
      intensity=0.85
      px,py,pz=lastContact.x,lastContact.y,lastContact.z+0.07
    end
    local distanceOk=true
    if camera then
      local dx,dy,dz=px-camera.x,py-camera.y,pz-camera.z
      distanceOk=dx*dx+dy*dy+dz*dz<=maxDistSq
    end
    local strength=intensity*(preview and max(1,cfg.density) or cfg.density)
    if distanceOk and strength>0.01 then
      level=min(#periods,max(1,math.ceil(strength*5)))
      local cache=w.waterCache
      if not cache then cache={};w.waterCache=cache end
      local dx,dy=px-(cache.x or px),py-(cache.y or py)
      if clock>=(cache.next or 0) or dx*dx+dy*dy>.25 then
        cache.next=clock+.16;cache.x,cache.y=px,py
        local surface=terra.waterSurfaceAt(px,py,pz-.35)
        cache.wet=surface~=nil and pz<=surface+.12
      end
      if cache.wet then level=0 end
    end
    local node=nodes[i]
    if level==0 then
      if node.active then node.object:setActive(false);node.active=false end
    else
      if not node.x or (px-node.x)^2+(py-node.y)^2+(pz-node.z)^2>0.0004 then
        node.object:setPosRot(px,py,pz,0,0,0,1)
        node.x,node.y,node.z=px,py,pz
        telemetry.updates=telemetry.updates+1
      end
      change(node,level)
      active=active+1
    end
    w.level=level
  end
  return active
end
function M.tick(dt)
  local cfg=config.get()
  local t=tonumber(dt) or 0
  config.tick(t)
  if initialized then
    updateSize(cfg.puffSizeScale)
    updateTint(cfg)
  end
  clock=clock+max(0,min(t,0.2))
  local preview=previewUntil>clock
  if not initialized then M.prepare() end
  if t<=0 or (not cfg.enabled and not preview) or (cfg.density<=0 and not preview) then
    stop();return
  end
  local camera
  if type(getCameraPosition)=='function' then
    local ok,pos=pcall(getCameraPosition)
    if ok then camera=pos end
  end
  local maxDistSq=cfg.drawDistanceM*cfg.drawDistanceM
  if not initialized then
    -- onClientPostStartMission is not guaranteed when the extension is loaded
    -- into an already-running map. Prepare on demand, retaining actual errors.
    local ok=M.prepare()
    if not ok then stop();return end
  end
  local total=0
  for id,group in pairs(groups) do
    total=total+tickGroup(id,group,cfg,camera,preview,maxDistSq)
  end
  telemetry.active=total
  telemetry.peak=max(telemetry.peak,total)
end
function M.preview()
  local ok,err=M.prepare(true)
  if not ok then previewError=err;return false,err end
  local lastContact=groups[0].lastContact
  if not lastContact then
    previewError='No grounded manual wheel contact yet'
    return false,previewError
  end
  previewError=nil
  previewUntil=clock+1.3
  return initialized,initialized and nil or 'Tire smoke was not prewarmed'
end
-- Scrape smoke has its own grey ParticleData and rates; tire tint cannot recolor it.
-- Nodes remain owned by scrapeSfx; tireSmoke owns both sets of datablocks.
function M.scrapeResources()
  local ok,err=M.prepare()
  if not ok then return nil,nil,err end
  return scrapeRates,nodeData,nil
end
function M.snapshot()
  return {active=telemetry.active,created=telemetry.created,peak=telemetry.peak,
    moves=telemetry.updates,ready=initialized,lastError=failed,previewError=previewError,
    prepareAttempts=prepareAttemptCount,prepareStage=prepareStage,retryInS=max(0,prepareRetryAt-clock),
    texture=texture,puffSizeScale=config.get().puffSizeScale or 1,sizeError=sizeError,
    tintR=config.get().tintR,tintG=config.get().tintG,tintB=config.get().tintB,tintError=tintError}
end
return M
