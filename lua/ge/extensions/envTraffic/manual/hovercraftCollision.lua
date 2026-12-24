local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error("GELua instance ID must be nonnegative") end
  local instanceSuffix=instanceId==0 and "" or "_"..tostring(instanceId)
-- GELua hovercraft contacts use the shared COL ground and worker response solvers.
local M={}
local core=require('envTraffic/physics/geRuntime')
local native=require('envTraffic/physics/vortexNative')
local surface=require('envTraffic/physics/vortexSurface')
local wheelMaterial=require('envTraffic/physics/wheelMaterial')
-- Shared EnvTraffic material vocabulary to GTA surface IDs. Snow/ice have no exact native equivalent.
local gtaSurface={[0]=0,1,6,26,28,9,24,35,24,39}
local materialRecords={{},{},{},{}}
local contacts={}
local scratch={priorState=false}
local com={x=0,y=0,z=0}
local nativeState={}
local function vec() return {x=0,y=0,z=0} end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
local staticWorldCOL=require('envTraffic/physics/staticWorldCOL')
local surfaceContinuity=require('envTraffic/physics/surfaceContinuity')
local terra=require('envTraffic/bridge/terraEnvironment')
local sounds=require('envTraffic/audio/collisionSfx')
local aircraftResponse=require('envTraffic/manual/aircraftCollisionResponse')
local scrapeSfx=require('envTraffic/audio/scrapeSfx')
local scrapeKey='rigid-hovercraft'..instanceSuffix
local scrapeSlots={{},{},{},{},{},{},{},{}}
local scrapeSamples={}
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
local landingContacts={}
local landingWheels={}
local visualWheelState={contacts=landingContacts,wheels=landingWheels}
local landingCount=0
local floorScratch={{},{},{},{}}
local WORLD_INTERVAL=3
local GTA_DT=1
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
-- The collision instance owns the histories and step context; common ground
-- acquisition owns no class-specific wheel/hull/contact response policy.
local groundOracleContext={core=core,terrainHeight=terrainHeight,
  staticHeight=staticHeight,normalAt=normalAt}
