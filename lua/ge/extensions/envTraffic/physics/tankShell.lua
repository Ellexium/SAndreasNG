-- V591 experimental collision-body cannon projectile.
-- One GELua-owned rigid-body state, with a cuboid lattice of real contact spheres
-- and a visible ball at the center of its rigid body. No V590 segmentSphere, hit raycast,
-- or native applyForceVector shortcut. Registered GELua/Atlas contacts use the existing collision worker.
local M={}
local particleTime=require('envTraffic/presentation/particleTime')
local cfg=require('envTraffic/config/tankTurretSettings')
local missileCfg=require('envTraffic/config/aircraftMissileSettings')
local gunCfg=require('envTraffic/config/aircraftMachineGunSettings')
local missileVisuals=require('envTraffic/presentation/missileVisuals')
local gunVisuals=require('envTraffic/presentation/gunVisuals')
local gunImpactParticles=require('envTraffic/presentation/gunImpactParticles')
local missileTrail=require('envTraffic/presentation/missileTrail')
local missileSfx=require('envTraffic/audio/missileSfx')
local gunSfx=require('envTraffic/audio/gunSfx')
local staticCOL=require('envTraffic/physics/staticWorldCOL')
local terra=require('envTraffic/bridge/terraEnvironment')
local groundContacts=require('envTraffic/physics/fleetGroundContacts')
local sharedSolver=require('envTraffic/physics/geRuntime')
local collisionSfx=require('envTraffic/audio/collisionSfx')
local destructionVfx=require('envTraffic/presentation/destructionVfx')
local explosionBody=require('envTraffic/physics/explosionBody')
local fragments=require('envTraffic/physics/generalFragmentManager')
local geLuaRegistry=require('envTraffic/manual/geLuaRegistry')
local health=require('envTraffic/physics/vehicleHealth')
local healthSettings=require('envTraffic/config/healthSettings')
local active={}
-- Short muzzle smoke uses a pooled ParticleEmitterNode, independent of shell physics.
local muzzleSmokeNodes={}
local muzzleSmokeData=nil
local muzzleSmokeReady=false
local muzzleNodeData
local MUZZLE_SMOKE_SECONDS=0.22
local MUZZLE_SMOKE_POOL=3
local clock,lastShot,serial=0,-1000,0
local lastMissileShot=-1000
local cannonLastShotByOwner=setmetatable({}, {__mode='k'})
local unownedCannon={}
local missileLastShotByOwner=setmetatable({}, {__mode='k'})
local gunLastShotByOwner=setmetatable({}, {__mode='k'})
local projectileById={}
local collisionIdBase=90000000
local sqrt,abs,min,max=math.sqrt,math.abs,math.min,math.max
local function v(x,y,z) return {x=x,y=y,z=z} end
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function sub(a,b) return v(a.x-b.x,a.y-b.y,a.z-b.z) end
local function scale(a,k) return v(a.x*k,a.y*k,a.z*k) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function length(a) return sqrt(dot(a,a)) end
local function normal(a) local n=length(a);return n>1e-8 and scale(a,1/n) or nil end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
local function clamp(a,lo,hi) return max(lo,min(hi,a)) end
local function point(st,x,y,z)
  local p,r,f,u=st.pos,st.right,st.forward,st.up
  return v(p.x+r.x*x+f.x*y+u.x*z,p.y+r.y*x+f.y*y+u.y*z,p.z+r.z*x+f.z*y+u.z*z)
end
-- The gun's misc_c dummy is already resolved by tankTurret.firingTransform().
-- A brief emission produces a lingering plume without attaching anything to
-- the projectile. Keep the nodes pooled across shots to avoid repeat creation.
local function smokeField(obj,key,value,index)
  obj:setField(key,index or 0,tostring(value))
end
local function createSmokeData(kind,name,props,arrays)
  local obj=assert(createObject(kind),'Cannot create '..kind)
  obj.canSave=false
  for key,value in pairs(props) do smokeField(obj,key,value) end
  if arrays then
    for key,values in pairs(arrays) do
      for i,value in ipairs(values) do smokeField(obj,key,value,i-1) end
    end
  end
  obj:registerObject(name)
  return obj
end
local function removeSmokeObjects()
  for _,slot in ipairs(muzzleSmokeNodes) do
    if slot.node then
      pcall(function() slot.node:setActive(false) end)
      pcall(function() slot.node:delete() end)
    end
  end
  muzzleSmokeNodes={}
  if muzzleNodeData then particleTime.untrack(muzzleNodeData);muzzleNodeData=nil end
  for i=#(muzzleSmokeData or {}),1,-1 do
    pcall(function() muzzleSmokeData[i]:delete() end)
  end
  muzzleSmokeData=nil
  muzzleSmokeReady=false
