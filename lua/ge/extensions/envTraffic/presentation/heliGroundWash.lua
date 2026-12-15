-- Rotor ground dust using verified Terra + TerrainBlock material at each node.
-- Owns independent mod particle resources, never mutates the water spray ring.
local M={}
local settings=require('envTraffic/config/heliGroundWashSettings')
local terra=require('envTraffic/bridge/terraEnvironment')
local wheelMaterial=require('envTraffic/physics/wheelMaterial')
local particleTime=require('envTraffic/presentation/particleTime')
local scene=require('envTraffic/presentation/sceneFolders')
local lod=require('envTraffic/presentation/lod')
local sin,cos,pi,max,min,sqrt,floor=math.sin,math.cos,math.pi,math.max,math.min,math.sqrt,math.floor
local owners={}
local views={}
function M.beginFrame() views.count=nil end
local resources,nodeData={},nil
local generation,serial,revision=0,0,-1
local failedRevision=-1
local lastError
local kinds={'dirt','dust','sand'}
local prefix='EnvTrafficHeliGroundWashV1081_'
local alpha={.08,.29,.21,0}
local sizes={.2,.55,.85,1.16}
local function field(o,k,v,i) o:setField(k,i or 0,tostring(v)) end
local function delete(o)
  if o then pcall(function() o:delete() end) end
end
local function makeData(class,name,properties,arrays)
  local o=assert(createObject(class),class..' unavailable')
  o.canSave=false
  for k,v in pairs(properties) do field(o,k,v) end
  if arrays then
    for k,items in pairs(arrays) do
      for i,v in ipairs(items) do field(o,k,v,i-1) end
    end
  end
  o:registerObject(name)
  local registered=scenetree.findObject(name)
  if not registered then error('Particle registration failed: '..name) end
  return registered
end
local function appearance(row,p)
  local old=row.applied
  if old and old.r==p.r and old.g==p.g and old.b==p.b and old.size==p.size
      and old.density==p.density and old.lifetimeS==p.lifetimeS
      and old.launchSpeed==p.launchSpeed and old.gravity==p.gravity
      and old.drag==p.drag then return true end
  local ok,err=pcall(function()
    if not old or old.r~=p.r or old.g~=p.g or old.b~=p.b or old.size~=p.size
        or old.lifetimeS~=p.lifetimeS or old.gravity~=p.gravity or old.drag~=p.drag then
      for i,a in ipairs(alpha) do
        field(row.particle,'colors',string.format('%.4f %.4f %.4f %.4f',p.r,p.g,p.b,a),i-1)
        field(row.particle,'sizes',sizes[i]*p.size,i-1)
      end
      field(row.particle,'lifetimeMS',floor(p.lifetimeS*1000+.5))
      field(row.particle,'lifetimeVarianceMS',floor(p.lifetimeS*200+.5))
      field(row.particle,'gravityCoefficient',p.gravity)
      field(row.particle,'dragCoefficient',p.drag)
      assert(row.particle:reload()~=false,'ground particle reload returned false')
      assert(scenetree.findObject(row.name),'ground particle invalidated during reload')
    end
    if not old or old.density~=p.density or old.launchSpeed~=p.launchSpeed then
      field(row.emitter,'ejectionPeriodMS',max(10,floor(90/max(.1,p.density)+.5)))
      field(row.emitter,'ejectionVelocity',p.launchSpeed)
      assert(row.emitter:reload()~=false,'ground emitter reload returned false')
    end
  end)
  if not ok then lastError=tostring(err);return false end
  row.applied={r=p.r,g=p.g,b=p.b,size=p.size,density=p.density,
    lifetimeS=p.lifetimeS,launchSpeed=p.launchSpeed,gravity=p.gravity,drag=p.drag}
  return true
end
local function destroyResources()
  if nodeData then particleTime.untrack(nodeData);delete(nodeData);nodeData=nil end
  for _,kind in ipairs(kinds) do
    local row=resources[kind]
    if row then delete(row.emitter);delete(row.particle);resources[kind]=nil end
  end
  revision=-1
