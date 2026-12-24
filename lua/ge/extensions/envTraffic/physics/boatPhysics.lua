-- Standalone GELua boat. Water height comes from Terra, while per-hull
-- sampling uses Rockstar COL geometry with Terra water lookup.
-- The recovered SA solver uses linear and off-centre force application.
-- Coefficient/unit mapping still requires verification; this is not a byte-exact port.
local M={}
local towAssist=require("envTraffic/physics/towAssist")
local ground=require('envTraffic/physics/geRuntime')
local terra=require('envTraffic/bridge/terraEnvironment')
local boatTuning=require('envTraffic/config/boatHandlingTuning')
local abs,max,min,sqrt,cos,sin,exp=math.abs,math.max,math.min,math.sqrt,math.cos,math.sin,math.exp
local function clamp(x,a,b) return max(a,min(b,x)) end
-- PHYSICS STEADY-STATE SCRATCH: vector constructors in M.step are ephemeral.
-- Keep the pool per vehicle, not per module, and never expose pooled vectors
-- as persistent state. Outside M.step constructors retain their ordinary ABI.
local activeVectorPool, activeVectorIndex
local function v(x,y,z)
  if activeVectorPool then
    local i=activeVectorIndex+1
    activeVectorIndex=i
    local row=activeVectorPool[i]
    if not row then
      row={x=0,y=0,z=0}
      activeVectorPool[i]=row
    end
    row.x=x or 0;row.y=y or 0;row.z=z or 0
    return row
  end
  return {x=x or 0,y=y or 0,z=z or 0}
end
local function cp(a) return v(a.x,a.y,a.z) end
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function sub(a,b) return v(a.x-b.x,a.y-b.y,a.z-b.z) end
local function mul(a,k) return v(a.x*k,a.y*k,a.z*k) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
local function len(a) return sqrt(dot(a,a)) end
local function unit(a) local n=len(a);return n>1e-8 and mul(a,1/n) or v(0,0,1) end
local function localV(s,a) return v(dot(s.right,a),dot(s.forward,a),dot(s.up,a)) end
local function worldV(s,a) return add(add(mul(s.right,a.x),mul(s.forward,a.y)),mul(s.up,a.z)) end
local function rotate(a,w,dt)
  local speed=len(w)
  if speed*dt<1e-9 then return add(a,mul(cross(w,a),dt)) end
  local axis=mul(w,1/speed);local angle=speed*dt
  return add(add(mul(a,cos(angle)),mul(cross(axis,a),sin(angle))),mul(axis,dot(axis,a)*(1-cos(angle))))
end
local FIELDS={'thrustY','thrustZ','thrustAppZ','aqPlaneForce','aqPlaneLimit','aqPlaneOffset',
  'waveAudioMult','moveResX','moveResY','moveResZ','turnResX','turnResY','turnResZ','lookCamHeight'}
function M.parseBase(line)
  local h,err=ground.parseHandlingLine(line)
  if not h then return nil,err end
  if h.mass<=0 or h.turnMass<=0 then return nil,'Boat mass and turn mass must be positive' end
  h.name=tostring(h.name):upper();h.rawLine=line
  return h
