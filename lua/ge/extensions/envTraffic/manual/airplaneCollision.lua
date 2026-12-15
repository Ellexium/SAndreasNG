-- V570 global manual-plane experimental yaw resistance switch, shared by all
-- plane instances. Based on the user's cleaned V556 archive.
local continuousTailwheelYawResistanceEnabled=true
local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error("GELua instance ID must be nonnegative") end
  local instanceSuffix=instanceId==0 and "" or "_"..tostring(instanceId)
-- Airplanes are manual EnvTraffic rigid bodies. Prototype COL-style geometry feeds the
-- same ground, static-world, VLua pair and Atlas solvers as a manual SA car.
-- Flight integration remains airplane-specific; contacts match the helicopter.
local M={}
local core=require('envTraffic/physics/geRuntime')
local worldCapture=require('envTraffic/diagnostics/worldCollisionCapture')
local gearSteering=require('envTraffic/physics/aircraftGearSteering')
local staticWorldCOL=require('envTraffic/physics/staticWorldCOL')
local contactDamage=require('envTraffic/physics/aircraftContactDamage')
local surfaceContinuity=require('envTraffic/physics/surfaceContinuity')
local terra=require('envTraffic/bridge/terraEnvironment')
local sounds=require('envTraffic/audio/collisionSfx')
local aircraftResponse=require('envTraffic/manual/aircraftCollisionResponse')
local stableRest=require('envTraffic/physics/stableRest')
local springSfx=require('envTraffic/audio/customVehicleSfx')
local scrapeSfx=require('envTraffic/audio/scrapeSfx')
local abs,max,min,sqrt=math.abs,math.max,math.min,math.sqrt
local generation=0
local body,proxy,flight=nil,nil,nil
local repliedByCarrier={}
local reason='not spawned'
local time,steps,supports,worldContacts=0,0,0,0
local lastHullImpactSound=-1e9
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
local skidResting=false
local skidRestAnchor=nil
local wheelForensics={}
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
local function normalAt(x,y,height,heightAt)
  local e=.22
  local top=height+.26
  local a,b=heightAt(x+e,y,top),heightAt(x-e,y,top)
  local c,d=heightAt(x,y+e,top),heightAt(x,y-e,top)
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
  staticHeight=staticHeight,normalAt=normalAt,damage=contactDamage}
local groundOracle=require('envTraffic/manual/aircraftGroundOracle').new(groundOracleContext)
-- Verified sphere-local ground acquisition for a supported aircraft.
-- Existing continuity handles ordinary shallow contacts. The bounded retry
-- can reacquire a runway after a collision sphere has already sunk below it.
local function hullGroundSurface(i,wx,wy,wz,radius)
  local bottom=wz-radius
  local h,source=surfaceContinuity.sample(hullHistory,i,wx,wy,bottom,
    terrainHeight,staticHeight,nil,nil,nil)
  if not h then
    local maxDepth=min(3.0,max(0.78,radius*1.2))
    local start=bottom+maxDepth+0.10
    h=terrainHeight(wx,wy,start)
    source='height'
    if not h then
      h=staticHeight(wx,wy,start)
      source='static'
    end
    if type(h)~='number' or h~=h or h<bottom-0.06 or h>bottom+maxDepth or h>wz+0.08 then
      return nil
    end
    local record=hullHistory[i] or {}
    record.x,record.y,record.z,record.source,record.misses=wx,wy,h,source,0
    hullHistory[i]=record
  end
  local nx,ny,nz=normalAt(wx,wy,h,source=='static' and staticHeight or terrainHeight)
  if nz<0.18 then return nil end
  local sp=body and body.definition and body.definition.collision
  sp=sp and sp.spheres and sp.spheres[i]
  if sp and proxy then
    contactDamage.observe(flight,proxy,core,steps,sp[1],sp[2],sp[3],
      wx,wy,wz,radius,wx,wy,h,nx,ny,nz,'authored_aircraft_hull_sphere')
  end
  return wx,wy,h,nx,ny,nz
end

local function airplaneGroundHandling(base)
  local h=core.convertHandlingToGameUnits(base)
  -- Gear geometry owns aircraft steering; car axle routing must not zero its input.
  h.flags.steerRearWheels=false
  h.flags.handbrakeRearWheelSteer=false
  h.suspensionForce=h.suspensionForce*1.8
  h.suspensionDamping=h.suspensionDamping*1.4
  return h
end

local originalFull,originalHull=nil,nil
local disabledSphereIndices,disabledFaceIndices={},{}
local fullFilter,hullFilter
local noGround={}
local function sphereKey(sp)
  return string.format('%.6f,%.6f,%.6f,%.6f',sp[1],sp[2],sp[3],sp[4])
end
local function faceKey(f)
  return string.format('%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f',
    f[1],f[2],f[3],f[4],f[5],f[6],f[7],f[8],f[9])
