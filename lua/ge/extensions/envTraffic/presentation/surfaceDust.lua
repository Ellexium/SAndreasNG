-- Terrain dust for manual GELua cars. Consumes verified surfaceId from wheel contacts.
-- Owns its ParticleData, emitter datablocks, scene nodes and per-vehicle state.
local M={}
local settings=require('envTraffic/config/surfaceDustSettings')
local particleTime=require('envTraffic/presentation/particleTime')
local terra=require('envTraffic/bridge/terraEnvironment')
local lod=require('envTraffic/presentation/lod')
local sqrt,abs,min,max=math.sqrt,math.abs,math.min,math.max
local prefix='EnvTrafficTerrainDustV1076_'
local texture='art/shapes/particles/smoke.png'
local debrisPrefix='EnvTrafficTerrainDebrisV1079_'
local fragmentTexture='art/envtraffic/terrain_debris.png'
local hayTexture='art/envtraffic/terrain_grass_flecks_v1080.png'
local debrisPeriods={650,285,150,85,49,20}
local debrisRates={1,3,5,7,9,12}
local debrisBaseSizes={.09,.15,.12,.035}
local debrisAlpha={.82,.94,.70,0}
local periods={450,185,90,42,17,8}
local dustRates={1,4,7,10,14,18}
local baseSizes={.13,.28,.44,.65}
local alpha={.15,.27,.16,0}
local groups={}
local profileData={}
local debrisData={}
local debrisFailedRevision,dustFailedRevision={},{}
local baseFailedRevision
local preparedRevision
local updateDebt=0
local nodeData
local initialized=false
local clock,previewUntil,previewId=0,0,3
local debrisPreviewUntil,debrisPreviewId=0,5
local lastContact
local lastError,appliedRevision
local activeCount,peakCount=0,0
local debrisActive,debrisPeak,debrisPrepared=0,0,0
local debrisGeneration=0
local preparedCount=0
local function field(o,k,v,index) o:setField(k,index or 0,tostring(v)) end
local function makeData(kind,name,values,arrays)
  local o=assert(createObject(kind),'Cannot construct '..kind)
  o.canSave=false
  for k,v in pairs(values) do field(o,k,v) end
  if arrays then
    for k,items in pairs(arrays) do
      for i,v in ipairs(items) do field(o,k,v,i-1) end
    end
  end
  o:registerObject(name)
  -- Some ParticleData registration failures (e.g. a missing texture) only log
  -- an engine error and destroy the SimObject. Never retain a dead userdata.
  local registered=scenetree.findObject(name)
  if not registered then error(kind..' failed to register: '..name) end
  return registered
end
-- C++ can invalidate a SimObject during a failed datablock onAdd or level teardown.
-- Deletion happens only at resource lifecycle boundaries, never per-frame.
local function delete(o)
  if o then pcall(function() o:delete() end) end
end
local function wheel()
  return {x=0,y=0,z=0,intensity=0,debrisStrength=0,surfaceId=0,valid=false}
end
local function groupFor(owner)
  local id=owner or 0
  local group=groups[id]
  if not group then
    group={wheels={wheel(),wheel(),wheel(),wheel(),wheel(),wheel()},nodes={},debrisNodes={}}
    groups[id]=group
  end
  return group
end
local function stopNodes(nodes)
  for _,n in ipairs(nodes) do
    if n.active then n.object:setActive(false);n.active=false end
  end
end
local function clearObservation(group)
  group.pending=false
  for _,w in ipairs(group.wheels) do w.valid=false;w.intensity=0;w.debrisStrength=0;w.waterCache=nil end
end
local function stop(group)
  group.emitting=false
  stopNodes(group.nodes)
  stopNodes(group.debrisNodes)