end
local function ensureResources()
  if nodeData then return true end
  if failedRevision==settings.revision() then return false end
  generation=generation+1
  local ok,err=pcall(function()
    for _,kind in ipairs(kinds) do
      local name=prefix..kind..'_'..generation
      local p=settings.get().profiles[kind]
      local colors,sz={},{ }
      for i,a in ipairs(alpha) do
        colors[i]=string.format('%.4f %.4f %.4f %.4f',p.r,p.g,p.b,a)
        sz[i]=sizes[i]*p.size
      end
      local row={name=name..'Particle'}
      resources[kind]=row
      row.particle=makeData('ParticleData',row.name,{
        textureName='art/shapes/particles/smoke',animTexName='art/shapes/particles/smoke',
        dragCoefficient=p.drag,gravityCoefficient=p.gravity,windCoefficient=.7,
        inheritedVelFactor=.15,lifetimeMS=floor(p.lifetimeS*1000+.5),
        lifetimeVarianceMS=floor(p.lifetimeS*200+.5),spinRandomMin=-90,
        spinRandomMax=90,useInvAlpha='1',
      },{colors=colors,sizes=sz,times={0,.22,.72,1}})
      row.emitter=makeData('ParticleEmitterData',name..'Emitter',{
        particles=row.name,ejectionPeriodMS=max(10,floor(90/max(.1,p.density)+.5)),
        periodVarianceMS=8,ejectionVelocity=p.launchSpeed,velocityVariance=1.0,
        ejectionOffset=0,thetaMin=10,thetaMax=66,phiVariance=360,blendStyle='NORMAL',
      })
      row.applied={r=p.r,g=p.g,b=p.b,size=p.size,density=p.density,
        lifetimeS=p.lifetimeS,launchSpeed=p.launchSpeed,gravity=p.gravity,drag=p.drag}
    end
    nodeData=makeData('ParticleEmitterNodeData',prefix..'NodeData'..generation,{timeMultiple=1})
    particleTime.track(nodeData)
  end)
  if not ok then
    lastError=tostring(err)
    failedRevision=settings.revision()
    destroyResources()
    return false
  end
  revision=settings.revision()
  lastError=nil
  return true
end
local function stop(o)
  if o.activeCount==0 then return end
  for i,node in ipairs(o.nodes) do
    if o.active[i] then node:setActive(false);o.active[i]=false end
  end
  o.activeCount=0
end
function M.suspend(id)
  local o=owners[id]
  if o then stop(o) end
end
function M.release(id)
  local o=owners[id]
  if not o then return end
  owners[id]=nil
  stop(o)
  for _,node in ipairs(o.nodes) do delete(node) end
end
function M.destroy()
  for id in pairs(owners) do M.release(id) end
  destroyResources()
  failedRevision=-1;lastError=nil
