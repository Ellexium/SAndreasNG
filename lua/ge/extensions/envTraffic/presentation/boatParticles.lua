-- EnvTraffic-owned water particles for independent GELua boats.
-- Source appearance: BeamNG BNG_water_wheels and BNG_sea_splash1.
local M={}
local particleTime=require('envTraffic/presentation/particleTime')
local abs,max,min,sqrt=math.abs,math.max,math.min,math.sqrt
local terra=require('envTraffic/bridge/terraEnvironment')
local settings=require('envTraffic/config/waterSplashSettings')
local SOURCE_COUNT,IMPACT_COUNT,TIER_COUNT,SIZE_BAND_COUNT=6,20,8,4
local particles,emitters,nodeData=nil,{},nil
local groups={}
local ready=false
local failure=nil
local prefix='EnvTrafficWaterV534'
local baseSpraySizes={.4,.7,.95,1.2}
local baseImpactSizes={.5,1.3,1.8,2.6}
local appliedInner,appliedOuter,appliedOverall
local particleTiers={}
local periods={125,85,50}
-- Prebuilt size classes avoid per-frame datablock edits and let differently
-- sized vehicles emit independently without changing global particle sizes.
local sizeBands={.65,1.00,1.65,2.75}
local function sizeBand(scale)
  if scale<.82 then return 1 end
  if scale<1.32 then return 2 end
  if scale<2.20 then return 3 end
  return 4
end

local function field(o,k,v,index)
  o:setField(k,index or 0,tostring(v))
end
local function makeData(kind,name,values,arrays)
  local o=assert(createObject(kind),'Cannot create '..kind)
  o.canSave=false
  for k,v in pairs(values) do field(o,k,v) end
  if arrays then
    for k,items in pairs(arrays) do
      for i,value in ipairs(items) do field(o,k,value,i-1) end
    end
  end
  o:registerObject(name)
  return o
end
local function delete(o)
  if o then o:delete() end
end
local function initialize()
  if ready then return true end
  if failure then return false,failure end
  local ok,err=pcall(function()
    particles={}
    nodeData=makeData('ParticleEmitterNodeData',prefix..'NodeData',{timeMultiple=1})
    particleTime.track(nodeData)
  end)
  if not ok then
    for _,o in ipairs(emitters) do delete(o) end
    if particles then for _,o in ipairs(particles) do delete(o) end end
    if nodeData then particleTime.untrack(nodeData) end
    delete(nodeData)
    particles,emitters,nodeData=nil,{},nil
    failure=tostring(err)
    return false,failure
  end
  ready=true
  return true
end
local function updateParticleSizes()
  if not ready then return end
  local cfg=settings.get()
  local inner,outer,overall=cfg.innerParticleSize,cfg.outerParticleSize,cfg.particleSize
  if inner==appliedInner and outer==appliedOuter and overall==appliedOverall then return end
  for index,row in pairs(particleTiers) do
    local band=math.floor((index-1)/TIER_COUNT)+1
    local tier=(index-1)%TIER_COUNT+1
    local t=(tier-1)/(TIER_COUNT-1)
    local factor=overall*(inner+(outer-inner)*t)*sizeBands[band]
    for j,size in ipairs(baseSpraySizes) do row.spray:setField('sizes',j-1,tostring(size*factor)) end
    for j,size in ipairs(baseImpactSizes) do row.impact:setField('sizes',j-1,tostring(size*factor)) end
    if row.spray.reload then row.spray:reload() end
    if row.impact.reload then row.impact:reload() end
  end
  appliedInner,appliedOuter,appliedOverall=inner,outer,overall
end
local function emitterIndex(rate,tier,band)
  return (((band or 1)-1)*TIER_COUNT+tier-1)*4+rate