end
function M.reset(owner,preserveNodes)
  if owner==nil then
    for id,group in pairs(groups) do
      if preserveNodes then stop(group);clearObservation(group)
      else
        for _,n in ipairs(group.nodes) do delete(n.object) end
        for _,n in ipairs(group.debrisNodes) do delete(n.object) end
        groups[id]=nil
      end
    end
    lastContact=nil;previewUntil=0;debrisPreviewUntil=0
    return
  end
  local group=groups[owner]
  if not group then return end
  if preserveNodes then stop(group);clearObservation(group)
  else
    for _,n in ipairs(group.nodes) do delete(n.object) end
    for _,n in ipairs(group.debrisNodes) do delete(n.object) end
    groups[owner]=nil
  end
end
function M.destroy(nativeTeardown)
  M.reset(nil,false)
  for id=1,9 do
    local row=profileData[id]
    if row then
      if not nativeTeardown then
        for _,emitter in ipairs(row.emitters) do delete(emitter) end
        delete(row.particle)
      end
      profileData[id]=nil
    end
  end
  for id,row in pairs(debrisData) do
    if not nativeTeardown then
      for _,emitter in ipairs(row.emitters) do delete(emitter) end
      delete(row.particle)
    end
    debrisData[id]=nil
  end
  if nodeData then
    particleTime.untrack(nodeData)
    if not nativeTeardown then delete(nodeData) end
    nodeData=nil
  end
  initialized=false;appliedRevision=nil;lastError=nil
  preparedCount=0;activeCount=0;peakCount=0
  debrisPrepared=0;debrisActive=0;debrisPeak=0
  debrisFailedRevision,dustFailedRevision={},{}
  baseFailedRevision=nil;preparedRevision=nil;updateDebt=0
end
local function applyAppearance(row,cfg)
  local p=row.particle
  local a=row.applied
  if a and a.r==cfg.r and a.g==cfg.g and a.b==cfg.b and a.size==cfg.size and a.lifetimeS==cfg.lifetimeS then return true end
  for i,a in ipairs(alpha) do
    field(p,'colors',string.format('%.4f %.4f %.4f %.4f',cfg.r,cfg.g,cfg.b,a),i-1)
    field(p,'sizes',baseSizes[i]*cfg.size,i-1)
  end
  field(p,'lifetimeMS',math.floor(cfg.lifetimeS*1000+.5))
  field(p,'lifetimeVarianceMS',math.floor(cfg.lifetimeS*200+.5))
  local ok,err=pcall(p.reload,p)
  if not ok or err==false or not scenetree.findObject(row.name) then lastError='Terrain particle reload failed: '..tostring(err);return false end
  row.applied={r=cfg.r,g=cfg.g,b=cfg.b,size=cfg.size,lifetimeS=cfg.lifetimeS}
  return true
end
local function debrisTextureFor(cfg)
  return cfg.textureMode==2 and hayTexture or fragmentTexture
end
local function applyDebrisAppearance(row,cfg)
  local applied=row.applied
  local particleChanged=not applied or
    applied.r~=cfg.r or applied.g~=cfg.g or applied.b~=cfg.b or
    applied.size~=cfg.size or applied.lifetimeS~=cfg.lifetimeS or
    applied.gravity~=cfg.gravity or applied.drag~=cfg.drag or
    applied.spin~=cfg.spin
  local emitterChanged=not applied or
    applied.ejectionVelocity~=cfg.ejectionVelocity or
    applied.velocityVariance~=cfg.velocityVariance
  if not particleChanged and not emitterChanged then return true end
  if particleChanged then
    local particle=row.particle
    for i,a in ipairs(debrisAlpha) do
      field(particle,'colors',string.format('%.4f %.4f %.4f %.4f',cfg.r,cfg.g,cfg.b,a),i-1)
      field(particle,'sizes',debrisBaseSizes[i]*cfg.size,i-1)
    end
    field(particle,'lifetimeMS',math.floor(cfg.lifetimeS*1000+.5))
    field(particle,'lifetimeVarianceMS',math.floor(cfg.lifetimeS*300+.5))
    field(particle,'gravityCoefficient',min(10,cfg.gravity))
    field(particle,'dragCoefficient',cfg.drag)
    field(particle,'spinRandomMin',max(-1000,-708*cfg.spin))
    field(particle,'spinRandomMax',min(1000,833*cfg.spin))
    local ok,err=pcall(particle.reload,particle)
    if not ok or err==false or not scenetree.findObject(row.name) then
      lastError='Debris particle reload failed or was invalidated: '..tostring(err)
      return false
    end
  end
  if emitterChanged then
    for _,emitter in ipairs(row.emitters) do
      field(emitter,'ejectionVelocity',cfg.ejectionVelocity)
      field(emitter,'velocityVariance',cfg.velocityVariance)
      local ok,err=pcall(emitter.reload,emitter)
      if not ok or err==false then
        lastError='Debris emitter reload failed: '..tostring(err)
        return false
      end
    end
  end
  if not applied then applied={};row.applied=applied end
  applied.r,applied.g,applied.b=cfg.r,cfg.g,cfg.b
  applied.size,applied.lifetimeS=cfg.size,cfg.lifetimeS
  applied.gravity,applied.drag,applied.spin=cfg.gravity,cfg.drag,cfg.spin
  applied.textureMode=cfg.textureMode
  applied.ejectionVelocity,applied.velocityVariance=cfg.ejectionVelocity,cfg.velocityVariance
  return true