local sampleGround=require('envTraffic/manual/aircraftGroundOracle').new(groundOracleContext)
local function addScrape(st,x,y,z,nx,ny,nz,source,surfaceId,paint)
  local c=scrapeSlots[#scrapeSamples+1]
  if not c then c={};scrapeSlots[#scrapeSlots+1]=c end
  local dx,dy,dz=x-st.pos.x,y-st.pos.y,z-st.pos.z
  local r,f,u=st.right,st.forward,st.up
  c.x,c.y,c.z=x,y,z
  c.lx,c.ly,c.lz=dx*r.x+dy*r.y+dz*r.z,dx*f.x+dy*f.y+dz*f.z,dx*u.x+dy*u.y+dz*u.z
  c.nx,c.ny,c.nz=nx,ny,nz
  c.source,c.surfaceId,c.surfacePaint=source,surfaceId,paint
  scrapeSamples[#scrapeSamples+1]=c
end
local function groundOracle(st,q,lx,ly,lz,radius,wx,wy,wz)
  local x,y,z,nx,ny,nz=sampleGround(st,q,lx,ly,lz,radius,wx,wy,wz)
  -- Match the shared COL solver's supporting gap, not predictive contacts.
  if x and (wz-z)*nz-radius<.035 then
    addScrape(st,x,y,z,nx,ny,nz,'height')
  end
  return x,y,z,nx,ny,nz
end
local function pull()
  if not proxy or not flight then return end
  local s=flight
  proxy.pos=s.pos;proxy.right=s.right;proxy.forward=s.forward;proxy.up=s.up
  proxy.mass=s.mass;proxy.turnMass=s.turnMass;proxy.centreOfMass=s.centreOfMass
  -- A live base-handling-line edit must also reach the landing springs.
  -- Ground handling uses the standard car parser and unit conversion.
  if s.baseHandling~=body.lastBaseHandling then
    proxy.handling=core.convertHandlingToGameUnits(s.baseHandling)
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
function M.replacementSupports()
  return body and body.definition.collision.spheres or nil
end
function M.bottomOffset()
  if not body then return nil end
  local lowest=math.huge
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
local function groundPass(oracle)
  groundOracleContext.histories=histories
  groundOracleContext.lookahead=lookahead
  groundOracleContext.flight=flight
  groundOracleContext.steps=steps
  local n=core.constrainCOLGround(proxy,body.definition.collision,
    floorScratch,{x=0,y=0,z=1},nil,GTA_DT,nil,oracle)
  supports=n
  return n
end
-- The exact same wheel-line acquisition and suspension/tire force pipeline
-- as manual cars. Aircraft wheel locations come from DFF dummy metadata.
local function landingSurface(wheelId,x,y,z)
  return surfaceContinuity.sample(landingHistory,wheelId,x,y,z,
    terrainHeight,staticHeight,nil,nil,nil)
end
local function landingNormal(x,y,z,out)
  local nx,ny,nz=normalAt(x,y,z)
  out=out or {}
  out.x,out.y,out.z=nx,ny,nz
  return out
end
local function groundWheelPass()
  local st=proxy
  local h=flight.baseHandling
  local R,F,U=st.right,st.forward,st.up
  local c0=st.centreOfMass
  com.x=R.x*c0.x+F.x*c0.y+U.x*c0.z
  com.y=R.y*c0.x+F.y*c0.y+U.y*c0.z
  com.z=R.z*c0.x+F.z*c0.y+U.z*c0.z
  local n=nativeState
  n.velocity,n.omega=st.moveSpeed,st.turnSpeed
  n.frictionVelocity,n.frictionOmega=st.frictionMoveSpeed,st.frictionTurnSpeed
  n.mass,n.turnMass,n.right,n.forward,n.up=st.mass,st.turnMass,R,F,U
  local travel=h.suspensionUpperLimit-h.suspensionLowerLimit
  local radius=travel*.5
  landingCount=0
  for i=1,4 do
    local w=landingWheels[i]
    local c=core.sampleWheelContact(st,w,w.radius,i,landingSurface,landingNormal)
    landingContacts[i]=c
    local k=contacts[i]
    local raw=c.hit and c.compression or 1
    -- Seaplane-style spherical-cap immersion at the COL underside, using
    -- Terra's shared wave surface. Each support owns one water query.
    local x=st.pos.x+R.x*w.x+F.x*w.y+U.x*body.waterBottom
    local y=st.pos.y+R.y*w.x+F.y*w.y+U.y*body.waterBottom
    local z=st.pos.z+R.z*w.x+F.z*w.y+U.z*body.waterBottom
    local water=terra.waterWaveSurfaceAt(x,y,z-radius-.02)
    local isWater=water and water>z-radius and (not c.hit or water>c.point.z) and U.z>.3
    k.waterSupport=isWater and true or false
    if isWater then
      local depth=min(2*radius,water-z+radius)
      k.immersion=depth*depth*(3*radius-depth)/(4*radius^3)
      c.hit=true;c.point=c._point;c.normal=c._normal;c.pointRel=c._pointRel
      c.point.x,c.point.y,c.point.z=x,y,water
      c.normal.x,c.normal.y,c.normal.z=0,0,1
      c.pointRel.x,c.pointRel.y,c.pointRel.z=x-st.pos.x,y-st.pos.y,z-st.pos.z
      k.fraction=1-k.immersion
      raw=1-k.immersion*travel/(travel+w.radius);c.compression=raw
      k.surface=39
    else
      if c.hit then
        k.surface=gtaSurface[wheelMaterial.resolve(materialRecords[i],c.point.x,c.point.y,c.point.z,landingHistory[i] and landingHistory[i].source,steps)]
      end
      k.fraction=raw==1 and 1 or native.normalizeFraction(raw,travel,travel+w.radius)
    end
    k.height=native.supportHeight(k.height,raw,travel,travel+w.radius,w.z,h.suspensionUpperLimit,false)
    c.suspensionOffset=k.height-w.z
    local probe=st._envAircraftProbe
    if probe then
      local row=probe.wheels[i];row.hit=c.hit;row.rawFraction=raw;row.compression=k.fraction;row.surfaceId=k.surface;row.water=isWater==true
    end
    if c.hit then
      landingCount=landingCount+1
      k.normal=c.normal
      k.P.x,k.P.y,k.P.z=c.pointRel.x,c.pointRel.y,c.pointRel.z
      k.x,k.y,k.z=k.P.x-com.x,k.P.y-com.y,k.P.z-com.z
      if not isWater then
        local g=st._worldGroundSupport or {}
        g.x,g.y,g.z=c.point.x,c.point.y,c.point.z
        g.nx,g.ny,g.nz=c.normal.x,c.normal.y,c.normal.z;g.tick=steps
        st._worldGroundSupport=g
      end
    end
  end
  native.springs(n,contacts,GTA_DT,h.suspensionForce,h.suspensionBias,flight.throttle)
  -- Sample all wet supports before applying their impulses, avoiding order bias.
  for i=1,4 do
    local k=contacts[i]
    if k.waterSupport then core.getSpeedAt(st,k.P,k.V) end
  end
  local waterDamping=2*sqrt(30/radius)
  for i=1,4 do
    local k=contacts[i]
    if k.waterSupport then native.waterSupport(n,k,GTA_DT,waterDamping) end
  end
  for i=1,4 do
    local k=contacts[i]
    if not k.waterSupport and k.fraction<.99999 then
      core.getSpeedAt(st,k.P,k.V)
      k.relative=-dot(k.V,k.normal.z>.35 and k.normal or U)
    end
  end
  for i=1,4 do local k=contacts[i];if k.fraction<.99999 then native.damping(n,k,GTA_DT,h.suspensionDamping,k.relative,false) end end
  local count=native.contactTimers(contacts,GTA_DT)
  -- Explicit host policy: ordinary Vortex, dry surface, no wheel transmission.
  -- Base traction uses the established EnvTraffic full-player conversion;
  -- native caller f29/f20 and wetness producer remain incompletely recovered.
  scratch.priorState=false
  local brake=flight.throttle<0 and dot(st.moveSpeed,F)>=.02 and -flight.throttle*st.handling.brakeDecelerationGame or 0
  for i=1,4 do
    local k=contacts[i]
    if k.timer>0 and k.normal then
      core.getSpeedAt(st,k.P,k.V)
      local normal=k.normal
      local d=dot(F,normal)
      local f,r=k.F,k.R
      f.x,f.y,f.z=F.x-d*normal.x,F.y-d*normal.y,F.z-d*normal.z
      local len=sqrt(dot(f,f))
      if len>0 then
        f.x,f.y,f.z=f.x/len,f.y/len,f.z/len
        r.x,r.y,r.z=f.y*normal.z-f.z*normal.y,f.z*normal.x-f.x*normal.z,f.x*normal.y-f.y*normal.x
        local bias=i%2==0 and 2*h.suspensionBias or 2-2*h.suspensionBias
        local grip=native.contactGrip(surface,k.surface,0,h.tractionMultiplier/1000,1,k.fraction,h.suspensionForce,bias,1)
        native.contactResponse(n,k,GTA_DT,count,i,f,r,k.V,k.P,com,0,brake,grip,h.tractionLoss,h.suspensionAntiDive,flight.throttle,true,scratch)
      end
    end
  end
  native.resetContactStates(contacts)
  return landingCount
end
local function soundAt(x,y,z,impulse,speed,kind)
  sounds.hit('manual-airplane'..instanceSuffix,x,y,z,impulse,speed,kind)
end
function M.suspendForMission()
  generation=generation+1
  body.generation=body.generation+1
  body.serial=0;repliedByCarrier={}
  scrapeSfx.remove(scrapeKey)
end
function M.reset()
  scrapeSfx.remove(scrapeKey)
  body=nil;proxy=nil;flight=nil;repliedByCarrier={};reason='not spawned'
  time,steps,supports,worldContacts=0,0,0,0
  grounded=false;lastWorldPose=nil;histories={};lookahead={};landingHistory={}
  landingCount=0;landingWheels={};landingContacts={};contacts={};materialRecords={{},{},{},{}}
  visualWheelState.contacts=landingContacts;visualWheelState.wheels=landingWheels
end
-- Same ground/suspension/static-COL/worker stages as the helicopter, but
-- collision points originate from the isolated prototype geometry provider.
-- A catalog-backed adapter will later pass converted aircraft geometry here.
function M.configure(geometry,s)
  M.reset()
  if type(geometry)~='table' or type(geometry.collision)~='table'
      or type(geometry.wheels)~='table' or (geometry.wheelCount or 0)~=4 then
    reason='Catalog aircraft requires Rockstar COL and DFF landing-wheel coordinates'
    return false,reason
  end
  if #(geometry.collision.spheres or {})<1 then
    reason='Aircraft COL lacks physical spheres';return false,reason
  end
  generation=generation+1
  local gen=100000000+instanceId*100000+generation
  local base=assert(s.baseHandling,'GTA base handling required for ground physics')
  local converted=core.convertHandlingToGameUnits(base)
  local def={collision=geometry.collision,dummies=geometry.dummies,
    halfWidth=geometry.halfWidth,frontExtent=geometry.frontExtent,
    rearExtent=geometry.rearExtent,halfHeight=geometry.halfHeight}
  proxy=core.newState(converted,s.pos,s.forward,s.up)
  proxy.centreOfMass=s.centreOfMass
  proxy.mass=s.mass
  proxy.turnMass=s.turnMass
  for i=1,4 do
    local w=geometry.wheels[i]
    if not w then return false,"Vortex requires four support dummies" end
    landingWheels[i]={x=w.x,y=w.y,z=w.z,radius=w.radius}
    contacts[i]={fraction=1,timer=0,responseState=0,height=w.z,P=vec(),V=vec(),F=vec(),R=vec()}
  end
  def.wheels=landingWheels
  body={generation=gen,serial=0,state=proxy,definition=def,wheelSupport=0,
    isHelicopter=true,isPlane=true,landingWheelCount=geometry.wheelCount,lastBaseHandling=base}
  flight=s;repliedByCarrier={}
  body.waterBottom=M.bottomOffset()
  s.aeroLever=geometry.lower[2] -- rear COL lever in host +Y-forward coordinates
  reason='native Vortex supports, shared COL and collision workers'
  return true
end
function M.preStep(dt)
  if not body then return end
  steps=steps+1;time=time+dt
  pull()
  core.beginWorldDamage(proxy,false,true)
  local hits=nil
  if steps%WORLD_INTERVAL==1 then
    local ground=proxy._worldGroundSupport
    if ground and steps-ground.tick>6 then ground=nil end
    hits=staticWorldCOL.sample(proxy,body.definition.collision,lastWorldPose,nil,ground)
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
  if evidence then evidence.stages.chassisContacts=stageDelta(before,proxy);before=motion(proxy) end
  groundWheelPass()
  if evidence then evidence.stages.wheels=stageDelta(before,proxy);before=motion(proxy) end
  groundPass(sampleGround)
  if evidence then evidence.stages.hullGround=stageDelta(before,proxy) end
  local rows=proxy._envWorldDamageContacts or {}
  local best,force=nil,0
  for _,row in ipairs(rows) do
    local f=sqrt(row[4]*row[4]+row[5]*row[5]+row[6]*row[6])
    if f>force then best,force=row,f end
  end
  if best then
    require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,best[7],flight.mass)
    worldContacts=worldContacts+1
    soundAt(best[1],best[2],best[3],force,best[7],best[8]==1 and 'underside' or 'body')
  end
  if evidence then endForensics(proxy) end
  local fv,fw=flight.native.frictionVelocity,flight.native.frictionOmega
  local pv,pw=proxy.frictionMoveSpeed,proxy.frictionTurnSpeed
  fv.x,fv.y,fv.z=pv.x,pv.y,pv.z;fw.x,fw.y,fw.z=pw.x,pw.y,pw.z
  push()
end
function M.postStep(dt)
  if not body then return end
  pull()
  local evidence=proxy._envAircraftProbe
  local before=evidence and motion(proxy)
  for i=#scrapeSamples,1,-1 do scrapeSamples[i]=nil end
  local n=groundPass(groundOracle)
  scrapeSfx.observeBody(scrapeKey,proxy,#scrapeSamples,0,false,false,.92,scrapeSamples)
  if evidence then
    evidence.stages.postStepHullGround=stageDelta(before,proxy)
    evidence.postStepGroundSupports=n
  end
  grounded=n>0 or landingCount>0
  flight.grounded=grounded
  if n>0 then flight.lastCollision='ground' end
  push()
end
function M.presentScrape(pose) scrapeSfx.presentation(scrapeKey,pose) end
function M.waterWetFraction()
  local wet=0
  for i=1,4 do
    local k=contacts[i]
    if k.waterSupport then wet=wet+k.immersion end
  end
  return wet*.25
end
function M.trailSources() return landingContacts,contacts,materialRecords end
function M.skirtSupports() return contacts end
function M.visualWheelState() return visualWheelState end
function M.snapshot()
  if not body then return nil end
  pull()
  body.serial=body.serial+1
  body.wheelSupport=landingCount
  body.pairOnlyContacts=landingContacts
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
  return aircraftResponse.apply(body,flight,repliedByCarrier,sounds,'plane-worker',false,gen,serial,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
end
function M.getDebugCar(model,renderPose)
  if not body then return nil end
  pull()
  local s=proxy
  return {id=-3000000-instanceId,vehicleModel=model,vehicleDef=body.definition,
    halfWidth=body.definition.halfWidth,frontExtent=body.definition.frontExtent,
    rearExtent=body.definition.rearExtent,state=s,renderPose=nil,
    ai={workerStatus='MANUAL HOVERCRAFT'},_debugManualAircraft=true,
    _debugAircraftKind='hovercraft',_debugEntityId=instanceId}
end
function M.forensics() return proxy and proxy._envAircraftProbe end
function M.status()
  return {enabled=body~=nil,reason=reason,generation=body and body.generation,
    groundSupports=supports,landingWheelContacts=landingCount,
    landingWheels=(body and body.landingWheelCount or 0),worldContacts=worldContacts,fullForensics=proxy and proxy._envAircraftProbe}
end
return M
end
local singleton=makeInstance(0)
function singleton.new(instanceId)
  if not instanceId or instanceId<1 then error("GELua.new requires unique positive ID") end
  return makeInstance(instanceId)
end
return singleton