end
local function ensureMuzzleSmoke()
  if muzzleSmokeReady then return true end
  if not createObject then return false end
  local ok=pcall(function()
    local prefix='EnvTrafficTankMuzzleSmokeV680'
    muzzleSmokeData={}
    local function definition(kind,name,props,arrays)
      local obj=createSmokeData(kind,prefix..name,props,arrays)
      muzzleSmokeData[#muzzleSmokeData+1]=obj
      return obj
    end
    definition('ParticleData','Particle',{
      textureName='art/shapes/particles/smoke',
      animTexName='art/shapes/particles/smoke',
      dragCoefficient=0.7,gravityCoefficient=-0.28,
      windCoefficient=0.45,inheritedVelFactor=0,
      lifetimeMS=920,lifetimeVarianceMS=160,
      spinRandomMin=-85,spinRandomMax=85,useInvAlpha='1',
    },{colors={'0.24 0.24 0.24 0.12','0.33 0.33 0.33 0.46',
      '0.48 0.48 0.48 0.26','0.58 0.58 0.58 0'},
      sizes={0.30,0.65,1.05,1.48},times={0,0.22,0.58,1}})
    local rate=definition('ParticleEmitterData','Emitter',{
      particles=prefix..'Particle',ejectionPeriodMS=17,
      periodVarianceMS=5,ejectionVelocity=1.65,velocityVariance=0.55,
      thetaMin=0,thetaMax=48,phiVariance=360,ejectionOffset=0,
      blendStyle='NORMAL',
    })
    muzzleNodeData=definition('ParticleEmitterNodeData','NodeData',{timeMultiple=1})
    particleTime.track(muzzleNodeData)
    for i=1,MUZZLE_SMOKE_POOL do
      local node=createSmokeData('ParticleEmitterNode',prefix..'Node'..i,{
        dataBlock=prefix..'NodeData',emitter=prefix..'Emitter',
        velocity=0,active='0',
      })
      muzzleSmokeNodes[#muzzleSmokeNodes+1]={node=node,remaining=0}
      node:setPosRot(0,0,-10000,0,0,0,1)
      node:setEmitterDataBlock(rate)
      node:setActive(false)
    end
  end)
  if not ok then removeSmokeObjects();return false end
  muzzleSmokeReady=true
  return true
end
local function burstMuzzleSmoke(pos)
  if not ensureMuzzleSmoke() then return end
  local selected=muzzleSmokeNodes[1]
  for _,slot in ipairs(muzzleSmokeNodes) do
    if slot.remaining<=0 then selected=slot;break end
    if slot.remaining<selected.remaining then selected=slot end
  end
  if not selected or not selected.node then return end
  pcall(function()
    selected.node:setActive(false)
    selected.node:setPosRot(pos.x,pos.y,pos.z,0,0,0,1)
    selected.node:setActive(particleTime.running())
    selected.paused=not particleTime.running()
    selected.remaining=MUZZLE_SMOKE_SECONDS
  end)
end
local function updateMuzzleSmoke(dt)
  for _,slot in ipairs(muzzleSmokeNodes) do
    if dt<=0 then
      if slot.remaining>0 and not slot.paused then
        slot.node:setActive(false)
        slot.paused=true
      end
    elseif slot.remaining>0 then
      if slot.paused then slot.node:setActive(true);slot.paused=false end
      slot.remaining=math.max(0,slot.remaining-dt)
      if slot.remaining<=0 then
        pcall(function() slot.node:setActive(false) end)
        slot.paused=false
      end
    end
  end
end
-- Cubic contact body: 3 x 3 x 3 spheres, spacing and extents user-adjustable.
-- Local +Y points along the direction of flight. The visible ball is
-- centered at the rigid body origin; this avoids a second simulated entity.
local shapeCache,shapeCacheKey
local function shapeFor(c)
  local key=string.format('%.6f|%.6f|%.6f|%.6f',c.shellCubeLength,c.shellCubeWidth,c.shellCubeHeight,c.shellSphereRadius)
  if shapeCache and shapeCacheKey==key then return shapeCache end
  local rows={}
  local radius=c.shellSphereRadius
  for yi=0,2 do
    for xi=0,2 do
      for zi=0,2 do
        rows[#rows+1]={ (xi-1)*(c.shellCubeWidth*0.5-radius*0.2),
          (yi-1)*(c.shellCubeLength*0.5-radius*0.2),
          (zi-1)*(c.shellCubeHeight*0.5-radius*0.2),radius }
      end
    end
  end
  shapeCache={spheres=rows,faces={}};shapeCacheKey=key
  return shapeCache
end
-- Floor support uses a single center sphere. The complete 27-sphere hull is
-- restored only when the shell is clear of the ground; a compact sphere is
-- already an actual contact shape understood by the shared vehicle worker.
local function compactShapeFor(c)
  return {spheres={{0,0,0,c.shellSphereRadius}},faces={}}
end
local function assignShape(b,compact)
  if b.compact==compact then return end
  b.compact=compact
  -- The native Atlas worker caches geometry per generation. Invalidate it
  -- whenever the collision hull changes so native targets see the new body.
  b.generation=b.generation+1
  b.serial=0
  b.shape=compact and b.compactShape or b.fullShape
  b.definition.collision=b.shape
  local c=b.settings
  local radius=c.shellSphereRadius
  b.definition.halfWidth=(compact and radius or c.shellCubeWidth*.5+radius)
  b.definition.halfHeight=(compact and radius or c.shellCubeHeight*.5+radius)
  b.definition.frontExtent=(compact and radius or c.shellCubeLength*.5+radius)
  b.definition.rearExtent=b.definition.frontExtent
  b.lastPose=nil
  sharedSolver.clearChassisContacts(b.state)
end
local function updateFloorShape(b,dt)
  local st=b.state
  if not terra.getSurfaceHeightBelow then return end
  local c=b.settings
  local surface=terra.getSurfaceHeightBelow(st.pos.x,st.pos.y,
    st.pos.z+max(2,c.shellCubeHeight+2))
  if type(surface)~='number' or surface~=surface then return end
  local dist=st.pos.z-surface
  local radius=c.shellSphereRadius
  -- Only floor-like upward normals activate the compact underside hull.
  -- A vertical wall contact therefore retains the full anti-tunnel shape.
  local n=groundContacts.surfaceNormal(st.pos.x,st.pos.y,surface,nil,'projectile')
  if n and n.z<0.58 then return end
  local lowest=radius
  for _,sp in ipairs(b.fullShape.spheres) do
    local p=point(st,sp[1],sp[2],sp[3])
    lowest=max(lowest,st.pos.z-(p.z-sp[4]))
  end
  local fall=max(0,-b.velocity.z)*min(max(dt,0),1/60)
  -- When the extended hull is about to touch a floor, swap to the center
  -- sphere before the large volume can prop the visible ball in midair.
  if not b.compact and dist<=lowest+0.12+fall then
    assignShape(b,true)
  elseif b.compact and dist>lowest+0.50 and b.velocity.z>0 then
    -- Keep the compact shape throughout small bounces. Re-arm the full
    -- anti-tunnel hull after an actual, sufficiently high rebound.
    assignShape(b,false)
  end
end
-- Local +Y is forward. Rear bell tapers to the cylindrical body; the nose
-- ends in a cone. Five contact spheres cover its main axis.
local missileShape,missileShapeLength,missileShapeRadius
local function missileShapeFor(c)
  local l,r=c.missileLength,c.missileRadius
  if missileShape and missileShapeLength==l and missileShapeRadius==r then return missileShape end
  local rows={
    {0,-l*.44,0,r*.7},{0,-l*.24,0,r},
    {0,0,0,r},{0,l*.23,0,r},{0,l*.42,0,r*.45},
  }
  missileShape={spheres=rows,faces={}}
  missileShapeLength,missileShapeRadius=l,r
  return missileShape
end
-- Collision geometry belongs to the machine-gun profile, not the tank configuration.
local function gunShapeFor(c)
  local r=c.shape=='cylinder' and c.cylinderRadius or c.shellSphereRadius
  if c.shape=='cube' then return shapeFor(c),c.shellSphereRadius,c.shellCubeLength*.5+c.shellSphereRadius end
  local half=c.cylinderLength*0.5
  local spacing=math.max(r*1.5,0.02)
  local count=math.min(12,math.max(2,math.ceil(c.cylinderLength/spacing)))
  local spheres={}
  for i=0,count do spheres[#spheres+1]={0,-half+c.cylinderLength*i/count,0,r} end
  return {spheres=spheres,faces={}},r,half+r
end
local function makeBody(pos,dir,owner,missile,inheritVelocity,gun)
  local source=missile and missileCfg.get() or gun and gunCfg.get() or cfg.get()
  local c={}
  for key,value in pairs(source) do c[key]=value end
  local forward=normal(dir)
  if not forward then return nil end
  local guide=abs(forward.z)<.94 and v(0,0,1) or v(0,1,0)
  local right=normal(cross(forward,guide)) or v(1,0,0)
  local up=normal(cross(right,forward)) or v(0,0,1)
  local gunShape,gunRadius,gunHalfExtent
  if gun then gunShape,gunRadius,gunHalfExtent=gunShapeFor(c) end
  local shape=missile and missileShapeFor(c) or gun and gunShape or shapeFor(c)
  -- The visible ball, collision body and rigid-body center all share
  -- the same position. The firing tank is excluded from self-collision.
  local center=v(pos.x,pos.y,pos.z)
  local st={pos=center,right=right,forward=forward,up=up,
    moveSpeed=(missile or gun) and scale(add(scale(forward,missile and c.missileSpeed or c.shellSpeed),inheritVelocity or v(0,0,0)),1/50) or scale(forward,c.shellSpeed/50),turnSpeed=v(0,0,0)}
  serial=serial+1
  local entityId=collisionIdBase+serial
  local ownerId=owner and owner.getInstanceId and owner.getInstanceId() or nil
  local radius=missile and c.missileRadius or gun and gunRadius or c.shellSphereRadius
  local definition=gun and (c.shape=='cylinder' and {collision=shape,halfWidth=radius,halfHeight=radius,frontExtent=gunHalfExtent,rearExtent=gunHalfExtent}
    or {collision=shape,halfWidth=c.shellCubeWidth*.5+radius,halfHeight=c.shellCubeHeight*.5+radius,
    frontExtent=c.shellCubeLength*.5+radius,rearExtent=c.shellCubeLength*.5+radius})
    or missile and {collision=shape,halfWidth=radius*1.35,halfHeight=radius*1.35,
    frontExtent=c.missileLength*.5,rearExtent=c.missileLength*.5}
    or {collision=shape,halfWidth=c.shellCubeWidth*0.5+radius,
    halfHeight=c.shellCubeHeight*0.5+radius,
    frontExtent=c.shellCubeLength*0.5+radius,
    rearExtent=c.shellCubeLength*0.5+radius}
  local body={state=st,shape=shape,fullShape=shape,compactShape=not missile and (not gun or c.shape=='cube') and compactShapeFor(c) or nil,compact=false,settings=c,definition=definition,owner=owner,ownerEntityId=ownerId,
    entityId=entityId,generation=entityId,serial=0,mass=missile and c.missileMass or c.shellMass,
    velocity=(missile or gun) and add(scale(forward,missile and c.missileSpeed or c.shellSpeed),inheritVelocity or v(0,0,0)) or scale(forward,c.shellSpeed),distance=0,age=0,
    maxDistance=missile and c.missileMaxDistance or c.shellMaxDistance,gravity=missile and c.missileGravity or c.shellGravity,
    missile=missile,gun=gun,effectModel=gun and owner.getModel(),initialForward=forward,
    launchPos=gun and v(pos.x,pos.y,pos.z) or nil,
    missileLength=missile and c.missileLength or nil,
    missileRadius=missile and c.missileRadius or nil,
    bounce=missile and 0 or c.shellRestitution,lastPose=nil}
  st.centreOfMass=v(0,0,0)
  st.mass=body.mass
  -- The same scalar turnMass is consumed by the shared contact solver and
  -- transmitted in the normal registered-body packet to the Atlas worker.
  st.turnMass=missile and max(1,body.mass*(c.missileLength*c.missileLength+4*radius*radius)/12)
    or gun and c.shape=='cylinder' and max(0.00001,body.mass*(4*gunHalfExtent*gunHalfExtent+4*radius*radius)/12*c.shellInertiaMultiplier)
    or max(1,body.mass*(c.shellCubeLength*c.shellCubeLength+c.shellCubeWidth*c.shellCubeWidth)/12
    *c.shellInertiaMultiplier)
  st.elasticity=missile and 0 or body.bounce
  st._envContactRestitution=st.elasticity
  st._envContactFriction=missile and 0 or c.shellGroundFriction
  st._envContactRollingResistance=missile and 0 or c.shellRollingResistance
  projectileById[entityId]=body
  return body
end
local function visualCenter(b) return b.state.pos end
-- Turn speed is stored in GTA units (rad/s / 50), consistent with landVehicle.
-- Damp after collisions and before angular integration, independent of substep rate.
local function dampAngular(st,dt,c)
  local t=st.turnSpeed
  local decay=math.exp(-max(0,c.shellAngularDamping)*dt)
  local x,y,z=t.x*decay,t.y*decay,t.z*decay
  local maxSpeed=math.rad(max(0,c.shellMaxAngularSpeed))/50
  local magnitude=sqrt(x*x+y*y+z*z)
  if magnitude>maxSpeed and magnitude>1e-12 then
    local ratio=maxSpeed/magnitude
    x,y,z=x*ratio,y*ratio,z*ratio
  end
  t.x,t.y,t.z=x,y,z
end
-- The existing authored-COL oracle supplies static face/side/underside
-- contact rows. Ground height and normal come from the same shared oracle
-- used for vehicle wheel/underside support. Only the shared chassis manifold
-- solver below can change velocity or pose; this module never reflects a
-- velocity, clamps to a floor, or invents a bounce impulse.
local function worldContactRows(b)
  local st=b.state
  local hits=staticCOL.sample(st,b.shape,b.lastPose)
  -- Shared authored-COL contacts also include elevated decks and rooftops,
  -- where the terrain-height probe alone cannot identify underside support.
  -- Switch before resolving the contact so the extended anti-tunneling hull
  -- cannot suspend the small visible sphere above an upward-facing surface.
  if not b.compact and b.compactShape then
    for _,h in ipairs(hits) do
      if (tonumber(h[3]) or 0)>0.65 then
        assignShape(b,true)
        hits=staticCOL.sample(st,b.shape,nil)
        break
      end
    end
  end
  b.lastPose=staticCOL.snapshotPose(st,b.lastPose)
  -- Locate the lowest authored sphere in each body quadrant. This provides
  -- stable ground anchors for oblique contact without a separate floor solver
  -- and avoids sampling 27 terrain heights on every substep.
  if terra.getSurfaceHeightBelow then
    local picked={}
    local r,f,u=st.right,st.forward,st.up
    for _,sp in ipairs(b.shape.spheres) do
      local p=point(st,sp[1],sp[2],sp[3])
      local q=(sp[1]>=0 and 1 or 2)+(sp[2]>=0 and 0 or 2)
      local candidate=p.z-sp[4]
      if not picked[q] or candidate<picked[q].bottom then
        picked[q]={sp=sp,p=p,bottom=candidate}
      end
    end
    for i=1,4 do
      local item=picked[i]
      if item and #hits<8 then
        local sp,p=item.sp,item.p
        -- Query the same surface service as normal vehicle ground support.
        local surface=terra.getSurfaceHeightBelow(p.x,p.y,p.z+max(2,sp[4]+1))
        if type(surface)=='number' and surface==surface then
          local nx,ny,nz=0,0,1
          local n=groundContacts.surfaceNormal(p.x,p.y,surface,nil,'projectile')
          if n then nx,ny,nz=n.x,n.y,n.z end
          local vn=b.velocity.x*nx+b.velocity.y*ny+b.velocity.z*nz
          local gap=(p.z-surface)*nz-sp[4]
          -- Preserve approaching contacts for the shared manifold's
          -- speculative crossing check instead of teleporting on overlap.
          if gap<max(.025,-vn/120+.035) then
            local lx=sp[1]-sp[4]*(nx*r.x+ny*r.y+nz*r.z)
            local ly=sp[2]-sp[4]*(nx*f.x+ny*f.y+nz*f.z)
            local lz=sp[3]-sp[4]*(nx*u.x+ny*u.y+nz*u.z)
            local plane=nx*p.x+ny*p.y+nz*p.z-gap-sp[4]
            hits[#hits+1]={nx,ny,nz,-gap,p.x-st.pos.x,p.y-st.pos.y,p.z-st.pos.z,lx,ly,lz,plane}
          end
        end
      end
    end
  end
  return hits
end
-- Gun visuals use a confirmed surface, not a witness point on the tank-sized
-- gun collision hull. The gun retains its existing full contact shape/solver.
local function gunStaticHit(b,dt)
  local velocity=b.velocity
  local speed=length(velocity)
  if speed<0.001 or not terra.hasStaticRays() then return end
  local dir=scale(velocity,1/speed)
  -- Advance by this frame's travel plus the actual forward collision extent.
  -- One world ray per gun per GE update, not per 120 Hz physics substep.
  local reach=speed*dt+b.definition.frontExtent
  local p=b.state.pos
  local dist=terra.castStaticRay(p.x,p.y,p.z,dir.x,dir.y,dir.z,reach)
  if type(dist)=='number' and dist>=0.12 and dist<=reach then
    return v(p.x+dir.x*dist,p.y+dir.y*dist,p.z+dir.z*dist)
  end
end
local function gunWorldPlanePoint(b,row)
  -- Static COL row[5..7] is the projectile's own witness, not the surface.
  -- The engine world-plane in row[11] gives the real hit plane.
  local st=b.state
  local nx,ny,nz=row[1],row[2],row[3]
  local x,y,z=st.pos.x+row[5],st.pos.y+row[6],st.pos.z+row[7]
  local offset=row[11]-(nx*x+ny*y+nz*z)
  x,y,z=x+nx*offset,y+ny*offset,z+nz*offset
  local dx,dy,dz=x-b.launchPos.x,y-b.launchPos.y,z-b.launchPos.z
  -- Do not present an extended-hull contact behind the barrel as an impact.
  if dx*b.initialForward.x+dy*b.initialForward.y+dz*b.initialForward.z<0.12 then return end
  return v(x,y,z)
end
local function gunVehicleSurface(b,modelId)
  -- GELua vehicle collisions transmit a projectile-surface witness. Reconstruct
  -- the first actual TARGET-surface intersection along the fired trajectory.
  local entity=geLuaRegistry.get(modelId)
  if not entity then return end
  -- Passive presentation access: collision snapshots advance worker packet
  -- serials, so never request one merely to place an effect.
  local state,shape=entity.instance.getDestructionVfxTarget()
  if not state or not shape then return end
  local spheres=shape and shape.spheres
  if not spheres or #spheres==0 then return end
  local from,dir=b.launchPos,b.initialForward
  local limit=b.maxDistance
  local closest=math.huge
  for _,sp in ipairs(spheres) do
    local center=point(state,sp[1],sp[2],sp[3])
    local delta=sub(from,center)
    local projection=dot(delta,dir)
    local discriminant=projection*projection-dot(delta,delta)+sp[4]*sp[4]
    if discriminant>=0 then
      local root=sqrt(discriminant)
      local entry=-projection-root
      -- Muzzle already inside the target sphere: use its exit surface,
      -- never spawn an impact at the gun's own zero-distance origin.
      if entry<0 then entry=-projection+root end
      if entry>=0.12 and entry<=limit and entry<closest then closest=entry end
    end
  end
  if closest<math.huge then
    return v(from.x+dir.x*closest,from.y+dir.y*closest,from.z+dir.z*closest)
  end
end
local function gunNativeSurface(b,targetId)
  local vehicle=be:getObjectByID(targetId)
  if not vehicle then return end
  local bb=vehicle:getSpawnWorldOOBB()
  local center,extent=bb:getCenter(),bb:getHalfExtents()
  local from,dir=b.launchPos,b.initialForward
  local offset=v(center.x-from.x,center.y-from.y,center.z-from.z)
  local near,far=-math.huge,math.huge
  for i=0,2 do
    local axis=bb:getAxis(i)
    local radius=i==0 and extent.x or i==1 and extent.y or extent.z
    local projected=dot(offset,axis)
    local along=dot(dir,axis)
    if abs(along)<1e-8 then
      if abs(projected)>radius then return end
    else
      local first,second=(projected-radius)/along,(projected+radius)/along
      if first>second then first,second=second,first end
      near,far=max(near,first),min(far,second)
      if near>far then return end
    end
  end
  if near<0 then near=far end
  local limit=b.maxDistance
  if near>=0.12 and near<=limit then
    return v(from.x+dir.x*near,from.y+dir.y*near,from.z+dir.z*near)
  end
end
local function gunWorkerPoint(b,hit,kind,targetId)
  -- The native/manual worker's 10-field impact packet has world coordinates
  -- in [1..3]. No projectile-position or muzzle fallback is valid here.
  if not hit or type(hit[1])~='number' or type(hit[2])~='number' or
    type(hit[3])~='number' then return end
  local p=v(hit[1],hit[2],hit[3])
  if targetId and targetId>0 then
    local surface=kind=='gelua' and gunVehicleSurface(b,targetId) or
      kind=='native' and gunNativeSurface(b,targetId)
    if surface then return surface end
  end
  -- Native/ambient contacts cannot expose a target COL in the GE reply.
  -- Only accept a genuine forward world contact, never the firing origin.
  local delta=sub(p,b.launchPos)
  if dot(delta,b.initialForward)<0.12 then return end
  return p
end
local function impactEffect(b,kind,where,target,impacts)
  if b.gun then
    -- Water entry owns all subsequent impact presentation for this bullet.
    if b.waterImpactPlayed then return end
    if where and (kind=='water' or clock>=(b.nextImpactTime or -1)) then
      if kind=='water' then b.waterImpactPlayed=true end
      b.nextImpactTime=clock+0.12
      -- One authoritative world point is passed to BOTH emitters.
      if kind=='water' then gunImpactParticles.waterSplash(where)
      else gunImpactParticles.impact(where,b.effectModel) end
      gunSfx.play(kind=='water' and 'water' or (target and (target.kind=='gelua' or target.kind=='native' or target.kind=='ambient' or target.kind=='fragment')) and 'metal' or 'static',where,b.aiControlled)
    end
  else
    local pos=where or visualCenter(b)
    if b.missile then
      local directAircraft
      for _,hit in ipairs(impacts or {}) do
        if hit[10]==2 and hit[12]~=0 then
          directAircraft=directAircraft or {}
          directAircraft[hit[9]]=true
        end
      end
      explosionBody.spawn(pos,false,'Missile',nil,nil,directAircraft)
      if kind=='water' then explosionBody.waterSplash(pos) end
    else destructionVfx.impact(pos,target) end
  end
end

-- Feed the projectile into precisely the same registered manual-body packet
-- pipeline used by cars, helicopters, boats, planes, and hovercraft.
function M.appendCollisionBodies(rows)
  for _,b in ipairs(active) do
    if not b.dead then
      local st=b.state
      b.serial=b.serial+1
      rows[#rows+1]={entityId=b.entityId,generation=b.generation,serial=b.serial,
        definition=b.definition,state=st,visualPose=st,
        ownerEntityId=b.ownerEntityId,projectile=b.gun and 2 or b.missile and 1 or 3,
        isHelicopter=true,wheelSupport=0}
    end
  end
  return rows
end

-- Called by the normal EnvTraffic worker reply after the genuine common
-- collision solver has changed the projectile velocity / pose. For native
-- Atlas contacts the worker also forwards the reciprocal impulse to Atlas.
function M.applyCollisionResponse(id,generation,seq,dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts)
  local b=projectileById[tonumber(id)]
  if not b or b.dead or generation~=b.generation or seq>b.serial then return false end
  local st=b.state
  local incomingVelocity=v(b.velocity.x,b.velocity.y,b.velocity.z)
  b.velocity=add(b.velocity,scale(v(dvx or 0,dvy or 0,dvz or 0),50))
  st.pos=add(st.pos,v(dpx or 0,dpy or 0,dpz or 0))
  st.moveSpeed=scale(b.velocity,1/50)
  b.dead=true
  -- The existing GELua/GELua contact mixer already plays impact audio.
  -- V596's unconditional hit() created a duplicate. Only the worker's
  -- explicitly Atlas-originated contact rows receive this supplemental sound.
  local strongest,peak=nil,0
  for _,hit in ipairs(type(impacts)=='table' and impacts or {}) do
    if type(hit)=='table' and tonumber(hit[8])==1 then
      local ix,iy,iz=tonumber(hit[4]) or 0,tonumber(hit[5]) or 0,tonumber(hit[6]) or 0
      local magnitude=math.sqrt(ix*ix+iy*iy+iz*iz)
      if magnitude>peak then peak=magnitude;strongest=hit end
    end
  end
  local anyHit=type(impacts)=='table' and impacts[1]
  local source=strongest or anyHit
  local target=source and tonumber(source[9])
  local code=source and tonumber(source[10])
  local kind=code==1 and 'native' or code==2 and (target and fragments.isDetachedBody(target) and 'fragment' or 'gelua') or code==3 and 'ambient' or nil
  local contact=b.gun and gunWorkerPoint(b,source,kind,target) or
    (type(source)=='table' and v(tonumber(source[1]) or st.pos.x,
      tonumber(source[2]) or st.pos.y,tonumber(source[3]) or st.pos.z) or visualCenter(b))
  if not b.impactTriggered then
    impactEffect(b,'worker',contact,target and target>0 and kind and {kind=kind,id=target} or nil,impacts)
    if b.gun and target and contact and healthSettings.get().gunEnabled>=0.5 then
      if kind=='gelua' then
        local entity=geLuaRegistry.get(target)
        if entity then
          health.gun(entity,function() geLuaRegistry.setDisabled(entity.id,true) end)
          if entity.kind=='car' then
            entity.instance.onTankProjectileImpact(contact,incomingVelocity,true)
          elseif entity.kind=='plane' or entity.kind=='helicopter' then
            require('envTraffic/diagnostics/aircraftComponents').onGunImpact(entity.instance,entity.kind,contact)
          end
        end
      elseif kind=='ambient' then
        require('envTraffic/fleet/core').onGunProjectileImpact(target,contact,incomingVelocity)
      end
    end
    if kind=='gelua' and target then
      local entity=geLuaRegistry.get(target)
      if not b.gun and entity and entity.kind=='car' and entity.instance.onTankProjectileImpact then
        entity.instance.onTankProjectileImpact(contact,incomingVelocity)
      end
    end
    if not b.gun and kind=='ambient' and target then
      local fleet=require('envTraffic/fleet/core')
      if fleet.onTankProjectileImpact then
        fleet.onTankProjectileImpact(target,contact,incomingVelocity)
      end
    end
  end
  if strongest and peak>0 and not b.gun then
    local audioPos=contact or visualCenter(b)
    local closing=tonumber(strongest[7]) or 0
    if closing>0 then
      collisionSfx.hit('tankShell:'..tostring(b.entityId),audioPos.x,audioPos.y,audioPos.z,
        peak,closing,'body')
    end
  end
  return true
end
local function ownerCannotFire(owner)
  if not owner or not owner.getManagerStatus then return false end
  local status=owner.getManagerStatus()
  return status.disabled or status.waterDisabled
end
function M.fire(pos,dir,owner,reloadOwner)
  if ownerCannotFire(owner) then return false,'Vehicle disabled or submerged' end
  if not pos or not dir then return false,'No articulated tank muzzle available' end
  local key=reloadOwner or owner or unownedCannon
  local previous=cannonLastShotByOwner[key]
  if previous and clock-previous<cfg.get().shellReload then return false,'Cannon reloading' end
  local body=makeBody(v(pos.x,pos.y,pos.z),v(dir.x,dir.y,dir.z),owner)
  if not body then return false,'Invalid muzzle direction' end
  active[#active+1]=body
  burstMuzzleSmoke(pos)
  cannonLastShotByOwner[key]=clock
  lastShot=clock
  return true
end
function M.canFireMissile(owner)
  local previous=missileLastShotByOwner[owner]
  return not previous or clock-previous>=missileCfg.get().missileReload
end
function M.fireMissile(pos,dir,owner,inheritVelocity,mirroredPos)
  if ownerCannotFire(owner) then return false,'Vehicle disabled or submerged' end
  if not pos or not dir then return false,'No aircraft missile mount available' end
  if not owner then return false,'No aircraft missile owner' end
  if not M.canFireMissile(owner) then return false,'Missile reloading' end
  -- A mirrored dummy is one firing event with two independently simulated missiles.
  -- Reserve both mesh slots before creating either projectile so a full pool
  -- cannot silently fire only one side.
  local visible=missileCfg.get().debugProjectileBody
  local visual=missileVisuals.acquire(owner,visible)
  if not visual then return false,'No prepared missile mesh available for this aircraft' end
  local mirrorVisual
  if mirroredPos then
    mirrorVisual=missileVisuals.acquire(owner,visible)
    if not mirrorVisual then
      missileVisuals.release(visual)
      return false,'Two prepared missile meshes required for mirrored launch'
    end
  end
  local body=makeBody(pos,dir,owner,true,inheritVelocity)
  if not body then
    missileVisuals.release(visual)
    if mirrorVisual then missileVisuals.release(mirrorVisual) end
    return false,'Invalid missile direction'
  end
  body.visual=visual
  body.trail=missileTrail.acquire()
  body.sound=missileSfx.acquire()
  missileSfx.launch(body.sound,body.state.pos)
  missileTrail.place(body.trail,body.state,body.missileLength)
  active[#active+1]=body
  if mirrorVisual then
    local mirrorBody=makeBody(mirroredPos,dir,owner,true,inheritVelocity)
    mirrorBody.visual=mirrorVisual
    mirrorBody.trail=missileTrail.acquire()
    mirrorBody.sound=missileSfx.acquire()
    missileSfx.launch(mirrorBody.sound,mirrorBody.state.pos)
    missileTrail.place(mirrorBody.trail,mirrorBody.state,mirrorBody.missileLength)
    active[#active+1]=mirrorBody
  end
  missileLastShotByOwner[owner]=clock
  lastMissileShot=clock
  return true
end
function M.canFireMachineGun(owner)
  local previous=gunLastShotByOwner[owner]
  if not previous then return true end
  local c=gunCfg.get()
  local interval=c.shellReload
  if owner.getModel()=='polmav' then interval=interval/c.polmavFireRateMultiplier end
  return clock-previous>=interval
end
function M.fireMachineGun(pos,dir,owner,inheritVelocity,mirroredPos,aiControlled)
  if ownerCannotFire(owner) then return false,'Vehicle disabled or submerged' end
  if not pos or not dir then return false,'No aircraft machine gun mount available' end
  local c=gunCfg.get()
  if not M.canFireMachineGun(owner) then return false,'Machine gun reloading' end
  local visible=c.debugProjectileBody
  local visual=gunVisuals.acquire(owner,visible)
  if not visual then return false,'No prepared gun projectile mesh available' end
  local mirrorVisual
  if mirroredPos then
    mirrorVisual=gunVisuals.acquire(owner,visible)
    if not mirrorVisual then
      gunVisuals.release(visual)
      return false,'Two prepared gun projectile meshes required'
    end
  end
  local body=makeBody(pos,dir,owner,false,inheritVelocity,true)
  if not body then
    gunVisuals.release(visual)
    if mirrorVisual then gunVisuals.release(mirrorVisual) end
    return false,'Invalid machine gun direction'
  end
  body.gunVisual=visual
  body.aiControlled=aiControlled
  active[#active+1]=body
  if mirrorVisual then
    local opposite=makeBody(mirroredPos,dir,owner,false,inheritVelocity,true)
    if opposite then
      opposite.gunVisual=mirrorVisual
      opposite.aiControlled=aiControlled
      active[#active+1]=opposite
      explosionBody.muzzleFlash(mirroredPos,dir)
      gunSfx.play('gunfire',mirroredPos,nil,opposite.effectModel)
    else
      gunVisuals.release(mirrorVisual)
    end
  end
  gunLastShotByOwner[owner]=clock
  explosionBody.muzzleFlash(pos,dir)
  gunSfx.play('gunfire',pos,nil,body.effectModel)
  return true
end
local function assistedAircraftDirection(pos,dir,mirrored,target,weight)
  local origin=mirrored and scale(add(pos,mirrored),.5) or pos
  local toward=normal(sub(target,origin))
  if not toward or dot(dir,toward)<0.8660254037844386 then return dir end
  return normal(add(scale(dir,1-weight),scale(toward,weight)))
end
function M.fireAircraftWeapon(owner,missile,aiTarget)
  if missile then
    if not M.canFireMissile(owner) then return false,'Missile reloading' end
    local pos,dir,velocity,mirrored=owner.getMissileFiringTransform()
    if not pos then return false,'No missile weapon dummy on this aircraft' end
    if aiTarget then dir=assistedAircraftDirection(pos,dir,mirrored,aiTarget,.35) end
    return M.fireMissile(pos,dir,owner,velocity,mirrored)
  end
  if not M.canFireMachineGun(owner) then return false,'Machine gun reloading' end
  local pos,dir,velocity,mirrored,directionFinal=owner.getMachineGunFiringTransform(aiTarget)
  if not pos then return false,'No machine gun dummy on this aircraft' end
  if aiTarget and not directionFinal then dir=assistedAircraftDirection(pos,dir,mirrored,aiTarget,.65) end
  return M.fireMachineGun(pos,dir,owner,velocity,mirrored,aiTarget~=nil)
end
function M.update(dt,geLua)
  dt=clamp(tonumber(dt) or 0,0,0.15);clock=clock+dt
  missileTrail.setPaused(dt<=0)
  updateMuzzleSmoke(dt)
  gunImpactParticles.update(dt)
  for i=#active,1,-1 do
    local b=active[i]
    local elapsed=0
    local dead=false
    local sweptWorldHit=b.gun and not b.dead and not b.waterImpactPlayed and gunStaticHit(b,dt) or nil
    if sweptWorldHit then impactEffect(b,'static',sweptWorldHit) end
    while elapsed<dt-1e-8 do
      local h=min(1/120,dt-elapsed);elapsed=elapsed+h
      local st=b.state
      local old=v(st.pos.x,st.pos.y,st.pos.z)
      -- Shared vehicle solver processes vertical and non-vertical contacts.
      -- GTA physics velocity units are metres/second divided by 50.
      if b.compactShape then updateFloorShape(b,h) end
      local contacts=worldContactRows(b)
      if not b.missile and not b.gun and not b.impactTriggered and b.age>0.025 then
        for _,row in ipairs(contacts) do
          local nx,ny,nz=row[1],row[2],row[3]
          local closing=-(b.velocity.x*nx+b.velocity.y*ny+b.velocity.z*nz)
          if row[4]>=-0.04 and closing>3 then
            local p=v(st.pos.x+row[5],st.pos.y+row[6],st.pos.z+row[7])
            b.impactTriggered=true
            destructionVfx.impact(p)
            break
          end
        end
      end
      if b.missile then
        for _,row in ipairs(contacts) do
          if row[4]>=-0.02 then
            local contact=v(st.pos.x+row[5],st.pos.y+row[6],st.pos.z+row[7])
            impactEffect(b,'static',contact)
            dead=true
            b.impactTriggered=true
            break
          end
        end
        if not dead then
          local surface=terra.waterSurfaceAt(st.pos.x,st.pos.y,st.pos.z)
          if surface and st.pos.z<=surface+.12 then
            impactEffect(b,'water',v(st.pos.x,st.pos.y,surface))
            dead=true
            b.impactTriggered=true
          end
        end
        if dead then break end
      else
        if b.gun and not b.waterImpactPlayed and not sweptWorldHit and clock>=(b.nextImpactTime or -1) then
          for _,row in ipairs(contacts) do
            local closing=-(b.velocity.x*row[1]+b.velocity.y*row[2]+b.velocity.z*row[3])
            if row[4]>=-0.04 and closing>3 then
              local impact=gunWorldPlanePoint(b,row)
              if impact then impactEffect(b,'static',impact);break end
            end
          end
        end
        sharedSolver.resolveChassisContacts(st,contacts,h*50)
        b.velocity=scale(st.moveSpeed,50)
      end
      b.velocity.z=b.velocity.z-b.gravity*h
      st.moveSpeed=scale(b.velocity,1/50)
      -- Preserve the existing orientation/turn integration used by vehicles.
      sharedSolver.applyMoveSpeed(st,h*50)
      if not b.missile then
        dampAngular(st,h,b.settings)
        sharedSolver.applyTurnSpeed(st,h*50)
      end
      if b.gun and not b.waterImpactPlayed and b.velocity.z<0 then
        local surface=terra.waterSurfaceAt(st.pos.x,st.pos.y,st.pos.z)
        if surface and old.z>surface and st.pos.z<=surface then
          local fraction=(old.z-surface)/(old.z-st.pos.z)
          impactEffect(b,'water',v(old.x+(st.pos.x-old.x)*fraction,old.y+(st.pos.y-old.y)*fraction,surface))
        end
      end
      b.age=b.age+h;b.distance=b.distance+length(sub(st.pos,old))
      if b.distance>b.maxDistance or b.age>(b.gun and b.settings.maxLifetime or 10) then dead=true;break end
      if b.gun then
        local velocity=length(b.velocity)
        if velocity<b.settings.minSpeed or
          (velocity>1e-8 and dot(b.velocity,b.initialForward)<velocity*math.cos(math.rad(b.settings.maxDeflection))) then
          dead=true;break
        end
      end
    end
    if b.trail and not (dead or b.dead) then missileTrail.place(b.trail,b.state,b.missileLength) end
    if dead or b.dead then
      if dead and not b.dead and not b.missile and not b.gun then destructionVfx.expiry(visualCenter(b)) end
      if b.trail then missileTrail.release(b.trail);b.trail=nil end
      if b.sound then missileSfx.release(b.sound);b.sound=nil end
      if b.visual then missileVisuals.release(b.visual);b.visual=nil end
      if b.gunVisual then gunVisuals.release(b.gunVisual);b.gunVisual=nil end
      projectileById[b.entityId]=nil
      table.remove(active,i)
    end
  end
  missileSfx.update(dt,active)
end
-- Preview uses precisely the same geometry and leading-face placement as a
-- real projectile, but allocates no physics entity, light, or collision state.
local function makeBodyPreview(pos,dir,c)
  local forward=normal(dir)
  if not forward then return nil end
  local guide=abs(forward.z)<.94 and v(0,0,1) or v(0,1,0)
  local right=normal(cross(forward,guide)) or v(1,0,0)
  local up=normal(cross(right,forward)) or v(0,0,1)
  return {shape=shapeFor(c),state={pos=v(pos.x,pos.y,pos.z),
    right=right,forward=forward,up=up}}
end
-- Solid missile visuals are prepared on aircraft spawn and never created while firing.
function M.render(previewPos,previewDir,missilePreviewPos,missilePreviewDir,trafficDebug)
  local showMissile=missileCfg.get().debugProjectileBody
  local showGun=gunCfg.get().debugProjectileBody
  for _,b in ipairs(active) do
    if b.missile and b.visual then
      missileVisuals.setVisible(b.visual,showMissile)
      if showMissile then missileVisuals.place(b.visual,b.state) end
    end
  end
  for _,b in ipairs(active) do
    if b.gunVisual then
      gunVisuals.setVisible(b.gunVisual,showGun)
      if showGun then gunVisuals.place(b.gunVisual,b.state) end
    end
  end
  if not (debugDrawer and vec3 and ColorF) then return end
  local c=cfg.get()
  local mc=missileCfg.get()
  local ball=ColorF(0.025,0.025,0.025,1)
  local hull=ColorF(0.1,1,0.85,0.25)
  local compactHull=ColorF(0.2,1,0.25,0.50)
  if c.debugShellCollision and previewPos and previewDir then
    local preview=makeBodyPreview(previewPos,previewDir,c)
    if preview then
      for _,sphere in ipairs(preview.shape.spheres) do
        local p=point(preview.state,sphere[1],sphere[2],sphere[3])
        if debugDrawer.drawSphere then debugDrawer:drawSphere(vec3(p.x,p.y,p.z),sphere[4],hull) end
      end
    end
  end
  if missilePreviewPos and missilePreviewDir then
    local forward=normal(missilePreviewDir)
    if forward then
      if mc.debugAimLine then
        local endPos=add(missilePreviewPos,scale(forward,80))
        debugDrawer:drawLine(vec3(missilePreviewPos.x,missilePreviewPos.y,missilePreviewPos.z),
          vec3(endPos.x,endPos.y,endPos.z),ColorF(0.1,0.9,1,1),2)
      end
      if mc.debugProjectileCollision then
        local guide=abs(forward.z)<.94 and v(0,0,1) or v(0,1,0)
        local right=normal(cross(forward,guide)) or v(1,0,0)
        local up=normal(cross(right,forward)) or v(0,0,1)
        local preview={pos=missilePreviewPos,right=right,forward=forward,up=up}
        for _,sp in ipairs(missileShapeFor(mc).spheres) do
          local p=point(preview,sp[1],sp[2],sp[3])
          debugDrawer:drawSphere(vec3(p.x,p.y,p.z),sp[4],hull)
        end
      end
    end
  end
  if trafficDebug and #active>0 then
    local camera=core_camera.getPosition()
    local textColor=ColorF(1,.91,.1,1)
    local background=ColorI(0,0,0,230)
    local labeled=0
    for _,b in ipairs(active) do
      local p=b.state.pos
      local dx,dy,dz=p.x-camera.x,p.y-camera.y,p.z-camera.z
      if dx*dx+dy*dy+dz*dz<95*95 then
        local name=b.missile and 'MISSILE' or b.gun and 'GUN ROUND' or 'TANK SHELL'
        local vel=b.velocity
        local speed=math.sqrt(vel.x*vel.x+vel.y*vel.y+vel.z*vel.z)/0.3048
        local msg=string.format('PROJECTILE %s #%d | %.1f ft/s | -- Hz | ACTIVE',
          name,b.entityId,speed)
        local at=vec3(p.x,p.y,p.z+0.6)
        if debugDrawer.drawTextAdvanced then
          debugDrawer:drawTextAdvanced(at,String(' '..msg..' '),textColor,true,false,background)
        else
          debugDrawer:drawText(at,msg,textColor)
        end
        labeled=labeled+1
        if labeled>=35 then break end
      end
    end
  end
  for _,b in ipairs(active) do
    local n=visualCenter(b)
    if b.missile then
      -- Solid mesh was posed above, independent of debug draw availability.
    elseif not b.gun and debugDrawer.drawSphere then
      debugDrawer:drawSphere(vec3(n.x,n.y,n.z),max(.12,c.shellSphereRadius*.6),ball)
    end
    if (b.missile and mc.debugProjectileCollision) or (not b.missile and (b.gun and b.settings.debugShellCollision or (not b.gun and c.debugShellCollision))) then
      for _,sp in ipairs(b.shape.spheres) do
        local p=point(b.state,sp[1],sp[2],sp[3])
        if debugDrawer.drawSphere then debugDrawer:drawSphere(vec3(p.x,p.y,p.z),sp[4],b.compact and compactHull or hull) end
      end
      if not b.missile and (not b.gun or b.settings.shape=='cube') then
        local front=point(b.state,0,b.settings.shellCubeLength*.5,0)
        debugDrawer:drawLine(vec3(n.x,n.y,n.z),vec3(front.x,front.y,front.z),ColorF(0.1,0.85,1,1),2)
      end
    end
  end
end
function M.status() return {active=#active,lastShot=lastShot,lastMissileShot=lastMissileShot,clock=clock,mode='registeredGELuaAtlasCompoundBody'} end
function M.clear()
  for _,b in ipairs(active) do
    if b.trail then missileTrail.release(b.trail);b.trail=nil end
    if b.sound then missileSfx.release(b.sound);b.sound=nil end
    if b.visual then missileVisuals.release(b.visual);b.visual=nil end
    if b.gunVisual then gunVisuals.release(b.gunVisual);b.gunVisual=nil end
  end
  missileVisuals.clear()
  gunVisuals.clear()
  gunImpactParticles.clear()
  gunSfx.clear()
  missileTrail.clear()
  missileSfx.clear()
  removeSmokeObjects()
  active={};projectileById={};clock=0;lastShot=-1000;lastMissileShot=-1000
  cannonLastShotByOwner=setmetatable({}, {__mode='k'})
  missileLastShotByOwner=setmetatable({}, {__mode='k'})
  gunLastShotByOwner=setmetatable({}, {__mode='k'})
end
return M