end
local function ensureBase()
  if initialized then return true end
  if baseFailedRevision==settings.revision() then return false end
  local ok,err=pcall(function()
    nodeData=makeData('ParticleEmitterNodeData',prefix..'NodeData',{timeMultiple=1})
    particleTime.track(nodeData)
  end)
  if not ok then
    if nodeData then particleTime.untrack(nodeData);delete(nodeData);nodeData=nil end
    lastError=tostring(err);baseFailedRevision=settings.revision()
    return false
  end
  initialized=true
  appliedRevision=settings.revision()
  return true
end
local function ensureProfile(id)
  if dustFailedRevision[id]==settings.revision() then return nil end
  local existing=profileData[id]
  if existing then return existing end
  if not ensureBase() then return nil end
  local cfg=settings.get()[id]
  local name=prefix..'Particle'..id
  local row={particle=nil,emitters={},name=name}
  local ok,err=pcall(function()
    local colors,sizes={},{ }
    for i,a in ipairs(alpha) do
      colors[i]=string.format('%.4f %.4f %.4f %.4f',cfg.r,cfg.g,cfg.b,a)
      sizes[i]=baseSizes[i]*cfg.size
    end
    row.particle=makeData('ParticleData',name,{
      textureName=texture,animTexName=texture,
      dragCoefficient=1.2,gravityCoefficient=(id==6 and 0.45 or -.15),
      windCoefficient=0.55,inheritedVelFactor=0.16,
      lifetimeMS=math.floor(cfg.lifetimeS*1000+.5),
      lifetimeVarianceMS=math.floor(cfg.lifetimeS*200+.5),
      spinRandomMin=-95,spinRandomMax=95,useInvAlpha='1',
    },{colors=colors,sizes=sizes,times={0,.2,.66,1}})
    for level,period in ipairs(periods) do
      row.emitters[level]=makeData('ParticleEmitterData',prefix..'Emitter'..id..'_'..level,{
        particles=name,ejectionPeriodMS=period,
        periodVarianceMS=math.floor(period*.10),
        ejectionVelocity=(id==6 and .32 or .45),velocityVariance=.3,
        ejectionOffset=0,thetaMin=0,thetaMax=63,phiVariance=180,blendStyle='NORMAL',
      })
    end
  end)
  if not ok then
    for _,emitter in ipairs(row.emitters) do delete(emitter) end
    delete(row.particle);lastError='Terrain dust creation failed: '..tostring(err)
    dustFailedRevision[id]=settings.revision()
    return nil
  end
  row.applied={r=cfg.r,g=cfg.g,b=cfg.b,size=cfg.size,lifetimeS=cfg.lifetimeS}
  profileData[id]=row
  preparedCount=preparedCount+1
  return row
