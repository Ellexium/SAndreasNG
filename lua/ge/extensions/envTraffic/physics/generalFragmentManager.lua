-- V638: Detached prebuilt appendages become persistent registered GELua collision bodies.
-- Visuals and generated collision spheres belong to registered GELua bodies.
local M={}
local sharedSolver=require('envTraffic/physics/geRuntime')
local staticCOL=require('envTraffic/physics/staticWorldCOL')
local terra=require('envTraffic/bridge/terraEnvironment')
local groundContacts=require('envTraffic/physics/fleetGroundContacts')
local waterEffects=require('envTraffic/presentation/waterVehicleEffects')
local scrapeSfx=require('envTraffic/audio/scrapeSfx')
local collisionSfx=require('envTraffic/audio/collisionSfx')
local lod=require('envTraffic/presentation/lod')
local driverFocus=require('envTraffic/traffic/driverFocus')
local players,views={},{}
local idBase=91000000
local nextBodyId=0
local liveById={}
local preparedRows={}
local closureDefinitions=setmetatable({},{__mode="k"})
local fragmentSphereSamples=require("envTraffic/physics/fragmentSphereSamples")
local closureDynamics=require("envTraffic/manual/closureDynamics")
local heliPhysics=require("envTraffic/physics/heliPhysics")
local rotorDisc=require("envTraffic/physics/rotorDisc")
local empty={}
local stepDt=1/120

local bodies={}
local owner=nil
local elapsed=0
local maxLife=0 -- explicit Restore owns the lifetime; no automatic reattachment
local engine=nil
local lastError=nil
local showRockstarDebug=false
function M.setRockstarDebug(v) showRockstarDebug=v==true end
local function v(x,y,z) return {x=x or 0,y=y or 0,z=z or 0} end
local function neg(a) return v(-a.x,-a.y,-a.z) end
local function mul(a,n) return v(a.x*n,a.y*n,a.z*n) end
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function length(a) return math.sqrt(a.x*a.x+a.y*a.y+a.z*a.z) end
local function unit(a)
  local l=length(a)
  return l>1e-9 and mul(a,1/l) or v(0,0,1)
end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
-- Rotation quaternion for a right-handed local XYZ basis expressed as world
-- axis columns. DAE XYZ uses (-aircraft.right,-aircraft.forward,+up).
local function basisQuaternion(xaxis,yaxis,zaxis)
  local x,y,z=unit(xaxis),unit(yaxis),unit(zaxis)
  local m00,m01,m02=x.x,y.x,z.x
  local m10,m11,m12=x.y,y.y,z.y
  local m20,m21,m22=x.z,y.z,z.z
  local trace=m00+m11+m22
  local qx,qy,qz,qw
  if trace>0 then
    local s=math.sqrt(trace+1)*2
    qw=.25*s;qx=(m21-m12)/s;qy=(m02-m20)/s;qz=(m10-m01)/s
  elseif m00>m11 and m00>m22 then
    local s=math.sqrt(math.max(1e-12,1+m00-m11-m22))*2
    qw=(m21-m12)/s;qx=.25*s;qy=(m01+m10)/s;qz=(m02+m20)/s
  elseif m11>m22 then
    local s=math.sqrt(math.max(1e-12,1+m11-m00-m22))*2
    qw=(m02-m20)/s;qx=(m01+m10)/s;qy=.25*s;qz=(m12+m21)/s
  else
    local s=math.sqrt(math.max(1e-12,1+m22-m00-m11))*2
    qw=(m10-m01)/s;qx=(m02+m20)/s;qy=(m12+m21)/s;qz=.25*s
  end
  return {x=qx,y=qy,z=qz,w=qw}
end
local function rotate(q,a)
  local qv=v(q.x,q.y,q.z)
  local t=mul(cross(qv,a),2)
  return add(a,add(mul(t,q.w),cross(qv,t)))
