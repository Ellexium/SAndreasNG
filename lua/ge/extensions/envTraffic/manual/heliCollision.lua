local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error("GELua instance ID must be nonnegative") end
  local instanceSuffix=instanceId==0 and "" or "_"..tostring(instanceId)
-- Helicopters are manual EnvTraffic rigid bodies. The authored COL feeds the
-- same ground, static-world, VLua pair and Atlas solvers as a manual SA car.
-- Flight integration remains helicopter-specific; contact response does not.
local M={}
local core=require('envTraffic/physics/geRuntime')
local bodySlidingSettings=require('envTraffic/physics/bodySlidingSettings')
local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
local heliWheelGeometry=require('envTraffic/physics/heliWheelGeometry')
local heliHullSupports=require('envTraffic/physics/heliHullSupports')
local collisionDonor=require('envTraffic/catalog/collisionDonor')
local staticWorldCOL=require('envTraffic/physics/staticWorldCOL')
local contactDamage=require('envTraffic/physics/aircraftContactDamage')
local surfaceContinuity=require('envTraffic/physics/surfaceContinuity')
local terra=require('envTraffic/bridge/terraEnvironment')
local sounds=require('envTraffic/audio/collisionSfx')
local aircraftResponse=require('envTraffic/manual/aircraftCollisionResponse')
local stableRest=require('envTraffic/physics/stableRest')
local rotorDisc=require('envTraffic/physics/rotorDisc')
local vehicleRuntimeSettings=require('envTraffic/config/vehicleRuntimeSettings')
local gunImpactParticles=require('envTraffic/presentation/gunImpactParticles')
local springSfx=require('envTraffic/audio/customVehicleSfx')
local scrapeSfx=require('envTraffic/audio/scrapeSfx')
local abs,max,min,sqrt=math.abs,math.max,math.min,math.sqrt
local generation=0
local body,proxy,flight=nil,nil,nil
local repliedByCarrier={}
local reason='not spawned'
local time,steps,supports,worldContacts=0,0,0,0
local grounded=false
local lastWorldPose
local histories={}
local lookahead={}
local landingHistory={}
local hullHistory={}
local landingContacts={}
local landingWheels={}
local landingCount=0
local supportMode='wheels'
local rigidSupportShape=nil
local skidRestTicks=0
local worldSampleShape={spheres={},faces=nil,source='helicopter_rotor_disc'}
local slowRotorShape={spheres={},faces=nil,source='helicopter_rotor_blades'}
local nextRotorStrikeAt=0
local rotorBlockedUntil=0