end
-- A ParticleData texture switch is a resource replacement, not a reload.
-- The engine may retain the previous texture binding after ParticleData:reload,
-- or invalidate its SimObject. Retire referencing nodes first, and rebuild on
-- the settings-change boundary. No additional work in the regular wheel loop.
local function retireProfile(rows,id,layer)
  local row=rows[id]
  if not row then return end
  local alternateId,alternate
  for other,candidate in pairs(rows) do
    if other~=id then alternateId,alternate=other,candidate;break end
  end
  for _,group in pairs(groups) do
    if alternate then
      for _,node in ipairs(group[layer]) do
        if node.id==id then
          if node.active then node.object:setActive(false);node.active=false end
          node.object:setEmitterDataBlock(alternate.emitters[1])
          node.id,node.level=alternateId,1
        end
      end
    else
      stopNodes(group[layer])
      for _,node in ipairs(group[layer]) do delete(node.object) end
      group[layer]={}
    end
  end
  for _,emitter in ipairs(row.emitters) do delete(emitter) end
  delete(row.particle)
  rows[id]=nil
  if layer=='nodes' then preparedCount=preparedCount-1 else debrisPrepared=debrisPrepared-1 end
end
local function ensureDebrisProfile(id)
  if debrisFailedRevision[id]==settings.revision() then return nil end
  local existing=debrisData[id]
  if existing then return existing end
  if not ensureBase() then return nil end
  local cfg=settings.get()[id].debris
  debrisGeneration=debrisGeneration+1
  local stem=debrisPrefix..id..'_'..debrisGeneration
  local name=stem..'Particle'
  local row={particle=nil,emitters={},name=name,emitterBase=stem..'Emitter'}
  local ok,err=pcall(function()
    local colors,sizes={},{}
    for i,a in ipairs(debrisAlpha) do
      colors[i]=string.format('%.4f %.4f %.4f %.4f',cfg.r,cfg.g,cfg.b,a)
      sizes[i]=debrisBaseSizes[i]*cfg.size
    end
    row.particle=makeData('ParticleData',name,{
      textureName=debrisTextureFor(cfg),animTexName=debrisTextureFor(cfg),
      dragCoefficient=cfg.drag,gravityCoefficient=min(10,cfg.gravity),
      windCoefficient=.15,inheritedVelFactor=.22,
      lifetimeMS=math.floor(cfg.lifetimeS*1000+.5),
      lifetimeVarianceMS=math.floor(cfg.lifetimeS*300+.5),
      spinRandomMin=max(-1000,-708*cfg.spin),spinRandomMax=min(1000,833*cfg.spin),
      spinSpeed=.1,useInvAlpha='1',
    },{colors=colors,sizes=sizes,times={0,.16,.72,1}})
    for level,period in ipairs(debrisPeriods) do
      row.emitters[level]=makeData('ParticleEmitterData',row.emitterBase..'_'..level,{
        particles=name,ejectionPeriodMS=period,
        periodVarianceMS=math.floor(period*.12),
        ejectionVelocity=cfg.ejectionVelocity,velocityVariance=cfg.velocityVariance,
        ejectionOffset=.04,thetaMin=8,thetaMax=70,phiVariance=360,
        blendStyle='NORMAL',
      })
    end
  end)
  if not ok then
    for _,emitter in ipairs(row.emitters) do delete(emitter) end
    delete(row.particle);lastError='Debris creation failed: '..tostring(err)
    debrisFailedRevision[id]=settings.revision()
    return nil
  end
  row.applied={r=cfg.r,g=cfg.g,b=cfg.b,size=cfg.size,lifetimeS=cfg.lifetimeS,
    gravity=cfg.gravity,drag=cfg.drag,spin=cfg.spin,textureMode=cfg.textureMode,
    ejectionVelocity=cfg.ejectionVelocity,velocityVariance=cfg.velocityVariance}
  debrisData[id]=row
  debrisPrepared=debrisPrepared+1
  return row
