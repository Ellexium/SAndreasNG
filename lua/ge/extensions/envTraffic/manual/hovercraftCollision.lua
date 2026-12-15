local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error("GELua instance ID must be nonnegative") end
  local instanceSuffix=instanceId==0 and "" or "_"..tostring(instanceId)
-- GELua hovercraft contacts use the shared COL ground and worker response solvers.
local M={}
local core=require('envTraffic/physics/geRuntime')
local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
local staticWorldCOL=require('envTraffic/physics/staticWorldCOL')
local surfaceContinuity=require('envTraffic/physics/surfaceContinuity')
local terra=require('envTraffic/bridge/terraEnvironment')
local sounds=require('envTraffic/audio/collisionSfx')
local aircraftResponse=require('envTraffic/manual/aircraftCollisionResponse')
local springSfx=require('envTraffic/audio/customVehicleSfx')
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
local GTA_DT=50/30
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
local groundOracle=require('envTraffic/manual/aircraftGroundOracle').new(groundOracleContext)
local function convertedHoverHandling(base)
  local h=core.convertHandlingToGameUnits(base)
  h.suspensionForce=h.suspensionForce*0.328
  h.suspensionDamping=h.suspensionDamping*0.5059644256269407
  return h
end
local function pull()
  if not proxy or not flight then return end
  local s=flight
  proxy.pos=s.pos;proxy.right=s.right;proxy.forward=s.forward;proxy.up=s.up
  proxy.mass=s.mass;proxy.turnMass=s.turnMass;proxy.centreOfMass=s.centreOfMass
  -- A live base-handling-line edit must also reach the landing springs.
  -- Ground handling uses the standard car parser and unit conversion.
  if s.baseHandling~=body.lastBaseHandling then
    proxy.handling=convertedHoverHandling(s.baseHandling)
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
local function groundPass()
  groundOracleContext.histories=histories
  groundOracleContext.lookahead=lookahead
  groundOracleContext.flight=flight
  groundOracleContext.steps=steps
  local n=core.constrainCOLGround(proxy,body.definition.collision,
    floorScratch,{x=0,y=0,z=1},nil,GTA_DT,nil,groundOracle)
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
  landingCount=0
  for i=1,4 do
    local wheel=landingWheels[i]
    local c
    if wheel then
      c=core.sampleWheelContact(st,wheel,wheel.radius,i,landingSurface,landingNormal)
    else
      c=landingContacts[i]
      if not c then c={};landingContacts[i]=c end
      c.hit=false;c.point=nil;c.normal=nil;c.compression=nil
    end
    landingContacts[i]=c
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
  local input=flight and flight.inputs or {}
  -- A released W pedal applies runway braking when S is also released.
  -- S is the momentary reverse taxi pedal: brake first, then back up.
  -- Wheel contact physics handles traction and braking, never airborne drag.
  local pedal=max(0,min(1,input.throttleUp or 0))
  local reversePedal=max(0,min(1,input.throttleDown or 0))
  local wheelSupported=landingCount>0 or flight.grounded==true
  -- With no pedal pressed, return to the prior automatic ground stop.
  -- S requests reverse via the shared GTA transmission. The transmission
  -- first brakes forward travel, then engages reverse once nearly stopped.
  -- W retains airplane-engine thrust, not duplicated car-engine acceleration.
  local coastBrake=wheelSupported and pedal<0.01 and reversePedal<0.01 and 0.82 or 0
  local lv=(st.moveSpeed.x*st.forward.x+st.moveSpeed.y*st.forward.y+st.moveSpeed.z*st.forward.z)*50
  local drive=wheelSupported and reversePedal>0 and pedal<0.01 and lv>-6.0 and -reversePedal or 0
  -- Reverse speed is limited without bypassing the wheel contact solver.
  -- Apply full steering at the wheels; .35 previously reduced 45 deg to ~5.5
  -- because the common car solver squares its smoothed steering input.
  core.updateControls(st,drive,coastBrake,wheelSupported and (input.yaw or 0) or 0,false,GTA_DT)
  core.applyWheelContactStages(st,landingContacts,GTA_DT)
  springSfx.suspension(landingContacts,st.pos,1/30,'manualAirplane'..instanceSuffix)
  return landingCount
end
local function soundAt(x,y,z,impulse,speed,kind)
  sounds.hit('manual-airplane'..instanceSuffix,x,y,z,impulse,speed,kind)
end
function M.suspendForMission()
  generation=generation+1
  body.generation=body.generation+1
  body.serial=0;repliedByCarrier={}
  springSfx.resetSuspension('manualAirplane'..instanceSuffix)
end
function M.reset()
  springSfx.resetSuspension('manualAirplane'..instanceSuffix)
  body=nil;proxy=nil;flight=nil;repliedByCarrier={};reason='not spawned'
  time,steps,supports,worldContacts=0,0,0,0
  grounded=false;lastWorldPose=nil;histories={};lookahead={};landingHistory={}
  landingCount=0;landingWheels={};landingContacts={}
  visualWheelState.contacts=landingContacts;visualWheelState.wheels=landingWheels
end
-- Same ground/suspension/static-COL/worker stages as the helicopter, but
-- collision points originate from the isolated prototype geometry provider.
-- A catalog-backed adapter will later pass converted aircraft geometry here.
function M.configure(geometry,s)
  M.reset()
  if type(geometry)~='table' or type(geometry.collision)~='table'
      or type(geometry.wheels)~='table' or (geometry.wheelCount or 0)<1 then
    reason='Catalog aircraft requires Rockstar COL and DFF landing-wheel coordinates'
    return false,reason
  end
  if #(geometry.collision.spheres or {})<1 then
    reason='Aircraft COL lacks physical spheres';return false,reason
  end
  generation=generation+1
  local gen=100000000+instanceId*100000+generation
  local base=assert(s.baseHandling,'GTA base handling required for ground physics')
  local converted=convertedHoverHandling(base)
  local def={collision=geometry.collision,dummies=geometry.dummies,
    halfWidth=geometry.halfWidth,frontExtent=geometry.frontExtent,
    rearExtent=geometry.rearExtent,halfHeight=geometry.halfHeight}
  proxy=core.newState(converted,s.pos,s.forward,s.up)
  proxy.centreOfMass=s.centreOfMass
  proxy.mass=s.mass
  proxy.turnMass=s.turnMass
  for i=1,4 do
    local w=geometry.wheels[i]
    if w then landingWheels[i]={x=w.x,y=w.y,z=w.z,radius=w.radius} end
  end
  def.wheels=landingWheels
  body={generation=gen,serial=0,state=proxy,definition=def,wheelSupport=0,
    isHelicopter=true,isPlane=true,landingWheelCount=geometry.wheelCount,lastBaseHandling=base}
  flight=s;repliedByCarrier={}
  reason='catalog Rockstar COL, DFF gear, shared ground and collision workers'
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
  groundPass()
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
  push()
end
function M.postStep(dt)
  if not body then return end
  pull()
  local evidence=proxy._envAircraftProbe
  local before=evidence and motion(proxy)
  local n=groundPass()
  if evidence then
    evidence.stages.postStepHullGround=stageDelta(before,proxy)
    evidence.postStepGroundSupports=n
  end
  grounded=n>0 or landingCount>0
  flight.grounded=grounded
  if n>0 then flight.lastCollision='ground' end
  push()
end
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