end
function M.parse(line)
  if type(line)~='string' or #line>500 then return nil,'Invalid % boat handling line' end
  local words={}
  for token in line:gmatch('%S+') do
    if token:sub(1,1)==';' then break end
    words[#words+1]=token
  end
  if #words~=16 or words[1]~='%' or not words[2]:match('^[%w_%-]+$') then
    return nil,'Expected % MODEL and exactly fourteen boat handling numbers'
  end
  local h={name=words[2]:upper(),rawLine=line}
  for i,key in ipairs(FIELDS) do
    local n=tonumber(words[i+2]);if not n or n~=n or abs(n)>1e6 then return nil,'Invalid boat parameter '..key end
    h[key]=n
  end
  return h
end
function M.parsePair(base,boat)
  local b,reason=M.parseBase(base);if not b then return nil,nil,reason end
  local h,why=M.parse(boat);if not h then return nil,nil,why end
  if b.name~=h.name then return nil,nil,'Base and % boat handling IDs differ' end
  return b,h
end
function M.setPair(s,b,h)
  s.baseHandling=b;s.handling=h;s.mass=b.mass
  -- VC Boat.cpp uses m_fTurnMass = pHandling->fTurnMass / 2.
  -- Unlike VC, SA handling lines already contain the turn-mass scalar; do
  -- not derive a second value from COL dimensions or fabricate a tensor.
  s.turnMass=max(1,b.turnMass*.5)
  -- Preserve the pre-V498 handling COM coordinate convention so the
  -- restored COL collision orientation and the mass centre agree.
  s.centreOfMass=cp(b.centreOfMass or v())
  -- Collision shells describe the outer hull; the original handling centre
  -- is not guaranteed to provide sufficient metacentric stability after
  -- translating this shell into a watertight volume. Infer a conservative
  -- ballast centre from the hull keel rather than adding a roll spring.
  -- This correction changes the actual mass lever for all applied impulses.
  local shape=s.geometry and s.geometry.collision
  if shape and shape.buoyancyColumns then
    local keel=math.huge
    for _,column in ipairs(shape.buoyancyColumns) do
      for _,interval in ipairs(column.intervals) do keel=min(keel,interval[1]) end
    end
    if keel<0 and keel<math.huge then
      local candidate=keel*.52
      s.centreOfMass.z=min(s.centreOfMass.z,candidate)
    end
  end
  s.inertia=v(s.turnMass,s.turnMass,s.turnMass)
  return true
end
function M.resetControls(s)
  s.throttle=0
  s.inputs={throttleUp=0,throttleDown=0,yaw=0}
  s.filtered={vcGas=0,vcBrake=0,vcSteer=0}
end
function M.newState(pos,forward,b,h,geometry)
  local f=unit(v(forward.x,forward.y,0))
  if len(f)<.1 then f=v(0,1,0) end
  local r=unit(cross(f,v(0,0,1)))
  local s={pos=cp(pos),prevPos=cp(pos),vel=v(),angVel=v(),right=r,forward=f,
    up=v(0,0,1),grounded=false,lastCollision='none',steps=0,
    sleeping=false,beachContactSeconds=0,beachIdleSeconds=0,beachDamping=0,
    capsized=false,debug={lift=0,thrust=0,drag=0,immersion=0,water=false},
    geometry=geometry}
  M.resetControls(s)
  M.setPair(s,b,h)
  return s
end
function M.setInput(s,key,value)
  if not s or s.inputs[key]==nil then return false end
  s.inputs[key]=clamp(tonumber(value) or 0,-1,1);return true
end
local function waterSurface(x,y,z)
  return terra.waterSurfaceAt(x,y,z)
end
-- GTA SA separates world water-surface lookup (0x6EB690 and descendants)
-- from hull contact evaluation (0x6C28C0, 0x6C2970, 0x6C3030).
-- Terra replaces only the GTA water-map query. Boat-owned original COL
-- spheres are sampled to distribute displaced volume and righting torque;
-- no airplane contact probes, fabricated landing points or wheel geometry.
-- For a sphere cut by a horizontal surface, the submerged-volume fraction is
-- h^2 * (3r-h) / (4r^3), with h constrained to [0,2r].
local function sphereSubmersion(surface,centerZ,r)
  local h=clamp(surface-(centerZ-r),0,2*r)
  return h*h*(3*r-h)/(4*r*r*r),h
end
-- The collision hull is represented by the geometric UNION of original
-- filled outer hull, sampled as disjoint vertical volume columns. At tilt,
-- each column follows the boat; submerged intervals supply the displaced
-- volume and centroid without counting overlapping COL spheres twice.
local function sampleUnionHull(s,shape)
  local columns=shape.buoyancyColumns
  local capacity=shape.buoyancyCapacity or 0
  if not columns or #columns==0 or capacity<=1e-9 then return 0,nil,0 end
  local lowerZ=math.huge
  for _,col in ipairs(columns) do
    local p=add(s.pos,worldV(s,v(col.x,col.y,0)))
    for _,interval in ipairs(col.intervals) do
      local a=p.z+s.up.z*interval[1]
      local b=p.z+s.up.z*interval[2]
      lowerZ=min(lowerZ,a,b)
    end
  end
  -- Terra currently returns only submerged surfaces. Query at a point
  -- below the lowest hull element, rather than at its elevated origin.
  local surface,gx,gy,mean,bound
  if s.benchmarkWaterLevel~=nil then surface=s.benchmarkWaterLevel
  else
    local a,b,c,d,h
    surface,a,b,c,d,gx,gy,mean,h,bound=terra.waterWaveAt(s.pos.x,s.pos.y,lowerZ-.05,false,true)
  end
  if not surface then return 0,nil,0 end
  local volume=0
  local moment=v()
  local wet=0
  for _,col in ipairs(columns) do
    local p=add(s.pos,worldV(s,v(col.x,col.y,0)))
    -- A bounded tangent-plane approximation avoids another native query for
    -- each disjoint hull column. Do not extrapolate past the wave envelope.
    local columnSurface=surface
    if bound and bound>0 then
      columnSurface=clamp(surface+gx*(p.x-s.pos.x)+gy*(p.y-s.pos.y),mean-bound,mean+bound)
    end
    local total=0
    local firstZ=0
    for _,interval in ipairs(col.intervals) do
      local lo,hi=interval[1],interval[2]
      if s.up.z>1e-6 then
        hi=min(hi,(columnSurface-p.z)/s.up.z)
      elseif s.up.z < -1e-6 then
        lo=max(lo,(columnSurface-p.z)/s.up.z)
      elseif p.z>columnSurface then
        hi=lo
      end
      if hi>lo then
        local d=hi-lo
        total=total+d
        firstZ=firstZ+(hi*hi-lo*lo)*.5
      end
    end
    if total>0 then
      local amount=total*col.area
      local averageZ=firstZ/total
      local center=add(p,mul(s.up,averageZ))
      moment=add(moment,mul(center,amount))
      volume=volume+amount
      wet=wet+1
    end
  end
  if volume<1e-9 then return 0,nil,0 end
  return clamp(volume/capacity,0,1),mul(moment,1/volume),wet
end
local function sampleHull(s)
  local g=s.geometry
  local shape=g.collision
  if shape and shape.buoyancyColumns then return sampleUnionHull(s,shape) end
  local spheres=shape and shape.spheres
  local weightedCenter=v()
  local displaced,totalCapacity,wetCount=0,0,0
  if not spheres or #spheres==0 then return 0,nil,0 end
  for i=1,#spheres do
    local sp=spheres[i]
    local radius=sp[4]
    if radius>.01 then
      local world=add(s.pos,worldV(s,v(sp[1],sp[2],sp[3])))
      -- Sampling from the lower surface works with Terra's submerged-only
      -- reports even while the boat origin and sphere center remain dry.
      local surface=s.benchmarkWaterLevel
      if surface==nil then surface=terra.waterWaveSurfaceAt(world.x,world.y,world.z-radius) end
      local fraction,cap=0,0
      if surface then fraction,cap=sphereSubmersion(surface,world.z,radius) end
      -- Radius cubed is proportional to actual COL sphere volume; common
      -- 4*pi/3 cancels during normalization.
      local capacity=radius*radius*radius
      totalCapacity=totalCapacity+capacity
      if fraction>0 then
        local weight=fraction*capacity
        -- Approximate centroid of displaced volume. Place the upward force
        -- halfway within the immersed spherical segment, below its center.
        local buoyPoint=v(world.x,world.y,world.z-radius+cap*.5)
        weightedCenter=add(weightedCenter,mul(buoyPoint,weight))
        displaced=displaced+weight
        wetCount=wetCount+1
      end
    end
  end
  if displaced<=1e-9 or totalCapacity<=1e-9 then return 0,nil,wetCount end
  return clamp(displaced/totalCapacity,0,1),mul(weightedCenter,1/displaced),wetCount
end
-- Rockstar's 0x5429F0 adds scaled linear force to velocity; 0x542A50
-- subtracts the centre of mass from the application point and integrates
-- the resulting cross-product into angular velocity. Apply the same rigid-
-- body structure in SI time without fabricated roll/pitch target angles.
local function applyForceAt(s,linear,angular,force,worldPoint)
  linear.x=linear.x+force.x/s.mass
  linear.y=linear.y+force.y/s.mass
  linear.z=linear.z+force.z/s.mass
  if worldPoint then
    local com=add(s.pos,worldV(s,s.centreOfMass))
    local tau=localV(s,cross(sub(worldPoint,com),force))
    angular.x=angular.x+tau.x/max(1,s.inertia.x)
    angular.y=angular.y+tau.y/max(1,s.inertia.y)
    angular.z=angular.z+tau.z/max(1,s.inertia.z)
  end
end
local function hullPoint(s,x,y,z)
  return add(s.pos,worldV(s,v(x,y,z)))
end
local OFF_INPUT={throttleUp=0,throttleDown=0,yaw=0}
local function stepCore(s,dt)
  dt=clamp(dt,0,.05)
  if dt<=0 then return end
  -- Beach sleep is owned by the boat's ground collision adapter. A sleeping
  -- boat still samples water each tick, so a changing water level wakes it.
  -- Throttle/steer input wakes without waiting for a collision solver pass.
  local pressed=not (s.disabled or s.waterDisabled) and (abs(s.inputs.throttleUp)>.035 or
    abs(s.inputs.throttleDown)>.035 or abs(s.inputs.yaw)>.08)
  if s.sleeping then
    local immersion=sampleHull(s)
    if pressed or immersion>.008 then
      s.sleeping=false;s.beachContactSeconds=0;s.beachIdleSeconds=0;s.beachDamping=0
    else
      s.vel=v();s.angVel=v();s.throttle=0
      s.debug.water=false;s.debug.immersion=0;s.debug.sleeping=true
      s.steps=s.steps+1
      return
    end
  end
  s.debug.sleeping=false
  s.prevPos=cp(s.pos)
  local h,inp=s.handling,((s.disabled or s.waterDisabled) and OFF_INPUT or s.inputs)
  local tuning=boatTuning.values()
  local immersion,buoyancyCenter,wetCount=sampleHull(s)
  local debug=s.debug
  debug.immersion=immersion;debug.water=immersion>0;debug.wetSamples=wetCount
  debug.buoyancyModel=s.geometry and s.geometry.collision and s.geometry.collision.buoyancyModel or 'sphere_fallback'
  debug.buoyancyCapacity=s.geometry and s.geometry.collision and s.geometry.collision.buoyancyCapacity or 0
  local desired=clamp(inp.throttleUp-inp.throttleDown,-1,1)
  -- Capsize propulsion interlock with hysteresis. Do not latch forever:
  -- an overturned boat loses power, but regains it after righting itself.
  -- Separate entry/exit thresholds prevent toggling near the roll boundary.
  if s.capsized then
    if s.up.z > 0.25 then s.capsized=false end
  elseif s.up.z < -0.45 then
    s.capsized=true
  end
  if s.capsized then desired=0 end
  s.throttle=desired
  local lv=localV(s,s.vel)
  local forwardSpeed=lv.y
  local fwd=max(0,forwardSpeed)
  local wet=clamp(immersion*3,0,1)
  local pct=clamp(s.baseHandling.percentSubmerged,10,150)
  -- 0x6DBD65 calls the water contact producer before any force stages;
  -- 0x6DC0C8..0x6DC119 then applies an off-centre water force. Terra and
  -- COL spheres provide the contact/centroid in place of the SA water map.
  local buoyAccel=9.81*immersion*(100/pct)*tuning.buoyancyMultiplier
  local accel=v(0,0,-9.81)
  local angular=v(0,0,0) -- LOCAL angular acceleration about right/forward/up
  if buoyancyCenter then
    applyForceAt(s,accel,angular,v(0,0,s.mass*buoyAccel),buoyancyCenter)
  end
  -- Vertical water resistance absorbs the incoming heave of a plunging hull.
  -- This is still a timestep-calibrated fluid loss, not an identified SA gain.
  local heave=abs(s.vel.z)
  local verticalLoss=(s.vel.z<0 and 5.0 or 3.8)+3.5*clamp(heave/7,0,1)
  accel.z=accel.z-s.vel.z*wet*verticalLoss

  -- reVC CBoat::ProcessControl, corresponding to SA 0x6DC450..0x6DCB88:
  -- propeller=(0,bbox.min.y*ThrustY,bbox.min.z*ThrustZ), then steer
  -- thrust itself. Importantly, steering torque does not depend on hull
  -- sideslip or a fabricated rudder-panel force cap.
  -- reVC CBoat::ProcessControlInputs(): player steering and pedal smoothing.
  -- CTimer timestep is expressed in game frames. Convert BeamNG seconds into
  -- a nominal 50-Hz game-frame count without imposing a fixed simulator FPS.
  local vcFrames=dt*50
  local steerBlend=1-math.pow(.8,vcFrames)
  local pedalBlend=1-math.pow(.9,vcFrames)
  local filtered=s.filtered
  filtered.vcSteer=filtered.vcSteer+(clamp(inp.yaw,-1,1)-filtered.vcSteer)*steerBlend
  filtered.vcGas=filtered.vcGas+(max(0,inp.throttleUp)-filtered.vcGas)*pedalBlend
  filtered.vcBrake=filtered.vcBrake+(max(0,inp.throttleDown)-filtered.vcBrake)*pedalBlend
  desired=filtered.vcBrake>=.05 and -filtered.vcBrake*.3 or filtered.vcGas
  if s.capsized then desired=0 end
  s.throttle=desired
  local steer=s.capsized and 0 or filtered.vcSteer
  -- reVC squares the pad steering fraction before multiplying steering lock.
  steer=steer*abs(steer)
  local b=s.baseHandling
  local lock=math.rad(clamp(abs(b.steeringLock),1,75))
  local steerAngle=-steer*lock
  local steerFactor=clamp(1-forwardSpeed*max(0,b.tractionBias)/50,0,1)
  local steerSin=sin(-steerAngle*steerFactor)
  local steerCos=cos(-steerAngle*steerFactor)
  local g=s.geometry or {}
  local lower=g.lower or {}
  -- Geometry has GTA Y-axis mirrored into GELua; the stern is -rearExtent.
  local sternY=-max(.2,tonumber(g.rearExtent) or abs(tonumber(lower[2]) or -2))
  local bottomZ=tonumber(lower[3]) or -(tonumber(g.bottomExtent) or 1)
  local propLocal=v(0,sternY*(h.thrustY),bottomZ*(h.thrustZ))
  local propeller=hullPoint(s,propLocal.x,propLocal.y,propLocal.z)
  -- Original submerged propeller gate: z-0.5 < waterLevel; depth is
  -- clamped to 1 and squared when less than 1.
  local surface=s.benchmarkWaterLevel
  if surface==nil then surface=waterSurface(propeller.x,propeller.y,propeller.z-0.5) end
  local depth=surface and clamp(surface-propeller.z+0.5,0,1) or 0
  local propellerDepth=depth*depth
  debug.waterSurface=surface
  local forceDir=worldV(s,v(-steerSin,steerCos,-abs(steerAngle)))
  -- VC HandlingMgr.cpp converts raw engine acceleration by .4/50^2 and
  -- divides by 2 for non-4WD or 4 for 4WD. Boat.cpp applies 40 times that
  -- game-frame acceleration; to express it in SI m/s^2 multiply by 50^2.
  local rawEngineAccel=max(0,b.engineAcceleration)
  local driveDivider=(b.driveType=='4') and 4 or 2
  local engineAccelerationGame=rawEngineAccel*.4/(50*50)/driveDivider
  local sourceAcceleration=40*engineAccelerationGame*(50*50)
  -- Preserve the full source-derived thrust magnitude; no arbitrary speed
  -- cap. Propeller depth and throttle gates are handled upstream.
  local thrustAccel=sourceAcceleration*desired*propellerDepth
  if s._envTowLoad and not (s.disabled or s.waterDisabled) then thrustAccel=towAssist.acceleration(s,forceDir,thrustAccel,'power') end
  local propForce=mul(forceDir,s.mass*thrustAccel)
  -- At deep immersion, turn-induced downward thrust must not keep pushing
  -- the occupied hull farther underwater while throttle and steering are held.
  local immersionLimit=tuning.maxHullImmersion
  local steeringDive=desired>.05 and abs(steer)>.01 and s.up.z>.2
  local diveProtection=steeringDive and clamp((immersion-(immersionLimit-.15))/.15,0,1) or 0
  if propForce.z<0 and diveProtection>0 then
    propForce.z=propForce.z*(1-diveProtection)
  end
  local immersionRecovery=0
  if steeringDive and immersion>immersionLimit then
    -- Supplemental displacement recovery is force-based, never a pose clamp.
    immersionRecovery=min(9.81,(immersion-immersionLimit)*9.81/.15)
    accel.z=accel.z+immersionRecovery
  end
  local prePropulsionRoll=angular.y
  if s.capsized then propForce=v() end
  if propellerDepth>0 and abs(desired)>.01 and not s.capsized then
    local applied=add(propeller,mul(s.up,-(h.thrustAppZ)))
    applyForceAt(s,accel,angular,propForce,applied)
    -- GTA reVC uses -Dot(right,thrust) * TractionMultiplier and applies
    -- this turning force at an UP lever. This is distinct from the
    -- propeller force and helps boats respond sharply to steering.
    local rightForce=-dot(s.right,propForce)*max(0,b.tractionMultiplier)
    local torqueOnly=localV(s,cross(s.up,mul(s.right,rightForce)))
    angular.x=angular.x+torqueOnly.x/max(1,s.inertia.x)
    angular.y=angular.y+torqueOnly.y/max(1,s.inertia.y)
    angular.z=angular.z+torqueOnly.z/max(1,s.inertia.z)
  end
  -- The original low-throttle/idle branch derives a separate turning force
  -- from traction loss and forward velocity. Unlike V493 it also works
  -- when there is no engine thrust, and reverses immediately with input.
  local slowAhead=abs(desired)<.05
  local idleForce=0
  if slowAhead and propellerDepth>0 and not s.capsized then
    local sourceSlow=min((b.tractionLoss)*forwardSpeed/50,
      .01*s.turnMass)
    -- Convert the original per-frame move impulse to SI acceleration;
    -- the conversion from game speed to SI uses 50 frames/second.
    idleForce=sourceSlow*50*s.turnMass/max(1,s.mass)
    local slowVec=mul(s.right,-steerSin*idleForce*propellerDepth)
    applyForceAt(s,accel,angular,slowVec,propeller)
    local extra=-steerSin*idleForce*.75/max(.1,steerFactor)
    local tau=localV(s,cross(s.up,mul(s.right,extra)))
    angular.x=angular.x+tau.x/max(1,s.inertia.x)
    angular.y=angular.y+tau.y/max(1,s.inertia.y)
    angular.z=angular.z+tau.z/max(1,s.inertia.z)
  end
  -- About the forward axis (local Y), throttle/steering may roll the hull.
  -- Scale only the torque injected by the propeller/slow-ahead branches;
  -- leave restoring buoyancy, planing, collisions and natural roll unchanged.
  angular.y=prePropulsionRoll+(angular.y-prePropulsionRoll)*tuning.steeringRollMultiplier
  local thrust=thrustAccel
  debug.boatSteeringRollMultiplier=tuning.steeringRollMultiplier
  debug.boatBuoyancyMultiplier=tuning.buoyancyMultiplier
  debug.steerAngleRad=steerAngle
  debug.propellerDepth=propellerDepth
  debug.maxHullImmersion=immersionLimit
  debug.immersionDiveProtection=diveProtection
  debug.immersionRecovery=immersionRecovery
  debug.rudderForce=dot(s.right,propForce)
  debug.slowAheadForce=idleForce
  debug.sternCrossFlow=nil
  -- Direct equation from reVC Boat.cpp ApplyWaterResistance():
  -- resistance=.001*SuspensionForceLevel*VolumeUnderWater^2*mass
  -- magic=abs((forwardSpeed^2+.05)*resistance+1)
  -- factors=(MoveResAxis/magic)^(0.5*CTimer::GetTimeStep())
  -- NOTE: reVC's VolumeUnderWater is supplied by Buoyancy::ProcessBuoyancyBoat.
  -- Pending that source, use the COL sampled normalized displaced fraction.
  -- GTA game-velocity unit mapping uses 50 game frames/second.
  -- Our buoyancy solver reports a normalized COL sphere displacement.
  -- This is not VC's exact m_fVolumeUnderWater. Keep it isolated here so
  -- the volume units can be calibrated without changing flotation physics.
  local vcVolume=immersion
  local vcFwd=forwardSpeed/50
  local resistance=.001*max(0,b.suspensionForce)*vcVolume*vcVolume*s.mass
  local magic=abs((vcFwd*vcFwd+.05)*resistance+1)
  local exponent=.5*vcFrames*wet
  local fx=math.pow(max(.00001,h.moveResX)/max(magic,.00001),exponent)
  local fy=math.pow(max(.00001,h.moveResY)/max(magic,.00001),exponent)
  local fz=math.pow(max(.00001,h.moveResZ)/max(magic,.00001),exponent)
  local damped=v(lv.x*fx,lv.y*fy,lv.z*fz)
  -- The VC routine damps Z again, with a distinct factor during downward
  -- motion. Do this after applying the linear impulses below.
  if wet>0 then
    accel=add(accel,worldV(s,v((damped.x-lv.x)/dt,(damped.y-lv.y)/dt,(damped.z-lv.z)/dt)))
    -- reVC: force=(fy-1)*already-damped-forwardSpeed*mass;
    -- ApplyTurnForce(force*GetForward(), -GetUp()).
    -- Delta-velocity equivalent is the force/mass with source frame units.
    -- Source impulse is in GTA velocity units; conversion to SI multiplies
    -- by 50, cancelling the /50 applied to the stored forward speed.
    local force=(fy-1)*damped.y*s.mass
    local moment=localV(s,cross(mul(s.up,-1),mul(s.forward,force)))
    angular.x=angular.x+moment.x/max(1,s.inertia.x)/max(dt,1e-6)
    angular.y=angular.y+moment.y/max(1,s.inertia.y)/max(dt,1e-6)
    angular.z=angular.z+moment.z/max(1,s.inertia.z)/max(dt,1e-6)
  end
  debug.engineAccelerationGame=engineAccelerationGame
  debug.engineAccelerationSI=sourceAcceleration
  debug.driveDivider=driveDivider
  debug.vcResistance=resistance
  debug.vcResistanceMagic=magic
  debug.vcMoveFactorY=fy
  debug.vcVolume=vcVolume

  -- reVC planing formula (source 0x6DC0.. hydrodynamics): speed^2,
  -- AqPlaneForce, buoyancy impulse, throttle, half-timestep and a mass/
  -- gravity AqPlaneLimit cap. Replaces the speed-threshold squared curve.
  local planeAccel=0
  if desired>.05 and buoyancyCenter and s.up.z>0 then
    local speedSquared=dot(s.vel,s.vel)
    local candidate=speedSquared*max(0,h.aqPlaneForce)*buoyAccel*.5*desired/50
    planeAccel=min(max(0,candidate),9.81*max(0,h.aqPlaneLimit))
    -- Only suppress extra planing lift as the propeller nears the waterline.
    -- Buoyancy and actual propulsion immersion remain owned by their solvers.
    local minPropellerDepth=tuning.planingPropellerDepthM
    if surface then
      local propellerSubmersion=surface-propeller.z
      planeAccel=planeAccel*clamp((propellerSubmersion-minPropellerDepth)/0.5,0,1)
    else
      planeAccel=0
    end
    if planeAccel>0 then
      -- Original applies lifting force UP, with torque point offset FROM
      -- buoyancy center BY AqPlaneOffset along the forward axis.
      local planePoint=sub(buoyancyCenter,mul(s.forward,h.aqPlaneOffset))
      applyForceAt(s,accel,angular,mul(s.up,s.mass*planeAccel),planePoint)
    end
  end

  s.vel=add(s.vel,mul(accel,dt))
  -- Direct reVC double-Z-water-resistance branch.
  if wet>0 then
    local localAfter=localV(s,s.vel)
    local zFactor=localAfter.z>0 and fz or ((1-fz)*.5+fz)
    localAfter.z=localAfter.z*zFactor
    s.vel=worldV(s,localAfter)
  end
  local turn=localV(s,s.angVel)
  turn=add(turn,mul(angular,dt))
  local trX=max(.00001,h.turnResX)
  local trY=max(.00001,h.turnResY)
  local trZ=max(.00001,h.turnResZ)
  -- reVC direct equation: local roll gets 1/(1000*omegaX^2+1)
  -- multiplied by Pow(TurnResX, timestep), not a target-angle force.
  local rollFrame=turn.x/50
  local nonlinear=1/(1000*rollFrame*rollFrame+1)
  local turnBlend=vcFrames*wet
  turn.x=clamp(turn.x*nonlinear^wet*trX^turnBlend,-2.3,2.3)
  turn.y=clamp(turn.y*trY^turnBlend,-3.0,3.0)
  turn.z=clamp(turn.z*trZ^turnBlend,-2.3,2.3)
  s.angVel=worldV(s,turn)
  s.right=unit(rotate(s.right,s.angVel,dt))
  s.forward=rotate(s.forward,s.angVel,dt)
  s.forward=unit(sub(s.forward,mul(s.right,dot(s.forward,s.right))))
  s.up=unit(cross(s.right,s.forward));s.forward=unit(cross(s.up,s.right))
  s.pos=add(s.pos,mul(s.vel,dt));s.steps=s.steps+1
  debug.lift=buoyAccel+planeAccel;debug.thrust=thrust
  debug.drag=len(sub(lv,damped))/max(dt,.001)
  debug.planing=planeAccel;debug.targetBankDeg=nil;debug.targetPitchDeg=nil
  debug.forwardAcceleration=dot(s.forward,accel);debug.capsized=s.capsized
  debug.sourceModel='revc-boat-units-v498-col-hull'
end
-- Preserve stable state identities for callers that cache position/axis
-- references. The arithmetic intermediates are recycled on the next tick.
-- The scratch tables grow only until this vehicle's maximum live vector count.
local function preserveVec(dest, src)
  if dest ~= src then dest.x=src.x;dest.y=src.y;dest.z=src.z end
  return dest
end
function M.step(s,dt)
  local pos,prevPos,vel,angVel=s.pos,s.prevPos,s.vel,s.angVel
  local right,forward,up=s.right,s.forward,s.up
  local pool=s._physicsVectorScratch
  if not pool then
    pool={}
    s._physicsVectorScratch=pool
  end
  activeVectorPool=pool
  activeVectorIndex=0
  stepCore(s,dt)
  s._envTowLoad=nil
  activeVectorPool=nil
  activeVectorIndex=0
  s.pos=preserveVec(pos,s.pos)
  s.prevPos=preserveVec(prevPos,s.prevPos)
  s.vel=preserveVec(vel,s.vel)
  s.angVel=preserveVec(angVel,s.angVel)
  s.right=preserveVec(right,s.right)
  s.forward=preserveVec(forward,s.forward)
  s.up=preserveVec(up,s.up)
end
function M.predict(s,dt)
  dt=clamp(dt,0,1/30)
  local r=unit(rotate(s.right,s.angVel,dt))
  local f=unit(rotate(s.forward,s.angVel,dt))
  f=unit(sub(f,mul(r,dot(f,r))))
  local u=unit(cross(r,f));f=unit(cross(u,r))
  return {pos=add(s.pos,mul(s.vel,dt)),right=r,forward=f,up=u,vel=s.vel,
    inputs=s.inputs,filtered=s.filtered,grounded=s.grounded,throttle=s.throttle,
    disabled=s.disabled,waterDisabled=s.waterDisabled,steps=s.steps}
end
function M.snapshot(s)
  if not s then return {active=false} end
  local localVelocity=localV(s,s.vel)
  return {active=true,pos=cp(s.pos),vel=cp(s.vel),speedKmh=len(s.vel)*3.6,
    forwardKmh=localVelocity.y*3.6,verticalMps=s.vel.z,mass=s.mass,
    turnMass=s.turnMass,throttle=s.throttle,grounded=s.grounded,
    immersion=s.debug.immersion,water=s.debug.water,planing=s.debug.planing,capsized=s.capsized,
    liftMps2=s.debug.lift,thrustMps2=s.debug.thrust,dragMps2=s.debug.drag,
    pitchDeg=math.asin(clamp(s.forward.z,-1,1))*180/math.pi,
    rollDeg=math.atan2(-s.right.z,max(.01,s.up.z))*180/math.pi,
    wetSamples=s.debug.wetSamples or 0,steps=s.steps,lastCollision=s.lastCollision,
    buoyancyModel=s.debug.buoyancyModel,buoyancyCapacity=s.debug.buoyancyCapacity,
    effectiveCentreOfMass=cp(s.centreOfMass),
    vcResistance=s.debug.vcResistance,vcResistanceMagic=s.debug.vcResistanceMagic,
    vcMoveFactorY=s.debug.vcMoveFactorY,vcVolume=s.debug.vcVolume,
    engineAccelerationGame=s.debug.engineAccelerationGame,
    engineAccelerationSI=s.debug.engineAccelerationSI,driveDivider=s.debug.driveDivider,
    boatSteeringRollMultiplier=s.debug.boatSteeringRollMultiplier,
    boatBuoyancyMultiplier=s.debug.boatBuoyancyMultiplier,
    sleeping=s.sleeping or false,beachContactSeconds=s.beachContactSeconds or 0,
    beachIdleSeconds=s.beachIdleSeconds or 0,beachDamping=s.beachDamping or 0}
end
M.v=v;M.copy=cp;M.add=add;M.sub=sub;M.mul=mul;M.dot=dot;M.length=len;M.unit=unit
return M