end
local function rebuild(o,count)
  if #o.nodes==count then return true end
  local new={}
  local ok,err=pcall(function()
    for i=1,count do
      serial=serial+1
      local name=prefix..'Node'..serial
      local node=assert(createObject('ParticleEmitterNode'))
      new[#new+1]=node
      node.canSave=false
      field(node,'dataBlock',nodeData:getName())
      field(node,'emitter',resources.dirt.emitter:getName())
      field(node,'velocity',1)
      field(node,'active',0)
      node:registerObject(name)
      assert(scenetree.findObject(name),'Ground node registration failed: '..name)
      node:setPosRot(0,0,-10000,0,0,0,1)
      node:setEmitterDataBlock(resources.dirt.emitter)
      node:setActive(false)
      scene.add(o.visual.owner,'RotorWash',node,'GroundDust')
    end
  end)
  if not ok then
    for _,node in ipairs(new) do delete(node) end
    lastError=tostring(err)
    failedRevision=settings.revision()
    return false
  end
  stop(o)
  for _,node in ipairs(o.nodes) do delete(node) end
  o.nodes=new;o.active={};o.nodeKinds={};o.cache={};o.activeCount=0
  return true
end
function M.prepare(id,visual,radius)
  M.release(id)
  local o={visual=visual,radius=radius,nodes={},active={},nodeKinds={},cache={},
    sampleNext={},sample={},surfaceZ=nil,centerNext=0,clock=0,phase=0,activeCount=0}
  owners[id]=o
  if not ensureResources() then return false,lastError end
  local ok,err=rebuild(o,settings.get().count)
  if not ok then return false,err end
  return true
end
function M.rebuildAll(count)
  local ok,err=settings.set('global','count',count)
  if not ok then return false,err end
  if not ensureResources() then return false,lastError end
  for _,o in pairs(owners) do
    local success,reason=rebuild(o,count)
    if not success then return false,reason end
  end
  return true
end
local function classify(cache,x,y,z,tick)
  -- Height is the closest *solid* surface below the aircraft, not the terrain
  -- painting height. wheelMaterial rejects bridges/roads over painted dirt.
  local id=wheelMaterial.resolve(cache,x,y,z,'height',tick)
  if id==4 then return 'sand' end
  if id==3 then
    local paint=cache.paintName
    if type(paint)=='string' and paint:lower():find('dust',1,true) then return 'dust' end
    return 'dirt'
  end
  return nil
end
function M.present(id,pose,dt,washResponse)
  local o=owners[id]
  if not o or not pose then return end
  if dt<=0 then stop(o);return end
  local c=settings.get()
  if not c.enabled or washResponse<=0 or c.strength<=0 or c.count==0 then
    stop(o);o.centerNext=0;return
  end
  if failedRevision==settings.revision() then stop(o);return end
  if not nodeData then
    if not ensureResources() then return end
  end
  if #o.nodes~=c.count then
    if not rebuild(o,c.count) then return end
  end
  if revision~=settings.revision() then
    for _,kind in ipairs(kinds) do
      if not appearance(resources[kind],c.profiles[kind]) then
        -- A native reload may invalidate its SimObject. Retire referencing
        -- nodes and datablocks together, then retry only after a new revision.
        for _,owner in pairs(owners) do
          stop(owner)
          for _,node in ipairs(owner.nodes) do delete(node) end
          owner.nodes={};owner.active={};owner.nodeKinds={}
          owner.cache={};owner.sample={};owner.sampleNext={}
        end
        failedRevision=settings.revision()
        destroyResources()
        return
      end
    end
    revision=settings.revision()
  end
  if failedRevision==settings.revision() then stop(o);return end
  local p=pose.pos
  if views.count==nil then lod.collectCameras(views) end
  if not lod.withinCameraDistance(views,p.x,p.y,p.z,c.distanceM*c.distanceM) then stop(o);return end
  local radius=o.radius*c.radiusScale
  o.clock=o.clock+min(.2,dt)
  if o.clock>=o.centerNext then
    o.centerNext=o.clock+.24
    o.surfaceZ=terra.getSurfaceHeightBelow(p.x,p.y,p.z+.35)
  end
  local center=o.surfaceZ
  if not center then stop(o);return end
  local altitude=p.z-center
  if altitude<-.2 or altitude>radius*c.heightScale then stop(o);return end
  local falloff=max(0,1-altitude/(radius*c.heightScale))
  local power=washResponse*min(1,c.strength*falloff)
  local count=#o.nodes
  local desired=min(count,floor(count*power+.5))
  if desired==0 then stop(o);return end
  o.phase=(o.phase+dt*max(1,radius*.8))%max(.1,radius)
  local active=0
  local tick=floor(o.clock*60)
  for i,node in ipairs(o.nodes) do
    local enabled=i<=desired
    if enabled then
      local angle=(i-1)*2*pi/desired
      local travel=((i-1)*.61803398875+o.phase/max(.1,radius))%1
      local distance=radius*(.22+.8*travel)
      local x,y=p.x+cos(angle)*distance,p.y+sin(angle)*distance
      -- Stagger first contact probes. A high emitter count must not perform
      -- its entire terrain/ray workload on the same render frame.
      if not o.sampleNext[i] then
        o.sampleNext[i]=o.clock+((i-1)%12)*.015
      end
      if o.clock>=o.sampleNext[i] then
        o.sampleNext[i]=o.clock+.2+(i%4)*.015
        local h=terra.getSurfaceHeightBelow(x,y,p.z+.35)
        local kind
        if h and p.z-h<=radius*c.heightScale and p.z-h>=-.2 then
          local cache=o.cache[i]
          if not cache then cache={};o.cache[i]=cache end
          kind=classify(cache,x,y,h,tick)
          if kind then
            local wet=terra.waterSurfaceAt(x,y,h-.3)
            if wet and h<=wet+.18 then kind=nil end
          end
        end
        local prior=o.sample[i]
        if not prior then prior={};o.sample[i]=prior end
        prior.kind=kind;prior.z=h;prior.x=x;prior.y=y
      end
      local sample=o.sample[i]
      local kind=sample and sample.kind
      local profile=kind and c.profiles[kind]
      if kind and profile and profile.enabled and profile.density>0 and
          o.clock-(o.sampleNext[i] or 0)<.35 then
        local src=resources[kind]
        if o.nodeKinds[i]~=kind then
          if o.active[i] then node:setActive(false);o.active[i]=false end
          node:setEmitterDataBlock(src.emitter)
          o.nodeKinds[i]=kind
        end
        node:setPosRot(sample.x,sample.y,sample.z+.09,0,0,0,1)
        if not o.active[i] then node:setActive(true);o.active[i]=true end
        active=active+1
      elseif o.active[i] then
        node:setActive(false);o.active[i]=false
      end
    elseif o.active[i] then node:setActive(false);o.active[i]=false end
  end
  o.activeCount=active
end
function M.setPaused(paused)
  if paused then for _,o in pairs(owners) do stop(o) end end
end
function M.snapshot()
  local live={}
  local count=0
  for id,o in pairs(owners) do
    count=count+1
    local kindsNow={dirt=0,dust=0,sand=0}
    for i,kind in pairs(o.nodeKinds) do
      if o.active[i] and kindsNow[kind] then kindsNow[kind]=kindsNow[kind]+1 end
    end
    live[#live+1]={id=id,active=o.activeCount,kinds=kindsNow}
  end
  return {helicopters=count,live=live,lastError=lastError}
end
return M