end
-- Fragment bodies use the existing registered GELua collision protocol.
local function physics()
  if engine then return engine end
  engine={}
  function engine.createBodyFromParent(parent,spec,dormant)
    nextBodyId=nextBodyId+1
    local id=idBase+nextBodyId
    local q=spec.rotation
    local axes={rotate(q,v(1,0,0)),rotate(q,v(0,1,0)),rotate(q,v(0,0,1))}
    local definition=spec.definition
    local shapes=definition and definition.collision or {spheres={},faces={}}
    local hw,hh,front,rear=0,0,0,0
    if definition then
      hw,hh,front,rear=definition.halfWidth,definition.halfHeight,definition.frontExtent,definition.rearExtent
    else
      for _,sp in ipairs(spec.shapes) do
        local o=sp.offset or {0,0,0};local r=tonumber(sp.radius) or .1
        local x,y,z=o[1] or o.x or 0,o[2] or o.y or 0,o[3] or o.z or 0
        shapes.spheres[#shapes.spheres+1]={x,y,z,r}
        hw=math.max(hw,math.abs(x)+r)
        hh=math.max(hh,math.abs(z)+r)
        front=math.max(front,y+r);rear=math.max(rear,-y+r)
      end
    end
    local p=spec.position
    local vel=parent.linearVelocity or v()
    local angular=parent.angularVelocity or v()
    -- Parent angular velocity is world rad/s. Detachment inherits velocity
    -- at the fragment center, including the omega-cross-offset term.
    local offset=v(p.x-parent.position.x,p.y-parent.position.y,p.z-parent.position.z)
    local initial=add(vel,cross(angular,offset))
    local st={pos=v(p.x,p.y,p.z),right=axes[1],forward=axes[2],up=axes[3],
      moveSpeed=mul(initial,1/50),turnSpeed=mul(angular,1/50),centreOfMass=v(),
      mass=spec.mass or 30,elasticity=spec.restitution or .2,
      _envContactRestitution=spec.restitution or .2,
      _envContactFriction=spec.friction or .8,
      _envContactRollingResistance=.035}
    local radius=math.max(hw,hh,front,rear,.1)
    st.turnMass=math.max(1,st.mass*radius*radius*.7)
    local body={id=id,entityId=id,generation=id,serial=0,state=st,
      definition=definition or {collision=shapes,halfWidth=hw,halfHeight=hh,
        frontExtent=front,rearExtent=rear},shape=shapes,
      linearDamping=spec.linearDamping or .06,
      angularDamping=spec.angularDamping or .15,
      previous=nil,renderDirty=true,restTime=0,
      groundPicks={{contact={}},{contact={}},{contact={}},{contact={}}},
      waterKey='water_fragment_'..id,waterEffectsAge=0,waterPresentAge=0,waterCurrentAge=1,
      accumulatedDt=0,fullRateFor=0,contactBuffer=staticCOL.newContactBuffer()}
    body.renderPosition=v()
    body.collisionRow={entityId=id,generation=id,definition=body.definition,state=st,
      visualPose=st,isHelicopter=true,fragment=true,wheelSupport=0,serial=0,dormant=dormant==true}
    if not dormant then liveById[id]=body end
    return id,body
  end
  function engine.destroyBody(id,prepared)
    local body=prepared or liveById[id]
    if body then
      if body.waterEffectsReady then waterEffects.release('fragment',id) end
      if body.scrapeKey then scrapeSfx.remove(body.scrapeKey) end
    end
    liveById[id]=nil
    return true
  end
  return engine
end

-- Packet geometry is owned per fragment. The shared worker resolves fragment
-- pairs, other GELua vehicles and native Atlas bodies using these same IDs.
-- A detached structural part owns its pose and collision spheres. VFX may
-- read this state without advancing worker serials or changing body ownership.
function M.getDestructionVfxTarget(id)
  local body=liveById[id]
  if not body then return nil end
  return body.state,body.shape,body.generation
end

function M.eachGrabBody(visit,camera,radiusSq)
  for _,body in pairs(liveById) do
    if not body.vluaGrabScope or (camera and not lod.isFar(body.state.pos,camera,radiusSq)) then
      visit(body,body.state,body.shape)
    end
  end
end
function M.grabPose(body,activationSerial)
  if liveById[body.id]==body and body.activationSerial==activationSerial then
    return body.state,body.shape
  end
end

function M.isDetachedBody(id)
  return liveById[id]~=nil
end
function M.isWaterWet(id)
  local body=liveById[id]
  return body and body.waterWet==true or false
end

function M.appendCollisionBodies(rows)
  for _,body in pairs(liveById) do
    body.serial=body.serial+1
    local row=body.collisionRow
    row.serial=body.serial
    row.sleeping=body.asleep==true
    rows[#rows+1]=row
  end
  return rows
end
function M.hasLiveBodies() return next(liveById)~=nil end
function M.getPreparedCollisionRows() return preparedRows end
function M.applyCollisionResponse(id,generation,seq,dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts)
  local body=liveById[tonumber(id)]
  if not body or generation~=body.generation or seq>body.serial or seq<body.serial-45 or seq<(body.activationSerial or 0) then return false end
  local st=body.state
  local mv,tv,p=st.moveSpeed,st.turnSpeed,st.pos
  mv.x=mv.x+(dvx or 0);mv.y=mv.y+(dvy or 0);mv.z=mv.z+(dvz or 0)
  tv.x=tv.x+(dtx or 0);tv.y=tv.y+(dty or 0);tv.z=tv.z+(dtz or 0)
  p.x=p.x+(dpx or 0);p.y=p.y+(dpy or 0);p.z=p.z+(dpz or 0)
  -- Zero impulse reports do not repeatedly reawaken settled debris.
  local moved=math.abs(dvx or 0)+math.abs(dvy or 0)+math.abs(dvz or 0)
    +math.abs(dtx or 0)+math.abs(dty or 0)+math.abs(dtz or 0)
    +math.abs(dpx or 0)+math.abs(dpy or 0)+math.abs(dpz or 0)
  if moved>1e-7 then
    if body.asleep then body.previous=nil end
    body.asleep=false
    body.restTime=0
    body.supportX=nil
    body.staticSupport=nil
    body.fullRateFor=body.scrapeKey and .6 or .15
    body.accumulatedDt=0
    body.renderDirty=true
  end
  return true
end
function M.explosionContact(blast)
  if blast.fragmentStrength==0 and blast.fireRadius==0 then return end
  for id,body in pairs(liveById) do
    if not blast.hit[id] or (blast.fireRadius>0 and not blast.fireHit[id]) then
      local st=body.state
      local px,py,pz=st.pos.x-blast.x,st.pos.y-blast.y,st.pos.z-blast.z
      local nearest=math.huge
      local r,f,u=st.right,st.forward,st.up
      for _,sp in ipairs(body.shape.spheres) do
        local x=px+r.x*sp[1]+f.x*sp[2]+u.x*sp[3]
        local y=py+r.y*sp[1]+f.y*sp[2]+u.y*sp[3]
        local z=pz+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]
        local d=math.sqrt(x*x+y*y+z*z)-sp[4]
        if d<nearest then nearest=d end
      end
      local dist=math.max(0,nearest)
      if dist<=blast.radius and dist<=blast.maxRadius then
        if blast.fireRadius>0 and dist<=blast.fireRadius and not blast.fireHit[id] then
          blast.fireHit[id]=true
          blast.ignite(st.pos,{kind='fragment',id=id})
        end
        if blast.fragmentStrength>0 and not blast.hit[id] then
          local len=math.sqrt(px*px+py*py+pz*pz)
          if len<0.001 then px,py,pz=0,0,1;len=1 end
          local strength=blast.impulse*blast.fragmentStrength*(1-dist/blast.maxRadius)^blast.falloff
          local impulse=strength/(math.max(1,st.mass)*50*len)
          local axisX,axisY=-py,px
          local axisLen=math.sqrt(axisX*axisX+axisY*axisY)
          local turn=axisLen>0.001 and blast.cogBias*strength/(math.max(1,st.mass)*50)*.6/axisLen or 0
          if M.applyCollisionResponse(id,body.generation,body.serial,
              px*impulse,py*impulse,pz*impulse+blast.upBias*strength/(math.max(1,st.mass)*50),
              axisX*turn,axisY*turn,0,0,0,0,0,nil) then
            blast.hit[id]=true
          end
        end
      end
    end
  end
end

local detached={}
-- Independent ownership for every GELua aircraft. The current-context locals
-- are rebound at API boundaries; render/update iterate every retained owner.
local contexts={}
local function activate(instance)
  local ctx=contexts[instance]
  if not ctx then
    ctx={owner=instance,bodies={},detached={},elapsed=0,prepared={},byMesh={},plans={},gearPlans={},batchDepth=0,staged={},tailCuts={},disabledSpheres={},disabledFaces={},snapshots={{},{}},snapshotIndex=1}
    contexts[instance]=ctx
  end
  owner=ctx.owner;bodies=ctx.bodies;detached=ctx.detached;elapsed=ctx.elapsed
  return ctx
end
local function persist(ctx)
  ctx.owner=owner;ctx.bodies=bodies;ctx.detached=detached;ctx.elapsed=elapsed
end
local function clear(t) for k in pairs(t) do t[k]=nil end end
local function applyDetached()
  if not owner then return end
  local ctx=contexts[owner]
  local snapshot=ctx.snapshots[ctx.snapshotIndex]
  ctx.snapshotIndex=3-ctx.snapshotIndex
  clear(snapshot)
  for name,active in pairs(detached) do snapshot[name]=active end
  if owner.setDetachedAircraftParts then owner.setDetachedAircraftParts(snapshot) end
  if owner.setDisabledRockstarPrimitives then
    local disabledSpheres,disabledFaces=ctx.disabledSpheres,ctx.disabledFaces
    clear(disabledSpheres);clear(disabledFaces)
    for _,b in ipairs(bodies) do
      for _,sp in ipairs(b.rockstar or empty) do disabledSpheres[sp.index]=true end
      for _,face in ipairs(b.rockstarFaces or empty) do disabledFaces[face.index]=true end
    end
    owner.setDisabledRockstarPrimitives(disabledSpheres,disabledFaces)
  end
  ctx.detachedWithChildren=snapshot
end
local function commit(ctx)
  if ctx.batchDepth>0 then return end
  if ctx.dirty then
    applyDetached();ctx.dirty=false
    local fire=require('envTraffic/presentation/destructionVfx')
    fire.transferDetachedSpheres(owner.getInstanceId(),ctx.staged)
    for _,cut in ipairs(ctx.tailCuts) do fire.igniteAircraftTailJunction(owner.getInstanceId(),cut) end
    clear(ctx.staged);clear(ctx.tailCuts)
  end
end
function M.beginBatch(instance)
  local ctx=contexts[instance]
  if ctx then ctx.batchDepth=ctx.batchDepth+1 end
end
function M.endBatch(instance)
  local ctx=contexts[instance]
  if not ctx then return end
  activate(instance)
  ctx.batchDepth=ctx.batchDepth-1
  commit(ctx)
end
function M.reapplyDetached(instance)
  local ctx=contexts[instance]
  if not ctx then return end
  activate(instance)
  applyDetached()
  persist(ctx)
end
function M.detachedNames(instance)
  local ctx=instance and contexts[instance]
  return ctx and ctx.detached or empty
end
local function deactivateBody(b)
  local body=b.body
  if not body then physics().destroyBody(b.id);return end
  liveById[b.id]=nil
  body.collisionRow.dormant=true
  if body.scrapeKey then scrapeSfx.remove(body.scrapeKey);body.scrapeKey=nil end
  require('envTraffic/presentation/destructionVfx').extinguishVehicle('fragment',body.id)
  if body.waterEffectsReady then waterEffects.deactivate('fragment',body.id,body.shape) end
  body.asleep=false;body.restTime=0;body.supportX=nil;body.staticSupport=nil
  body.previous=nil;body.waterWet=false;body.waterCheck=0;body.waterProbeAge=nil
  body.waterProbeX=nil;body.waterProbeY=nil;body.waterSurface=nil;body.waterCurrentAge=1
  body.waterWaveIndex=nil;body.waterWaveRevision=nil;body.waterMean=nil;body.waterWaveBound=nil
  body.waterEffectsAge=0;body.waterPresentAge=0
  body.accumulatedDt=0;body.fullRateFor=0
end
local function release(ctx,permanent)
  for _,b in ipairs(bodies) do
    deactivateBody(b)
    if ctx.car then
      b.mesh=nil
      if b.overlays then clear(b.overlays) end
    end
  end
  if ctx.car then
    for _,plan in pairs(ctx.plans) do
      local plate=plan.plateOverlay
      if plate then
        plate.plateRecord=nil;plate.axes=nil
        plate.axesStorage[1],plate.axesStorage[2],plate.axesStorage[3]=false,false,false
      end
    end
  end
  clear(bodies);clear(detached);clear(ctx.staged);clear(ctx.tailCuts)
  ctx.batchDepth=0;ctx.dirty=false;elapsed=0
  if not permanent then
    if owner.setDetachedAircraftParts then applyDetached() end
    if owner.restoreBrokenAircraftGear then owner.restoreBrokenAircraftGear() end
    if ctx.rotors and ctx.rotors.main then owner.setMainRotorDetached(false) end
  end
  if permanent then
    for _,b in ipairs(ctx.prepared) do
      physics().destroyBody(b.id,b.body)
      for i=#preparedRows,1,-1 do if preparedRows[i]==b.body.collisionRow then table.remove(preparedRows,i);break end end
    end
  end
  persist(ctx)
end
function M.setMissionDormant(instance,value)
  local ctx=contexts[instance]
  if not ctx then return end
  if value then
    local saved={}
    for _,record in ipairs(ctx.bodies) do
      local body=record.body
      if liveById[body.id] then
        local visible={}
        local function hide(obj)
          if obj and not obj:isHidden() then
            visible[#visible+1]=obj:getName();obj:setHidden(true)
          end
        end
        hide(record.mesh)
        for _,overlay in ipairs(record.overlays or empty) do
          hide(overlay.plateRecord and overlay.plateRecord.actor or overlay.mesh)
        end
        saved[#saved+1]={body=body,visible=visible}
        liveById[body.id]=nil
        body.collisionRow.dormant=true
        if body.scrapeKey then scrapeSfx.remove(body.scrapeKey) end
        waterEffects.suspend('fragment',body.id)
        require('envTraffic/presentation/destructionVfx').extinguishVehicle('fragment',body.id)
      end
    end
    ctx.missionBodies=saved
  else
    for _,row in ipairs(ctx.missionBodies) do
      local body=row.body
      body.activationSerial=body.serial+1
      body.collisionRow.dormant=false
      liveById[body.id]=body
      for _,name in ipairs(row.visible) do
        local obj=scenetree.findObject(name)
        if obj then obj:setHidden(false) end
      end
    end
    ctx.missionBodies=nil
  end
end


function M.reset(instance,permanent)
  if instance then
    local ctx=contexts[instance]
    if ctx then
      activate(instance);release(ctx,permanent)
      if permanent then contexts[instance]=nil end
    end
  else
    for key,ctx in pairs(contexts) do activate(key);release(ctx,true);contexts[key]=nil end
  end
  owner=nil;bodies={};detached={};elapsed=0;lastError=nil
  return true
end
function M.status(instance)
  local ctx=instance and contexts[instance]
  local total=0
  for _,entry in pairs(contexts) do total=total+#entry.bodies end
  return {active=ctx~=nil and #ctx.bodies>0,count=ctx and #ctx.bodies or 0,totalCount=total,
    elapsed=ctx and ctx.elapsed or 0,maxLife=maxLife,
    chassisOwner='GELua',engine='registeredGELuaAtlasBody',error=lastError}
end
local function duplicatesSupport(sample,supports)
  for _,sp in ipairs(supports) do
    if sample.radius<=sp.radius*1.5 then
      local dx,dy,dz=sample.x-sp.x,sample.y-sp.y,sample.z-sp.z
      local d=math.min(sample.radius,sp.radius)*.4
      if dx*dx+dy*dy+dz*dz<=d*d then return true end
    end
  end
  return false
end
local function makeBody(lp,instance,part,samples,pose,velocity,angular,rockstar,rockstarFaces)
  local pivot=v(part.center[1],part.center[2],part.center[3])
  local mesh,prebuilt,meshPivot
  if part.mesh then
    mesh,prebuilt,meshPivot=part.mesh,true,part.pivot
  else
    mesh,prebuilt,meshPivot=instance.createFragmentExperimentMesh(part.raw,pivot)
  end
  if meshPivot then pivot=v(meshPivot.x,meshPivot.y,meshPivot.z) end
  if not mesh or not prebuilt then
    return nil,'Structural mesh was not part of the aircraft at spawn: '..part.name
  end
  local axesX,axesY,axesZ=neg(pose.right),neg(pose.forward),pose.up
  local rot=basisQuaternion(axesX,axesY,axesZ)
  local position=add(pose.pos,add(mul(axesX,pivot.x),add(mul(axesY,pivot.y),mul(axesZ,pivot.z))))
  local shapes={}
  local supports=not part.noSupports and instance.getRigidUndersideSupports and instance.getRigidUndersideSupports(part.name) or {}
  local allSamples={}
  for _,sample in ipairs(samples) do allSamples[#allSamples+1]=sample end
  local stride=math.max(1,math.ceil(#allSamples/math.max(1,24-#supports)))
  for i=1,#allSamples,stride do
    local sample=allSamples[i]
    if not duplicatesSupport(sample,supports) then
      shapes[#shapes+1]={type='sphere',offset={sample.x-pivot.x,sample.y-pivot.y,sample.z-pivot.z},radius=sample.radius}
    end
  end
  for _,sp in ipairs(supports) do
    shapes[#shapes+1]={type='sphere',offset={sp.x-pivot.x,sp.y-pivot.y,sp.z-pivot.z},radius=sp.radius}
  end
  local mass=math.max(12,math.min(800,#allSamples*9))
  local parent={position=pose.pos,rotation=rot,
    linearVelocity=velocity or v(0,0,0),angularVelocity=angular or v(0,0,0)}
  local spec={position=position,rotation=rot,shapes=shapes,mass=mass,
    friction=.8,restitution=.24,angularDamping=.15,linearDamping=.06,
    tag='envTraffic_debris_'..tostring(part.name)}
  local ok,id,body=pcall(lp.createBodyFromParent,parent,spec,true)
  if not ok or type(id)~='number' then
    return nil,'GELua fragment body rejected '..part.name..': '..tostring(id)
  end
  -- The aircraft already displays this very same mesh in the correct pose.
  -- Never place/recreate/teleport it during ownership transfer. The first
  -- GELua render updates its existing transform after simulation.
  return {id=id,body=body,mesh=mesh,kind=part.name,pivot=pivot,shapes=shapes,
    rockstar=rockstar or {},rockstarFaces=rockstarFaces or {}}
end
local function structuralRoot(name,kind)
  name=tostring(name or ''):lower()
  if kind=='helicopter' and (name:match('^main_fuselage_island_%d+$')
      or name:match('^door_.*_ok$') or name=='boot_ok') then return true end
  if name:find('chassis',1,true) or name:find('fuselage',1,true) or name:find('body',1,true) then return false end
  return name:find('wing',1,true) or name:find('tail',1,true)
    or name:find('stabil',1,true) or name:find('fin',1,true)
    or name:find('pontoon',1,true) or name:find('float_',1,true)
end
local function detachable(name,kind,instance)
  name=tostring(name or ''):lower()
  if kind=='plane' and instance and instance.isAircraftAileronPart
      and instance.isAircraftAileronPart(name) then return true end
  return structuralRoot(name,kind) or (kind=='plane' and (name:match('^gear[_%-]') or name=='misc_a' or name=='misc_b')) or name:find('aileron',1,true)
    or name:find('elevator',1,true) or name:find('rudder',1,true)
    or name:find('flap',1,true) or name:find('static_prop',1,true)
    or name:find('propeller',1,true)
end
-- All geometry and body storage is created during aircraft construction.
local function retain(ctx,record)
  ctx.prepared[#ctx.prepared+1]=record
  record.context=ctx
  record.grabBase=ctx.nextGrabIndex or 1000000
  ctx.nextGrabIndex=record.grabBase+#record.body.shape.spheres
  local extentSq,scanRadiusSq=0,0
  local off=record.meshOffset
  for _,sp in ipairs(record.body.shape.spheres) do
    local x,y,z=sp[1],sp[2],sp[3]
    extentSq=math.max(extentSq,x*x+y*y+z*z)
    if off then x,y,z=x-off.x,y-off.y,z-off.z end
    scanRadiusSq=math.max(scanRadiusSq,x*x+y*y+z*z)
  end
  record.grabExtent=math.sqrt(extentSq)
  record.grabScanRadiusSq=scanRadiusSq
  if record.mesh then ctx.byMesh[record.mesh]=record end
  local body=record.body
  body.owner=ctx.owner
  body.vluaGrabScope=ctx.vluaGrabScope
  body.ownerId=ctx.owner.getInstanceId and ctx.owner.getInstanceId()
  body.record=record
  preparedRows[#preparedRows+1]=body.collisionRow
  if body.ownerId then
    body.waterEffectsReady=waterEffects.prepare('fragment',body.id,body.shape)==true
    body.waterState={pos=body.state.pos,right=body.state.right,forward=body.state.forward,up=body.state.up,vel=v(),angVel=v()}
  end
  staticCOL.prepareShape(body.shape)
  body.previousStorage=staticCOL.snapshotPose(body.state)
  body.staticSupportStorage={}
  return record
end
local function activateBody(record,source,x,y,z,extraX,extraY,extraZ,omegaX,omegaY,omegaZ)
  local body=record.body
  if liveById[body.id] then return false end
  local st=body.state
  local pose=source.pose
  local center=record.center or record.pivot
  local dx=-pose.right.x*center.x-pose.forward.x*center.y+pose.up.x*center.z
  local dy=-pose.right.y*center.x-pose.forward.y*center.y+pose.up.y*center.z
  local dz=-pose.right.z*center.x-pose.forward.z*center.y+pose.up.z*center.z
  st.pos.x,st.pos.y,st.pos.z=pose.pos.x+dx,pose.pos.y+dy,pose.pos.z+dz
  local r,f,u=st.right,st.forward,st.up
  r.x,r.y,r.z=x.x,x.y,x.z;f.x,f.y,f.z=y.x,y.y,y.z;u.x,u.y,u.z=z.x,z.y,z.z
  local vel,ang=source.velocity,source.angularVelocity
  local ax,ay,az=ang.x+(omegaX or 0),ang.y+(omegaY or 0),ang.z+(omegaZ or 0)
  st.moveSpeed.x=(vel.x+(extraX or 0)+ang.y*dz-ang.z*dy)/50
  st.moveSpeed.y=(vel.y+(extraY or 0)+ang.z*dx-ang.x*dz)/50
  st.moveSpeed.z=(vel.z+(extraZ or 0)+ang.x*dy-ang.y*dx)/50
  st.turnSpeed.x,st.turnSpeed.y,st.turnSpeed.z=ax/50,ay/50,az/50
  body.serial=body.serial+1;body.activationSerial=body.serial
  body.renderDirty=true;body.collisionRow.dormant=false
  liveById[body.id]=body
  return true
end
local function stage(ctx,record,name,root,tag,source,x,y,z)
  if not activateBody(record,source,x,y,z) then return false end
  record.kind=tag or name;record.partName=tag and name or nil
  record.assemblyRoot=root
  bodies[#bodies+1]=record;detached[name]=true
  ctx.staged[#ctx.staged+1]=record;ctx.dirty=true
  return true
end
local function prepareRotor(ctx,visual,kind,source)
  if not visual then return end
  local hub,spec=visual.pivot,visual.spec
  local r=spec.radius
  local tail=kind=='tail'
  local shapes=rotorDisc.fragmentShapes(spec,tail)
  local id,body=physics().createBodyFromParent({position=source.pose.pos},
    {position=source.pose.pos,rotation={x=0,y=0,z=0,w=1},shapes=shapes,
      mass=tail and math.max(3,math.min(45,12*r)) or math.max(25,math.min(400,30*r)),
      friction=.65,restitution=.22,linearDamping=.055,angularDamping=.18},true)
  local name=tail and 'tailRotor' or 'mainRotor'
  local record=retain(ctx,{id=id,body=body,mesh=visual.mesh,pivot=hub,kind=name,shapes=shapes,
    rotorKind=kind,rotorParent=visual.parent,grabFailure=tail and name or 'rotor'})
  ctx.rotors[kind]=record
  return record
end
local function stageRotor(ctx,record,root,violent,grabTear)
  if liveById[record.id] then return false end
  local state=ctx.owner.getGrabPhysicsState()
  local source={pose=state,velocity=state.vel,angularVelocity=state.angVel}
  local _,x,y,z,axis=heliPhysics.rotorFrame(state,record.pivot,record.rotorKind)
  local spin=heliPhysics.rotorSpeed(state,record.rotorKind)
  local launch,side=0,0
  if not grabTear and record.rotorKind=='main' then launch,side=violent and 7 or 2,violent and 4 or 1 end
  local u,r=state.up,state.right
  activateBody(record,source,x,y,z,u.x*launch+r.x*side,u.y*launch+r.y*side,u.z*launch+r.z*side,axis.x*spin,axis.y*spin,axis.z*spin)
  record.assemblyRoot=root
  bodies[#bodies+1]=record;detached[record.kind]=true;ctx.dirty=true
  if record.rotorKind=='main' then ctx.owner.setMainRotorDetached(true) end
  state.rotary[record.rotorKind].omega=0
  return true
end
function M.detachRotor(instance,kind,violent,grabTear)
  local ctx=contexts[instance]
  local record=ctx and ctx.rotors and ctx.rotors[kind]
  if not record or liveById[record.id] then return false,'Rotor already detached or unavailable' end
  activate(instance)
  stageRotor(ctx,record,nil,violent,grabTear)
  commit(ctx)
  local pos=record.body.state.pos
  collisionSfx.detached(instance.getGrabPhysicsState(),pos.x,pos.y,pos.z)
  return true,record.id
end
local function indexRows(rows)
  local result={}
  for _,row in ipairs(rows or empty) do
    local list=result[row.name]
    if not list then list={};result[row.name]=list end
    list[#list+1]=row
  end
  return result
end
local function axes(ctx,pose)
  local x,y=ctx.axisX,ctx.axisY
  x.x,x.y,x.z=-pose.right.x,-pose.right.y,-pose.right.z
  y.x,y.y,y.z=-pose.forward.x,-pose.forward.y,-pose.forward.z
  return x,y,pose.up
end
function M.prepareAircraft(instance,kind,source,parts,generated,ownership,faceOwnership)
  local ctx=activate(instance)
  ctx.axisX=v();ctx.axisY=v();ctx.aircraftKind=kind
  local samplesByName=indexRows(generated.metadata)
  local spheresByName,facesByName=indexRows(ownership),indexRows(faceOwnership)
  local function make(piece,samples,claim)
    local record=ctx.byMesh[piece.mesh]
    if record then return record end
    local b,why=makeBody(physics(),instance,piece,samples,source.pose,source.velocity,source.angularVelocity,
      claim and spheresByName[piece.name] or nil,claim and facesByName[piece.name] or nil)
    if not b then error(why) end
    return retain(ctx,b)
  end
  -- First prepare every independently detachable root, then resolve shared dependent meshes.
  for _,part in ipairs(parts) do
    local name=part.name
    if detachable(name,kind,instance) and instance.canDetachAircraftPart(name) then
      local mesh,prebuilt,pivot=instance.createFragmentExperimentMesh(part,v(part.center[1],part.center[2],part.center[3]))
      if mesh and prebuilt then
        local samples=samplesByName[name] or empty
        local isDoor=name:lower():match('^door') or name:lower()=='boot_ok'
        if not isDoor or #samples>=2 then
          if #samples==0 then
            local h,c=part.halfExtents,part.center
            samples={{x=c[1],y=c[2],z=c[3],radius=math.max(.09,math.min(.55,math.min(h[1],h[2],h[3])*.8+.08))}}
          end
          local record=make({name=name,mesh=mesh,pivot=pivot,center=part.center},samples,true)
          local lower=name:lower()
          local tail=lower:find('tail',1,true) or lower:find('stabil',1,true) or lower:find('rudder',1,true) or lower:find('fin',1,true)
          ctx.plans[name]={root=record,entries={{name=name,record=record}},center=part.center,cut=tail and v() or nil}
          record.grabFailure=name;record.grabRoot=record
        end
      end
    end
  end
  if kind=='helicopter' then
    ctx.rotors={}
    prepareRotor(ctx,instance.getMainRotorFragment(),'main',source)
    local tail=prepareRotor(ctx,instance.getTailRotorFragment(),'tail',source)
    local plan=tail and ctx.plans[tail.rotorParent]
    if plan then plan.entries[#plan.entries+1]={name=tail.kind,record=tail} end
  end
  for _,part in ipairs(parts) do
    local name=part.name
    local plan=ctx.plans[name]
    if plan then
    local seen={[plan.root.mesh]=true};local claimed={[name]=true}
    for _,child in ipairs(instance.getFragmentDependentMeshes(name)) do
      if child.mesh and not seen[child.mesh] then
        assert(child.name and child.pivot,'Dependent render mesh lacks identity or pivot')
        seen[child.mesh]=true
        local claim=not claimed[child.name];claimed[child.name]=true
        local pivot=child.pivot
        local samples=claim and samplesByName[child.name] or nil
        if not samples or #samples==0 then samples={{x=pivot.x,y=pivot.y,z=pivot.z,radius=.15}} end
        local record=make({name=child.name,mesh=child.mesh,pivot=pivot,center={pivot.x,pivot.y,pivot.z},noSupports=not claim},samples,claim)
        plan.entries[#plan.entries+1]={name=child.name,record=record}
        if not record.grabRoot then record.grabRoot=plan.root end
      end
    end
  end
    end
  -- Gear-only meshes use the original weighted center and silhouette.
  for slot=1,4 do
    local plan={tag='landingGear_'..slot,entries={}}
    for j,row in ipairs(instance.getAircraftGearFragmentMeshes(slot)) do
      if row.mesh and row.pivot then
        local record=ctx.byMesh[row.mesh]
        if not record then
          local pivot=row.pivot
          local raw=samplesByName[row.name] or empty
          local center=v(pivot.x,pivot.y,pivot.z)
          if #raw>0 then
            local weight=0;center=v()
            for _,sp in ipairs(raw) do
              local w=math.max(.001,sp.radius)^3
              center.x=center.x+sp.x*w;center.y=center.y+sp.y*w;center.z=center.z+sp.z*w;weight=weight+w
            end
            center=mul(center,1/weight)
          end
          local shapes={}
          local supports=instance.getRigidUndersideSupports(row.name)
          local stride=math.max(1,math.ceil(#raw/math.max(1,24-#supports)))
          for k=1,#raw,stride do local sp=raw[k]
            if not duplicatesSupport(sp,supports) then shapes[#shapes+1]={type='sphere',offset={sp.x-center.x,sp.y-center.y,sp.z-center.z},radius=sp.radius} end
          end
          for _,sp in ipairs(supports) do shapes[#shapes+1]={type='sphere',offset={sp.x-center.x,sp.y-center.y,sp.z-center.z},radius=sp.radius} end
          if #shapes==0 then shapes[1]={type='sphere',offset={0,0,0},radius=j==1 and .22 or .13} end
          local id,body=physics().createBodyFromParent({position=source.pose.pos},
            {position=source.pose.pos,rotation={x=0,y=0,z=0,w=1},shapes=shapes,
              mass=#raw>0 and math.max(12,math.min(800,#raw*9)) or (j==1 and 24 or 12),friction=.8,restitution=#raw>0 and .24 or .15},true)
          record=retain(ctx,{id=id,body=body,mesh=row.mesh,pivot=pivot,center=center,
            meshOffset=v(pivot.x-center.x,pivot.y-center.y,pivot.z-center.z),shapes=shapes,
            rockstar=spheresByName[row.name] or {},rockstarFaces=facesByName[row.name] or {}})
        end
        plan.entries[#plan.entries+1]={name=row.name,record=record}
      if not record.grabGear then
        plan.grabRoot=plan.grabRoot or record
        record.grabRoot=plan.grabRoot;plan.grabRoot.grabFailure=slot;record.grabGear=true
      end
      end
    end
    ctx.gearPlans[slot]=plan
  end
  return true
end
function M.detachPart(instance,kind,source,name)
  local ctx=contexts[instance]
  local plan=ctx and ctx.plans[name]
  if not plan then return false,'No prepared detachable mesh: '..name end
  activate(instance)
  if detached[name] or liveById[plan.root.id] then return false,'Already detached: '..name end
  local x,y,z=axes(ctx,source.pose)
  for i,entry in ipairs(plan.entries) do
    if not liveById[entry.record.id] then
      if entry.record.rotorKind then stageRotor(ctx,entry.record,name,false,true)
      else stage(ctx,entry.record,entry.name,i>1 and name or nil,nil,source,x,y,z) end
    end
  end
  if plan.cut then
    local c,p=plan.center,source.pose
    local cut=plan.cut
    cut.x=p.pos.x-p.right.x*c[1]-p.forward.x*c[2]+p.up.x*c[3]
    cut.y=p.pos.y-p.right.y*c[1]-p.forward.y*c[2]+p.up.y*c[3]
    cut.z=p.pos.z-p.right.z*c[1]-p.forward.z*c[2]+p.up.z*c[3]
    ctx.tailCuts[#ctx.tailCuts+1]=cut
  end
  commit(ctx)
  local pos=plan.root.body.state.pos
  collisionSfx.detached(instance.getGrabPhysicsState(),pos.x,pos.y,pos.z)
  lastError=nil
  return true,#bodies
end
-- Prepared car panels share immutable collision definitions by vehicle hybrid.
-- The selected lamp PM and cosmetic pose are runtime values, not shape inputs.
local zero=v()
local identity={x=0,y=0,z=0,w=1}
local lampShape={{type='sphere',offset={0,0,0},radius=.08}}
local lampDefinition
local function prepareClosureBody(ctx,name,definition,shapes,mass,friction,restitution,center)
  local id,body=physics().createBodyFromParent({position=zero,linearVelocity=zero,angularVelocity=zero},
    {position=zero,rotation=identity,definition=definition,shapes=shapes,mass=mass,
      friction=friction,restitution=restitution,angularDamping=center and .22 or .15,
      linearDamping=center and .08 or .06},true)
  return retain(ctx,{id=id,body=body,kind=name,meshOffset=center and neg(center) or v(),rockstar=empty,rockstarFaces=empty})
end
function M.prepareCar(instance,car,renderer,sensors,withOverlays,swing,releaseGrab,tearGrab,vluaGrabScope)
  local ctx=activate(instance)
  ctx.vluaGrabScope=vluaGrabScope
  if ctx.car~=car then ctx.chassisSurface=nil end
  ctx.car=car
  ctx.carRenderer=renderer
  ctx.grabSwing,ctx.releaseGrab,ctx.tearGrab=swing,releaseGrab,tearGrab
  local hybrid=car.vehicleDef.hybrid
  local defs=closureDefinitions[hybrid]
  if not defs then defs={};closureDefinitions[hybrid]=defs end
  local hinges=hybrid.closureHinges or hybrid.doorHinges or empty
  local removable=require("envTraffic/presentation/closureProcedural").isRemovableFixedPanel
  local closureType=require("envTraffic/config/damagedPartsSettings").closureType
  for name,part in pairs(renderer.parts) do
    local entry=sensors.parts[name]
    if entry and part.objs.dam and (hinges[name] or removable(name)) then
      local def=defs[name]
      local shapes
      if not def then
        local p=part.pivot
        local samples=fragmentSphereSamples.fromHullState(entry.states.dam or entry.states.ok)
        if samples and #samples>0 then
          local center=v()
          for _,sp in ipairs(samples) do
            center.x=center.x+sp.x-p.x;center.y=center.y+sp.y-p.y;center.z=center.z+sp.z-p.z
          end
          center.x=center.x/#samples;center.y=center.y/#samples;center.z=center.z/#samples
          shapes={}
          for i,sp in ipairs(samples) do shapes[i]={offset={sp.x-p.x-center.x,sp.y-p.y-center.y,sp.z-p.z-center.z},radius=sp.radius} end
          def={center=center,mass=math.max(8,math.min(65,#samples*2.5))}
          defs[name]=def
        end
      end
      if def then
        local root=prepareClosureBody(ctx,'closure_'..name,def.definition,shapes,def.mass,.85,.18,def.center)
        def.definition=root.body.definition
        local plan={root=root,center=def.center,pivot=part.pivot,part=part,children={},x=v(),y=v(),z=v(),name=name}
        root.grabPlan=plan;root.grabRoot=root;root.grabFailure=name
        plan.atlasDefinition=def
        plan.atlasIntactState=entry.states.ok
        plan.hinge=swing and swing.prepared[name]
        local prefix="closure_"..closureType(name).."_"
        root.grabEnabledKey=prefix.."enabled"
        if plan.hinge then root.grabHingeKey=prefix.."hinge" end
        if withOverlays then
          root.overlays={}
          root.overlayWorld=v();root.overlayX=v();root.overlayY=v();root.overlayZ=v()
          plan.plateOverlay={offset=v(),axesStorage={false,false,false}}
        end
        for _,lamp in ipairs(part.lamps) do
          if lamp.variant=='dam' then
            local child=prepareClosureBody(ctx,'closure_attachment_'..name,lampDefinition,lampShape,8,.8,.2)
            lampDefinition=child.body.definition
            plan.children[#plan.children+1]={lamp=lamp,record=child}
          end
        end
        ctx.plans[name]=plan
      end
    end
  end
  ctx.atlasPlans,ctx.atlasGeometry,ctx.atlasFrames=nil,nil,nil
  local ok,why=pcall(require('envTraffic/physics/explosionBody').prepareDestruction)
  if not ok then log('W','EnvTrafficCarFragments',tostring(why)) end
  return true
end
function M.closurePlan(instance,name)
  local ctx=contexts[instance]
  return ctx and ctx.plans[name]
end
local function writeVec(o,x,y,z) o.x,o.y,o.z=x,y,z end
local function activateClosureBody(record,mesh,x,y,z,px,py,pz,parent,extra,hx,hy,hz,armX,armY,armZ)
  local body=record.body
  local st=body.state
  local r,f,u=st.right,st.forward,st.up
  writeVec(r,x.x,x.y,x.z);writeVec(f,y.x,y.y,y.z);writeVec(u,z.x,z.y,z.z)
  writeVec(st.pos,px,py,pz)
  local mv,tv=parent.moveSpeed,parent.turnSpeed
  local dx,dy,dz=px-parent.pos.x,py-parent.pos.y,pz-parent.pos.z
  writeVec(st.moveSpeed,mv.x+(extra and extra.x or 0)/50+tv.y*dz-tv.z*dy+(hy*armZ-hz*armY)/50,
    mv.y+(extra and extra.y or 0)/50+tv.z*dx-tv.x*dz+(hz*armX-hx*armZ)/50,
    mv.z+(extra and extra.z or 0)/50+tv.x*dy-tv.y*dx+(hx*armY-hy*armX)/50)
  writeVec(st.turnSpeed,tv.x+hx/50,tv.y+hy/50,tv.z+hz/50)
  record.mesh=mesh
  body.serial=body.serial+1;body.activationSerial=body.serial
  body.renderDirty=true;body.collisionRow.dormant=false
  liveById[body.id]=body
  bodies[#bodies+1]=record
end
function M.activateClosure(instance,name,mesh,pose,parent,offset,angle,direction,axis,omega,tilt,extra)
  local ctx=activate(instance)
  local plan=ctx.plans[name]
  local root=plan.root
  local r,f,u=pose.right,pose.forward,pose.up
  local x,y,z=plan.x,plan.y,plan.z
  local co,si=math.cos(angle*direction),math.sin(angle*direction)
  if axis=='z' then
    writeVec(x,-r.x*co-f.x*si,-r.y*co-f.y*si,-r.z*co-f.z*si)
    writeVec(y,-f.x*co+r.x*si,-f.y*co+r.y*si,-f.z*co+r.z*si)
    writeVec(z,u.x,u.y,u.z)
  else
    writeVec(x,-r.x,-r.y,-r.z)
    writeVec(y,-f.x*co+u.x*si,-f.y*co+u.y*si,-f.z*co+u.z*si)
    writeVec(z,u.x*co+f.x*si,u.y*co+f.y*si,u.z*co+f.z*si)
  end
  if tilt and tilt~=0 then
    local ct,st=math.cos(tilt),math.sin(tilt)
    local xx,xy,xz=x.x,x.y,x.z
    writeVec(x,xx*ct+z.x*st,xy*ct+z.y*st,xz*ct+z.z*st)
    writeVec(z,z.x*ct-xx*st,z.y*ct-xy*st,z.z*ct-xz*st)
  end
  local p,c=plan.pivot,plan.center
  local ax=x.x*c.x+y.x*c.y+z.x*c.z
  local ay=x.y*c.x+y.y*c.y+z.y*c.z
  local az=x.z*c.x+y.z*c.y+z.z*c.z
  local px=pose.pos.x-r.x*p.x-f.x*p.y+u.x*(offset+p.z)+ax
  local py=pose.pos.y-r.y*p.x-f.y*p.y+u.y*(offset+p.z)+ay
  local pz=pose.pos.z-r.z*p.x-f.z*p.y+u.z*(offset+p.z)+az
  local hinge=axis=='z' and z or x
  local spin=omega*direction
  activateClosureBody(root,mesh,x,y,z,px,py,pz,parent,extra,hinge.x*spin,hinge.y*spin,hinge.z*spin,ax,ay,az)
  for _,child in ipairs(plan.children) do
    local obj=child.lamp.visible
    if obj then activateClosureBody(child.record,obj,x,y,z,px,py,pz,parent,extra,0,0,0,0,0,0) end
  end
  detached[name]=true
  persist(ctx)
  collisionSfx.detached(parent,px,py,pz)
  return root.id
end

function M.detachGear(instance,kind,slot,source)
  local ctx=contexts[instance]
  local plan=ctx and ctx.gearPlans[slot]
  if not plan then return false,'No prepared gear slot' end
  activate(instance)
  if detached[plan.tag] then return false,'Gear already detached' end
  local x,y,z=axes(ctx,source.pose)
  local count,first=0,nil
  for _,entry in ipairs(plan.entries) do
    if stage(ctx,entry.record,entry.name,nil,plan.tag,source,x,y,z) then
      count=count+1;first=first or entry.record
    end
  end
  if count==0 then return false,'No renderable landing-gear pieces' end
  detached[plan.tag]=true;commit(ctx)
  local pos=first.body.state.pos
  collisionSfx.detached(instance.getGrabPhysicsState(),pos.x,pos.y,pos.z)
  return true,count
end
-- Only the grabber queries these prepared points. A dormant fragment has no
-- independent physics owner: its coordinates are expressed in the parent basis.
function M.grabFailureRoot(record)
  return record.grabRoot or (record.grabFailure and record)
end
function M.grabFailureLimit(root)
  local mass=root.body.state.mass
  local ctx=root.context
  if ctx.car then
    if not ctx.tearGrab then return end
    local cfg=require('envTraffic/config/damagedPartsSettings').get()
    if cfg[root.grabEnabledKey]<.5 or (root.grabHingeKey and cfg[root.grabHingeKey]<.5) then return end
    return math.max(650,mass*9.81*(root.grabPlan.hinge and 6 or 4))
  end
  local damage=require('envTraffic/config/aircraftDamageTuning').get()
  if type(root.grabFailure)=='number' then
    if not damage.gearEnabled then return end
    return math.max(1000,mass*9.81*6)
  end
  if not damage.impactEnabled then return end
  return math.max(1000,mass*9.81*(root.rotorKind and 7 or 5))
end
function M.tearGrabPart(root)
  if liveById[root.id] then return false end
  local ctx=root.context
  local failure=root.grabFailure
  if ctx.car then return ctx.tearGrab(failure) end
  local instance=ctx.owner
  if root.rotorKind then return M.detachRotor(instance,root.rotorKind,false,true) end
  local components=require('envTraffic/diagnostics/aircraftComponents')
  if type(failure)=='number' then
    local ok=components.breakGear(instance,ctx.aircraftKind,failure)
    if ok then
      local state=instance.getGrabPhysicsState()
      state.brokenLandingWheels=state.brokenLandingWheels or {}
      state.brokenLandingWheels[failure]=true
    end
    return ok
  end
  return components.dismantlePart(instance,ctx.aircraftKind,failure)
end
-- Only synchronous attached-point scans consume these aircraft mesh axes.
local grabMeshX,grabMeshY,grabMeshZ=v(),v(),v()
local function rotateGrabAxis(out,qx,qy,qz,qw,x,y,z)
  local tx,ty,tz=(qy*z-qz*y)*2,(qz*x-qx*z)*2,(qx*y-qy*x)*2
  out.x=x+(tx*qw+(qy*tz-qz*ty))
  out.y=y+(ty*qw+(qz*tx-qx*tz))
  out.z=z+(tz*qw+(qx*ty-qy*tx))
end
local function attachedFrame(record,pose,offset)
  local ctx=record.context
  if ctx.car then
    local plan=record.grabPlan
    if not plan or ctx.detached[plan.name] then return end -- lamp bodies share their panel's prepared centre
    return require('envTraffic/presentation/closureProcedural').grabFrame(plan.part,ctx.car,plan.name,pose,offset)
  end
  if record.rotorKind then return heliPhysics.rotorFrame(pose,record.pivot,record.rotorKind) end
  local mesh=record.mesh
  local p,q=mesh:getPosition(),mesh:getRotation()
  -- Aircraft PM place() submits the conjugate of the DAE basis quaternion.
  local qx,qy,qz,qw=-q.x,-q.y,-q.z,q.w
  rotateGrabAxis(grabMeshX,qx,qy,qz,qw,1,0,0)
  rotateGrabAxis(grabMeshY,qx,qy,qz,qw,0,1,0)
  rotateGrabAxis(grabMeshZ,qx,qy,qz,qw,0,0,1)
  return p,grabMeshX,grabMeshY,grabMeshZ
end
local function worldGrabPoint(sp,off,p,x,y,z)
  local sx,sy,sz=sp[1],sp[2],sp[3]
  if off then sx,sy,sz=sx-off.x,sy-off.y,sz-off.z end
  return p.x+x.x*sx+y.x*sy+z.x*sz,
    p.y+x.y*sx+y.y*sy+z.y*sz,
    p.z+x.z*sx+y.z*sy+z.z*sz
end
local function localGrabPoint(record,index,pose,p,x,y,z,out)
  local wx,wy,wz=worldGrabPoint(record.body.shape.spheres[index],record.meshOffset,p,x,y,z)
  local dx,dy,dz=wx-pose.pos.x,wy-pose.pos.y,wz-pose.pos.z
  local r,f,u=pose.right,pose.forward,pose.up
  out[1],out[2],out[3]=dx*r.x+dy*r.y+dz*r.z,dx*f.x+dy*f.y+dz*f.z,dx*u.x+dy*u.y+dz*u.z
  return out
end
-- Shared model spheres in solver-local coordinates, with the origin drop baked in.
function M.getChassisSurface(instance)
  local ctx=contexts[instance]
  if not ctx or not ctx.car then return end
  if not ctx.chassisSurface then
    local car=ctx.car
    ctx.chassisSurface=fragmentSphereSamples.chassis(car._compiledPM or car.assets.compiled,car.vehicleDef.originDrop)
  end
  return ctx.chassisSurface
end
-- Component-local geometry is immutable. Only a changed hinge, variant, visibility
-- or cosmetic transform replaces a frame row; workers publish those revisions.
local atlasLocalPose={pos=v(),right=v(1,0,0),forward=v(0,1,0),up=v(0,0,1)}
function M.getAtlasComponentSurface(instance,offset)
  local ctx=contexts[instance]
  if not ctx or not ctx.car then return end
  if not ctx.atlasPlans then
    local plans,geometry={},{}
    for _,plan in pairs(ctx.plans) do
      if plan.atlasDefinition then plans[#plans+1]=plan end
    end
    table.sort(plans,function(a,b) return a.name<b.name end)
    for i,plan in ipairs(plans) do
      local def,part=plan.atlasDefinition,plan.part
      if not def.atlasGeometry then
        local intact,damaged={},{}
        local samples=fragmentSphereSamples.fromHullState(plan.atlasIntactState)
        -- Sensor data is external; an unavailable intact hull must not abort preparation.
        for j,sp in ipairs(samples or empty) do
          intact[j]={sp.x-part.pivot.x,sp.y-part.pivot.y,sp.z-part.pivot.z,sp.radius}
        end
        for j,sp in ipairs(plan.root.body.shape.spheres) do
          damaged[j]={sp[1]+def.center.x,sp[2]+def.center.y,sp[3]+def.center.z,sp[4]}
        end
        def.atlasGeometry={intact,damaged}
      end
      geometry[i]=def.atlasGeometry
    end
    ctx.atlasPlans,ctx.atlasGeometry,ctx.atlasFrames=plans,geometry,{}
  end
  local car=ctx.car
  local frames=ctx.atlasFrames
  local angles=car._hybridClosureAngles or empty
  local continuous=car._hybridContinuousClosureAngles or empty
  local damage=car._hybridDamage or empty
  local replacements=car._hybridUpgradeReplacements or empty
  local swings=ctx.grabSwing.parts
  local bouncing=ctx.carRenderer.bouncing or empty
  local procedural=require('envTraffic/presentation/closureProcedural')
  for i,plan in ipairs(ctx.atlasPlans) do
    local name,part=plan.name,plan.part
    local adj=part.adjustment
    local frame=frames[i]
    if ctx.detached[name] or adj.hidden or replacements[name] then
      if not frame or frame[2]~=0 then frames[i]={i,0} end
    else
      local moving=swings[name] or bouncing[name]
      local angle=moving and moving.angle*180/math.pi or continuous[name] or angles[name] or 0
      local tilt=moving and moving.bounceAxis==0 and moving.tilt or 0
      local variant=damage[name] and 2 or 1
      local pos,rot,scale=adj.position,adj.rotation,adj.scale
      local k=plan.atlasTransformKey
      if not frame or frame[2]~=variant or not k or k[1]~=angle or k[2]~=tilt or k[3]~=offset or
          k[4]~=pos[1] or k[5]~=pos[2] or k[6]~=pos[3] or k[7]~=rot[1] or k[8]~=rot[2] or k[9]~=rot[3] or
          k[10]~=scale[1] or k[11]~=scale[2] or k[12]~=scale[3] then
        local p,x,y,z=procedural.grabFrame(part,car,name,atlasLocalPose,offset,angle,tilt)
        local sx,sy,sz=scale[1],scale[2],scale[3]
        frames[i]={i,variant,p.x,p.y,p.z,x.x*sx,x.y*sx,x.z*sx,y.x*sy,y.y*sy,y.z*sy,
          z.x*sz,z.y*sz,z.z*sz,math.max(math.abs(sx),math.abs(sy),math.abs(sz))}
        if not k then k={};plan.atlasTransformKey=k end
        k[1],k[2],k[3],k[4],k[5],k[6]=angle,tilt,offset,pos[1],pos[2],pos[3]
        k[7],k[8],k[9],k[10],k[11],k[12]=rot[1],rot[2],rot[3],sx,sy,sz
      end
    end
  end
  return ctx.atlasGeometry,frames
end
function M.eachAtlasComponentSphere(instance,pose,offset,visit)
  local geometry,frames=M.getAtlasComponentSurface(instance,offset)
  if not geometry then return end
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  for i,row in ipairs(frames) do
    if row[2]~=0 then
      for _,sp in ipairs(geometry[i][row[2]]) do
        local x,y,z=sp[1],sp[2],sp[3]
        local a=row[3]+row[6]*x+row[9]*y+row[12]*z
        local b=row[4]+row[7]*x+row[10]*y+row[13]*z
        local c=row[5]+row[8]*x+row[11]*y+row[14]*z
        visit(p.x+r.x*a+f.x*b+u.x*c,p.y+r.y*a+f.y*b+u.y*c,p.z+r.z*a+f.z*b+u.z*c,sp[4]*row[15])
      end
    end
  end
end
function M.eachChassisGrab(instance,visit)
  local samples=M.getChassisSurface(instance)
  if not samples or #samples==0 then return false end
  for i,sp in ipairs(samples) do
    visit(-1000-i,sp,sp[1],sp[2],sp[3],sp[4])
  end
  return true
end
function M.eachAttachedGrab(instance,pose,offset,accept,visit)
  local ctx=contexts[instance]
  if not ctx then return end
  for _,record in ipairs(ctx.prepared) do
    if not liveById[record.id] then
      local p,x,y,z=attachedFrame(record,pose,offset)
      if p and accept(p,x,y,z,record.grabScanRadiusSq) then
        for i,sp in ipairs(record.body.shape.spheres) do
          local wx,wy,wz=worldGrabPoint(sp,record.meshOffset,p,x,y,z)
          visit(-(record.grabBase+i),record,i,wx,wy,wz,sp[4])
        end
      end
    end
  end
end
-- False means still attached, a body means detached, nil means stale identity.
function M.resolveGrabPart(record,activation)
  local ctx=record.context
  if contexts[ctx.owner]~=ctx then return end
  local body=record.body
  if liveById[body.id]==body and body.activationSerial~=activation then return body end
  if body.activationSerial==activation and not liveById[body.id] and not (record.grabPlan and ctx.detached[record.grabPlan.name]) then return false end
end
function M.attachedGrabPoint(record,index,pose,offset,out)
  local p,x,y,z=attachedFrame(record,pose,offset)
  if p then return localGrabPoint(record,index,pose,p,x,y,z,out) end
end

-- Only a currently grabbed closure needs physical FK/Jacobian geometry.
-- The descriptor references the existing hinge state, not a second angle solver.
function M.attachedGrabHinge(record,index,pose,offset,out)
  if record.rotorKind then
    local kind=record.rotorKind
    local h=record.grabHinge
    if not h then
      local st=record.body.state
      h={rotary=true,apply=heliPhysics.applyRotorImpulse,mass=st.mass,inertia=st.turnMass,pivot=v()}
      record.grabHinge=h
    end
    local p,x,y,z,axis=heliPhysics.rotorFrame(pose,record.pivot,kind)
    localGrabPoint(record,index,pose,p,x,y,z,out)
    writeVec(h.pivot,p.x-pose.pos.x,p.y-pose.pos.y,p.z-pose.pos.z)
    h.center=h.pivot;h.axis=axis;h.part=pose.rotary[kind]
    h.active=heliPhysics.rotorFree(pose)
    return h
  end
  local plan=record.grabPlan
  local joint=plan and plan.hinge
  if not joint then return end
  local ctx=record.context
  local h=plan.grabHinge
  if not h then
    local st=record.body.state
    h={part=joint,release=ctx.releaseGrab,apply=closureDynamics.applyGrabImpulse,mass=st.mass,inertia=st.turnMass,pivot=v(),center=v(),axis=v()}
    plan.grabHinge=h
  end
  local car=ctx.car
  local active=ctx.grabSwing.parts[plan.name]
  local angle=active and active.angle*180/math.pi or ((car._hybridClosureAngles or empty)[plan.name] or 0)
  local p,x,y,z=require('envTraffic/presentation/closureProcedural').grabFrame(plan.part,car,plan.name,pose,offset,angle)
  if not p then return end
  localGrabPoint(record,index,pose,p,x,y,z,out)
  local r,f,u=pose.right,pose.forward,pose.up
  local pivot,c=plan.pivot,plan.center
  local px,py,pz=-pivot.x,-pivot.y,pivot.z+offset
  writeVec(h.pivot,(r.x*px+f.x*py)+u.x*pz,(r.y*px+f.y*py)+u.y*pz,(r.z*px+f.z*py)+u.z*pz)
  writeVec(h.center,p.x-pose.pos.x+((x.x*c.x+y.x*c.y)+z.x*c.z),
    p.y-pose.pos.y+((x.y*c.x+y.y*c.y)+z.y*c.z),p.z-pose.pos.z+((x.z*c.x+y.z*c.y)+z.z*c.z))
  local axis,d=u,joint.direction
  if joint.axis~='z' then axis,d=r,-d end
  writeVec(h.axis,axis.x*d,axis.y*d,axis.z*d)
  h.active=active~=nil
  h.held=not active and angle>joint.minAngle*180/math.pi
  return h
end

function M.restorePart(name,instance)
  local ctx=contexts[instance]
  if not ctx or not ctx.detached[name] then return false,'Part is not detached: '..name end
  if name=='tailRotor' and ctx.rotors and ctx.rotors.tail and ctx.detached[ctx.rotors.tail.rotorParent] then
    return false,'Restore the tail assembly first'
  end
  activate(instance)
  local kind=name
  for _,b in ipairs(bodies) do if b.partName==name then kind=b.kind;break end end
  for i=#bodies,1,-1 do
    local b=bodies[i]
    if b.kind==kind or b.assemblyRoot==kind then
      deactivateBody(b)
      detached[b.partName or b.kind]=nil
      table.remove(bodies,i)
    end
  end
  detached[name]=nil;detached[kind]=nil
  for _,b in ipairs(bodies) do
    detached[b.kind]=true
    if b.partName then detached[b.partName]=true end
  end
  if kind=='mainRotor' then instance.setMainRotorDetached(false) end
  applyDetached()
  if #bodies==0 then elapsed=0 end
  persist(ctx)
  return true
end
function M.dismantle(instance,kind,source,parts)
  local ctx=contexts[instance]
  if not ctx then return false,'No prepared aircraft' end
  M.beginBatch(instance)
  local count=0
  for _,part in ipairs(parts) do
    if structuralRoot(part.name,kind) and not ctx.detached[part.name] then
      local ok=M.detachPart(instance,kind,source,part.name)
      if ok then count=count+1 end
    end
  end
  M.endBatch(instance)
  if count==0 then return false,'No detachable appendages available' end
  return true,count
end
-- Small detached bodies have no boat handling. Sample their real collision spheres
-- and use the existing water particle ownership; aircraft debris retains its prepared emitters.
local function fragmentWater(b,h)
  local st=b.state
  local p,r,f,u=st.pos,st.right,st.forward,st.up
  local spheres=b.shape.spheres
  local mv,tv=st.moveSpeed,st.turnSpeed
  -- Terra's structured water/current results allocate; they are not physics
  -- substep inputs. Reuse surface and flow for short intervals, refreshing
  -- sooner after meaningful horizontal travel into a different water region.
  local probeAge=(b.waterProbeAge or .16)+h
  local currentAge=b.waterCurrentAge+h
  local px,py=p.x,p.y
  local dx,dy=px-(b.waterProbeX or px),py-(b.waterProbeY or py)
  local moved=dx*dx+dy*dy
  local period=b.waterWet and .20 or (mv.z<-.06 and .06 or .16)
  local waveOffset,gx,gy
  if b.waterWaveIndex then
    local bound
    waveOffset,gx,gy,bound=terra.evaluateWaterWave(b.waterWaveIndex,b.waterWaveRevision,px,py)
    if bound then b.waterWaveBound=bound end
    if waveOffset==nil then probeAge=period end -- rescan invalidated the patch
  end
  if probeAge>=period or moved>2.25 then
    b.waterProbeAge=0
    b.waterProbeX,b.waterProbeY=px,py
    local low=math.huge
    for i=1,#spheres do
      local sp=spheres[i]
      local z=p.z+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]-sp[4]
      if z<low then low=z end
    end
    -- One Terra traversal gives the surface and, when due, the river
    -- current. The scalar API does not create an observation tree or copy
    -- vector tables; the current is never queried separately.
    local refreshCurrent=not b.waterWet or currentAge>=.6 or moved>9
    local surface,fx,fy,_,_,sx,sy,mean,index,bound,revision=terra.waterWaveAt(px,py,low-.06,refreshCurrent,true)
    b.waterSurface=surface
    b.waterWaveIndex,b.waterWaveRevision,b.waterMean,b.waterWaveBound=index,revision,mean,bound
    waveOffset,gx,gy=index and surface-mean or nil,sx,sy
    if not surface then
      b.waterFlowX,b.waterFlowY=0,0
    elseif refreshCurrent then
      b.waterCurrentAge=0
      b.waterFlowX,b.waterFlowY=fx,fy
    end
  else
    b.waterProbeAge=probeAge
  end
  if b.waterCurrentAge~=0 then b.waterCurrentAge=currentAge end
  local surface=b.waterSurface
  if waveOffset then surface=b.waterMean+waveOffset end
  if not surface then
    if b.waterWet and b.scrapeKey and b.waterEffectsReady then
      local w=b.waterState
      w.vel.x,w.vel.y,w.vel.z=mv.x*50,mv.y*50,mv.z*50
      w.angVel.x,w.angVel.y,w.angVel.z=tv.x*50,tv.y*50,tv.z*50
      waterEffects.physics('fragment',b.id,w,h,b.waterKey,nil,true)
    end
    b.waterEffectsAge=0
    b.waterWet=false
    return false
  end
  local immersed,momentX,momentY=0,0,0
  for i=1,#spheres do
    local sp=spheres[i]
    local z=p.z+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]
    local radius=math.max(.001,sp[4])
    local localSurface=surface
    local dx,dy
    if waveOffset then
      dx=r.x*sp[1]+f.x*sp[2]+u.x*sp[3]
      dy=r.y*sp[1]+f.y*sp[2]+u.y*sp[3]
      localSurface=math.max(b.waterMean-b.waterWaveBound,math.min(b.waterMean+b.waterWaveBound,surface+gx*dx+gy*dy))
    end
    local fraction=math.max(0,math.min(1,(localSurface-z+radius)/(radius*2)))
    immersed=immersed+fraction
    if waveOffset then
      -- Retain the flat-water solver's established balance. Only the wave-
      -- induced change in displaced volume contributes new rotational force.
      local delta=fraction-math.max(0,math.min(1,(b.waterMean-z+radius)/(radius*2)))
      momentX=momentX+dx*delta;momentY=momentY+dy*delta
    end
  end
  immersed=immersed/#spheres
  if immersed<=0 then
    if b.waterWet and b.scrapeKey and b.waterEffectsReady then
      waterEffects.physics('fragment',b.id,b.waterState,h,b.waterKey,nil,true)
    end
    b.waterEffectsAge=0
    b.waterWet=false
    return false
  end
  b.waterWet=true
  -- Solver velocity is metres per 1/50-second GTA frame.
  local fx,fy=b.waterFlowX or 0,b.waterFlowY or 0
  local drag=math.exp(-2.2*immersed*h)
  mv.x=fx/50+(mv.x-fx/50)*drag
  mv.y=fy/50+(mv.y-fy/50)*drag
  mv.z=mv.z*math.exp(-1.9*immersed*h)+9.81*1.22*immersed*h/50
  if waveOffset then
    local torqueScale=9.81*1.22*st.mass*h/(50*st.turnMass*#spheres)
    tv.x=tv.x+momentY*torqueScale
    tv.y=tv.y-momentX*torqueScale
  end
  local angular=math.exp(-1.7*immersed*h)
  tv.x=tv.x*angular;tv.y=tv.y*angular;tv.z=tv.z*angular
  if b.scrapeKey and b.waterEffectsReady then
    local w=b.waterState
    w.pos,w.right,w.forward,w.up=st.pos,st.right,st.forward,st.up
    -- Only movement exceeding the downstream current, opposing it, or
    -- crossing it produces spray/audio. Do not treat passive downstream
    -- drift (including slower drift) as motion through still water.
    local vx,vy=mv.x*50,mv.y*50
    local flowSq=fx*fx+fy*fy
    if flowSq>0.000001 then
      local downstream=(vx*fx+vy*fy)/flowSq
      local offset=downstream>0 and math.min(1,downstream) or 1
      vx,vy=vx-fx*offset,vy-fy*offset
    end
    w.vel.x,w.vel.y,w.vel.z=vx,vy,mv.z*50
    w.angVel.x,w.angVel.y,w.angVel.z=tv.x*50,tv.y*50,tv.z*50
    b.waterEffectsAge=b.waterEffectsAge+h
    if b.waterEffectsAge>=1/20 then
      local fxDt=b.waterEffectsAge
      b.waterEffectsAge=0
      waterEffects.physics('fragment',b.id,w,fxDt,b.waterKey,surface,true)
    end
  end
  return true
end
-- Distance tiers change only the cadence of slow, non-interacting debris.
-- Fast fragments and recently contacted bodies always use 120 Hz.
local function fragmentStep(b,h,group)
  local detailed=b.scrapeKey~=nil
  local wet=fragmentWater(b,h)
  local st=b.state
  if group then group.apply(st,group,h) end
  local hits=staticCOL.sample(st,b.shape,b.previous,nil,nil,b.contactBuffer,not detailed)
  b.previous=staticCOL.snapshotPose(st,b.previous or b.previousStorage)
  local p,r,f,u=st.pos,st.right,st.forward,st.up
  local mv,tv=st.moveSpeed,st.turnSpeed
  local speed2=2500*(mv.x*mv.x+mv.y*mv.y+mv.z*mv.z)
  local spin2=2500*(tv.x*tv.x+tv.y*tv.y+tv.z*tv.z)
  local staticGround=false
  for i=1,#hits do
    local hit=hits[i]
    if hit[3]>.55 and hit[4]>-.06 then
      staticGround=true
      local saved=b.staticSupportStorage
      for j=1,11 do saved[j]=hit[j] end
      b.staticSupport=saved
      b.staticX,b.staticY,b.staticZ=p.x,p.y,p.z
      b.staticUpX,b.staticUpY,b.staticUpZ=u.x,u.y,u.z
      break
    end
  end
  if detailed and not staticGround and b.staticSupport and speed2<.04 and spin2<.0081 then
    local dx,dy,dz=p.x-b.staticX,p.y-b.staticY,p.z-b.staticZ
    local dot=u.x*b.staticUpX+u.y*b.staticUpY+u.z*b.staticUpZ
    if dx*dx+dy*dy+dz*dz<.0025 and dot>.999 then
      hits[#hits+1]=b.staticSupport
    else
      b.staticSupport=nil
    end
  end
  local picks=b.groundPicks
  local nearGround=false
  for j=1,4 do picks[j].sp=nil end
  local spheres=b.shape.spheres
  for j=1,#spheres do
    local sp=spheres[j]
    local x,y,z,radius=sp[1],sp[2],sp[3],sp[4]
    local wx=p.x+r.x*x+f.x*y+u.x*z
    local wy=p.y+r.y*x+f.y*y+u.y*z
    local wz=p.z+r.z*x+f.z*y+u.z*z
    local quadrant=(x>=0 and 1 or 2)+(y>=0 and 0 or 2)
    local item=picks[quadrant]
    local bottom=wz-radius
    if not item.sp or bottom<item.bottom then
      item.sp=sp;item.x=wx;item.y=wy;item.z=wz;item.bottom=bottom
    end
  end
  for j=1,4 do
    local item=picks[j]
    local sp=item.sp
    if sp and #hits<12 then
      local x,y,z=item.x,item.y,item.z
      local radius=sp[4]
      local surface
      if detailed then
        surface=terra.getSurfaceHeightBelow(x,y,z+math.max(2,radius+1))
      else
        -- Geometry only: a downward static ray supports the fragment without
        -- reading terrain cells, materials or reconstructing a terrain normal.
        local top=z+radius+.25
        local dist=terra.castStaticRay(x,y,top,0,0,-1,2*radius+math.max(2,math.abs(mv.z)*50*h+.5))
        if dist then surface=top-dist end
      end
      if type(surface)=='number' and surface==surface then
        local clearance=z-radius-surface
        if clearance<1.5 then nearGround=true end
        -- Deep-water debris often has valid terrain *far* beneath it.
        -- Do not reconstruct a terrain normal for a sphere that cannot reach
        -- that surface within this step; the static-world sampler remains live.
        local reach=math.max(.5,math.abs(mv.z)*50*h+.15)
        if clearance<=reach then
          local nx,ny,nz=0,0,1
          if detailed then
            local n=groundContacts.surfaceNormal(x,y,surface,item.normal,'projectile')
            item.normal=n
            nx,ny,nz=n.x,n.y,n.z
          end
          local speedNormal=(st.moveSpeed.x*nx+st.moveSpeed.y*ny+st.moveSpeed.z*nz)*50
          local gap=(z-surface)*nz-radius
          if gap<math.max(.035,-speedNormal*h+.045) then
            local lx=sp[1]-radius*(nx*r.x+ny*r.y+nz*r.z)
            local ly=sp[2]-radius*(nx*f.x+ny*f.y+nz*f.z)
            local lz=sp[3]-radius*(nx*u.x+ny*u.y+nz*u.z)
            local contact=item.contact
            contact[1],contact[2],contact[3],contact[4]=nx,ny,nz,-gap
            contact[5],contact[6],contact[7]=x-p.x,y-p.y,z-p.z
            contact[8],contact[9],contact[10]=lx,ly,lz
            contact[11]=nx*x+ny*y+nz*z-gap-radius
            hits[#hits+1]=contact
          end
        end
      end
    end
  end
  b.groundNearby=nearGround or staticGround or b.staticSupport~=nil
  if detailed then
    -- Debris on a solid floor shares the existing contact-smoke emitter pool.
    -- Present at 20 Hz, only for actual sliding and never while submerged.
    b.smokeAge=b.smokeAge+h
    if b.smokeAge>=.05 then
      b.smokeAge=0
      if wet or not b.groundNearby or speed2<1.3225 then
        scrapeSfx.remove(b.scrapeKey)
      else
        local contact=nil
        for j=1,#hits do
          local hit=hits[j]
          if hit[3]>.55 and hit[4]>-.06 then contact=hit;break end
        end
        if contact then
          local c=b.smokeSample[1]
          c.x,c.y,c.z=p.x+contact[5],p.y+contact[6],p.z+contact[7]
          c.lx,c.ly,c.lz=contact[8],contact[9],contact[10]
          scrapeSfx.observeBody(b.scrapeKey,st,1,0,false,false,.92,b.smokeSample)
        else
          scrapeSfx.remove(b.scrapeKey)
        end
      end
    end
  end
  local supported=false
  for j=1,#hits do
    if hits[j][3]>.55 and hits[j][4]>-.06 then supported=true;break end
  end
  if detailed then
    if supported then b.supportX,b.supportY,b.supportZ=p.x,p.y,p.z end
    if not supported and b.supportX then
      local dx,dy,dz=p.x-b.supportX,p.y-b.supportY,p.z-b.supportZ
      supported=dx*dx+dy*dy+dz*dz<.0025
    end
  end
  sharedSolver.resolveChassisContacts(st,hits,h*50)
  -- Test post-contact motion, not the gravity-induced incoming velocity.
  -- Background pieces tolerate bounded contact jitter, never sustained drift.
  local speedLimit=detailed and .11 or .35
  local spinLimit=detailed and .09 or .55
  local slow=2500*(mv.x*mv.x+mv.y*mv.y+mv.z*mv.z)<speedLimit*speedLimit
    and 2500*(tv.x*tv.x+tv.y*tv.y+tv.z*tv.z)<spinLimit*spinLimit
  if not group and supported and not wet and slow then
    if not b.supportX then b.supportX,b.supportY,b.supportZ=p.x,p.y,p.z end
    local dx,dy,dz=p.x-b.supportX,p.y-b.supportY,p.z-b.supportZ
    if dx*dx+dy*dy+dz*dz>.0025 then
      b.supportX,b.supportY,b.supportZ=p.x,p.y,p.z
      b.restTime=0
    end
    b.restTime=b.restTime+h
    if b.restTime>=(detailed and 1.25 or .35) then
      b.asleep=true
      mv.x,mv.y,mv.z=0,0,0
      tv.x,tv.y,tv.z=0,0,0
      if b.scrapeKey then scrapeSfx.remove(b.scrapeKey) end
      if detailed and b.waterEffectsReady then waterEffects.deactivate('fragment',b.id,b.shape) end
    end
  else
    b.restTime=0
    if not detailed or not slow then b.supportX=nil end
  end
  if not b.asleep then
    local linear=math.exp(-b.linearDamping*h)
    local angular=math.exp(-b.angularDamping*h)
    mv.x=mv.x*linear;mv.y=mv.y*linear;mv.z=mv.z*linear-9.81*h/50
    tv.x=tv.x*angular;tv.y=tv.y*angular;tv.z=tv.z*angular
    sharedSolver.applyMoveSpeed(st,h*50)
    sharedSolver.applyTurnSpeed(st,h*50)
  end
  b.renderDirty=true
end
function M.update(dt,grabs)
  dt=math.max(0,math.min(.12,dt))
  if dt>0 then
    for _,ctx in pairs(contexts) do if #ctx.bodies>0 then ctx.elapsed=ctx.elapsed+dt end end
  end
  if not next(liveById) then return end
  driverFocus.collect(players)
  views.count=nil
  for _,b in pairs(liveById) do
    local detailed=false
    if not b.vluaGrabScope then
      for i=1,players.count do
        local player=players[i]
        if player.kind=='gelua' and player.id==b.ownerId then detailed=true;break end
      end
      -- During an incomplete ownership transition, keep previously admitted detail.
      if not players.complete and b.scrapeKey then detailed=true end
    end
    if detailed then
      if not b.scrapeKey then
        b.scrapeKey='fragment_scrape_'..b.id
        b.smokeSample=b.smokeSample or {{}}
        b.smokeAge=0
        b.restTime=0;b.supportX=nil;b.staticSupport=nil
      end
    elseif b.scrapeKey then
      scrapeSfx.remove(b.scrapeKey);b.scrapeKey=nil
      if b.waterEffectsReady then waterEffects.deactivate('fragment',b.id,b.shape) end
      b.waterEffectsAge=0;b.waterPresentAge=0
      b.restTime=0;b.supportX=nil;b.staticSupport=nil
    end
    local group=grabs[b]
    if group then
      local _,point=next(group.points)
      if point.strength==0 then group=nil end
    end
    if dt>0 and group and b.asleep then
      b.asleep=false;b.previous=nil;b.restTime=0
      b.supportX=nil;b.staticSupport=nil;b.accumulatedDt=0
    end
    if dt>0 and b.asleep and detailed then
      b.waterCheck=(b.waterCheck or 0)+dt
      if b.waterCheck>=.25 then
        b.waterCheck=0
        if fragmentWater(b,.25) then
          b.asleep=false;b.previous=nil;b.restTime=0;b.fullRateFor=.6
          b.renderDirty=true;b.accumulatedDt=0
        end
      end
    end
    if dt>0 and not b.asleep then
      b.fullRateFor=math.max(0,b.fullRateFor-dt)
      local h=stepDt
      local st=b.state
      local mv,tv=st.moveSpeed,st.turnSpeed
      local speed2=2500*(mv.x*mv.x+mv.y*mv.y+mv.z*mv.z)
      local spin2=2500*(tv.x*tv.x+tv.y*tv.y+tv.z*tv.z)
      if not group and not detailed then
        -- Keep fast/rapidly rotating bodies at the original integration rate.
        if b.fullRateFor==0 then
          if speed2<16 and spin2<4 then h=1/30
          elseif speed2<225 and spin2<36 then h=1/60 end
        end
      elseif not group and b.fullRateFor==0 and speed2<16 and spin2<4 then
        if views.count==nil then lod.collectCameras(views) end
        local d2=lod.nearestDistanceSquared(views,st.pos)
        if d2 then
          if d2>200*200 and speed2<4 and spin2<1 then h=1/30
          elseif d2>80*80 then h=1/60 end
        end
      end
      if not group and b.waterWet and not b.groundNearby and b.fullRateFor==0 and speed2<16 and spin2<4 then
        h=math.max(h,1/60)
      end
      b.accumulatedDt=b.accumulatedDt+dt
      while not b.asleep and b.accumulatedDt+1e-10>=h do
        b.accumulatedDt=b.accumulatedDt-h
        fragmentStep(b,h,group)
      end
      if b.asleep then b.accumulatedDt=0 end
    end
  end
end
local function overlayAxis(out,r,f,u,a)
  writeVec(out,r.x*a[1]+f.x*a[2]+u.x*a[3],r.y*a[1]+f.y*a[2]+u.y*a[3],r.z*a[1]+f.z*a[2]+u.z*a[3])
end
function M.render(dtSim)
  for _,body in pairs(liveById) do
    local b,owner=body.record,body.owner
    if body.renderDirty or not body.asleep or showRockstarDebug then
      local st=body.state
      local p,r,f,u=st.pos,st.right,st.forward,st.up
      local offset=b.meshOffset
      if body.renderDirty then
        local meshPos=body.renderPosition
        local ox,oy,oz=0,0,0
        if offset then ox,oy,oz=offset.x,offset.y,offset.z end
        meshPos.x=p.x+r.x*ox+f.x*oy+u.x*oz
        meshPos.y=p.y+r.y*ox+f.y*oy+u.y*oz
        meshPos.z=p.z+r.z*ox+f.z*oy+u.z*oz
        owner.placeFragmentExperimentMesh(b.mesh,meshPos,r,f,u)
        for _,overlay in ipairs(b.overlays or empty) do
          local offset=overlay.offset
          local localAxes=overlay.axes
          local target=overlay.plateRecord and overlay.plateRecord.actor or overlay.mesh
          local world=b.overlayWorld
          writeVec(world,p.x+r.x*offset.x+f.x*offset.y+u.x*offset.z,
            p.y+r.y*offset.x+f.y*offset.y+u.y*offset.z,p.z+r.z*offset.x+f.z*offset.y+u.z*offset.z)
          if localAxes then
            overlayAxis(b.overlayX,r,f,u,localAxes[1]);overlayAxis(b.overlayY,r,f,u,localAxes[2]);overlayAxis(b.overlayZ,r,f,u,localAxes[3])
            owner.placeFragmentExperimentMesh(target,world,b.overlayX,b.overlayY,b.overlayZ)
          else
            owner.placeFragmentExperimentMesh(target,world,r,f,u)
          end
        end
        body.renderDirty=false
      end
      if body.scrapeKey and not body.asleep then scrapeSfx.presentation(body.scrapeKey,st) end
      if body.scrapeKey and body.waterEffectsReady and not body.asleep then
        local presentAge=body.waterPresentAge+(dtSim or 0)
        if presentAge>=1/20 then
          body.waterPresentAge=0
          waterEffects.present('fragment',body.id,st,presentAge,body.waterKey)
        else
          body.waterPresentAge=presentAge
        end
      end
      if showRockstarDebug and debugDrawer and vec3 and ColorF and b.rockstar then
        local ambiguousColor=ColorF(1,.25,.20,.90)
        local normalColor=ColorF(.15,.88,1,.9)
        for _,sp in ipairs(b.rockstar) do
          local ox,oy,oz=sp.x-b.pivot.x,sp.y-b.pivot.y,sp.z-b.pivot.z
          if offset then ox,oy,oz=ox+offset.x,oy+offset.y,oz+offset.z end
          local wx=p.x+r.x*ox+f.x*oy+u.x*oz
          local wy=p.y+r.y*ox+f.y*oy+u.y*oz
          local wz=p.z+r.z*ox+f.z*oy+u.z*oz
          local c=sp.ambiguous and ambiguousColor or normalColor
          debugDrawer:drawSphere(vec3(wx,wy,wz),math.max(.015,sp.radius),c)
          if debugDrawer.drawText then
            debugDrawer:drawText(vec3(wx,wy,wz+sp.radius+.10),
              string.format('#%d %s%s',sp.index,sp.name,sp.ambiguous and (' (? '..tostring(sp.runnerUp or 'unassigned')..')') or ''),c)
          end
        end
        if b.rockstarFaces and debugDrawer.drawLine then
          local color=ColorF(.93,.73,.22,.65)
          local ambiguous=ColorF(1,.25,.20,.88)
          local function vertexWorld(verts,j)
            local ox,oy,oz=verts[j]-b.pivot.x,verts[j+1]-b.pivot.y,verts[j+2]-b.pivot.z
            return vec3(p.x+r.x*ox+f.x*oy+u.x*oz,
              p.y+r.y*ox+f.y*oy+u.y*oz,p.z+r.z*ox+f.z*oy+u.z*oz)
          end
          for _,face in ipairs(b.rockstarFaces) do
            local verts=face.vertices
            if verts then
              local a,c,d=vertexWorld(verts,1),vertexWorld(verts,4),vertexWorld(verts,7)
              local ink=face.ambiguous and ambiguous or color
              debugDrawer:drawLine(a,c,ink,1)
              debugDrawer:drawLine(c,d,ink,1)
              debugDrawer:drawLine(d,a,ink,1)
            end
          end
        end
      end
    end
  end
end
return M