end
local function ensureLayerNodes(owner,group,profile,layer,layerPrefix,profiles,velocity)
  if #group[layer]==6 then return true end
  local created={}
  local ok,err=pcall(function()
    for i=1,6 do
      local obj=assert(createObject('ParticleEmitterNode'),'Cannot construct terrain particle node')
      obj.canSave=false
      field(obj,'dataBlock',prefix..'NodeData')
      local selected=profiles[profile]
      field(obj,'emitter',selected.emitterBase and (selected.emitterBase..'_1') or
        (layerPrefix..'Emitter'..profile..'_1'))
      field(obj,'velocity',velocity)
      field(obj,'active','0')
      created[#created+1]={object=obj,active=false,id=profile,level=1}
      local nodeName=layerPrefix..'Wheel'..owner..'_'..i
      obj:registerObject(nodeName)
      assert(scenetree.findObject(nodeName),'ParticleEmitterNode registration failed: '..nodeName)
      obj:setPosRot(0,0,-10000,0,0,0,1)
      obj:setEmitterDataBlock(profiles[profile].emitters[1])
      obj:setActive(false)
    end
  end)
  if not ok then
    for _,n in ipairs(created) do delete(n.object) end
    lastError=tostring(err)
    return false
  end
  group[layer]=created
  return true
end
local function firstProfile(rows)
  for id=1,9 do if rows[id] then return id end end
end
local function prepareNodes(owner,group)
  local dustId,debrisId=firstProfile(profileData),firstProfile(debrisData)
  if dustId then ensureLayerNodes(owner,group,dustId,'nodes',prefix,profileData,.4) end
  if debrisId then ensureLayerNodes(owner,group,debrisId,'debrisNodes',debrisPrefix,debrisData,1) end
end
function M.prepare()
  if preparedRevision==settings.revision() then return initialized,lastError end
  preparedRevision=settings.revision()
  if not ensureBase() then return false,lastError end
  for id=1,9 do ensureProfile(id);ensureDebrisProfile(id) end
  return true,lastError
end
function M.prepareOwner(owner)
  local ok,err=M.prepare()
  if not ok then return false,err end
  local group=groupFor(owner)
  prepareNodes(owner,group)
  return #group.nodes==6 and #group.debrisNodes==6,lastError
end
-- Quantize to the nearest authored rate tier, with a small hysteresis band.
local function rateFor(strength,scale,rates,previous)
  local target=max(1,min(rates[#rates],strength*scale+.5))
  if previous>0 then
    local lo=previous==1 and 0 or (rates[previous-1]+rates[previous])*.5-.35
    local hi=previous==#rates and math.huge or (rates[previous]+rates[previous+1])*.5+.35
    if target>=lo and target<=hi then return previous end
  end
  for i=1,#rates-1 do if target<(rates[i]+rates[i+1])*.5 then return i end end
  return #rates
end
local function place(w,point,dx,dy,dz,id,strength,debrisStrength)
  w.x=point.x+(dx or 0);w.y=point.y+(dy or 0)
  w.z=point.z+(dz or 0)+.08
  w.surfaceId=id;w.intensity=strength;w.debrisStrength=debrisStrength;w.valid=true
end
local function motion(state,c,i)
  if not (c.contactSpeed and c.point) then return nil,nil end
  local v=c.contactSpeed
  local sx,sy,sz=v.x*50,v.y*50,v.z*50
  local speed=sqrt(sx*sx+sy*sy+sz*sz)
  local mode=state.wheelStates and state.wheelStates[i] or 0
  local forward,right=state.forward,state.right
  local fwd=sx*forward.x+sy*forward.y+sz*forward.z
  local lateral=abs(sx*right.x+sy*right.y+sz*right.z)
  local tread=state.wheelTreadSpeeds and state.wheelTreadSpeeds[i] or fwd
  local slide=mode==3 and speed or lateral
  local slip=max(slide,mode==1 and abs(tread-fwd) or 0)
  return speed,slip
end
local function intensity(speed,slip,cfg,slipThreshold)
  if not speed then return 0 end
  local amount=0
  if cfg.rolling>0 and speed>=cfg.minSpeedMps then
    amount=min(1,(speed-cfg.minSpeedMps)/8+.18)*cfg.rolling
  end
  if cfg.slip>0 and slip>slipThreshold then
    amount=max(amount,min(1,(slip-slipThreshold)/6+.2)*cfg.slip)
  end
  return min(1,amount)*cfg.density
end
function M.observe(state,contacts,dualRearOffsets,owner)
  local group=groups[owner]
  if not group then return end
  local wheels=group.wheels
  group.pending=false;group.seen=clock
  local cfg=settings.get()
  for i=1,4 do
    local c=contacts and contacts[i]
    local w=wheels[i]
    local id=c and c.surfaceId or 0
    local p=c and c.point
    -- UI diagnosis retains real wheel material even below the FX emission threshold.
    w.groundSurfaceId=c and c.hit and id or 0
    w.groundPaint=c and c.hit and c.surfacePaint or nil
    if c and c.hit and p and c.normal and c.normal.z>.45 then
      if not lastContact then lastContact={} end
      lastContact.x,lastContact.y,lastContact.z=p.x,p.y,p.z
    end
    local profile=cfg[id]
    local amount,debrisAmount=0,0
    if state and profile and c and c.hit and c.normal and c.normal.z>.45 then
      if cfg.enabled and profile.enabled or cfg.debrisEnabled and profile.debris.enabled then
        local speed,slip=motion(state,c,i)
        if cfg.enabled and profile.enabled then amount=intensity(speed,slip,profile,cfg.slipThresholdMps) end
        if cfg.debrisEnabled and profile.debris.enabled then
          debrisAmount=intensity(speed,slip,profile.debris,cfg.debrisSlipThresholdMps)
        end
      end
    end
    if amount>0 or debrisAmount>0 then group.pending=true;place(w,p,nil,nil,nil,id,amount,debrisAmount)
    else w.valid=false;w.intensity=0;w.debrisStrength=0 end
    if i==2 or i==4 then
      local innerId=i==2 and 5 or 6
      local inner=wheels[innerId]
      local inward=dualRearOffsets and dualRearOffsets[i]
      if w.valid and inward and c.normal.z>.45 then
        local dx,dy=state.right.x*inward,state.right.y*inward
        local dz=-(c.normal.x*dx+c.normal.y*dy)/c.normal.z
        place(inner,p,dx,dy,dz,id,amount,debrisAmount)
      else inner.valid=false;inner.intensity=0;inner.debrisStrength=0 end
    end
  end
end
-- Scrapes share the SAME profile datablocks as slipping wheels, not a parallel FX system.
-- A scrape voice owns its own six visual slots, each fed by a verified contact.
-- Contact coordinates are updated by scrapeSfx from the render pose.
function M.observeScrape(owner,contacts)
  local group=groups[owner]
  if not group then return end
  group.pending=false;group.seen=clock
  local cfg=settings.get()
  for i=1,6 do
    local w=group.wheels[i]
    local c=contacts and contacts[i]
    local id=c and c.surfaceId or 0
    local profile=cfg[id]
    if cfg.scrapeEnabled and c and id>0 and profile then
      local speed=c.speed or 0
      -- A scraping surface does not have rolling-wheel motion. Use the
      -- exact tire-slip curve, without the rolling contribution.
      local dust=0
      if cfg.enabled and profile.enabled and speed>cfg.slipThresholdMps then
        dust=min(1,min(1,(speed-cfg.slipThresholdMps)/6+.2)*profile.slip)*profile.density
      end
      local debris=0
      if cfg.debrisEnabled and profile.debris.enabled and speed>cfg.debrisSlipThresholdMps then
        debris=min(1,min(1,(speed-cfg.debrisSlipThresholdMps)/6+.2)*profile.debris.slip)*profile.debris.density
      end
      if dust>0 or debris>0 then
        group.pending=true;place(w,c,0,0,0,id,dust,debris)
      else
        w.valid=false;w.intensity=0;w.debrisStrength=0
      end
    else
      w.valid=false;w.intensity=0;w.debrisStrength=0
    end
  end
end
local function wet(w)
  local cache=w.waterCache
  if not cache then cache={};w.waterCache=cache end
  local x,y,z=w.x,w.y,w.z
  local dx,dy=x-(cache.x or x),y-(cache.y or y)
  if clock>=(cache.next or 0) or dx*dx+dy*dy>4 or abs(z-(cache.z or z))>.25 then
    cache.next=clock+.20;cache.z=z;cache.x,cache.y=x,y
    local level=terra.waterSurfaceAt(x,y,z-.35)
    cache.wet=level~=nil and z<=level+.12
  end
  return cache.wet
end
local function updateLayer(node,rows,rates,scale,id,strength,enabled,x,y,z)
  local row=enabled and strength>.01 and rows[id]
  if not node then return 0 end
  if not row then
    if node.active then node.object:setActive(false);node.active=false end
    return 0
  end
  local level=rateFor(strength,scale,rates,node.active and node.id==id and node.level or 0)
  if node.id~=id or node.level~=level then
    if node.active and node.id~=id then node.object:setActive(false);node.active=false end
    node.object:setEmitterDataBlock(row.emitters[level])
    node.id,node.level=id,level
  end
  if not node.x or (x-node.x)^2+(y-node.y)^2+(z-node.z)^2>.0004 then
    node.object:setPosRot(x,y,z,0,0,0,1)
    node.x,node.y,node.z=x,y,z
  end
  if not node.active then node.object:setActive(true);node.active=true end
  return 1
end
local function process(group,cfg,camera,rangeSq,dustPreview,debrisPreview)
  local dustCount,debrisCount=0,0
  for i=1,6 do
    local w=group.wheels[i]
    local id=w.valid and w.surfaceId or 0
    local dust=w.valid and w.intensity or 0
    local debris=w.valid and w.debrisStrength or 0
    local px,py,pz=w.x,w.y,w.z
    if dustPreview and i==1 and lastContact then
      id=previewId;dust=1;px,py,pz=lastContact.x,lastContact.y,lastContact.z+.08
    end
    local debrisId=id
    if debrisPreview and i==1 and lastContact then
      debrisId=debrisPreviewId;debris=1;px,py,pz=lastContact.x,lastContact.y,lastContact.z+.08
    end
    local within=false
    if dust>.01 or debris>.01 then
      local dx,dy,dz=0,0,0
      if camera then dx,dy,dz=px-camera.x,py-camera.y,pz-camera.z end
      within=dx*dx+dy*dy+dz*dz<=rangeSq
    end
    local dry=within and (dustPreview or debrisPreview or not wet(w))
    dustCount=dustCount+updateLayer(group.nodes[i],profileData,dustRates,7,id,dust,dry and (cfg.enabled or dustPreview),px,py,pz)
    debrisCount=debrisCount+updateLayer(group.debrisNodes[i],debrisData,debrisRates,6,debrisId,debris,dry and (cfg.debrisEnabled or debrisPreview),px,py,pz)
  end
  group.emitting=dustCount+debrisCount>0
  return dustCount,debrisCount
end
function M.tick(dt)
  settings.tick(dt)
  clock=clock+max(0,min(dt or 0,.2))
  local cfg=settings.get()
  if initialized and appliedRevision~=settings.revision() then
    lastError=nil
    for id,row in pairs(profileData) do
      local ok,updated=pcall(applyAppearance,row,cfg[id])
      if not ok or not updated then
        if not ok then lastError='Terrain dust settings update failed: '..tostring(updated) end
        retireProfile(profileData,id,'nodes');dustFailedRevision[id]=settings.revision()
      end
    end
    for id,row in pairs(debrisData) do
      if row.applied.textureMode~=cfg[id].debris.textureMode then
        retireProfile(debrisData,id,'debrisNodes')
      else
      local ok,updated=pcall(applyDebrisAppearance,row,cfg[id].debris)
      if not ok or not updated then
        if not ok then lastError='Debris settings update failed: '..tostring(updated) end
        retireProfile(debrisData,id,'debrisNodes')
        debrisFailedRevision[id]=settings.revision()
      end
      end
    end
    appliedRevision=settings.revision()
    M.prepare()
    for owner,group in pairs(groups) do prepareNodes(owner,group) end
  end
  local preview=previewUntil>clock
  local debrisPreview=debrisPreviewUntil>clock
  if (not cfg.enabled and not preview and not cfg.debrisEnabled and not debrisPreview) or dt<=0 then
    for _,group in pairs(groups) do if group.emitting then stop(group);end end
    activeCount=0;debrisActive=0
    return
  end
  updateDebt=updateDebt+dt
  if updateDebt+1e-8<1/30 then return end
  updateDebt=math.max(0,updateDebt-1/30) % (1/30)
  if activeCount==0 and debrisActive==0 and not preview and not debrisPreview then
    local pending=false
    for _,group in pairs(groups) do if group.pending then pending=true;break end end
    if not pending then return end
  end
  local camera=lod.distanceReference()
  local rangeSq=cfg.drawDistanceM*cfg.drawDistanceM
  local count,debrisCount=0,0
  for id,group in pairs(groups) do
    local showPreview=id=='preview' and (preview or debrisPreview)
    if group.pending and clock-group.seen>.2 then clearObservation(group);stop(group) end
    if group.pending or group.emitting or showPreview then
      local dustNow,debrisNow=process(group,cfg,camera,rangeSq,preview and id=='preview',debrisPreview and id=='preview')
      count=count+dustNow;debrisCount=debrisCount+debrisNow
    end
  end
  activeCount=count;peakCount=max(peakCount,count)
  debrisActive=debrisCount;debrisPeak=max(debrisPeak,debrisCount)
end
function M.preview(id)
  if type(id)~='number' or id<1 or id>9 or id%1~=0 then
    lastError='Invalid surface ID';return false,lastError
  end
  if not lastContact then
    lastError='No grounded GELua car wheel available for preview';return false,lastError
  end
  local group=groupFor('preview')
  local row=ensureProfile(id)
  if not row or not ensureLayerNodes('preview',group,id,'nodes',prefix,profileData,.4) then return false,lastError end
  previewId=id;previewUntil=clock+1.4;lastError=nil
  return true
end
function M.previewDebris(id)
  if type(id)~='number' or id<1 or id>9 or id%1~=0 then
    lastError='Invalid surface ID';return false,lastError
  end
  if not lastContact then
    lastError='No grounded GELua car wheel available for preview';return false,lastError
  end
  local group=groupFor('preview')
  local current=debrisData[id]
  if current and current.applied.textureMode~=settings.get()[id].debris.textureMode then
    retireProfile(debrisData,id,'debrisNodes')
  end
  local row=ensureDebrisProfile(id)
  if not row or not ensureLayerNodes('preview',group,id,'debrisNodes',debrisPrefix,debrisData,1) then return false,lastError end
  debrisPreviewId=id;debrisPreviewUntil=clock+3;lastError=nil
  return true
end
function M.snapshot(owner)
  local seen={}
  local group=owner and groups[owner]
  if group then
    local cfg=settings.get()
    for i=1,4 do
      local w=group.wheels[i]
      local id=w.groundSurfaceId or 0
      local node=group.debrisNodes[i]
      local emittedId=node and node.active and node.id or 0
      local row=debrisData[emittedId]
      seen[i]={wheel=i,surfaceId=id,paint=w.groundPaint,
        configuredTexture=id>0 and cfg[id].debris.textureMode or 0,
        emitterSurfaceId=emittedId,
        emitterTexture=row and row.applied.textureMode or 0,
        emitterActive=not not (node and node.active)}
    end
  end
  return {active=activeCount,peak=peakCount,materialsPrepared=preparedCount,
    lastError=lastError,ready=initialized,texture=texture,
    previewSurface=previewId,previewActive=previewUntil>clock,
    debrisActive=debrisActive,debrisPeak=debrisPeak,debrisPrepared=debrisPrepared,
    debrisPreviewSurface=debrisPreviewId,debrisPreviewActive=debrisPreviewUntil>clock,
    observedOwner=owner,liveWheels=seen}
end
return M