end
local function emitterFor(rate,tier,band)
  local index=emitterIndex(rate,tier,band)
  local emitter=emitters[index]
  if emitter then return emitter end
  local particleIndex=(band-1)*TIER_COUNT+tier
  local row=particleTiers[particleIndex]
  local sprayName=prefix..'SprayParticle'..tier..'Size'..band
  local impactName=prefix..'ImpactParticle'..tier..'Size'..band
  if not row then
    local cfg=settings.get()
    local t=(tier-1)/(TIER_COUNT-1)
    local factor=cfg.particleSize*(cfg.innerParticleSize+(cfg.outerParticleSize-cfg.innerParticleSize)*t)*sizeBands[band]
    local spraySizes,impactSizes={},{}
    for j,size in ipairs(baseSpraySizes) do spraySizes[j]=size*factor end
    for j,size in ipairs(baseImpactSizes) do impactSizes[j]=size*factor end
    local spray=makeData('ParticleData',sprayName,{
      textureName='art/shapes/particles/sea_splash2.dds',
      animTexName='art/shapes/particles/sea_splash2.dds',
      dragCoefficient=2,gravityCoefficient=1,inheritedVelFactor=.4,
      lifetimeMS=300,lifetimeVarianceMS=100,spinRandomMin=-708,
      spinRandomMax=833,useInvAlpha='1',
    },{colors={'1 1 1 0','1 1 1 0.47','1 1 1 0.30','1 1 1 0'},
      sizes=spraySizes,times={0,.3,.7,1}})
    local impact=makeData('ParticleData',impactName,{
      textureName='art/shapes/particles/sea_splash1.dds',
      animTexName='art/shapes/particles/sea_splash1.dds',
      dragCoefficient=2,gravityCoefficient=1,inheritedVelFactor=.4,
      lifetimeMS=500,lifetimeVarianceMS=200,spinRandomMin=-360,
      spinRandomMax=360,useInvAlpha='1',
    },{colors={'1 1 1 0.12','1 1 1 0.04','1 1 1 0','1 1 1 0'},
      sizes=impactSizes,times={0,.2,.6,1}})
    particles[#particles+1]=spray
    particles[#particles+1]=impact
    row={spray=spray,impact=impact}
    particleTiers[particleIndex]=row
  end
  if rate==4 then
    emitter=makeData('ParticleEmitterData',prefix..'ImpactRateTier'..tier..'Size'..band,{
      particles=impactName,ejectionPeriodMS=25,
      periodVarianceMS=8,ejectionVelocity=2.5,velocityVariance=1.2,
      ejectionOffset=.2,thetaMin=12,thetaMax=78,phiVariance=180,
      blendStyle='NORMAL',
    })
  else
    local period=periods[rate]
    emitter=makeData('ParticleEmitterData',prefix..'SprayRate'..rate..'Tier'..tier..'Size'..band,{
      particles=sprayName,ejectionPeriodMS=period,
      periodVarianceMS=math.floor(period*.15),ejectionVelocity=1.2,
      velocityVariance=.65,ejectionOffset=.12,thetaMin=12,thetaMax=52,
      phiVariance=180,blendStyle='NORMAL',
    })
  end
  emitters[index]=emitter
  return emitter
end
local function newNode(id,i,impact)
  -- Engine registration resolves the emitter datablock immediately.
  -- The lazy variant must exist before the node is registered.
  local emitter=emitterFor(impact and 4 or 1,1,1)
  local obj=assert(createObject('ParticleEmitterNode'))
  obj.canSave=false
  field(obj,'dataBlock',prefix..'NodeData')
  field(obj,'emitter',prefix..(impact and 'ImpactRateTier1Size1' or 'SprayRate1Tier1Size1'))
  field(obj,'velocity',1)
  field(obj,'active','0')
  obj:registerObject(prefix..'Node_'..id..'_'..i)
  obj:setPosRot(0,0,-10000,0,0,0,1)
  obj:setEmitterDataBlock(emitter)
  obj:setActive(false)
  return {object=obj,active=false,rate=impact and 4 or 1,tier=1,band=1,x=nil,y=nil,z=nil,pulse=0,impact=impact}
end
local function stop(n)
  if n.active then n.object:setActive(false);n.active=false end
end
function M.suspend(id)
  local group=groups[id]
  if not group then return end
  for _,n in ipairs(group.sprayNodes) do stop(n) end
  for _,n in ipairs(group.impactNodes) do stop(n) end
end
function M.release(id)
  local group=groups[id]
  if not group then return end
  groups[id]=nil
  for _,n in ipairs(group.sprayNodes) do stop(n);delete(n.object) end
  for _,n in ipairs(group.impactNodes) do stop(n);delete(n.object) end
end
local function addSprayNodes(g,id,count)
  local built={}
  local generation=(g.generation or 0)+1
  local ok,err=pcall(function()
    for i=1,count do built[i]=newNode(id,'S'..generation..'_'..i,false) end
  end)
  if not ok then
    for _,n in ipairs(built) do delete(n.object) end
    return false,tostring(err)
  end
  for _,n in ipairs(g.sprayNodes) do stop(n);delete(n.object) end
  g.sprayNodes=built
  g.generation=generation
  return true
end
function M.rebuildAll(count)
  count=tonumber(count)
  if not count or count~=count or count<0 or count%1~=0 or count==math.huge then
    return false,'Emitter count must be a nonnegative whole number'
  end
  local old=settings.get().emitterCount
  for id,g in pairs(groups) do
    local ok,err=addSprayNodes(g,id,g.compact and math.min(count,2) or count)
    if not ok then
      for previousId,previous in pairs(groups) do
        if #previous.sprayNodes~=(previous.compact and math.min(old,2) or old) then addSprayNodes(previous,previousId,previous.compact and math.min(old,2) or old) end
      end
      return false,err
    end
  end
  local ok,err=settings.set('emitterCount',count)
  if not ok then
    for id,g in pairs(groups) do addSprayNodes(g,id,g.compact and math.min(old,2) or old) end
    return false,err
  end
  return true
end
function M.counts()
  local vehicles,pooled,active=0,0,0
  for _,g in pairs(groups) do
    vehicles=vehicles+1
    pooled=pooled+#g.sprayNodes+#g.impactNodes
    for _,n in ipairs(g.sprayNodes) do if n.active then active=active+1 end end
    for _,n in ipairs(g.impactNodes) do if n.active then active=active+1 end end
  end
  return vehicles,pooled,active
end
function M.prepare(id,geometry)
  M.release(id)
  local ok,reason=initialize()
  if not ok then return false,reason end
  updateParticleSizes()
  local g={sprayNodes={},impactNodes={},width=max(.3,geometry.halfWidth or 1),
    front=max(.3,geometry.frontExtent or 2),rear=max(.3,geometry.rearExtent or 2),
    bottom=(geometry.lower and geometry.lower[3]) or -(geometry.bottomExtent or 1),
    wet=false,speed=0,forwardSpeed=0,throttle=0,propeller=0,surface=nil,travel=0,
    -- Hull footprint influences spray size, independently of propeller wash.
    hullSize=max(.65,min(2.5,sqrt(max(.3,geometry.halfWidth or 1)*2*
      (max(.3,geometry.frontExtent or 2)+max(.3,geometry.rearExtent or 2)) / 24))),
    spheres=geometry.collision.spheres,contacts={},contactRows={},nextImpact=1,
    compact=geometry.impactPoolSize~=nil}
  for i=1,#g.spheres do local c={bottom=nil,cooldown=0};g.contacts[i]=c;g.contactRows[i]=c end
  groups[id]=g
  local built,err=pcall(function()
    for i=1,(geometry.impactPoolSize or IMPACT_COUNT) do g.impactNodes[i]=newNode(id,'I'..i,true) end
  end)
  if not built then M.release(id);return false,tostring(err) end
  local sprayOk,sprayErr=addSprayNodes(g,id,geometry.sprayPoolSize or settings.get().emitterCount)
  if not sprayOk then M.release(id);return false,sprayErr end
  return true
end
-- Generic COL contact effects use the same owned particle resources and bounded
-- pool as boats, but never inherit boat propulsion, bow or physics logic.
function M.prepareVehicle(id,shape,compact)
  if not (shape and type(shape.spheres)=='table' and #shape.spheres>0) then return false,'Missing COL spheres' end
  local left,right,front,rear,low=0,0,0,0,0
  for i=1,#shape.spheres do
    local sp=shape.spheres[i]
    local x,y,z,rad=sp[1],sp[2],sp[3],sp[4]
    left=min(left,x-rad);right=max(right,x+rad)
    front=max(front,y+rad);rear=min(rear,y-rad)
    low=min(low,z-rad)
  end
  local ok,why=M.prepare(id,{halfWidth=max(.3,(right-left)*.5),
    frontExtent=max(.3,front),rearExtent=max(.3,-rear),lower={0,0,low},collision=shape,
    impactPoolSize=compact and 2 or nil,sprayPoolSize=compact and 2 or nil})
  if not ok then return false,why end
  local g=groups[id]
  g.generic=true
  g.trails={}
  for i=1,SOURCE_COUNT do g.trails[i]={index=nil} end
  return true
end
-- Collision shapes are revised when components detach. Retain the particle
-- pool, but discard every old sphere index and its entry/spray history.
function M.setVehicleShape(id,shape)
  local g=groups[id]
  if not g then return false end
  g.spheres=shape.spheres
  local contacts=g.contacts
  local rows=g.contactRows
  for i=1,#g.spheres do
    local c=rows[i]
    if not c then c={};rows[i]=c end -- a new shape can be larger than its original pool
    for k in pairs(c) do c[k]=nil end
    c.cooldown=0;c.wet=false;contacts[i]=c
  end
  for i=#contacts,#g.spheres+1,-1 do contacts[i]=nil end
  g.surface=nil;g.surfaceWet=false;g.wetCount=0;g.wet=false
  g.speed=0;g.forwardSpeed=0;g.travel=0
  if g.trails then
    for i=1,#g.trails do
      g.trails[i].index=nil;g.trails[i].score=nil
    end
  end
  for _,node in ipairs(g.impactNodes) do node.pending=false;node.pulse=0 end
  for _,node in ipairs(g.sprayNodes) do node.pending=false;node.pulse=0 end
  return true
end
function M.deactivateVehicle(id,shape)
  local g=groups[id]
  if not g then return end
  M.setVehicleShape(id,shape)
  for _,node in ipairs(g.impactNodes) do stop(node) end
  for _,node in ipairs(g.sprayNodes) do stop(node) end
end
function M.observe(id,state,dt)
  local g=groups[id]
  if not g then return end
  if g.generic then
    local v=state.vel or state.moveSpeed
    if not v then return end
    local speed=sqrt(v.x*v.x+v.y*v.y)
    -- Car moveSpeed uses original SA integration units, not metres/second.
    if state.moveSpeed and not state.vel then speed=speed*30 end
    g.speed=speed;g.throttle=0;g.propeller=0
    g.vx=v.x;g.vy=v.y
    g.wet=g.surface~=nil and g.surfaceWet==true
    return
  end
  local debug=state.debug
  g.wet=debug.water and debug.immersion>.012
  local f=state.forward
  -- Continuous hull spray follows actual water-relative motion, not throttle
  -- direction: reverse and sideways drift must still displace water.
  local vx,vy=state.vel.x,state.vel.y
  g.speed=sqrt(vx*vx+vy*vy)
  g.forwardSpeed=vx*f.x+vy*f.y+state.vel.z*f.z
  g.vx,g.vy=vx,vy
  g.throttle=max(0,state.throttle)
  g.propeller=debug.propellerDepth or 0
  -- Water level is sampled in physicsObserve, using the same Terra source as buoyancy.
end
local function move(n,x,y,z)
  if not n.x or (x-n.x)^2+(y-n.y)^2+(z-n.z)^2>.0004 then
    n.object:setPosRot(x,y,z,0,0,0,1)
    n.x,n.y,n.z=x,y,z
  end
end
local function activate(n,rate,tier,band)
  tier=tier or 1;band=band or 1
  if n.rate~=rate or n.tier~=tier or n.band~=band then
    n.object:setEmitterDataBlock(emitterFor(rate,tier,band))
    n.rate=rate;n.tier=tier;n.band=band
  end
  if not n.active then n.object:setActive(true);n.active=true end
end
-- Sample the original COL spheres at the boat simulation rate. Each sphere
-- remembers its previous penetration; an already-wet hull can splash again
-- when it bounces back into the water. No transient tables on this path.
function M.physicsObserve(id,state,dt,knownSurface,hasKnownSurface,quietFragment)
  local g=groups[id]
  if not g then return end
  local p,f,r,u=state.pos,state.forward,state.right,state.up
  if quietFragment then
    for i=1,#g.impactNodes do
      local n=g.impactNodes[i]
      n.pulse=0
      n.pending=false
    end
  end
  local surface=hasKnownSurface and knownSurface or (not g.generic and state.debug.waterSurface)
  if g.generic and not hasKnownSurface then
    -- Probe the world-lowest COL extent, including inverted aircraft.
    local lowest=nil
    for i=1,#g.spheres do
      local sp=g.spheres[i]
      local z=p.z+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]-sp[4]
      lowest=lowest and min(lowest,z) or z
    end
    surface=terra.waterSurfaceAt(p.x,p.y,(lowest or p.z)-.06)
  end
  if not surface and not g.generic then
    -- The propeller can be dry during bow-first entry. Probe the bottom of
    -- the original hull instead so impacts are not tied to propeller contact.
    surface=terra.waterSurfaceAt(p.x,p.y,p.z+g.bottom-.1)
  end
  g.surface=surface
  local w=state.angVel or state.turnSpeed
  local velocity=state.vel or state.moveSpeed
  local vScale=state.vel and 1 or 30
  g.surfaceWet=false
  g.wetCount=0
  if g.generic then
    for j=1,SOURCE_COUNT do g.trails[j].index=nil end
  end
  for i=1,#g.spheres do
    local sp=g.spheres[i]
    local contact=g.contacts[i]
    contact.cooldown=max(0,contact.cooldown-dt)
    local lx,ly,lz,rad=sp[1],sp[2],sp[3],sp[4]
    local ax=r.x*lx+f.x*ly+u.x*lz
    local ay=r.y*lx+f.y*ly+u.y*lz
    local az=r.z*lx+f.z*ly+u.z*lz
    local x,y,z=p.x+ax,p.y+ay,p.z+az
    local bottom=z-rad
    local previous=contact.bottom
    contact.bottom=bottom
    if g.generic then
      -- Only geometry that actually straddles the surface may spray.
      -- Entirely underwater spheres are ineligible regardless of speed.
      contact.wet=surface and bottom<surface+.08 and z+rad>surface+.02 or false
      if contact.wet then
        g.surfaceWet=true
        g.wetCount=g.wetCount+1
      end
      if contact.wet then
        -- Prefer exterior COL spheres near the surface for movement spray.
        local score=(abs(lx)+abs(ly))*.15+rad*.2-abs(z-surface)*.6
        for j=1,SOURCE_COUNT do
          local slot=g.trails[j]
          if not slot.index or score>slot.score then
            for k=SOURCE_COUNT,j+1,-1 do
              g.trails[k].index=g.trails[k-1].index
              g.trails[k].score=g.trails[k-1].score
            end
            slot.index=i;slot.score=score
            break
          end
        end
      end
    end
    if not quietFragment and surface and previous and contact.cooldown==0 and
        bottom<surface+.08 and z+rad>surface+.02 and previous>bottom then
      -- Rigid body local vertical velocity includes rotation around its COM.
      local down=-(velocity.z+w.x*ay-w.y*ax)*vScale
      local entry=previous-bottom
      -- A buried sphere cannot create a new surface splash. Allow a shallow
      -- partial-submersion bounce, but not impacts from deep underwater.
      if down>.65 and entry>.015 and previous>surface-min(.12,rad*.25) then
        local strength=min(1,(down-.5)*.14+entry*.9)
        if strength>.10 then
          -- Choose a free node, never overwrite a pulse still emitting.
          local selected
          local impactCount=#g.impactNodes
          for j=1,impactCount do
            local index=(g.nextImpact+j-2)%impactCount+1
            local node=g.impactNodes[index]
            if node.pulse==0 then selected=index;break end
          end
          if selected then
            local node=g.impactNodes[selected]
            node.x,node.y,node.z=nil,nil,nil
            node.hitX,node.hitY,node.hitZ=x,y,surface+.06
            node.pulse=.065+strength*.095
            node.totalPulse=node.pulse
            node.pending=true
            local speed=sqrt(velocity.x*velocity.x+velocity.y*velocity.y)*vScale
            local sizeFactor=(g.generic and 1 or g.hullSize)*(.7+min(1.5,speed/13)*.65)
            node.impactBand=g.generic and 2 or sizeBand(sizeFactor*(.85+strength*.4))
            g.nextImpact=selected==impactCount and 1 or selected+1
            contact.cooldown=.40
          end
        end
      end
    end
  end
end
local paused=false
function M.setPaused(value)
  if paused==value then return end
  paused=value
  if not value then return end
  for _,g in pairs(groups) do
    for _,n in ipairs(g.sprayNodes) do stop(n) end
    for _,n in ipairs(g.impactNodes) do stop(n) end
  end
end
function M.present(id,pose,simDt)
  local g=groups[id]
  if not g then return end
  if simDt<=0 then M.setPaused(true);return end
  local p,f,r,u=pose.pos,pose.forward,pose.right,pose.up
  local surface=g.surface
  local speed=g.speed
  local cfg=settings.get()
  updateParticleSizes()
  -- Hull movement spray is independent of engine drive direction. Reverse
  -- produces hull spray but does not enable reverse propeller wash.
  local active=cfg.enabled and g.wet and surface and speed>1.15
  local rate=active and (speed>17 and 3 or speed>8 and 2 or 1) or nil
  local speedFactor=min(2.5,max(.32,speed/9))
  local band=g.generic and 2 or sizeBand(g.hullSize*(.65+min(1.65,speed/12)*.9))
  local elapsed=min(.1,simDt)
  local trailLength=cfg.trailLength*(g.generic and 1 or speedFactor)
  local travelSpeed=cfg.travelSpeed*(g.generic and 1 or speedFactor)
  local travel=trailLength>0 and g.travel or 0
  if trailLength>0 and travelSpeed>0 then
    travel=(travel+elapsed*travelSpeed)%trailLength
  end
  g.travel=travel
  -- Source locations follow the existing boat flank, stern and generic COL
  -- contact rules. Additional nodes repeat sources with staggered wake phases.
  for i,n in ipairs(g.sprayNodes) do
    local source=(i-1)%(SOURCE_COUNT+1)+1
    local slot=(source-1)%SOURCE_COUNT+1
    local isStern=source==SOURCE_COUNT+1
    local valid
    if isStern then
      -- Preserve stationary propeller wash: throttle, not forward boat speed,
      -- determines whether this source should emit.
      valid=cfg.enabled and not g.generic and g.wet and surface and g.propeller>.08 and g.throttle>.09
    else
      valid=rate and (not g.generic or g.trails[slot].index)
    end
    if valid then
      local lx,ly,lz
      local sprayRate=rate
      if isStern then
        lx,ly,lz=0,-g.rear*.75,g.bottom*.45
        sprayRate=g.throttle>.65 and 3 or g.throttle>.25 and 2 or 1
      elseif g.generic then
        local sp=g.spheres[g.trails[slot].index]
        lx,ly,lz=sp[1],sp[2],sp[3]
      else
        local side=slot<=3 and -1 or 1
        local section=(slot-1)%3
        lx,ly,lz=side*g.width*(.89-section*.14),
          (g.forwardSpeed<-.5 and -g.rear or g.front)*(.48+section*.19),g.bottom*.25
        if section==2 then sprayRate=max(1,rate-1) end
      end
      local x=p.x+r.x*lx+f.x*ly+u.x*lz
      local y=p.y+r.y*lx+f.y*ly+u.y*lz
      local z=p.z+r.z*lx+f.z*ly+u.z*lz
      local inSurfaceBand
      if g.generic then
        local radius=g.spheres[g.trails[slot].index][4]
        inSurfaceBand=(z-radius<surface+.08 and z+radius>surface+.02)
      else inSurfaceBand=abs(z-surface)<(isStern and 1.8 or 1.35) end
      if inSurfaceBand then
        -- Keep the emitted particles in world space as the origin travels
        -- rearward; the emitter snaps back to its source once each loop.
        local fraction=0
        if trailLength>0 then fraction=((travel/trailLength)+(i-1)/#g.sprayNodes)%1 end
        local offset=fraction*trailLength
        local fx,fy=f.x,f.y
        if g.generic or not isStern then
          -- Hull wakes follow world velocity. On reverse the wake travels
          -- forward from the hull, rather than continuing behind the stern.
          local vx,vy=g.vx,g.vy
          if vx and vy then
            local horizontal=sqrt(vx*vx+vy*vy)
            if horizontal>.5 then fx,fy=vx/horizontal,vy/horizontal end
          end
        end
        move(n,x-fx*offset,y-fy*offset,surface+.04)
        local tier=min(TIER_COUNT,math.floor(fraction*(TIER_COUNT-1)+.5)+1)
        activate(n,sprayRate,tier,isStern and 2 or band)
      else stop(n) end
    else stop(n) end
  end
  for i=1,#g.impactNodes do
    local n=g.impactNodes[i]
    if cfg.enabled and n.pulse>0 then
      -- Grow successive impact particles over the brief contact burst.
      if n.pending then
        move(n,n.hitX,n.hitY,n.hitZ)
        n.pending=false
      end
      local fraction=1-n.pulse/max(.001,n.totalPulse or n.pulse)
      local tier=min(TIER_COUNT,math.floor(fraction*(TIER_COUNT-1)+.5)+1)
      activate(n,4,tier,n.impactBand or 2)
      n.pulse=max(0,n.pulse-elapsed)
      if n.pulse==0 then stop(n) end
    else stop(n) end
  end
end
function M.vehicleWetFraction(id)
  local g=groups[id]
  if not g or not g.generic or not g.surfaceWet then return 0 end
  return g.wetCount/max(1,#g.spheres)
end
function M.destroy(nativeTeardown)
  for id in pairs(groups) do M.release(id) end
  if not nativeTeardown then
    for _,o in pairs(emitters) do delete(o) end
    if particles then for _,o in ipairs(particles) do delete(o) end end
    delete(nodeData)
  end
  if nodeData then particleTime.untrack(nodeData) end
  particles,emitters,nodeData=nil,{},nil
  ready=false;failure=nil
  appliedInner,appliedOuter,appliedOverall=nil,nil,nil
  particleTiers={}
end
return M