local function worldCollisionShape()
  local shape=body and body.definition and body.definition.collision
  if not shape then return nil end
  local rotor=flight and flight.mainRotorCollision
  if not rotor or (tonumber(flight.rotorRPM) or 0)<0.15 then return shape end
  local cfg=vehicleRuntimeSettings.getPower()
  local extras=rotorDisc.build(rotor,flight.rotorRPM,flight.rotorAngle,cfg.heliRotorTipGrid,cfg.heliRotorTipCubeSize)
  if #extras==0 then return shape end
  local fast=rotorDisc.isDisc(rotor,flight.rotorRPM)
  local target=fast and worldSampleShape or slowRotorShape
  if fast and target.sourceShape==shape and target.sourceRotor==rotor then return target end
  local dst=target.spheres
  for i=#dst,1,-1 do dst[i]=nil end
  for i=1,#shape.spheres do dst[#dst+1]=shape.spheres[i] end
  for i=1,#extras do
    local sp=extras[i]
    -- DAE aircraft visuals use -right/-forward; core COL uses +right/+forward.
    dst[#dst+1]={-sp[1],-sp[2],sp[3],sp[4]}
  end
  target.faces=shape.faces
  target.rotorActive=true
  target.sourceShape=shape
  target.sourceRotor=rotor
  target.planRevision=(target.planRevision or 0)+1
  return target
end
local function terrainHeight(x,y,z)
  if terra.isHole(x,y) then return nil end
  return terra.getSurfaceHeightBelow(x,y,z)
end
local function staticHeight(x,y,z)
  return terra.getStaticGroundHeight(x,y,z,3.0)
end
local function normalAt(x,y,height)
  local e=.22
  local top=height+.26
  local a,b=terrainHeight(x+e,y,top),terrainHeight(x-e,y,top)
  local c,d=terrainHeight(x,y+e,top),terrainHeight(x,y-e,top)
  if not a or not b or not c or not d or max(abs(a-height),abs(b-height),abs(c-height),abs(d-height))>.35 then
    return 0,0,1
  end
  local nx,ny=-(a-b)/(2*e),-(c-d)/(2*e)
  local inv=1/sqrt(nx*nx+ny*ny+1)
  return nx*inv,ny*inv,inv
end
-- The rotor is not a landing support. A short vertical tip query catches
-- thickness contact and flat groundplanes that a radial ray can graze.
-- Terrain height also covers terrain not returned by the static ray provider.
local function rotorGroundTip(x,y,z,hubZ,thickness,radius)
  local h=terrainHeight(x,y,math.max(z,hubZ)+thickness+.12)
  if h and h>=z-thickness then
    local nx,ny,nz=normalAt(x,y,h)
    return {nx=nx,ny=ny,nz=nz,x=x,y=y,z=h,distance=radius}
  end
  local top=z+thickness+.12
  local reach=2*thickness+.12
  local d=terra.castStaticRay(x,y,top,0,0,-1,reach)
  if type(d)=='number' and d>0 and d<reach then
    local nx,ny,nz=terra.reconstructContactNormal(x,y,top,0,0,-1,d,reach)
    if type(nx)~='number' then nx,ny,nz=0,0,1 end
    return {nx=nx,ny=ny,nz=nz,x=x,y=y,z=top-d,distance=radius}
  end
end
-- A radial probe tests the actual blade tip instead of relying on the
-- chassis-oriented world sampler selecting one of hundreds of disc spheres.
-- Sample the next short angular arc so low-RPM blades cannot tunnel into walls.
local function probeRotorTips(dt,launching)
  local spec=flight and flight.mainRotorCollision
  if not spec or not terra.hasStaticRays() then return nil end
  local p,r,f,u=proxy.pos,proxy.right,proxy.forward,proxy.up
  local hub=spec.pivot
  local x=p.x-r.x*hub.x-f.x*hub.y+u.x*hub.z
  local y=p.y-r.y*hub.x-f.y*hub.y+u.y*hub.z
  local z=p.z-r.z*hub.x-f.z*hub.y+u.z*hub.z
  local radius=spec.radius
  local cfg=vehicleRuntimeSettings.getPower()
  local angle=flight.rotorAngle or 0
  local omega=flight.rotorRPM==0 and flight.rotary.main.omega or 30*flight.rotorRPM
  local advance=math.max(-1.1,math.min(1.1,omega*dt))
  local best=nil
  local disc=rotorDisc.isDisc(spec,flight.rotorRPM)
  local probes=disc and 8 or #spec.blades*3
  for j=0,probes-1 do
    local a,span
    if disc then a,span=j*math.pi/4,radius
    else
      local blade=spec.blades[math.floor(j/3)+1]
      span=blade[2]
      local spread=math.min(.32,cfg.heliRotorTipCubeSize*.6/math.max(span,.1))
      a=blade[1]-(angle+advance*(j%3)/2)+(j%3-1)*spread
    end
    local ca,sa=math.cos(a),math.sin(a)
    local dx,dy,dz=-r.x*ca-f.x*sa,-r.y*ca-f.y*sa,-r.z*ca-f.z*sa
    local reach=span+cfg.heliRotorTipCubeSize*.35
    local distance=terra.castStaticRay(x,y,z,dx,dy,dz,reach)
    if type(distance)=='number' and distance>0 and distance<reach then
      if not best or distance<best.distance then
        local nx,ny,nz=terra.reconstructContactNormal(x,y,z,dx,dy,dz,distance,span+.3)
        if type(nx)~='number' then nx,ny,nz=-dx,-dy,-dz end
        best={nx=nx,ny=ny,nz=nz,x=x+dx*distance,y=y+dy*distance,z=z+dz*distance,distance=distance}
      end
    elseif not best then
      best=rotorGroundTip(x+dx*span,y+dy*span,z+dz*span,z,spec.thickness,span)
    end
  end
  if best then return best,true end
  if launching then return nil,false end
  -- Block thrust even while a blade is pointing away from a nearby wall.
  -- This is only an occupancy query; it does not trigger an impact itself.
  for j=0,7 do
    local a=j*math.pi/4
    local ca,sa=math.cos(a),math.sin(a)
    local dx,dy,dz=-r.x*ca-f.x*sa,-r.y*ca-f.y*sa,-r.z*ca-f.z*sa
    local distance=terra.castStaticRay(x,y,z,dx,dy,dz,radius)
    if type(distance)=='number' and distance>0 and distance<radius then
      return nil,true
    end
  end
  return nil,false
end

local function rotorStrike(hits,dt,tipHit,blocked,launching)
  local first=#body.definition.collision.spheres
  local best=tipHit
  if not best and hits then
    for i=1,#hits do
      local h=hits[i]
      if h[12] and h[12]>first and h[4]>-.025 then
        best={nx=h[1],ny=h[2],nz=h[3],x=proxy.pos.x+h[5],y=proxy.pos.y+h[6],z=proxy.pos.z+h[7]}
        break
      end
    end
  end
  -- AI launch ignores preventive rotor lockout, not the strike response below.
  if launching then rotorBlockedUntil=0
  elseif blocked or best then rotorBlockedUntil=time+.45 end
  flight.rotorObstructed=time<rotorBlockedUntil
  if not best or time<nextRotorStrikeAt then return end
  if flight.rotorRPM==0 then
    local joint=flight.rotary.main
    if joint.omega~=0 then
      local health=require('envTraffic/config/healthSettings').get()
      if health.aircraftRotorDetachImpact==1 and abs(joint.omega)*flight.mainRotorCollision.radius>=health.aircraftRotorDetachHitSpeed then
        flight.pendingMainRotorDetachment=true
      else
        joint.omega=0
      end
    end
    return
  end
  if flight.rotorRPM<.02 then return end
  local cfg=vehicleRuntimeSettings.getPower()
  nextRotorStrikeAt=time+cfg.heliRotorHitInterval
  -- The first actual blade strike must drop below the static-blade threshold.
  -- Subsequent strikes drain more speed without stalling the rotating blades.
  local healthSettings=require('envTraffic/config/healthSettings').get()
  if healthSettings.aircraftRotorDetachImpact==1 then
    local rotor=flight.mainRotorCollision
    local tipSpeed=30*(flight.rotorRPM or 0)*rotor.radius
    local linear=proxy.moveSpeed
    local speed=50*math.sqrt(linear.x*linear.x+linear.y*linear.y+linear.z*linear.z)
    if math.max(tipSpeed,speed)>=healthSettings.aircraftRotorDetachHitSpeed then
      flight.pendingMainRotorDetachment=true
    end
  end
  flight.rotorRPM=math.max(.14,math.min(.60,flight.rotorRPM*.65))
  local kick=math.min(12,cfg.heliRotorRebound*(.6+.8*(flight.rotorRPM or 0)))
  local v=proxy.moveSpeed
  v.x=v.x+best.nx*kick/50
  v.y=v.y+best.ny*kick/50
  v.z=v.z+best.nz*kick/50
  local px,py,pz=best.x-proxy.pos.x,best.y-proxy.pos.y,best.z-proxy.pos.z
  local torque=proxy.turnSpeed
  local tx=py*best.nz-pz*best.ny
  local ty=pz*best.nx-px*best.nz
  local tz=px*best.ny-py*best.nx
  local arm=math.sqrt(tx*tx+ty*ty+tz*tz)
  if arm>.001 then
    local spin=math.min(2.2,kick*.11)/50
    torque.x=torque.x+tx/arm*spin
    torque.y=torque.y+ty/arm*spin
    torque.z=torque.z+tz/arm*spin
  end
  stableRest.wake(flight)
  gunImpactParticles.sparks({x=best.x,y=best.y,z=best.z},24,.28)
  sounds.hit('manual-helicopter-rotor'..instanceSuffix,best.x,best.y,best.z,
    math.max(300,(flight.mass or 1000)*kick*.3),math.max(6,kick),'rotor',flight)
end

local skidResting=false
local floorScratch={{},{},{},{}}
local WORLD_INTERVAL=3
local GTA_DT=50/30
local function finite(x) return type(x)=='number' and x==x and abs(x)<1e5 end
local function colGeometry(asset)
  if not asset or not asset.descriptor then return nil,'missing helicopter asset' end
  local json=collisionDonor.load(asset,'helicopter')
  if type(json)~='table' then return nil,'missing helicopter collision and no compatible donor' end
  local tr,phys=json.beamngTransform,json.physical
  if json.schemaVersion~=1 or json.coordinateSpace~='GTA_SA_vehicle_local'
      or type(tr)~='table' or tr.appliedToData~=false
      or type(tr.axisSigns)~='table' or tr.axisSigns[1]~=-1
      or tr.axisSigns[2]~=-1 or tr.axisSigns[3]~=1
      or type(phys)~='table' then
    return nil,'unrecognized Rockstar COL coordinates'
  end
  local scale=tonumber(tr.scale)
  if not scale or scale<=0 or scale>2 then return nil,'invalid COL scale' end
  local spheres,faces={},{}
  for _,row in ipairs(phys.spheres or {}) do
    local c,rad=row.center,tonumber(row.radius)
    if type(c)=='table' and rad and #spheres<96 then
      local x,y,z=tonumber(c[1]),tonumber(c[2]),tonumber(c[3])
      if finite(x) and finite(y) and finite(z) and rad>.025 and rad<15 then
        spheres[#spheres+1]={x*scale,y*scale,z*scale,rad*scale}
      end
    end
  end
  local mesh=phys.mesh or {}
  local vertices=mesh.vertices or {}
  for _,face in ipairs(mesh.faces or {}) do
    if #faces>=128 then break end
    local idx=face.indices
    if type(idx)=='table' and #idx==3 then
      local verts={vertices[(idx[1] or -1)+1],vertices[(idx[2] or -1)+1],vertices[(idx[3] or -1)+1]}
      local line={}
      for i=1,3 do
        local a=verts[i]
        if type(a)~='table' then break end
        local x,y,z=tonumber(a[1]),tonumber(a[2]),tonumber(a[3])
        if not (finite(x) and finite(y) and finite(z)) then break end
        line[#line+1]=x*scale;line[#line+1]=y*scale;line[#line+1]=z*scale
      end
      if #line==9 then faces[#faces+1]=line end
    end
  end
  if #spheres==0 then return nil,'helicopter COL has no physical spheres' end
  return {spheres=spheres,faces=faces,source='rockstar_col',donorModel=json.donorModel},nil,scale
end
-- The collision instance owns the histories and step context; common ground
-- acquisition owns no class-specific wheel/hull/contact response policy.
local groundOracleContext={core=core,terrainHeight=terrainHeight,
  staticHeight=staticHeight,normalAt=normalAt,damage=contactDamage}
local groundOracle=require('envTraffic/manual/aircraftGroundOracle').new(groundOracleContext)
-- Identical wheel-supported hull ground check to the fixed-wing aircraft.
-- It prevents belly/underside penetration without imposing an independent
-- resting height while landing-gear contacts carry the helicopter.
local function hullGroundSurface(i,wx,wy,wz,radius)
  local bottom=wz-radius
  local h,source=surfaceContinuity.sample(hullHistory,i,wx,wy,bottom,
    terrainHeight,staticHeight,nil,nil,nil)
  if not h then
    local maxDepth=min(3.0,max(.78,radius*1.2))
    local start=bottom+maxDepth+.10
    h=terrainHeight(wx,wy,start)
    source='height'
    if not h then h=staticHeight(wx,wy,start);source='static' end
    if type(h)~='number' or h~=h or h<bottom-.06 or h>bottom+maxDepth or h>wz+.08 then
      return nil
    end
    local record=hullHistory[i] or {}
    record.x,record.y,record.z,record.source,record.misses=wx,wy,h,source,0
    hullHistory[i]=record
  end
  local nx,ny,nz=normalAt(wx,wy,h)
  if nz<.18 then return nil end
  local shape=body and body.definition and body.definition.collision
  local sp=shape and shape.spheres and shape.spheres[i]
  if sp and proxy then
    contactDamage.observe(flight,proxy,core,steps,sp[1],sp[2],sp[3],
      wx,wy,wz,radius,wx,wy,h,nx,ny,nz,'authored_aircraft_hull_sphere')
  end
  return wx,wy,h,nx,ny,nz
end

-- The shared automobile spring solver needs stronger support for wheeled helicopters.
-- Convert from the original handling each time so live edits never compound the boost.
local function convertGroundHandling(base)
  local handling=core.convertHandlingToGameUnits(base)
  if supportMode=='wheels' then
    handling.suspensionForce=handling.suspensionForce*2
    handling.suspensionDamping=handling.suspensionDamping*2
  end
  return handling
end

local function pull()
  if not proxy or not flight then return end
  local s=flight
  proxy.pos=s.pos;proxy.right=s.right;proxy.forward=s.forward;proxy.up=s.up
  proxy.mass=s.mass;proxy.turnMass=s.turnMass;proxy.centreOfMass=s.centreOfMass
  -- A live base-handling-line edit must also reach the landing springs.
  -- Ground handling uses the standard car parser and unit conversion.
  if s.baseHandling~=body.lastBaseHandling then
    proxy.handling=convertGroundHandling(s.baseHandling)
    proxy._envHandlingId=tostring(s.baseHandling.name):lower()
    body.lastBaseHandling=s.baseHandling
  end
  local v,t=proxy.moveSpeed,proxy.turnSpeed
  v.x,v.y,v.z=s.vel.x/50,s.vel.y/50,s.vel.z/50
  t.x,t.y,t.z=s.angVel.x/50,s.angVel.y/50,s.angVel.z/50
  body.visualPose=proxy
end
local function push()
  local s=flight
  local v,t=proxy.moveSpeed,proxy.turnSpeed
  -- The GTA car solver works in 1/50 m/s. Flight remains in SI units.
  s.pos=proxy.pos;s.right=proxy.right;s.forward=proxy.forward;s.up=proxy.up
  s.vel.x,s.vel.y,s.vel.z=v.x*50,v.y*50,v.z*50
  s.angVel.x,s.angVel.y,s.angVel.z=t.x*50,t.y*50,t.z*50
end
local originalRockstarShape,activeRockstarShape=nil,nil
function M.setDisabledRockstarPrimitives(mask,faceMask)
  if not body then return false end
  local result=activeRockstarShape
  local n=0
  for i,sp in ipairs(originalRockstarShape.spheres) do
    if not (mask and mask[i]) then
      n=n+1;result.spheres[n]=sp;result.groundSphereIndices[n]=n
    end
  end
  for i=#result.spheres,n+1,-1 do result.spheres[i]=nil;result.groundSphereIndices[i]=nil end
  n=0
  for i,face in ipairs(originalRockstarShape.faces) do
    if not (faceMask and faceMask[i]) then n=n+1;result.faces[n]=face end
  end
  for i=#result.faces,n+1,-1 do result.faces[i]=nil end
  result.planRevision=(result.planRevision or 0)+1
  body.definition.collision=result
  body.collisionRevision=(body.collisionRevision or 0)+1
  scrapeSfx.remove('rigid-heli'..instanceSuffix)
  return true
end
function M.getActiveVfxCollision()
  return body and body.definition.collision, body and body.collisionRevision or 0
end
function M.setDisabledRockstarSphereIndices(mask)
  return M.setDisabledRockstarPrimitives(mask,nil)
end
function M.getStructuralFaces()
  return originalRockstarShape and originalRockstarShape.faces
end
function M.getStructuralSpheres()
  return originalRockstarShape and originalRockstarShape.spheres
end
function M.replacementSupports()
  if not body then return nil end
  if supportMode=='hull_support' and rigidSupportShape then return rigidSupportShape.spheres end
  local supports={}
  local lower=proxy and proxy.handling.suspensionLowerLimit or 0
  for i=1,4 do
    local w=landingWheels[i]
    if w then supports[#supports+1]={w.x,w.y,w.z,w.radius-lower} end
  end
  return supports
end
function M.bottomOffset()
  if not body then return nil end
  -- Wheeled models use extended tire tread; wheel-less models use the
  -- underside of their rigid collision supports (no suspension travel).
  local lowest=math.huge
  local bottomWheels=supportMode=='hull_support' and (rigidSupportShape and rigidSupportShape.spheres or {}) or landingWheels
  for i=1,4 do
    local w=bottomWheels[i]
    if w then lowest=min(lowest,(w.z or w[3])-(w.radius or w[4])) end
  end
  if lowest<math.huge then
    local lower=supportMode=='wheels' and proxy and proxy.handling.suspensionLowerLimit or 0
    return lowest+lower
  end
  for _,sp in ipairs(body.definition.collision.spheres) do
    lowest=min(lowest,sp[3]-sp[4])
  end
  for _,face in ipairs(body.definition.collision.faces) do
    for j=3,9,3 do lowest=min(lowest,face[j]) end
  end
  return lowest<math.huge and lowest
end

-- Read-only GE flight/contact forensics. Dedicated to aircraft states, so
-- ordinary traffic-car physics incurs no instrumentation overhead.
local function vec3(v) return v and {v.x,v.y,v.z} or nil end
local contactForensics=require('envTraffic/manual/aircraftContactForensics')
local motion,stageDelta=contactForensics.motion,contactForensics.stageDelta
local function startForensics(st) return contactForensics.startForensics(st,steps) end
local endForensics=contactForensics.endForensics
local rigidSupportOriginal
local detachedRigidParts={}
local function refreshRigidSupports()
  if not rigidSupportShape or not rigidSupportOriginal then return end
  local dst=rigidSupportShape.spheres
  local n=0
  for _,sp in ipairs(rigidSupportOriginal) do
    if not (detachedRigidParts[sp.owner] or detachedRigidParts[sp.ownerKey]) then
      n=n+1
      dst[n]=sp
    end
  end
  for i=#dst,n+1,-1 do dst[i]=nil end
end
function M.setDetachedRigidParts(parts)
  detachedRigidParts=parts or {}
  refreshRigidSupports()
  histories={};lookahead={}
  return supportMode=='hull_support' and rigidSupportOriginal~=nil
    and #rigidSupportShape.spheres<#rigidSupportOriginal
end
function M.getRigidUndersideSupports(name)
  local result={}
  if rigidSupportOriginal then
    local ownerKey=name:lower()
    for _,sp in ipairs(rigidSupportOriginal) do
      if sp.ownerKey==ownerKey then
        result[#result+1]={x=-sp[1],y=-sp[2],z=sp[3],radius=sp[4]}
      end
    end
  end
  return result
end
local function updateBodySlideClass()
  proxy._envSlideKind='aircraft'
  proxy._envHeliRigidSkids=(supportMode=='hull_support')
  local total=0
  if supportMode=='hull_support' then
    total=rigidSupportOriginal and #rigidSupportOriginal or 0
  else
    for i=1,4 do if landingWheels[i] then total=total+1 end end
  end
  if supportMode=='hull_support' then
    proxy._envBodyGearMissing=(total==0 or #rigidSupportShape.spheres==0)
  else
    local broken=flight and flight.brokenLandingWheels
    local removed=0
    if broken then for i=1,4 do if broken[i] then removed=removed+1 end end end
    proxy._envBodyGearMissing=(total==0 or removed>=total)
  end
end
local function groundPass()
  groundOracleContext.histories=histories
  groundOracleContext.lookahead=lookahead
  groundOracleContext.flight=flight
  groundOracleContext.steps=steps
  updateBodySlideClass()
  local n=core.constrainCOLGround(proxy,body.definition.collision,
    floorScratch,{x=0,y=0,z=1},nil,GTA_DT,nil,groundOracle)
  supports=n
  return n
end
-- Rigid, non-suspension ground supports for skid/wheel-less helicopters.
-- No tire sampling, friction stage, GTA wheel spring, or suspension SFX.
-- Contacts are simply four bottom-aligned collision spheres.
local function damageRigidSupports()
  if not rigidSupportOriginal or not flight or not proxy then return end
  local tuning=require('envTraffic/config/aircraftDamageTuning').get()
  local attempted=flight.rigidSupportBreakAttempted
  if tuning.gearEnabled and flight.vel then
    local px,py,pz=proxy.pos.x,proxy.pos.y,proxy.pos.z
    local r,f,u=proxy.right,proxy.forward,proxy.up
    for i,sp in ipairs(rigidSupportOriginal) do
      if not (detachedRigidParts[sp.owner] or detachedRigidParts[sp.ownerKey]) and not (attempted and attempted[i]) then
        local x=px+r.x*sp[1]+f.x*sp[2]+u.x*sp[3]
        local y=py+r.y*sp[1]+f.y*sp[2]+u.y*sp[3]
        local z=pz+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]-sp[4]
        local h=terrainHeight(x,y,z+.5) or staticHeight(x,y,z+.5)
        -- Only a genuinely bottom-facing support near the world floor can fail.
        local closing=0
        if h then
          local nx,ny,nz=normalAt(x,y,h)
          closing=contactDamage.pointClosing(proxy,x,y,z+sp[4],nx,ny,nz,core)
          closing=max(closing,contactDamage.recentApproach(flight,sp[1],sp[2],sp[3],steps))
        end
        -- Local normal-speed test, no whole-chassis vertical/level gate.
        if h and z-h<.22 and z-h>-.8 and closing>=tuning.skidBreakSpeed then
          if not attempted then
            attempted={};flight.rigidSupportBreakAttempted=attempted
          end
          attempted[i]=true
          flight.pendingGearBreaks=flight.pendingGearBreaks or {}
          flight.pendingGearBreaks[i]=true
          -- The visible mesh owns the support; structural damage receives
          -- the impact location without removing a non-detachable contact.
          local impact=flight.mass*closing*.25
          if not flight.pendingStructuralImpact or
              (flight.pendingStructuralImpact.impulse or 0)<impact then
            flight.pendingStructuralImpact={point={x=x,y=y,z=h},
              impulse=impact,speed=closing,mass=flight.mass,
              source='rigid_underside_support'}
          end
        end
      end
    end
  end
end
local function rigidSupportPass()
  damageRigidSupports()
  updateBodySlideClass()
  -- The rigid-skid path runs before groundPass and needs its own live context.
  groundOracleContext.histories=histories
  groundOracleContext.lookahead=lookahead
  groundOracleContext.flight=flight
  groundOracleContext.steps=steps
  local n=core.constrainCOLGround(proxy,rigidSupportShape,
    floorScratch,{x=0,y=0,z=1},nil,GTA_DT,nil,groundOracle)
  landingCount=n
  supports=n
  return n
end
local SKID_GROUND_TOLERANCE=.065
local SKID_REST_GAP=.035
local SKID_REST_SPEED=.12 -- m/s; lateral sliding above this never sleeps
local SKID_REST_VERTICAL=.18 -- m/s
local SKID_REST_ANGULAR=.075 -- rad/s
local SKID_REST_TICKS=8 -- persistent 30Hz contact before settling
-- Idle collective can already provide ~9.44 m/s^2 on the Maverick, so
-- comparing lift to 8.8 permanently disabled the resting state. Only wake
-- for commanded collective or actual upward lift above gravity.
local SKID_WAKE_LIFT=10.10 -- m/s^2; higher than gravity, not idle hover lift
local function skidContacts()
  local contacts={}
  if not rigidSupportShape or not proxy then return contacts end
  local st=proxy
  local p,r,f,u=st.pos,st.right,st.forward,st.up
  if u.z<.6 then return contacts end
  for i=1,#rigidSupportShape.spheres do
    local sp=rigidSupportShape.spheres[i]
    local lx,ly,lz,radius=sp[1],sp[2],sp[3],sp[4]
    local x=p.x+r.x*lx+f.x*ly+u.x*lz
    local y=p.y+r.y*lx+f.y*ly+u.y*lz
    local z=p.z+r.z*lx+f.z*ly+u.z*lz
    local bottom=z-radius
    local h=terrainHeight(x,y,bottom+.30)
    if not h then h=staticHeight(x,y,bottom+.30) end
    if h then
      local nx,ny,nz=normalAt(x,y,h)
      if nz>=.7 and abs(bottom-h)<=SKID_GROUND_TOLERANCE then
        contacts[#contacts+1]={x=x,y=y,z=bottom,nx=nx,ny=ny,nz=nz,gap=bottom-h}
      end
    end
  end
  return contacts
end
local function skidFlightWantsTakeoff()
  if not flight then return true end
  local lift=flight.liftAcceleration
  local input=flight.inputs or {}
  return lift>=SKID_WAKE_LIFT or (input.collectiveUp or 0)>.05
    or abs(input.pitch or 0)>.12 or abs(input.roll or 0)>.12
    or abs(input.yaw or 0)>.12
end
-- The standard COL solver is velocity/penetration based and will correct tiny
-- negative gaps every tick after gravity is integrated. Once every skid is
-- demonstrably resting, suppress only the tiny vertical/roll-pitch motion
-- that drives those corrections. Keep XY/yaw independent and allow immediate
-- wake on real sliding, impact, command, or rotor takeoff.
local function settleRigidSkids()
  local contacts=skidContacts()
  local full=#contacts==4
  local p=proxy and proxy.pos
  local v=proxy and proxy.moveSpeed
  local w=proxy and proxy.turnSpeed
  -- RC skid helicopters have very little mass and rotational inertia. The
  -- same rigid-ground penetration correction injects more angular/vertical
  -- speed than it does on the full-size helicopters. Recognize a stable
  -- supported footprint without mistaking solver-generated jitter for a
  -- deliberate launch or skid. This affects sleep eligibility only.
  local compact=proxy and proxy.mass<=250 and proxy.turnMass<=150
  local restSpeed=compact and .15 or SKID_REST_SPEED
  local restVertical=compact and .50 or SKID_REST_VERTICAL
  local restAngular=compact and .45 or SKID_REST_ANGULAR
  local restTicks=compact and 12 or SKID_REST_TICKS
  local eligible=full and not skidFlightWantsTakeoff()
  if eligible then
    local minGap,maxGap=math.huge,-math.huge
    for i=1,4 do
      local gap=contacts[i].gap
      minGap=min(minGap,gap);maxGap=max(maxGap,gap)
    end
    eligible=maxGap<SKID_REST_GAP and minGap>-.045
      and maxGap-minGap<.045
      and sqrt(v.x*v.x+v.y*v.y)*50<restSpeed
      and abs(v.z)*50<restVertical
      and sqrt(w.x*w.x+w.y*w.y+w.z*w.z)*50<restAngular
  end
  if not eligible then
    skidRestTicks=0;skidResting=false
    return
  end
  skidRestTicks=min(restTicks,skidRestTicks+1)
  if skidRestTicks<restTicks then return end
  skidResting=true
  local minGap=math.huge
  for i=1,4 do minGap=min(minGap,contacts[i].gap) end
  -- Remove any residual penetration without imparting upward velocity.
  -- A millimetre of clearance prevents the next COL pass re-projecting us.
  p.z=p.z+max(-.015,min(.015,.002-minGap))*.25
  v.z=0
  w.x=0;w.y=0
  -- Very small leftover horizontal speed can be cancelled at a stable rest,
  -- but the sleep gate above prevents stopping a deliberate ground slide.
  v.x=0;v.y=0;w.z=0
end

local function hullPenetrationPass()
  local n=core.constrainCOLSpherePenetrations(proxy,body.definition.collision,
    GTA_DT,hullGroundSurface)
  supports=n
  return n
end
-- The exact same wheel-line acquisition and suspension/tire force pipeline
-- as manual cars. Aircraft wheel locations come from DFF dummy metadata.
local function landingSurface(wheelId,x,y,z)
  return surfaceContinuity.sample(landingHistory,wheelId,x,y,z,
    terrainHeight,staticHeight,nil,nil,nil)
end
local function landingNormal(x,y,z)
  local nx,ny,nz=normalAt(x,y,z)
  return {x=nx,y=ny,z=nz}
end
local function groundWheelPass()
  local st=proxy
  landingCount=0
  local impactWheel,impactSpeed=nil,2
  for i=1,4 do
    local wheel=landingWheels[i]
    local c=landingContacts[i]
    -- High-normal-speed FIRST impact can shear the wheel/strut off.
    -- Once broken, it never contributes tire/ground forces again.
    local broken=flight and flight.brokenLandingWheels
    local intact=wheel and not (broken and broken[i])
    if intact then
      core.sampleAircraftWheelContact(st,wheel,wheel.radius,i,landingSurface,landingNormal,c)
    else
      c.hit=false;c.compression=nil;c.suspensionOffset=nil;c.penetration=nil
    end
    if c.hit and flight and not (flight.brokenLandingWheels and flight.brokenLandingWheels[i]) then
      local normal=c.normal
      local closing=0
      if normal and c.pointRel then
        local v=core.getSpeedAt(st,c.pointRel)
        closing=max(0,-(v.x*normal.x+v.y*normal.y+v.z*normal.z)*50)
      end
      -- Local point NORMAL speed includes aircraft pitch and roll, not just COM speed.
      local tune=require('envTraffic/config/aircraftDamageTuning').get()
      if tune.gearEnabled and closing>tune.gearBreakSpeed and not c._lastHit then
        flight.brokenLandingWheels=flight.brokenLandingWheels or {}
        flight.pendingGearBreaks=flight.pendingGearBreaks or {}
        flight.brokenLandingWheels[i]=true
        flight.pendingGearBreaks[i]=true
        c.hit=false;c.compression=nil;c.suspensionOffset=nil
      elseif not c._lastHit and c.compression<1 and closing>impactSpeed then
        impactWheel,impactSpeed=i,closing
      end
    end
    c._lastHit=c.hit==true
    local probe=st._envAircraftProbe
    if probe then
      local row=probe.wheels[i]
      row.slot=i;row.present=wheel~=nil
      row.localCenter=wheel and {wheel.x,wheel.y,wheel.z} or nil
      row.radiusM=wheel and wheel.radius
      row.hit=c.hit==true
      row.compression=c.compression
      row.normal=vec3(c.normal)
      row.contactPoint=vec3(c.point)
      row.raycastStart=vec3(c.start)
      row.raycastEnd=vec3(c.finish)
    end
    if c.hit then
      landingCount=landingCount+1
      local g=st._worldGroundSupport or {}
      g.x,g.y,g.z=c.point.x,c.point.y,c.point.z
      g.nx,g.ny,g.nz=c.normal.x,c.normal.y,c.normal.z
      g.tick=steps
      st._worldGroundSupport=g
    end
  end
  core.updateControls(st,0,1,0,true,GTA_DT)
  core.applyWheelContactStages(st,landingContacts,GTA_DT)
  springSfx.suspension(landingContacts,st.pos,1/30,'manualHelicopter'..instanceSuffix)
  return impactWheel,impactSpeed
end
local function soundAt(x,y,z,impulse,speed,kind)
  return sounds.hit('manual-helicopter'..instanceSuffix,x,y,z,impulse,speed,kind,flight)
end
local function groundImpactSound(before)
  local correction=proxy.moveSpeed.z*50-before
  if before>=-2 or correction<.8 then return false end
  local pos=proxy._envDamageGroundContact or proxy.pos
  return soundAt(pos.x,pos.y,pos.z,proxy.mass*correction,-before,'underside')
end
local function strongestContact(first)
  local rows=proxy._envWorldDamageContacts
  local best,force=nil,0
  if rows then
    for i=first,#rows do
      local row=rows[i]
      local f=sqrt(row[4]*row[4]+row[5]*row[5]+row[6]*row[6])
      if f>force then best,force=row,f end
    end
  end
  return best,force
end
local function observeUndersideScraping()
  if not proxy then return end
  -- World manifold supports wings, tail, fuselage, walls and roofs;
  -- rigid underside points additionally support skid/pontoon gliding.
  proxy._envRigidContactShape=supportMode=='hull_support' and rigidSupportShape
  local samples={}
  local st=proxy
  local p,r,f,u=st.pos,st.right,st.forward,st.up
  local shape=body and body.definition and body.definition.collision
  if shape and shape.spheres then
    for _,sp in ipairs(shape.spheres) do
      local lx,ly,lz,rad=sp[1],sp[2],sp[3],sp[4]
      if rad and rad>0 then
        local wx=p.x+r.x*lx+f.x*ly+u.x*lz
        local wy=p.y+r.y*lx+f.y*ly+u.y*lz
        local bottom=p.z+r.z*lx+f.z*ly+u.z*lz-rad
        local h=terrainHeight(wx,wy,bottom+.30)
        local source='height'
        if not h then h=staticHeight(wx,wy,bottom+.30);source='static' end
        if h and bottom-h<.09 and bottom-h>-.13 then
          samples[#samples+1]={x=wx,y=wy,z=h,lx=lx,ly=ly,lz=lz-rad,source=source}
        end
      end
    end
  end
  -- On skid/float aircraft, the DFF-derived corner supports are the
  -- authoritative ground-contact footprint. Sample them alongside authored
  -- COL so a touching side rail yields distinct endpoints, which the scrape
  -- controller can fill along the longitudinal edge. Do not invent nose
  -- contacts or bridge across the left/right sides.
  if supportMode=='hull_support' and rigidSupportShape and rigidSupportShape.spheres then
    for _,sp in ipairs(rigidSupportShape.spheres) do
      local lx,ly,lz,rad=sp[1],sp[2],sp[3],sp[4]
      if rad and rad>0 then
        local wx=p.x+r.x*lx+f.x*ly+u.x*lz
        local wy=p.y+r.y*lx+f.y*ly+u.y*lz
        local bottom=p.z+r.z*lx+f.z*ly+u.z*lz-rad
        local h=terrainHeight(wx,wy,bottom+.30)
        local source='height'
        if not h then h=staticHeight(wx,wy,bottom+.30);source='static' end
        if h and bottom-h<.09 and bottom-h>-.13 then
          -- Convert the true world contact to body space. Simply using
          -- lz-radius is incorrect when the aircraft pitches or rolls.
          local dx,dy,dz=wx-p.x,wy-p.y,h-p.z
          samples[#samples+1]={x=wx,y=wy,z=h,
            lx=dx*r.x+dy*r.y+dz*r.z,
            ly=dx*f.x+dy*f.y+dz*f.z,
            lz=dx*u.x+dy*u.y+dz*u.z,source=source}
        end
      end
    end
  end
  scrapeSfx.observeBody('rigid-heli'..instanceSuffix,proxy,
    math.max(landingCount,supports,#samples),supportMode=='wheels' and landingCount or 0,
    supportMode=='hull_support',skidResting,0.92,samples)
end
function M.eachGrabSupport(visit)
  if not body or not flight then return end
  if flight.gear and not flight.gear.contactsEnabled then return end
  if supportMode=='hull_support' then
    for i,sp in ipairs(rigidSupportOriginal) do
      if not (detachedRigidParts[sp.owner] or detachedRigidParts[sp.ownerKey]) then
        visit(-i,sp,sp[1],sp[2],sp[3],sp[4])
      end
    end
  else
    local broken=flight.brokenLandingWheels
    for i,w in pairs(landingWheels) do
      if not (broken and broken[i]) then
        local c=landingContacts[i]
        local dz=c and c.hit and c.suspensionOffset or proxy.handling.suspensionLowerLimit
        visit(-i,w,w.x,w.y,w.z+dz,w.radius)
      end
    end
  end
end
function M.getLandingSupport(slot)
  local sp=rigidSupportOriginal and rigidSupportOriginal[slot]
  if not sp and landingWheels and landingWheels[slot] then
    local w=landingWheels[slot]
    if w then return {x=w.x,y=w.y,z=w.z,radius=w.radius} end
  end
  return sp and {x=sp[1],y=sp[2],z=sp[3],radius=sp[4],owner=sp.owner} or nil
end
function M.suspendForMission()
  generation=generation+1
  body.generation=body.generation+1
  body.serial=0;repliedByCarrier={}
  springSfx.resetSuspension('manualHelicopter'..instanceSuffix)
  scrapeSfx.remove('rigid-heli'..instanceSuffix)
end
function M.reset()
  originalRockstarShape=nil;activeRockstarShape=nil
  rigidSupportOriginal=nil;detachedRigidParts={}
  springSfx.resetSuspension('manualHelicopter'..instanceSuffix)
  scrapeSfx.remove('rigid-heli'..instanceSuffix)
  body=nil;proxy=nil;flight=nil;repliedByCarrier={};reason='not spawned'
  time,steps,supports,worldContacts=0,0,0,0
  nextRotorStrikeAt=0;rotorBlockedUntil=0
  grounded=false;lastWorldPose=nil;histories={};lookahead={};landingHistory={};hullHistory={}
  landingCount=0;landingWheels={};landingContacts={};supportMode='wheels';rigidSupportShape=nil
  skidRestTicks=0;skidResting=false
end
function M.configure(asset,low,high,s,rotorSpec)
  M.reset()
  local shape,why,scale=colGeometry(asset)
  if not shape then reason=why;return false,why end
  -- Keep original COL spheres for aircraft water displacement before ground filtering.
  s.waterShape=shape
  generation=generation+1
  -- Dedicated generation domain prevents an old helicopter reply from
  -- affecting a manual car or newly spawned aircraft.
  local gen=100000000+instanceId*100000+generation
  -- The converter's DFF dummy centers are BeamNG-local. The existing GTA COL
  -- solver uses Rockstar's unflipped X/Y axes; undo only those two signs.
  local meta=asset.descriptor and asset.descriptor.wheels
  if type(meta)~='table' or meta.source~='rockstar_dff_wheel_dummies'
      or meta.coordinateSpace~='beamng_vehicle_local_meters'
      or meta.complete~=true or type(meta.centers)~='table'
      or type(meta.sourcePositionsGta)~='table' then
    reason='Missing complete Rockstar DFF wheel dummies in helicopter vehicle.json; reconvert with V411+'
    return false,reason
  end
  local width=high[1]-low[1]
  local baseRadius=min(.24,max(.12,width*.085))
  -- Prefer actual DFF wheel mesh size when exported. Preserve the historical
  -- envelope only for source aircraft with no measured wheel mesh.
  local renderWheel=meta.sourceWheelRenderMesh or {}
  local measured=heliWheelGeometry.fromAsset(asset) or tonumber(renderWheel.radiusBeamUnits)
  if not finite(measured) or measured<=.025 or measured>=2.5 then measured=nil end
  local labels={'FL','FR','RL','RR'}
  local authoredWheels={}
  for i=1,4 do
    local label=labels[i]
    local point=meta.centers[label]
    local authored=meta.sourcePositionsGta[label]
    if type(point)~='table' or type(authored)~='table' then
      reason='Missing Rockstar wheel '..label..' coordinates'
      return false,reason
    end
    local x,y,z=tonumber(point[1]),tonumber(point[2]),tonumber(point[3])
    local gx,gy,gz=tonumber(authored[1]),tonumber(authored[2]),tonumber(authored[3])
    if not (finite(x) and finite(y) and finite(z)
        and finite(gx) and finite(gy) and finite(gz)) then
      reason='Invalid Rockstar wheel '..label..' coordinates'
      return false,reason
    end
    if abs(x+gx*scale)>.005 or abs(y+gy*scale)>.005
        or abs(z-gz*scale)>.005 then
      reason='Rockstar wheel '..label..' does not match COL scale/axis transform'
      return false,reason
    end
    -- Rockstar authors the center, not the tire radius. Keep the V410
    -- bottom-contact envelope aligned with the converter's chassis underside.
    local radius=measured or max(baseRadius,min(.4,max(0,z-low[3])))
    local sp={-x,-y,z,radius}
    authoredWheels[i]=sp
  end
  -- Wheel-less amphibious helicopters can float on the actual exported DFF
  -- wheel dummy anchors. These supports belong only to water displacement;
  -- they never enter the ground wheel/suspension pipeline.
  local floatRadius=max(.27,min(.75,width*.15))
  local floatSpheres={}
  for i=1,#authoredWheels do
    local w=authoredWheels[i]
    floatSpheres[i]={w[1],w[2],w[3],floatRadius}
  end
  -- Wheel-less/skid models have four invisible DFF-derived underside
  -- supports instead of fabricated tires at Rockstar wheel dummy anchors.
  -- An actual DFF wheel mesh always keeps the tested V456 wheel path.
  local underside,kind,metrics=heliHullSupports.fromAsset(asset)
  rigidSupportOriginal=nil
  if kind=='hull_support' and underside then
    s.waterFloatShape={spheres=floatSpheres,source='authored_helicopter_wheel_dummies'}
    authoredWheels=underside
    supportMode='hull_support'
  else
    supportMode='wheels'
  end
  -- Like the fixed-wing catalog, remove only low, near-gear COL spheres
  -- from the hull support shape. Wheel contacts own the suspension points;
  -- these COL spheres must not serve as a second rigid set of landing gear.
  -- The original authored source collision is never modified.
  local filtered={spheres={},faces=shape.faces,groundSphereIndices={},source=shape.source}
  local excluded=0
  for _,sp in ipairs(shape.spheres) do
    local nearGear=false
    for _,w in ipairs(authoredWheels) do
      local dx,dy=sp[1]-w[1],sp[2]-w[2]
      local footprint=w[4]+min(sp[4],.55)+.20
      local lowEnough=sp[3]<=w[3]+max(.18,w[4]*.55)
      local verticallyNear=abs(sp[3]-w[3])<=sp[4]+w[4]+.18
      if dx*dx+dy*dy<=footprint*footprint and lowEnough and verticallyNear then
        nearGear=true
        break
      end
    end
    if nearGear then
      excluded=excluded+1
    else
      filtered.spheres[#filtered.spheres+1]=sp
      filtered.groundSphereIndices[#filtered.groundSphereIndices+1]=#filtered.spheres
    end
  end
  if #filtered.spheres>0 then
    shape=filtered
  else
    excluded=0
    shape.groundSphereIndices={}
    for i=1,#shape.spheres do shape.groundSphereIndices[i]=i end
  end
  if supportMode=='hull_support' then
    -- These are true collision primitives, never fabricated vehicle wheels.
    rigidSupportOriginal=authoredWheels
    rigidSupportShape={spheres={},faces={},source='helicopter_rigid_underside'}
    for _,sp in ipairs(rigidSupportOriginal) do rigidSupportShape.spheres[#rigidSupportShape.spheres+1]=sp end
    springSfx.resetSuspension('manualHelicopter'..instanceSuffix)
  end
  if supportMode=='wheels' then
    for i=1,4 do
      local sp=authoredWheels[i]
      landingWheels[i]={x=sp[1],y=sp[2],z=sp[3],radius=sp[4]}
      landingContacts[i]={hit=false,point=core.V.new(),pointRel=core.V.new(),
        start=core.V.new(),finish=core.V.new(),wheelCenter=core.V.new(),normal=core.V.new()}
    end
  end
  originalRockstarShape=shape
  shape.source=supportMode=='hull_support' and 'rockstar_col_filtered_heli_hull_support' or 'rockstar_col_filtered_helicopter_gear'
  activeRockstarShape={}
  for k,v in pairs(shape) do activeRockstarShape[k]=v end
  activeRockstarShape.spheres={};activeRockstarShape.faces={};activeRockstarShape.groundSphereIndices={}
  for i,sp in ipairs(shape.spheres) do activeRockstarShape.spheres[i]=sp;activeRockstarShape.groundSphereIndices[i]=i end
  for i,face in ipairs(shape.faces) do activeRockstarShape.faces[i]=face end
  local base=assert(s.baseHandling,'GTA base handling required for ground physics')
  local converted=convertGroundHandling(base)
  local def={collision=shape,rotorSpec=rotorSpec,dummies=asset.descriptor and asset.descriptor.dummies,wheels=landingWheels,halfWidth=max(.1,(high[1]-low[1])*.5),
    frontExtent=max(.1,-low[2]),rearExtent=max(.1,high[2]),
    halfHeight=max(.1,abs(low[3]),abs(high[3]))}
  if supportMode=='hull_support' then def.pairOnlySupports=rigidSupportOriginal end
  proxy=core.newState(converted,s.pos,s.forward,s.up)
  proxy.centreOfMass=s.centreOfMass
  proxy.mass=s.mass
  proxy.turnMass=s.turnMass
  body={generation=gen,serial=0,state=proxy,definition=def,wheelSupport=0,
    isHelicopter=true,lastBaseHandling=base,excludedWheelAreaSpheres=excluded,
    landingSupportMode=supportMode,undersideMetrics=metrics}
  flight=s;contactDamage.reset(s);repliedByCarrier={}
  reason=supportMode=='hull_support' and 'rigid underside COL supports + skid friction / no wheel suspension or tire stages / traffic / Atlas' or 'shared automobile wheel-line suspension + tire grip / authored COL / traffic / Atlas'
  return true
end
function M.preStep(dt,launching)
  if not body then return end
  steps=steps+1;time=time+dt
  pull()
  core.beginWorldDamage(proxy,false,true)
  local hits=nil
  if steps%WORLD_INTERVAL==1 then
    local ground=proxy._worldGroundSupport
    if ground and steps-ground.tick>6 then ground=nil end
    hits=staticWorldCOL.sample(proxy,worldCollisionShape(),lastWorldPose,nil,ground)
    lastWorldPose=staticWorldCOL.snapshotPose(proxy,lastWorldPose)
  end
  local evidence,before
  if worldCapture.matches('aircraft',instanceId) then
    evidence=startForensics(proxy)
    before=motion(proxy)
  else
    proxy._envAircraftProbe=nil
    proxy._envWorldTrace=nil
  end
  core.resolveChassisContacts(proxy,hits,GTA_DT)
  local tipHit,blocked=probeRotorTips(dt,launching)
  rotorStrike(hits,dt,tipHit,blocked,launching)
  if evidence then evidence.stages.chassisContacts=stageDelta(before,proxy);before=motion(proxy) end
  proxy._envDamageGroundContact=nil
  local beforeGround=proxy.moveSpeed.z*50
  local impactWheel,impactSpeed
  if supportMode=='hull_support' then rigidSupportPass() else
    impactWheel,impactSpeed=groundWheelPass()
    beforeGround=proxy.moveSpeed.z*50
  end
  if evidence then evidence.stages.wheels=stageDelta(before,proxy);before=motion(proxy) end
  local n
  n=landingCount>0 and hullPenetrationPass() or groundPass()
  grounded=landingCount>0 or n>0
  flight.grounded=grounded
  if evidence then evidence.stages.hullGround=stageDelta(before,proxy) end
  local best,force=strongestContact(1)
  if best then
    worldContacts=worldContacts+1
    if not flight.pendingStructuralImpact or
        (tonumber(flight.pendingStructuralImpact.impulse) or 0)<force then
      flight.pendingStructuralImpact={point={x=best[1],y=best[2],z=best[3]},
        impulse=force,speed=tonumber(best[7]) or 0,mass=flight.mass}
    end
    soundAt(best[1],best[2],best[3],force,best[7],best[8]==1 and 'underside' or 'body')
  elseif not groundImpactSound(beforeGround) and impactWheel then
    local point=landingContacts[impactWheel].point
    soundAt(point.x,point.y,point.z,max(0,proxy.springLimits[impactWheel])*50,impactSpeed,'underside')
  end
  if evidence then endForensics(proxy) end
  push()
end
function M.postStep(dt)
  if not body then return end
  pull()
  local evidence=proxy._envAircraftProbe
  local before=evidence and motion(proxy)
  proxy._envDamageGroundContact=nil
  local beforeGround=proxy.moveSpeed.z*50
  local rows=proxy._envWorldDamageContacts
  local first=rows and #rows+1 or 1
  local n
  if supportMode=='hull_support' then
    local rigid=rigidSupportPass()
    n=hullPenetrationPass()
    landingCount=rigid
  else
    n=landingCount>0 and hullPenetrationPass() or groundPass()
  end
  local best,force=strongestContact(first)
  if best then
    soundAt(best[1],best[2],best[3],force,best[7],best[8]==1 and 'underside' or 'body')
  else
    groundImpactSound(beforeGround)
  end
  if evidence then
    evidence.stages.postStepHullGround=stageDelta(before,proxy)
    evidence.postStepGroundSupports=n
  end
  grounded=n>0 or landingCount>0
  if supportMode=='hull_support' then
    settleRigidSkids()
    -- Only verified ground support generates yaw resistance. The helicopter
    -- flight integrator remains authoritative whenever it is airborne.
    if (n>0 or landingCount>0) and not skidResting and proxy and proxy.turnSpeed then
      local rate=bodySlidingSettings.get().heliSkidYaw or 0
      if rate>0 then
        local decay=math.exp(-rate*math.max(0,math.min(0.1,tonumber(dt) or 1/30)))
        proxy.turnSpeed.z=proxy.turnSpeed.z*decay
      end
    end
  end
  observeUndersideScraping()
  -- Post-flight ground contacts occur after the preStep damage scan. Do not
  -- silently lose them before beginWorldDamage clears the buffer next tick.
  -- Only new post-flight rows: pre-step contacts were already handled.
  if best and (not flight.pendingStructuralImpact or (flight.pendingStructuralImpact.impulse or 0)<force) then
    flight.pendingStructuralImpact={point={x=best[1],y=best[2],z=best[3]},
      impulse=force,speed=tonumber(best[7]) or 0,mass=flight.mass}
  end
  flight.grounded=grounded
  if n>0 then flight.lastCollision='ground' end
  push()
end
function M.snapshot()
  if not body then return nil end
  pull()
  body.serial=body.serial+1
  body.wheelSupport=supportMode=='wheels' and landingCount or 0
  body.rotorSpec=flight.mainRotorCollision
  body.rotorRPM=flight.rotorRPM
  body.rotorAngle=flight.rotorAngle
  body.pairOnlyContacts=landingContacts
  body.pairOnlyActiveSupports=supportMode=='hull_support' and rigidSupportShape.spheres or nil
  body.pairOnlyBroken=flight and flight.brokenLandingWheels
  body.pairOnlyGearEnabled=flight and flight.gear and flight.gear.contactsEnabled~=false
  local g=proxy._worldGroundSupport
  if g and steps-(g.tick or 0)<=6 then
    body.groundPoint={x=g.x,y=g.y,z=g.z}
    body.groundNormal={x=g.nx,y=g.ny,z=g.nz}
  else
    body.groundPoint=nil;body.groundNormal=nil
  end
  return body
end
function M.applyResponse(gen,serial,dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
  local accepted=aircraftResponse.apply(body,flight,repliedByCarrier,sounds,'manual-helicopter'..instanceSuffix,true,gen,serial,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
  if accepted and flight.mainRotorCollision and flight.rotorRPM>=.15 and impacts then
    for i=1,#impacts do
      local h=impacts[i]
      local n=sqrt(h[4]^2+h[5]^2+h[6]^2)
      if h[11]==1 and (h[12] or 0)==0 and n>0 then
        pull()
        rotorStrike(nil,0,{x=h[1],y=h[2],z=h[3],nx=h[4]/n,ny=h[5]/n,nz=h[6]/n},false,false)
        push()
        break
      end
    end
  end
  if accepted and flight and (abs(dvx or 0)+abs(dvy or 0)+abs(dvz or 0)
      +abs(dtx or 0)+abs(dty or 0)+abs(dtz or 0)+abs(dpx or 0)
      +abs(dpy or 0)+abs(dpz or 0)+abs(dyaw or 0))>1e-5 then
    stableRest.wake(flight)
  end
  return accepted
end
function M.getDebugCar(model,renderPose)
  if not body then return nil end
  pull()
  local s=proxy
  return {id=-1000000,vehicleModel=model,vehicleDef=body.definition,
    halfWidth=body.definition.halfWidth,frontExtent=body.definition.frontExtent,
    rearExtent=body.definition.rearExtent,state=s,renderPose=nil,
    ai={workerStatus='MANUAL HELI'},_debugManualAircraft=true,
    _debugAircraftKind='heli',_debugEntityId=instanceId,
    _debugAircraftYaw=flight and flight.inputs and flight.inputs.yaw or 0,
    _debugSteeringLock=flight and flight.baseHandling and flight.baseHandling.steeringLock,
    _debugWheelContacts=supportMode=='wheels' and landingContacts or {},
    _debugRigidUndersideSpheres=supportMode=='hull_support' and rigidSupportShape.spheres,
    _debugRotorSpheres=flight and rotorDisc.build(flight.mainRotorCollision,flight.rotorRPM,flight.rotorAngle,
      vehicleRuntimeSettings.getPower().heliRotorTipGrid,vehicleRuntimeSettings.getPower().heliRotorTipCubeSize) or nil}
end
-- Read-only suspension pose for the procedural helicopter wheel meshes.
-- Use the same wheel-line contact and lower limit as the flight collision solver.
function M.visualWheels()
  if not body or not proxy or supportMode~='wheels' then return nil end
  local lower=proxy.handling and proxy.handling.suspensionLowerLimit or 0
  local offsets,speeds,rolling={},{},{}
  for i=1,4 do
    local c=landingContacts[i]
    local touching=c and c.hit==true and c.compression~=nil
    offsets[i]=(touching and c.suspensionOffset) or lower
    -- No visual wheel steering. Wheel rotation is possible only while the
    -- individual wheel touches the ground, never from airborne body motion.
    rolling[i]=touching
    if touching then
      local v=c.contactSpeed or proxy.moveSpeed
      speeds[i]=v and (v.x*proxy.forward.x+v.y*proxy.forward.y+v.z*proxy.forward.z)*50 or 0
    else
      speeds[i]=0
    end
  end
  return {offsets=offsets,speeds=speeds,rolling=rolling}
end

function M.groundSupportCount() return max(supports,landingCount) end
function M.status()
  return {enabled=body~=nil,reason=reason,generation=body and body.generation,
    groundSupports=max(supports,landingCount),landingWheelContacts=landingCount,skidResting=supportMode=='hull_support' and skidResting or false,skidRestTicks=supportMode=='hull_support' and skidRestTicks or 0,
    landingWheels=supportMode=='wheels' and #landingWheels or 0,rigidUndersideContacts=supportMode=='hull_support' and #rigidSupportShape.spheres or 0,landingSupportMode=supportMode,excludedWheelAreaSpheres=body and body.excludedWheelAreaSpheres or 0,worldContacts=worldContacts,fullForensics=proxy and proxy._envAircraftProbe}
end
return M
end
local singleton=makeInstance(0)
function singleton.new(instanceId)
  if not instanceId or instanceId<1 then error("GELua.new requires unique positive ID") end
  return makeInstance(instanceId)
end
return singleton