end
local function makeMatch(full,hull,key)
  local groups,lookup,rows={},{},{}
  for i,sp in ipairs(full) do
    local k=key(sp)
    local g=lookup[k]
    if not g then g={indices={},removed=0,seen=0};lookup[k]=g;groups[#groups+1]=g end
    g.indices[#g.indices+1]=i
  end
  for i,sp in ipairs(hull) do
    local g=lookup[key(sp)]
    rows[i]=g or false
  end
  return {groups=groups,rows=rows}
end
local function prepareFilter(shape,match)
  local result={}
  for k,v in pairs(shape) do result[k]=v end
  result.spheres={};result.faces={};result.groundSphereIndices={}
  local filter={source=shape,result=result,oldToNew={}}
  if match then
    filter.sphereMatch=makeMatch(originalFull.spheres,shape.spheres,sphereKey)
    filter.faceMatch=makeMatch(originalFull.faces,shape.faces,faceKey)
  end
  return filter
end
local function filterRows(source,dest,mask,match,indices)
  if match then
    for _,g in ipairs(match.groups) do
      local n=0
      for _,i in ipairs(g.indices) do if mask[i] then n=n+1 end end
      g.removed=n;g.seen=0
    end
  end
  local n=0
  for i,row in ipairs(source) do
    local removed
    if match then
      local g=match.rows[i]
      if g then g.seen=g.seen+1;removed=g.seen<=g.removed end
    else removed=mask[i] end
    if not removed then
      n=n+1;dest[n]=row
      if indices then indices[i]=n end
    elseif indices then indices[i]=nil end
  end
  for i=#dest,n+1,-1 do dest[i]=nil end
end
local function filteredCollision(filter)
  local source,result=filter.source,filter.result
  local oldToNew=filter.oldToNew
  filterRows(source.spheres,result.spheres,disabledSphereIndices,filter.sphereMatch,oldToNew)
  filterRows(source.faces,result.faces,disabledFaceIndices,filter.faceMatch)
  local n=0
  for _,oldIndex in ipairs(source.groundSphereIndices or noGround) do
    local newIndex=oldToNew[oldIndex]
    if newIndex then n=n+1;result.groundSphereIndices[n]=newIndex end
  end
  for i=#result.groundSphereIndices,n+1,-1 do result.groundSphereIndices[i]=nil end
  result.planRevision=(result.planRevision or 0)+1
  return result
end
function M.setDisabledRockstarPrimitives(mask,faceMask)
  if not body then return false end
  for i=1,#originalFull.spheres do disabledSphereIndices[i]=mask and mask[i] or nil end
  for i=1,#originalFull.faces do disabledFaceIndices[i]=faceMask and faceMask[i] or nil end
  body.fullCollision=filteredCollision(fullFilter)
  body.hullCollision=fullFilter==hullFilter and body.fullCollision or filteredCollision(hullFilter)
  body.definition.collision=(flight.gear and flight.gear.retractable
    and not flight.gear.contactsEnabled) and body.hullCollision or body.fullCollision
  for k in pairs(hullHistory) do hullHistory[k]=nil end
  body.collisionRevision=(body.collisionRevision or 0)+1
  scrapeSfx.remove('rigid-plane'..instanceSuffix)
  return true
end
function M.getActiveWaterCollision()
  return body and body.hullCollision, body and body.collisionRevision or 0
end
function M.getActiveVfxCollision()
  return body and body.definition.collision, body and body.collisionRevision or 0
end
function M.setDisabledRockstarSphereIndices(mask)
  return M.setDisabledRockstarPrimitives(mask,disabledFaceIndices)
end
local function pull()
  if not proxy or not flight then return end
  local s=flight
  proxy.pos=s.pos;proxy.right=s.right;proxy.forward=s.forward;proxy.up=s.up
  proxy.mass=s.mass;proxy.turnMass=s.turnMass;proxy.centreOfMass=s.centreOfMass
  -- A live base-handling-line edit must also reach the landing springs.
  -- Ground handling uses the standard car parser and unit conversion.
  if s.baseHandling~=body.lastBaseHandling then
    proxy.handling=airplaneGroundHandling(s.baseHandling)
    proxy._envHandlingId=tostring(s.baseHandling.name):lower()
    body.lastBaseHandling=s.baseHandling
  end
  local v,t=proxy.moveSpeed,proxy.turnSpeed
  v.x,v.y,v.z=s.vel.x/50,s.vel.y/50,s.vel.z/50
  t.x,t.y,t.z=s.angVel.x/50,s.angVel.y/50,s.angVel.z/50
  body.visualPose=proxy
  local gear=s.gear
  body.definition.collision=(gear and gear.retractable and not gear.contactsEnabled)
    and body.hullCollision or body.fullCollision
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
  local lowest=math.huge
  if supportMode=='hull_support' and rigidSupportShape then
    for _,sp in ipairs(rigidSupportShape.spheres) do lowest=min(lowest,sp[3]-sp[4]) end
    return lowest<math.huge and lowest
  end
  for i=1,4 do
    local w=landingWheels[i]
    if w then lowest=min(lowest,w.z-w.radius) end
  end
  local lower=proxy and proxy.handling.suspensionLowerLimit or 0
  return lowest<math.huge and lowest+lower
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
local function hullPenetrationPass()
  local n=core.constrainCOLSpherePenetrations(proxy,body.definition.collision,
    GTA_DT,hullGroundSurface)
  supports=n
  return n
end
-- The exact same wheel-line acquisition and suspension/tire force pipeline
-- as manual cars. Aircraft wheel locations come from DFF dummy metadata.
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
          local nx,ny,nz=normalAt(x,y,h,terrainHeight)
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
      local nx,ny,nz=normalAt(x,y,h,terrainHeight)
      if nz>=.7 and abs(bottom-h)<=SKID_GROUND_TOLERANCE then
        contacts[#contacts+1]={x=x,y=y,z=bottom,nx=nx,ny=ny,nz=nz,gap=bottom-h}
      end
    end
  end
  return contacts
end
local function skidFlightWantsTakeoff()
  if not flight then return true end
  local input=flight.inputs or {}
  -- Fixed-wing aircraft leave rest when engine thrust/taxi commands or
  -- meaningful aerodynamic lift request a departure.
  return (input.throttleUp or 0)>.05
    or (input.throttleDown or 0)>.05 or abs(input.pitch or 0)>.12
    or abs(input.roll or 0)>.12 or abs(input.yaw or 0)>.12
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
  -- Compact wheel-less RC airplanes have a much smaller mass and turnMass
  -- than a Skimmer. The ordinary rigid COL gravity/penetration correction can
  -- generate ~0.2-0.4 m/s vertical jitter and ~0.1-0.3 rad/s angular jitter
  -- even when all four supports have stable millimetre-scale ground gaps.
  -- Select this entry profile by *both* mass and support footprint so larger
  -- airplanes and helicopters retain their existing, stricter rest rules.
  local compact=false
  if supportMode=='hull_support' and rigidSupportShape and
      (tonumber(proxy.mass) or math.huge)<=250 then
    local spheres=rigidSupportShape.spheres or {}
    local minX,maxX,minY,maxY=math.huge,-math.huge,math.huge,-math.huge
    for i=1,#spheres do
      local sphere=spheres[i]
      minX=min(minX,sphere[1]);maxX=max(maxX,sphere[1])
      minY=min(minY,sphere[2]);maxY=max(maxY,sphere[2])
    end
    compact=#spheres==4 and maxX-minX<=1.5 and maxY-minY<=2.5
  end
  local restSpeed=compact and .15 or SKID_REST_SPEED
  local restVertical=compact and .50 or SKID_REST_VERTICAL
  local restAngular=compact and .45 or SKID_REST_ANGULAR
  local restTicks=compact and 12 or SKID_REST_TICKS
  local wantsTakeoff=skidFlightWantsTakeoff()
  -- Once stationary, distinguish an external push from the ordinary
  -- gravity/penetration corrections added by the rigid COL solver.  V464
  -- retested the narrow entry gate every frame, which repeatedly woke a
  -- resting Skimmer and restarted the downward/upward correction cycle.
  if skidResting and skidRestAnchor then
    local horizontal=sqrt(v.x*v.x+v.y*v.y)*50
    local angular=sqrt(w.x*w.x+w.y*w.y+w.z*w.z)*50
    local displacement=sqrt((p.x-skidRestAnchor.x)^2+(p.y-skidRestAnchor.y)^2)
    -- Use hysteresis: never reapply the stricter entry gate to a settled
    -- compact aircraft. The tolerance only absorbs solver-internal jitter;
    -- control input, lost ground support and actual travel still wake it.
    local wakeVertical=compact and .85 or .75
    local wakeAngular=compact and .60 or .30
    if not wantsTakeoff and #contacts>=2 and horizontal<.30
        and abs(v.z)*50<wakeVertical and angular<wakeAngular
        and displacement<.06 then
      local minGap=math.huge
      for i=1,#contacts do minGap=min(minGap,contacts[i].gap) end
      if minGap>-.065 and minGap<.07 then
        -- Do not integrate the artificial horizontal impulses produced by
        -- alternating COL contact points. The anchor is established only
        -- after eight genuinely low-speed qualification frames.
        p.x=p.x+(skidRestAnchor.x-p.x)*.25
        p.y=p.y+(skidRestAnchor.y-p.y)*.25
        p.z=p.z+max(-.015,min(.015,.002-minGap))*.25
        v.x=0;v.y=0;v.z=0
        w.x=0;w.y=0;w.z=0
        return
      end
    end
    skidRestAnchor=nil;skidResting=false;skidRestTicks=0
  end
  local eligible=full and not wantsTakeoff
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
    skidRestTicks=0;skidResting=false;skidRestAnchor=nil
    return
  end
  skidRestTicks=min(restTicks,skidRestTicks+1)
  if skidRestTicks<restTicks then return end
  skidResting=true
  if not skidRestAnchor then skidRestAnchor={x=p.x,y=p.y} end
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


local function landingSurface(wheelId,x,y,z)
  return surfaceContinuity.sample(landingHistory,wheelId,x,y,z,
    terrainHeight,staticHeight,nil,nil,nil)
end
local landingNormalScratch={x=0,y=0,z=1}
local function landingNormal(x,y,z)
  local nx,ny,nz=normalAt(x,y,z,terrainHeight)
  landingNormalScratch.x,landingNormalScratch.y,landingNormalScratch.z=nx,ny,nz
  return landingNormalScratch
end
-- Wheel contacts remain authoritative, but at low taxi speeds the existing
-- roll-rate damping cannot straighten a plane after it has banked: zero roll
-- speed with nonzero bank is an equilibrium. Apply a bounded ground-only
-- roll *angle* recovery while at least two tires support the aircraft.
-- At steep bank angles and while airborne, leave the collision solver alone.
-- Taxi bank is measured from the height of the wing/right axis, not
-- turnSpeed dot forward: pitched aircraft yawing about a world-space axis
-- can have those two signed rates disagree. Work in actual bank-angle rate.
-- All evaluation is scalar and gated by wheel support; trace rows only exist
-- during the existing Start World Capture opt-in profiling session.
local function taxiBankRate(st)
  local r,u,w=st.right,st.up,st.turnSpeed
  local rz,uz=r.z,u.z
  local denom=rz*rz+uz*uz
  if denom<0.01 then return 0 end
  local drz=w.x*r.y-w.y*r.x
  local duz=w.x*u.y-w.y*u.x
  return 50*(-drz*uz+rz*duz)/denom
end
local function taxiBankForwardGain(st)
  local f,r,u=st.forward,st.right,st.up
  local rz,uz=r.z,u.z
  local denom=rz*rz+uz*uz
  if denom<0.01 then return 0 end
  local drz=f.x*r.y-f.y*r.x
  local duz=f.x*u.y-f.y*u.x
  return (-drz*uz+rz*duz)/denom
end
local function dampGroundRoll(st)
  if landingCount<2 then return end
  local f,w=st.forward,st.turnSpeed
  local gain=taxiBankForwardGain(st)
  if math.abs(gain)<0.25 then return end
  local bank=math.atan2(-st.right.z,math.max(0.1,st.up.z))
  local bankRateBefore=taxiBankRate(st)
  local legacyRollRate=(w.x*f.x+w.y*f.y+w.z*f.z)*50
  -- Keep the existing 55% damping and 12% correction response, but base
  -- them on true bank-angle velocity. Correct for the forward-axis gain.
  local damping=-bankRateBefore*0.55/(50*gain)
  w.x=w.x+f.x*damping
  w.y=w.y+f.y*damping
  w.z=w.z+f.z*damping
  local dampedRate=taxiBankRate(st)
  local targetRate=nil
  local recovery=0
  if math.abs(bank)<=0.55 then
    targetRate=math.max(-0.9,math.min(0.9,-bank*2.8))
    recovery=(targetRate-dampedRate)*0.12/(50*gain)
    w.x=w.x+f.x*recovery
    w.y=w.y+f.y*recovery
    w.z=w.z+f.z*recovery
  end
  local trace=st._envTaxiRollTrace
  if trace then
    -- Counterfactual: what the prior V555 forward-axis controller would
    -- change about ACTUAL bank rate, without applying its adjustment.
    local oldDamping=-legacyRollRate*0.55/50
    local legacyAfterDamp=legacyRollRate*0.45
    local oldRecovery=targetRate and (targetRate-legacyAfterDamp)*0.12/50 or 0
    trace.groundRollController={bankAngleDeg=bank*180/math.pi,
      legacyForwardAxisRollRateRadS=legacyRollRate,
      actualBankRateBeforeRadS=bankRateBefore,
      forwardAxisToBankGain=gain,
      legacyPredictedBankRateAfterRadS=bankRateBefore+50*gain*(oldDamping+oldRecovery),
      dampingDeltaBankRateRadS=50*gain*damping,
      recoveryDeltaBankRateRadS=50*gain*recovery,
      actualBankRateAfterRadS=taxiBankRate(st),
      targetBankRateRadS=targetRate,
      result='applied'}
  end
end

-- A single 30-Hz trace of non-aerodynamic roll sources. This recorder is
-- instantiated ONLY during Start World Capture for the selected manual plane.
-- Rate changes are measured in body axes at the time of each stage; force
-- entries are the actual torque from spring/damper/tire impulse application.
local function taxiRollState(st)
  local f,r,u=st.forward,st.right,st.up
  local v,w=st.moveSpeed,st.turnSpeed
  local roll=w.x*f.x+w.y*f.y+w.z*f.z
  local yaw=w.x*u.x+w.y*u.y+w.z*u.z
  return {rollAngleDeg=math.atan2(-r.z,math.max(.1,u.z))*180/math.pi,
    actualBankRateRadS=taxiBankRate(st),
    rollRateRadS=roll*50,yawRateRadS=yaw*50,
    forwardSpeedMps=(v.x*f.x+v.y*f.y+v.z*f.z)*50,
    lateralSpeedMps=(v.x*r.x+v.y*r.y+v.z*r.z)*50,
    verticalSpeedMps=v.z*50,
    groundSupportWheels=landingCount,steerRaw=st.rawSteer,
    steerRequestedRad=st.steerAngle,steerEffectiveRad=st.effectiveSteerAngle,
    angularWorldRadS={w.x*50,w.y*50,w.z*50},
    velocityWorldMps={v.x*50,v.y*50,v.z*50},
    forwardWorld={f.x,f.y,f.z},rightWorld={r.x,r.y,r.z},upWorld={u.x,u.y,u.z},
    positionWorld={st.pos.x,st.pos.y,st.pos.z}}
end
-- Explicit stage boundaries avoid perturbing the calculations when tracing
-- is disabled. The stage helper above is used only in the enabled branch.
local function traceRollStage(st,name,a)
  local trace=st._envTaxiRollTrace
  if not trace then return end
  local b=taxiRollState(st)
  trace.stages[#trace.stages+1]={name=name,before=a,after=b,
    rollRateDeltaRadS=b.rollRateRadS-a.rollRateRadS,
    actualBankRateDeltaRadS=b.actualBankRateRadS-a.actualBankRateRadS,
    yawRateDeltaRadS=b.yawRateRadS-a.yawRateRadS,
    bankAngleDeltaDeg=b.rollAngleDeg-a.rollAngleDeg}
end
local function startRollStage(st) return st._envTaxiRollTrace and taxiRollState(st) or nil end

-- V570: identical rear-yaw resistance during active steering and after
-- release. Keeping a single continuous damping envelope avoids a release snap.
-- It acts only on world-vertical angular velocity on grounded wheeled airplanes.
local function dampContinuousTailwheelYaw(st,steeringInput)
  local gear=st._envAircraftGearSteering
  local eligible=(gear and type(gear.wheels)=='table' and #gear.wheels>=1 and landingCount>=2) or false
  local trace=st._envTaxiRollTrace
  if not continuousTailwheelYawResistanceEnabled or not eligible then
    st._envTailwheelContinuousYawSeconds=0
    if trace then trace.v570TailwheelContinuousYaw={enabled=continuousTailwheelYawResistanceEnabled,
      eligible=eligible,applied=false,steeringInput=steeringInput or 0} end
    return
  end
  local elapsed=math.min(4,(st._envTailwheelContinuousYawSeconds or 0)+1/30)
  st._envTailwheelContinuousYawSeconds=elapsed
  -- Same V565 exponential yaw resistance (2.4/s), but uninterrupted by
  -- steering state. 0.45s smooth initial activation only.
  local a=math.min(1,elapsed/0.45)
  local ramp=a*a*(3-2*a)
  local factor=math.exp(-2.4*ramp/30)
  local yawBefore=st.turnSpeed.z*50
  st.turnSpeed.z=st.turnSpeed.z*factor
  if trace then trace.v570TailwheelContinuousYaw={enabled=true,eligible=true,
    applied=true,steeringActive=math.abs(steeringInput or 0)>=0.06,
    steeringInput=steeringInput or 0,elapsedEnabledSeconds=elapsed,
    initialRamp=ramp,decayMultiplier=factor,
    worldYawBeforeRadS=yawBefore,worldYawAfterRadS=st.turnSpeed.z*50,
    worldYawDeltaRadS=st.turnSpeed.z*50-yawBefore,groundWheelContacts=landingCount,landingWheelCount=gear and #gear.wheels or 0,
    note='Same V565 yaw damping while steering and after release; no steering-release transition'} end
end

local function groundWheelPass()
  local st=proxy
  landingCount=0
  local enabled=not (flight and flight.gear and not flight.gear.contactsEnabled)
  for i=1,4 do
    local wheel=landingWheels[i]
    local c=landingContacts[i]
    -- High-normal-speed FIRST impact can shear the wheel/strut off.
    -- Once broken, it never contributes tire/ground forces again.
    local broken=flight and flight.brokenLandingWheels
    local intact=wheel and not (broken and broken[i])
    if intact and enabled then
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
      row.normal=c.hit and vec3(c.normal) or nil
      row.contactPoint=c.hit and vec3(c.point) or nil
      row.raycastStart=vec3(c.start)
      row.raycastEnd=vec3(c.finish)
      row.solvedCenter=c.hit and vec3(c.wheelCenter) or nil
      row.suspensionOffset=c.suspensionOffset
      row.hardStopPenetration=c.penetration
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
  local input=flight.inputs
  -- A released W pedal applies runway braking when S is also released.
  -- S is the momentary reverse taxi pedal: brake first, then back up.
  -- Wheel contact physics handles traction and braking, never airborne drag.
  local pedal=(flight.disabled or flight.waterDisabled) and 0 or input.throttleUp
  local reversePedal=(flight.disabled or flight.waterDisabled) and 0 or input.throttleDown
  local wheelSupported=landingCount>0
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
  -- Aircraft yaw-positive turns right in Traffic Debug; the GTA tire
  -- projection uses the opposite steering-angle convention.
  -- Preserve wheel-generated yaw and body roll without post-stage cancellation.
  -- The bounded ground roll-angle recovery below remains from V552.
  local rollBefore=startRollStage(st)
  core.updateControls(st,drive,coastBrake,wheelSupported and -input.yaw or 0,false,GTA_DT)
  if rollBefore then traceRollStage(st,'ground.controls',rollBefore) end
  rollBefore=startRollStage(st)
  core.applyWheelContactStages(st,landingContacts,GTA_DT)
  if rollBefore then traceRollStage(st,'ground.springs_dampers_tires',rollBefore) end
  rollBefore=startRollStage(st)
  dampGroundRoll(st)
  if rollBefore then traceRollStage(st,'ground.roll_angle_recovery',rollBefore) end
  rollBefore=startRollStage(st)
  dampContinuousTailwheelYaw(st,input.yaw)
  if rollBefore then traceRollStage(st,'ground.tailwheel_continuous_yaw_resistance',rollBefore) end
  local rollTrace=st._envTaxiRollTrace
  if rollTrace then
    rollTrace.groundInput={yaw=input.yaw,pitch=input.pitch,roll=input.roll,
      throttleUp=pedal,throttleDown=reversePedal,drive=drive,coastBrake=coastBrake,
      sentWheelSteering=wheelSupported and -input.yaw or 0,
      forwardSpeedBeforeControlsMps=lv,grounded=wheelSupported}
    rollTrace.wheels={}
    for i=1,4 do
      local c,w=landingContacts[i],landingWheels[i]
      rollTrace.wheels[i]={slot=i,present=w~=nil,hit=c.hit==true,
        compression=c.compression,normal=c.hit and {c.normal.x,c.normal.y,c.normal.z} or nil,
        contactPosition=c.hit and {c.point.x,c.point.y,c.point.z} or nil,
        contactSpeed=c.contactSpeed and {c.contactSpeed.x*50,c.contactSpeed.y*50,c.contactSpeed.z*50} or nil,
        springLimit=st.springLimits and st.springLimits[i],wheelState=st.wheelStates and st.wheelStates[i]}
    end
  end
  if st._envAircraftProbe then
    for i=1,4 do
    local w,c=landingWheels[i],landingContacts[i]
    local row=wheelForensics[i] or {};wheelForensics[i]=row
    row.slot=i;row.present=w~=nil;row.hit=c and c.hit==true or false
    row.localCenter=w and {w.x,w.y,w.z} or nil
    row.radiusM=w and w.radius
    row.compression=c and c.compression
    row.contactWorld=c and c.point and {c.point.x,c.point.y,c.point.z} or nil
    row.normal=c and c.normal and {c.normal.x,c.normal.y,c.normal.z} or nil
    row.springLimit=st.springLimits and st.springLimits[i]
    row.treadSpeed=st.wheelTreadSpeeds and st.wheelTreadSpeeds[i]
    row.wheelState=st.wheelStates and st.wheelStates[i]
    row.wheelCountMemory=st.wheelCounts and st.wheelCounts[i]
    row.steerAngle=st.effectiveSteerAngle
    row.requestedSteerAngle=st.steerAngle
    row.driveType=st.handling and st.handling.driveType
    row.numContactWheels=st.numContactWheels
    row.numDriveWheelsOnGround=st.numDriveWheelsOnGround
    row.tractionMultiplier=st.handling and st.handling.tractionMultiplier
    row.tractionLoss=st.handling and st.handling.tractionLoss
    row.surfaceAdhesion=st.surfaceAdhesion
    row.gasPedal=st.gasPedal
    row.brakePedal=st.brakePedal
    row.handbrake=st.handbrake
    row.contactSpeed=c and c.contactSpeed and {c.contactSpeed.x,c.contactSpeed.y,c.contactSpeed.z} or nil
    row.suspensionBias=st.handling and (i==1 or i==3) and st.handling.suspensionBias
      or st.handling and (1-st.handling.suspensionBias) or nil
    row.solver=st._envAircraftProbe and st._envAircraftProbe.wheels[i]
    row.queryStart=c and vec3(c.start) or nil
    row.queryEnd=c and vec3(c.finish) or nil
    end
  end
  springSfx.suspension(landingContacts,st.pos,1/30,'manualAirplane'..instanceSuffix)
  return landingCount
end
local function soundAt(x,y,z,impulse,speed,kind)
  return sounds.hit('manual-airplane'..instanceSuffix,x,y,z,impulse,speed,kind,flight)
end
-- Only authored COL hull-to-ground response feeds collision crash audio. Landing
-- gear wheel/suspension stages stay deliberately silent. Use the existing
-- collisionSfx.hit mixer for audio tuning, positional attenuation and cooldowns.
-- Observe the actual solver velocity correction, not predicted overlap or
-- frame-to-frame gravity/aerodynamic acceleration.
local function hullImpactSound(vzBefore,st,stage)
  if vzBefore==nil then return end
  local vzAfter=st.moveSpeed.z*50
  local correction=vzAfter-vzBefore
  -- Minimum significant new contact. Excludes minor support adjustments,
  -- ordinary rolling, and position-only penetrations without impact velocity.
  if vzBefore>=-2.0 or correction<0.8 then return end
  local capture=worldCapture.matches('aircraft',instanceId)
  local since=time-lastHullImpactSound
  if since<0.18 then
    -- The collision-contact damage hook is independent from audio throttling.
    -- The following burst suppression must not discard damage evidence.
    local p=st._envDamageGroundContact
    if p and flight then
      local mass=max(0,tonumber(st.mass) or 0)
      local imp=mass*correction
      if not flight.pendingStructuralImpact or (flight.pendingStructuralImpact.impulse or 0)<imp then
        flight.pendingStructuralImpact={point={x=p.x,y=p.y,z=p.z},impulse=imp,
          speed=-vzBefore,mass=mass,source='authored_col_ground'}
      end
    end
    if capture then worldCapture.record('GE','aircraft_hull_collision_audio_skipped',{
      stage=stage,reason='hull_impact_burst_cooldown',remainingS=0.18-since,
      incomingVerticalMps=-vzBefore,solverVerticalCorrectionMps=correction}) end
    return
  end
  lastHullImpactSound=time
  local mass=max(0,tonumber(st.mass) or 0)
  -- SI units: kg * m/s = N*s, unlike the GTA solver's native impulse units.
  local impulse=mass*correction
  local closing=-vzBefore
  local contact=st._envDamageGroundContact
  local pos=contact or st.pos
  -- The legacy hull-audio fallback had enough impulse information for damage
  -- but did not notify structural components, and used chassis-centre coords.
  -- Ground contact localization now comes from the original COL point.
  if contact and flight then
    local existing=flight.pendingStructuralImpact
    if not existing or (tonumber(existing.impulse) or 0)<impulse then
      flight.pendingStructuralImpact={point={x=contact.x,y=contact.y,z=contact.z},
        impulse=impulse,speed=closing,mass=mass,source='authored_col_ground'}
    end
  end
  if capture then worldCapture.record('GE','aircraft_hull_collision_audio_candidate',{
    stage=stage,kind='underside',source='manual-airplane'..instanceSuffix,
    positionM={pos.x,pos.y,pos.z},incomingVerticalMps=closing,
    solverVerticalCorrectionMps=correction,impulseNs=impulse,
    massKg=mass,landingWheelContacts=landingCount,
    wheelSolverExcluded=true}) end
  soundAt(pos.x,pos.y,pos.z,impulse,closing,'underside')
end
local function observeUndersideScraping()
  if not proxy then return end
  -- World manifold supports wings, tail, fuselage, walls and roofs;
  -- rigid underside points additionally support skid/pontoon gliding.
  proxy._envRigidContactShape=supportMode=='hull_support' and rigidSupportShape
  -- Upright landing contacts disappear when inverted. Collect the actual
  -- authored COL spheres near the floor so roof, fuselage and wing contacts
  -- still generate scraping at their physical contact locations.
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
  scrapeSfx.observeBody('rigid-plane'..instanceSuffix,proxy,
    math.max(landingCount,supports,#samples),supportMode=='wheels' and landingCount or 0,
    supportMode=='hull_support',skidResting,0.92,samples)
end
function M.getTailGearSlots()
  -- Steering classification is computed from the solver's Rockstar-local
  -- wheel positions, after aircraftAssets converts the BeamNG-facing DFF
  -- dummy coordinates back to GTA X/Y. This correctly identifies a
  -- taildragger's narrow REAR group even if two source dummies coincide.
  local found={}
  local gear=body and body.definition and body.definition.aircraftGearSteering
  if gear and gear.reason=='tail gear' then
    for i,selected in pairs(gear.selected or {}) do
      if selected then
        local wheel=gear.wheels and gear.wheels[i]
        if wheel and wheel.slot and wheel.slot<=4 then found[#found+1]=wheel.slot end
      end
    end
    table.sort(found)
  end
  return found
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
  springSfx.resetSuspension('manualAirplane'..instanceSuffix)
  scrapeSfx.remove('rigid-plane'..instanceSuffix)
end
function M.reset()
  originalFull=nil;originalHull=nil;fullFilter=nil;hullFilter=nil
  rigidSupportOriginal=nil;detachedRigidParts={}
  springSfx.resetSuspension('manualAirplane'..instanceSuffix)
  scrapeSfx.remove('rigid-plane'..instanceSuffix)
  body=nil;proxy=nil;flight=nil;repliedByCarrier={};reason='not spawned'
  time,steps,supports,worldContacts=0,0,0,0
  grounded=false;lastWorldPose=nil;histories={};lookahead={};landingHistory={};hullHistory={}
  landingCount=0;landingWheels={};landingContacts={};wheelForensics={}
  supportMode='wheels';rigidSupportShape=nil;skidRestTicks=0;skidResting=false;skidRestAnchor=nil
  lastHullImpactSound=-1e9
end
-- Same ground/suspension/static-COL/worker stages as the helicopter, but
-- collision points originate from the isolated prototype geometry provider.
-- A catalog-backed adapter will later pass converted aircraft geometry here.
function M.configure(geometry,s)
  M.reset()
  disabledSphereIndices={};disabledFaceIndices={}
  if type(geometry)~='table' or type(geometry.collision)~='table'
      or type(geometry.wheels)~='table'
      or ((geometry.wheelCount or 0)<1 and geometry.landingSupportMode~='hull_support') then
    reason='Catalog aircraft requires Rockstar COL and valid DFF landing supports'
    return false,reason
  end
  if #(geometry.collision.spheres or {})<1 then
    reason='Aircraft COL lacks physical spheres';return false,reason
  end
  rigidSupportOriginal=nil
  supportMode=geometry.landingSupportMode=='hull_support' and 'hull_support' or 'wheels'
  -- The fixed-wing flight integrator owns speed-based control-surface forces;
  -- wheel and skid contacts continue to own ground collision response.
  s.rigidUndersideGround=supportMode=='hull_support'
  if supportMode=='hull_support' then
    if type(geometry.rigidUndersideSpheres)~='table' or #geometry.rigidUndersideSpheres~=4 then
      reason='Rigid plane supports require four DFF underside contacts';return false,reason
    end
    rigidSupportOriginal=geometry.rigidUndersideSpheres
    rigidSupportShape={spheres={},faces={},source='plane_rigid_underside'}
    for _,sp in ipairs(rigidSupportOriginal) do rigidSupportShape.spheres[#rigidSupportShape.spheres+1]=sp end
    springSfx.resetSuspension('manualAirplane'..instanceSuffix)
  end
  generation=generation+1
  local gen=100000000+instanceId*100000+generation
  local base=assert(s.baseHandling,'GTA base handling required for ground physics')
  local converted=airplaneGroundHandling(base)
  local def={collision=geometry.collision,dummies=geometry.dummies,
    wheels=geometry.wheels,additionalWheels=geometry.additionalWheels,
    halfWidth=geometry.halfWidth,frontExtent=geometry.frontExtent,
    rearExtent=geometry.rearExtent,halfHeight=geometry.halfHeight}
  if supportMode=='hull_support' then def.pairOnlySupports=rigidSupportOriginal end
  def.aircraftGearSteering=gearSteering.fromDefinition(def)
  proxy=core.newState(converted,s.pos,s.forward,s.up)
  proxy._envAircraftGearSteering=def.aircraftGearSteering
  proxy.centreOfMass=s.centreOfMass
  proxy.mass=s.mass
  proxy.turnMass=s.turnMass
  for i=1,4 do
    local w=geometry.wheels[i]
    if w then landingWheels[i]={x=w.x,y=w.y,z=w.z,radius=w.radius} end
    landingContacts[i]={hit=false,point=core.V.new(),pointRel=core.V.new(),
      start=core.V.new(),finish=core.V.new(),wheelCenter=core.V.new(),normal=core.V.new()}
  end
  originalFull=geometry.collision;originalHull=geometry.collisionHull or geometry.collision
  fullFilter=prepareFilter(originalFull,false)
  hullFilter=originalHull==originalFull and fullFilter or prepareFilter(originalHull,true)
  filteredCollision(fullFilter)
  if hullFilter~=fullFilter then filteredCollision(hullFilter) end
  body={generation=gen,serial=0,state=proxy,definition=def,wheelSupport=0,
    fullCollision=geometry.collision,hullCollision=geometry.collisionHull or geometry.collision,
    isHelicopter=true,isPlane=true,landingWheelCount=geometry.wheelCount,lastBaseHandling=base,
    landingSupportMode=supportMode,excludedWheelAreaSpheres=geometry.excludedWheelAreaSpheres,
    wheelVisual={contacts=landingContacts,state=proxy}}
  flight=s;contactDamage.reset(s);repliedByCarrier={}
  reason=supportMode=='hull_support' and 'DFF-derived rigid underside contacts, no wheel springs or tire stages'
    or 'catalog Rockstar COL, DFF gear, shared ground and collision workers'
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
    -- This is the sole opt-in allocation site for taxi forensics.
    proxy._envTaxiRollTrace={schema='EnvTrafficPlaneTaxiRollV1',tick=steps,
      timeSeconds=time,instanceId=instanceId,supportMode=supportMode,
      stages={},forces={},chassisImpulses={},flightStages={},initial=taxiRollState(proxy)}
    evidence=startForensics(proxy)
    before=motion(proxy)
  else
    proxy._envAircraftProbe=nil
    proxy._envWorldTrace=nil
    proxy._envTaxiRollTrace=nil
  end
  local rollBefore=startRollStage(proxy)
  core.resolveChassisContacts(proxy,hits,GTA_DT)
  if rollBefore then traceRollStage(proxy,'pre.chassis_manifold',rollBefore) end
  if evidence then evidence.stages.chassisContacts=stageDelta(before,proxy);before=motion(proxy) end
  rollBefore=startRollStage(proxy)
  if supportMode=='hull_support' then rigidSupportPass() else groundWheelPass() end
  if rollBefore then traceRollStage(proxy,'pre.wheel_or_rigid_support',rollBefore) end
  if evidence then evidence.stages.wheels=stageDelta(before,proxy);before=motion(proxy) end
  -- Landing gear supports the plane; hull spheres still block ground overlap.
  -- Wheel-free belly landings retain the existing COL ground support solver.
  local beforeHull=proxy.moveSpeed.z*50
  rollBefore=startRollStage(proxy)
  local n=landingCount>0 and hullPenetrationPass() or groundPass()
  if rollBefore then traceRollStage(proxy,'pre.hull_penetration_or_ground',rollBefore) end
  grounded=landingCount>0 or n>0
  flight.grounded=grounded
  if evidence then evidence.stages.hullGround=stageDelta(before,proxy) end
  local rows=proxy._envWorldDamageContacts or {}
  local best,force=nil,0
  for _,row in ipairs(rows) do
    local f=sqrt(row[4]*row[4]+row[5]*row[5]+row[6]*row[6])
    if f>force then best,force=row,f end
  end
  if best then
    worldContacts=worldContacts+1
    if not flight.pendingStructuralImpact or
        (tonumber(flight.pendingStructuralImpact.impulse) or 0)<force then
      flight.pendingStructuralImpact={point={x=best[1],y=best[2],z=best[3]},
        impulse=force,speed=tonumber(best[7]) or 0,mass=flight.mass}
    end
    soundAt(best[1],best[2],best[3],force,best[7],best[8]==1 and 'underside' or 'body')
  else
    -- Report only an independent hull collision, not the wheel-suspension
    -- response. The snapshot starts AFTER groundWheelPass().
    hullImpactSound(beforeHull,proxy,'preStepHullGround')
  end
  if evidence then endForensics(proxy) end
  if proxy._envTaxiRollTrace then proxy._envTaxiRollTrace.preFlightState=taxiRollState(proxy) end
  push()
end
-- Called only by the opt-in plane World Capture path. Flight state is in
-- SI units; the ground proxy remains GTA /50 until the next pull().
function M.captureFlightMarker(name,s)
  local trace=proxy and proxy._envTaxiRollTrace
  if not trace or not s then return end
  local f,r,u=s.forward,s.right,s.up
  local v,w=s.vel,s.angVel
  local rows=trace.flightStages
  rows[#rows+1]={name=name,
    rollAngleDeg=math.atan2(-r.z,math.max(.1,u.z))*180/math.pi,
    rollRateRadS=w.x*f.x+w.y*f.y+w.z*f.z,
    yawRateRadS=w.x*u.x+w.y*u.y+w.z*u.z,
    forwardSpeedMps=v.x*f.x+v.y*f.y+v.z*f.z,
    lateralSpeedMps=v.x*r.x+v.y*r.y+v.z*r.z,
    verticalSpeedMps=v.z,
    rollInput=s.inputs and s.inputs.roll,yawInput=s.inputs and s.inputs.yaw,
    groundFlag=s.grounded,velocityWorldMps={v.x,v.y,v.z},angularWorldRadS={w.x,w.y,w.z}}
end
function M.postStep(dt)
  if not body then return end
  pull()
  local evidence=proxy._envAircraftProbe
  local rollBefore=startRollStage(proxy)
  if rollBefore then traceRollStage(proxy,'flight_step_and_water_between_pre_post',
    proxy._envTaxiRollTrace.preFlightState or rollBefore) end
  local before=evidence and motion(proxy)
  local preHullVertical=proxy.moveSpeed.z*50
  if supportMode=='hull_support' then rigidSupportPass() end
  rollBefore=startRollStage(proxy)
  local n=landingCount>0 and hullPenetrationPass() or groundPass()
  if rollBefore then traceRollStage(proxy,'post.hull_ground',rollBefore) end
  rollBefore=startRollStage(proxy)
  if supportMode=='hull_support' then settleRigidSkids() end
  if rollBefore then traceRollStage(proxy,'post.skid_rest',rollBefore) end
  observeUndersideScraping()
  hullImpactSound(preHullVertical,proxy,'postStepHullGround')
  if evidence then
    evidence.stages.postStepHullGround=stageDelta(before,proxy)
    evidence.postStepGroundSupports=n
  end
  grounded=n>0 or landingCount>0
  flight.grounded=grounded
  if n>0 then flight.lastCollision='ground' end
  local rollTrace=proxy._envTaxiRollTrace
  if rollTrace then
    rollTrace.final=taxiRollState(proxy)
    rollTrace.groundSupport={wheels=landingCount,hull=n,grounded=grounded}
    rollTrace.planeFlightDebug={stallFactor=flight.debug and flight.debug.stallFactor,
      lift=flight.debug and flight.debug.lift,
      throttle=flight.throttle,airborne=not grounded}
    -- Normal World Capture manual profile: same exported JSON, same target.
    worldCapture.record('GE','aircraft_taxi_roll_tick',rollTrace)
    proxy._envTaxiRollTrace=nil
  end
  push()
end
function M.wheelVisualState()
  return body and body.wheelVisual
end
function M.snapshot()
  if not body then return nil end
  pull()
  body.serial=body.serial+1
  body.wheelSupport=landingCount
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
  local accepted=aircraftResponse.apply(body,flight,repliedByCarrier,sounds,'manual-airplane'..instanceSuffix,true,gen,serial,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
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
  return {id=-2000000-instanceId,vehicleModel=model,vehicleDef=body.definition,
    halfWidth=body.definition.halfWidth,frontExtent=body.definition.frontExtent,
    rearExtent=body.definition.rearExtent,state=s,renderPose=nil,
    ai={workerStatus='MANUAL PLANE'},_debugManualAircraft=true,
    _debugAircraftKind='plane',_debugEntityId=instanceId,
    _debugAircraftYaw=flight and flight.inputs and flight.inputs.yaw or 0,
    _debugSteeringLock=flight and flight.baseHandling and flight.baseHandling.steeringLock,
    _debugSolverSteerAngle=s.effectiveSteerAngle or s.steerAngle or 0,
    _debugWheelContacts=supportMode=='wheels' and landingContacts or {},
    _debugRigidUndersideSpheres=supportMode=='hull_support' and rigidSupportShape.spheres}
end
function M.setTailwheelContinuousYawResistanceEnabled(enabled)
  continuousTailwheelYawResistanceEnabled=(enabled==true)
  if proxy then proxy._envTailwheelContinuousYawSeconds=0 end
  return true
end
function M.getTailwheelContinuousYawResistanceEnabled()
  return continuousTailwheelYawResistanceEnabled
end
function M.groundSupportCount() return max(supports,landingCount) end
function M.status()
  -- Copy mutable per-tick evidence before world capture stores the row.
  local wheelCopy={}
  for i=1,4 do
    local src=wheelForensics[i]
    if src then
      local dst={}
      for key,value in pairs(src) do dst[key]=value end
      wheelCopy[i]=dst
    end
  end
  return {enabled=body~=nil,reason=reason,generation=body and body.generation,
    groundSupports=max(supports,landingCount),landingWheelContacts=landingCount,
    landingWheels=(body and body.landingWheelCount or 0),worldContacts=worldContacts,
    landingSupportMode=supportMode,rigidUndersideContacts=rigidSupportShape and #rigidSupportShape.spheres or 0,
    skidResting=skidResting,skidRestTicks=skidRestTicks,
    wheelForensics=wheelCopy,solverWheelSlots=4,
    bodyGroundSupports=supports,groundedByHullOrTires=grounded,
    gear=flight and flight.gear and {
      position=flight.gear.position,phase=flight.gear.phase,
      contactsEnabled=flight.gear.contactsEnabled} or nil,
    fullForensics=proxy and proxy._envAircraftProbe}
end
return M
end
local singleton=makeInstance(0)
function singleton.new(instanceId)
  if not instanceId or instanceId<1 then error("GELua.new requires unique positive ID") end
  return makeInstance(instanceId)
end
return singleton
