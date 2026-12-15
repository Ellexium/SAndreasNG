-- EnvTraffic: GTA San Andreas-style lightweight automobile solver.
-- Independent Lua translation of the ordinary four-wheel path reconstructed in
-- the gta-reversed source supplied for this experiment. No game assets are included.
--
-- The solver runs at GTA SA's 30 FPS reference cadence. In the original game,
-- CTimer::GetTimeStep() is 50 / FPS, therefore one 30 Hz solver tick uses 50/30.

return function(host)
local M = {}
local isVehicleHost = host == "vehicle"
-- Independent from GTA handling source; identical defaults are intentional.
local tuningDefault={springMultiplier=1,dampingMultiplier=1,springConversion=0.016,
  dampingFrameLimit=0.25,dampingSpringCap=2,tractionSuspensionMultiplier=1,
  antiDiveMultiplier=1,tireGroundSlopM=0.003,tireGroundMaxShiftM=0.14,
}
if not isVehicleHost then
  local terrainDefaults={surfaceAsphaltGrip=1,surfaceGravelGrip=0.68,surfaceDirtGrip=0.72,
  surfaceSandGrip=0.42,surfaceGrassGrip=0.73,surfaceMudGrip=0.38,
  surfaceRockGrip=0.88,surfaceSnowGrip=0.40,surfaceIceGrip=0.16,
  surfaceAsphaltSinkM=0,surfaceGravelSinkM=0.017,surfaceDirtSinkM=0.027,
  surfaceSandSinkM=0.042,surfaceGrassSinkM=0.022,surfaceMudSinkM=0.055,
  surfaceRockSinkM=0.010,surfaceSnowSinkM=0.034,surfaceIceSinkM=0,
  surfaceSinkSpacingM=1.8}
  for key,value in pairs(terrainDefaults) do tuningDefault[key]=value end
end
local tuningGlobal=tuningDefault
local tuningModels={}
function M.setTuningConfig(config)
  if type(config)~='table' then return false end
  tuningGlobal={}
  for k,default in pairs(tuningDefault) do
    local n=tonumber(config.global and config.global[k])
    tuningGlobal[k]=(n and n==n and n>=0 and n<1e6) and n or default
  end
  tuningModels={}
  if type(config.models)=='table' then
    for name,values in pairs(config.models) do
      if type(name)=='string' and type(values)=='table' then
        local out={}
        for k in pairs(tuningDefault) do
          local n=tonumber(values[k])
          out[k]=(n and n==n and n>=0 and n<1e6) and n or tuningGlobal[k]
        end
        tuningModels[name:lower()]=out
      end
    end
  end
  return true
end
local function tuningValue(state,k)
  return (state._envTuning or tuningGlobal)[k]
end
local surfaceTypes=not isVehicleHost and require('envTraffic/physics/surfaceTypes') or nil


local abs = math.abs
local min = math.min
local max = math.max
local sqrt = math.sqrt
local sin = math.sin
local cos = math.cos
local asin = math.asin
local pow = math.pow
local rad = math.rad

local bit=require('bit')
local band,bxor,lshift,rshift=bit.band,bit.bxor,bit.lshift,bit.rshift
local floor=math.floor

local V = {}
function V.new(x, y, z) return {x = x or 0, y = y or 0, z = z or 0} end
function V.copy(a) return {x = a.x, y = a.y, z = a.z} end
function V.add(a,b) return {x=a.x+b.x, y=a.y+b.y, z=a.z+b.z} end
function V.sub(a,b) return {x=a.x-b.x, y=a.y-b.y, z=a.z-b.z} end
function V.mul(a,s) return {x=a.x*s, y=a.y*s, z=a.z*s} end
function V.div(a,s) return {x=a.x/s, y=a.y/s, z=a.z/s} end
function V.dot(a,b) return a.x*b.x + a.y*b.y + a.z*b.z end
function V.cross(a,b)
  return {
    x = a.y*b.z - a.z*b.y,
    y = a.z*b.x - a.x*b.z,
    z = a.x*b.y - a.y*b.x
  }
end
function V.lenSq(a) return V.dot(a,a) end
function V.len(a) return sqrt(V.lenSq(a)) end
function V.norm(a)
  local l = V.len(a)
  if l < 1e-12 then return {x=0,y=0,z=0}, 0 end
  return V.div(a,l), l
end
function V.clampLen(a, maxLen)
  local l = V.len(a)
  if l > maxLen and l > 0 then return V.mul(a, maxLen/l) end
  return V.copy(a)
end

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

local function signPow2(x)
  if x < 0 then return -(x*x) end
  return x*x
end

local function boolFlag(flags, bitIndex)
  return band(flags or 0, 2^bitIndex) ~= 0
end

function M.hasRearWheelSteering(flags)
  return boolFlag(flags, 5)
end

M.V = V
M.clamp = clamp
local ROLL_WORLD_UP=V.new(0,0,1)

M.constants = {
  ACCEL_CONST = 1 / (50 * 50),
  VELOCITY_CONST = 0.277778 / 50,
  GTA_REFERENCE_FPS = 30,
  GTA_TIME_STEP = 50 / 30,

  -- Reconstructed transmission constants.
  TRANSMISSION_FREE_ACCELERATION = 0.1,
  TRANSMISSION_SMOOTHER_FRAC = 0.85,
  TRANSMISSION_AI_CHEAT_MULT = 1.2,
  TRANSMISSION_NITROS_MULT = 2.0,
  TRANSMISSION_AI_CHEAT_INERTIA_MULT = 0.75,
  TRANSMISSION_NITROS_INERTIA_MULT = 0.5,

  -- Vehicle.cpp globals visible in the reversed source.
  WHEEL_FRICTION = 0.9,
  WS_TRAC_FRAC_LIMIT = 0.3,
  WS_ALREADY_SPINNING_LOSS = 0.2,

  -- Runtime globals in the original executable. The 30 FPS vehicle-control audit
  -- identifies the per-frame damping clamp as 0.25. The spring-force multiplier
  -- is still exposed because its literal is not present in the supplied reversed source.
  DAMPING_LIMIT_IN_FRAME = 0.25,
  DAMPING_LIMIT_OF_SPRING_FORCE = 2.0,

  -- Rubber-on-road adhesion matrix entry for the first BeamNG proof of concept.
  -- Exposed at runtime because the full GTA surface.dat lookup is not ported yet.
  DEFAULT_SURFACE_ADHESION = 4.5,
}

M.WHEEL_STATE_NORMAL = 0
M.WHEEL_STATE_SPINNING = 1
M.WHEEL_STATE_SKIDDING = 2
M.WHEEL_STATE_FIXED = 3

M.WHEEL_FL = 1
M.WHEEL_RL = 2
M.WHEEL_FR = 3
M.WHEEL_RR = 4

local function deepCopy(v)
  if type(v) ~= 'table' then return v end
  local out = {}
  for k,val in pairs(v) do out[k] = deepCopy(val) end
  return out
end

local function tokenize(line)
  local out = {}
  for tok in tostring(line):gmatch('%S+') do out[#out+1] = tok end
  return out
end

local function numberOr(s, fallback)
  local n = tonumber(s)
  if n == nil then return fallback end
  return n
end

local function hexOr(s, fallback)
  if s == nil then return fallback end
  local t = tostring(s):gsub('^0[xX]', '')
  local n = tonumber(t, 16)
  if n == nil then return fallback end
  return n
end

-- Parse an ordinary GTA SA handling.cfg automobile line (35 values after the name).
function M.parseHandlingLine(line)
  local t = tokenize(line)
  if #t < 36 then
    return nil, string.format('expected name + 35 handling fields, got %d tokens', #t)
  end

  local h = {
    name = t[1],
    mass = numberOr(t[2], 1400),
    turnMass = numberOr(t[3], 3200),
    dragMult = numberOr(t[4], 2),
    centreOfMass = V.new(numberOr(t[5],0), numberOr(t[6],0), numberOr(t[7],-0.2)),
    percentSubmerged = numberOr(t[8],75),
    tractionMultiplier = numberOr(t[9],0.8),
    tractionLoss = numberOr(t[10],0.9),
    tractionBias = numberOr(t[11],0.5),
    numGears = math.floor(numberOr(t[12],5)),
    maxVelocity = numberOr(t[13],160),
    engineAcceleration = numberOr(t[14],24),
    engineInertia = numberOr(t[15],5),
    driveType = tostring(t[16] or 'R'):sub(1,1),
    engineType = tostring(t[17] or 'P'):sub(1,1),
    brakeDeceleration = numberOr(t[18],8),
    brakeBias = numberOr(t[19],0.55),
    abs = numberOr(t[20],0),
    steeringLock = numberOr(t[21],30),
    suspensionForce = numberOr(t[22],1.1),
    suspensionDamping = numberOr(t[23],0.12),
    suspensionHighSpeedCompressionDamping = numberOr(t[24],0),
    suspensionUpperLimit = numberOr(t[25],0.28),
    suspensionLowerLimit = numberOr(t[26],-0.14),
    suspensionBias = numberOr(t[27],0.5),
    suspensionAntiDive = numberOr(t[28],0.1),
    seatOffset = numberOr(t[29],0.2),
    collisionDamageMultiplier = numberOr(t[30],0.5),
    monetaryValue = numberOr(t[31],35000),
    modelFlags = hexOr(t[32],0),
    handlingFlags = hexOr(t[33],0),
    frontLights = numberOr(t[34],0),
    rearLights = numberOr(t[35],1),
    animGroup = numberOr(t[36],0),
  }
  return h
end

function M.defaultHandling()
  -- Deliberately a neutral test sedan profile, not claimed to be a stock GTA vehicle.
  return {
    name = 'PROC_TEST',
    mass = 1450,
    turnMass = 3400,
    dragMult = 2.0,
    centreOfMass = V.new(0, 0, -0.22),
    percentSubmerged = 75,
    tractionMultiplier = 0.82,
    tractionLoss = 0.90,
    tractionBias = 0.50,
    numGears = 5,
    maxVelocity = 165,
    engineAcceleration = 25,
    engineInertia = 5,
    driveType = 'R',
    engineType = 'P',
    brakeDeceleration = 8.5,
    brakeBias = 0.55,
    abs = 0,
    steeringLock = 30,
    suspensionForce = 1.15,
    suspensionDamping = 0.12,
    suspensionHighSpeedCompressionDamping = 0,
    suspensionUpperLimit = 0.28,
    suspensionLowerLimit = -0.14,
    suspensionBias = 0.50,
    suspensionAntiDive = 0.10,
    seatOffset = 0.20,
    collisionDamageMultiplier = 0.50,
    monetaryValue = 35000,
    modelFlags = 0,
    handlingFlags = 0,
    frontLights = 0,
    rearLights = 1,
    animGroup = 0,
  }
end

local function initGearRatios(tr)
  tr.gears = {}
  for i=0, tr.numGears do
    tr.gears[i] = {maxVelocity=0, changeUpVelocity=0, changeDownVelocity=0}
  end

  local avgHalf = 0.5 * tr.maxVelocity / tr.numGears
  local maxGearVelocity = tr.maxVelocity - avgHalf
  for i=1, tr.numGears do
    local gear = tr.gears[i]
    local previous = tr.gears[i-1]
    gear.maxVelocity = i * maxGearVelocity / tr.numGears + avgHalf
    local velocityDifference = gear.maxVelocity - previous.maxVelocity
    if i >= tr.numGears then
      gear.changeUpVelocity = tr.maxVelocity
    else
      tr.gears[i+1].changeDownVelocity = 0.42 * velocityDifference + previous.maxVelocity
      gear.changeUpVelocity = 0.6667 * velocityDifference + previous.maxVelocity
    end
  end

  tr.gears[0].maxVelocity = tr.maxReverseVelocity
  tr.gears[0].changeUpVelocity = -0.01
  tr.gears[0].changeDownVelocity = tr.maxReverseVelocity
  tr.gears[1].changeDownVelocity = -0.01
end

-- Reproduces the handling.cfg -> internal game-unit conversion relevant to ordinary cars.
function M.convertHandlingToGameUnits(src)
  local h = deepCopy(src)
  h.numGears = max(1, math.floor(h.numGears or 1))
  h.handlingFlags = h.handlingFlags or 0

  local tr = {
    numGears = h.numGears,
    driveType = h.driveType or 'R',
    engineType = h.engineType or 'P',
    engineInertia = h.engineInertia or 5,
    handlingFlags = h.handlingFlags,
  }

  -- tHandlingData::InitFromData multiplies file engine acceleration by 0.4 first.
  tr.engineAcceleration = (h.engineAcceleration or 0) * 0.4

  -- cHandlingDataMgr::ConvertDataToGameUnits.
  tr.engineAcceleration = tr.engineAcceleration * M.constants.ACCEL_CONST
  tr.maxVelocity = (h.maxVelocity or 0) * M.constants.VELOCITY_CONST
  h.brakeDecelerationGame = (h.brakeDeceleration or 0) * M.constants.ACCEL_CONST
  h.reciprocalMass = h.mass ~= 0 and (1 / h.mass) or 0
  h.buoyancyConstant = h.mass * 0.8 / max(h.percentSubmerged or 1, 1)
  h.collisionDamageMultiplierGame = (h.collisionDamageMultiplier or 0) * h.reciprocalMass * 2000

  -- Exact drag-limited maximum-speed search from ConvertDataToGameUnits.
  local engineAccelLimit = tr.engineAcceleration / 6
  local maxVelocity = tr.maxVelocity
  while maxVelocity > 0 do
    maxVelocity = maxVelocity - 0.01
    if (h.dragMult or 0) >= 0.01 then
      if (maxVelocity * maxVelocity * ((h.dragMult or 0) / 2) / 1000) <= engineAccelLimit then
        break
      end
    else
      local recip = 1 / (maxVelocity * maxVelocity * (h.dragMult or 0) + 1)
      if (recip - 1) * -maxVelocity <= engineAccelLimit then
        break
      end
    end
  end
  maxVelocity = max(maxVelocity, 0)

  local useMaxSpeedLimit = boolFlag(h.handlingFlags, 24)
  if useMaxSpeedLimit then
    tr.maxFlatVelocity = maxVelocity / 1.2
    tr.maxReverseVelocity = min(-tr.maxFlatVelocity / 4, -0.2)
    -- Original leaves m_MaxVelocity at the converted handling.cfg request here.
  else
    tr.maxVelocity = maxVelocity * 1.2
    tr.maxFlatVelocity = maxVelocity
    tr.maxReverseVelocity = min(-maxVelocity * 0.3, -0.2)
  end

  tr.engineAcceleration = tr.engineAcceleration / (tr.driveType == '4' and 4 or 2)
  initGearRatios(tr)
  h.transmission = tr

  -- CVehicle::GetDefaultAirResistance for ordinary vehicles.
  h.airResistance = (h.dragMult or 0) <= 0.01 and (h.dragMult or 0) or ((h.dragMult or 0) / 1000 / 2)

  h.flags = {
    oneGBoost = boolFlag(h.handlingFlags, 0),
    twoGBoost = boolFlag(h.handlingFlags, 1),
    npcAntiRoll = boolFlag(h.handlingFlags, 2),
    npcNeutralHandling = boolFlag(h.handlingFlags, 3),
    noHandbrake = boolFlag(h.handlingFlags, 4),
    steerRearWheels = M.hasRearWheelSteering(h.handlingFlags),
    handbrakeRearWheelSteer = boolFlag(h.handlingFlags, 6),
    hydraulicGeometry = boolFlag(h.handlingFlags, 16),
    hydraulicsInstalled = boolFlag(h.handlingFlags, 17),
    nosInstalled = boolFlag(h.handlingFlags, 19),
    offroadAbility = boolFlag(h.handlingFlags, 20),
    offroadAbility2 = boolFlag(h.handlingFlags, 21),
    processRearWheelsFirst = boolFlag(h.handlingFlags, 23),
    useMaxSpeedLimit = useMaxSpeedLimit,
  }

  local massBias=clamp((h.mass-1800)/700,0,1)
  local offroadBias=0
  if h.flags.offroadAbility or h.flags.offroadAbility2 then
    offroadBias=clamp((h.mass-1200)/500,0,1)
  end
  h.towPower=1.6+.3*max(massBias,offroadBias)

  return h
end

local function worldFromLocal(state, localVec)
  local r, f, u = state.right, state.forward, state.up
  local x, y, z = localVec.x, localVec.y, localVec.z
  return {x=(r.x*x + f.x*y) + u.x*z,
          y=(r.y*x + f.y*y) + u.y*z,
          z=(r.z*x + f.z*y) + u.z*z}
end
M.worldFromLocal = worldFromLocal

local function reorthogonalize(state)
  local f = state.forward
  local fl = sqrt(f.x*f.x + f.y*f.y + f.z*f.z)
  local fx, fy, fz
  if fl < 1e-12 then fx, fy, fz = 0, 1, 0
  else fx, fy, fz = f.x/fl, f.y/fl, f.z/fl end
  local u = state.up
  local rx = fy*u.z - fz*u.y
  local ry = fz*u.x - fx*u.z
  local rz = fx*u.y - fy*u.x
  local rl = sqrt(rx*rx + ry*ry + rz*rz)
  if rl < 1e-12 then rx, ry, rz = 1, 0, 0
  else rx, ry, rz = rx/rl, ry/rl, rz/rl end
  local ux = ry*fz - rz*fy
  local uy = rz*fx - rx*fz
  local uz = rx*fy - ry*fx
  local ul = sqrt(ux*ux + uy*uy + uz*uz)
  if ul < 1e-12 then ux, uy, uz = 0, 0, 1
  else ux, uy, uz = ux/ul, uy/ul, uz/ul end
  -- Axes are owned by this state. Keep them stable instead of replacing three tables per step.
  f.x, f.y, f.z = fx, fy, fz
  local r = state.right
  r.x, r.y, r.z = rx, ry, rz
  u.x, u.y, u.z = ux, uy, uz
end
M.reorthogonalize = reorthogonalize

-- V188.14: steering/route sight. This is an INTENT vector, NOT the physical
-- collision orientation. The current steering wheel alone is unreliable when
-- paused or leaving a diagonal stop; the active near road waypoint provides
-- the direction the AI will actually attempt to enter. Pure scalar math,
-- shared by GE and vehicle VM, with no allocation or map/terrain queries.
function M.trafficLookDirection(state,agent)
  local f=state and state.forward
  if not f then return 0,1,'body' end
  local fx,fy=f.x or 0,f.y or 0
  local fl=sqrt(fx*fx+fy*fy)
  if fl<0.001 then return 0,1,'body' end
  fx,fy=fx/fl,fy/fl
  local angle=state.effectiveSteerAngle or state.steerAngle or 0
  -- GTA handling uses positive wheel angle toward vehicle LEFT.
  local angleLimit=0.65
  if angle>angleLimit then angle=angleLimit elseif angle < -angleLimit then angle=-angleLimit end
  local ca,sa=cos(angle),sin(angle)
  local wx,wy=fx*ca-fy*sa,fy*ca+fx*sa
  local point
  if agent then
      local path,index=agent.path,agent.pathIndex
      if isVehicleHost then
        point=(agent._rollingTarget and agent._rollingX and agent._rollingTarget)
          or (path and index and path[index] and path[index].pos)
      else
        point=path and index and path[index] and path[index].pos
      end
  end
  if point and state.pos then
    local dx,dy=point.x-state.pos.x,point.y-state.pos.y
    local dl=sqrt(dx*dx+dy*dy)
    if dl>2.0 then
      local px,py=dx/dl,dy/dl
      -- Do not authorize a stale/reversed waypoint as a new 'front'.
      if px*fx+py*fy > -0.20 then
        local speed=state.moveSpeed
        local mps=speed and sqrt((speed.x or 0)^2+(speed.y or 0)^2)*50 or 0
        local routeWeight=mps<3 and 0.88 or mps<8 and 0.72 or 0.55
        local x,y=wx*(1-routeWeight)+px*routeWeight,wy*(1-routeWeight)+py*routeWeight
        local l=sqrt(x*x+y*y)
        if l>0.001 then return x/l,y/l,'steer+route' end
      end
    end
  end
  return wx,wy,'wheels'
end

function M.newState(convertedHandling, pos, forward, up)
  local h = assert(convertedHandling,'Vehicle physics requires converted descriptor handling; synthetic fixtures must be explicit')
  local f = V.norm(forward or V.new(0,1,0))
  local u = V.norm(up or V.new(0,0,1))
  local r = V.norm(V.cross(f,u))
  u = V.norm(V.cross(r,f))

  local s = {
    handling = h,
    _envHandlingId=tostring(h.name or ''):lower(),
    pos = V.copy(pos or V.new()),
    right = r,
    forward = f,
    up = u,
    moveSpeed = V.new(),
    turnSpeed = V.new(),
    frictionMoveSpeed = V.new(),
    frictionTurnSpeed = V.new(),
    mass = h.mass,
    turnMass = h.turnMass,
    centreOfMass = V.copy(h.centreOfMass),
    airResistance = h.airResistance or 0.001,
    elasticity = 0.1,
    currentGear = 1,
    gearChangeCount = 0,
    inertia1 = 0,
    inertia2 = 1,
    rawSteer = 0,
    -- Separate rear steering response uses the same slew and curve as front steering.
    rearRawSteer = 0,
    rearSteerAngle = 0,
    rearSteerEffectiveAngle = 0,
    steerAngle = 0,
    effectiveSteerAngle = 0,
    gasPedal = 0,
    brakePedal = 0,
    handbrake = false,
    wheelStates = {M.WHEEL_STATE_NORMAL, M.WHEEL_STATE_NORMAL, M.WHEEL_STATE_NORMAL, M.WHEEL_STATE_NORMAL},
    wheelCounts = {0,0,0,0},
    wheelBurnoutSpeed = {0,0,0,0},
    wheelTreadSpeeds = {0,0,0,0},
    springLimits = {0,0,0,0}, -- Owned scratch, reused across suspension steps.
    surfaceSinkDepths = not isVehicleHost and {0,0,0,0} or nil, -- GELua only; ambient depth is prepared by GE.
    -- These are private, synchronous calculation buffers; never part of VM packets.
    _tireScratch = {
      forward=V.new(), right=V.new(), total=V.new(), turn=V.new(),
      direction=V.new(), turnDirection=V.new(), moveForce=V.new(), turnForce=V.new(),
    },
    _suspensionDown = V.new(),
    _suspensionNormal = V.new(),
    _springDampingVelocityScratch = V.new(),
    _springForceScratch = V.new(),
    _springDistanceScratch = V.new(),
    tireTemperature = 1,
    surfaceAdhesion = M.constants.DEFAULT_SURFACE_ADHESION,
    numContactWheels = 0,
    numDriveWheelsOnGround = 0,
    ageTicks = 0,
  }
  return s
end

function M.getMassAt(state, pos, dir)
  local cx = pos.y*dir.z - pos.z*dir.y
  local cy = pos.z*dir.x - pos.x*dir.z
  local cz = pos.x*dir.y - pos.y*dir.x
  local denom = (cx*cx + cy*cy + cz*cz) / state.turnMass + 1 / state.mass
  if denom <= 1e-12 then return state.mass end
  return 1 / denom
end

function M.applyMoveForce(state, force)
  local v = state.moveSpeed
  v.x = v.x + force.x/state.mass
  v.y = v.y + force.y/state.mass
  v.z = v.z + force.z/state.mass
end

function M.applyTurnForce(state, force, point)
  local com, r, f, u = state.centreOfMass, state.right, state.forward, state.up
  local cx=(r.x*com.x+f.x*com.y)+u.x*com.z
  local cy=(r.y*com.x+f.y*com.y)+u.y*com.z
  local cz=(r.z*com.x+f.z*com.y)+u.z*com.z
  local px, py, pz = point.x-cx, point.y-cy, point.z-cz
  local t = state.turnSpeed
  t.x = t.x + (py*force.z - pz*force.y)/state.turnMass
  t.y = t.y + (pz*force.x - px*force.z)/state.turnMass
  t.z = t.z + (px*force.y - py*force.x)/state.turnMass
  -- Opt-in, single-aircraft taxi forensics. The nil branch performs no
  -- arithmetic, table construction or calls during normal simulation.
  local trace=state._envTaxiRollTrace
  if trace then
    local tx,ty,tz=py*force.z-pz*force.y,pz*force.x-px*force.z,px*force.y-py*force.x
    local f,u=state.forward,state.up
    local row=trace.forces
    if #row<80 then
      row[#row+1]={stage=state._envTaxiForceKind or 'other',wheel=state._envTaxiForceWheel,
        force={force.x,force.y,force.z},armFromCOM={px,py,pz},
        torque={tx,ty,tz},rollTorque=tx*f.x+ty*f.y+tz*f.z,
        yawTorque=tx*u.x+ty*u.y+tz*u.z,
        rollRateDeltaRadS=(tx*f.x+ty*f.y+tz*f.z)*50/state.turnMass,
        yawRateDeltaRadS=(tx*u.x+ty*u.y+tz*u.z)*50/state.turnMass}
    else
      trace.truncatedForces=(trace.truncatedForces or 0)+1
    end
  end
end

function M.applyForce(state, force, point, updateTurnSpeed)
  M.applyMoveForce(state, force)
  if updateTurnSpeed ~= false then M.applyTurnForce(state, force, point) end
end

function M.getSpeedAt(state, point, out)
  local com, r, f, u = state.centreOfMass, state.right, state.forward, state.up
  local cx=(r.x*com.x+f.x*com.y)+u.x*com.z
  local cy=(r.y*com.x+f.y*com.y)+u.y*com.z
  local cz=(r.z*com.x+f.z*com.y)+u.z*com.z
  local dx, dy, dz = point.x-cx, point.y-cy, point.z-cz
  local t, ft = state.turnSpeed, state.frictionTurnSpeed
  local tx, ty, tz = t.x+ft.x, t.y+ft.y, t.z+ft.z
  local v, fv = state.moveSpeed, state.frictionMoveSpeed
  out=out or {}
  out.x=(ty*dz-tz*dy)+(v.x+fv.x)
  out.y=(tz*dx-tx*dz)+(v.y+fv.y)
  out.z=(tx*dy-ty*dx)+(v.z+fv.z)
  return out
end

function M.applyGravity(state, gtaDt)
  state.moveSpeed.z = state.moveSpeed.z - gtaDt * 0.008
end

function M.applyAirResistance(state, gtaDt)
  local v = state.moveSpeed
  local speedMagnitude = sqrt(v.x*v.x + v.y*v.y + v.z*v.z) * state.airResistance
  local base = max(0, 1-speedMagnitude)
  local damping = pow(base, gtaDt)
  v.x, v.y, v.z = v.x*damping, v.y*damping, v.z*damping
  local t = state.turnSpeed
  t.x, t.y, t.z = t.x*0.99, t.y*0.99, t.z*0.99
end

function M.applyMoveSpeed(state, gtaDt)
  local p, v = state.pos, state.moveSpeed
  p.x, p.y, p.z = p.x + v.x*gtaDt, p.y + v.y*gtaDt, p.z + v.z*gtaDt
end

function M.applyTurnSpeed(state, gtaDt)
  local t = state.turnSpeed
  local sx, sy, sz = t.x*gtaDt, t.y*gtaDt, t.z*gtaDt
  -- All three axes rotate from the same pre-step orientation.
  local r, f, u = state.right, state.forward, state.up
  local rx, ry, rz = r.x + (sy*r.z-sz*r.y), r.y + (sz*r.x-sx*r.z), r.z + (sx*r.y-sy*r.x)
  local fx, fy, fz = f.x + (sy*f.z-sz*f.y), f.y + (sz*f.x-sx*f.z), f.z + (sx*f.y-sy*f.x)
  local ux, uy, uz = u.x + (sy*u.z-sz*u.y), u.y + (sz*u.x-sx*u.z), u.z + (sx*u.y-sy*u.x)
  -- GTA's center-of-mass correction uses the already rotated basis.
  local com = state.centreOfMass
  local cx = -(rx*com.x + fx*com.y) - ux*com.z
  local cy = -(ry*com.x + fy*com.y) - uy*com.z
  local cz = -(rz*com.x + fz*com.y) - uz*com.z
  local p = state.pos
  p.x, p.y, p.z = p.x+(sy*cz-sz*cy), p.y+(sz*cx-sx*cz), p.z+(sx*cy-sy*cx)
  r.x, r.y, r.z = rx, ry, rz
  f.x, f.y, f.z = fx, fy, fz
  u.x, u.y, u.z = ux, uy, uz
  reorthogonalize(state)
end

function M.applySpringCollisionAlt(state, suspensionForce, direction, collisionPoint, springLength, suspensionBias, normal, gtaDt)
  local springStress = 1 - springLength
  if springStress <= 0 then return 0 end

  local flip = V.dot(direction, normal) > 0 and -1 or 1
  local ts = min(gtaDt, 3)
  local limit = springStress * (ts * state.mass) * suspensionForce * suspensionBias * tuningValue(state,'springConversion')
  local signed = limit * flip
  local force=state._springForceScratch
  force.x,force.y,force.z=normal.x*signed,normal.y*signed,normal.z*signed
  M.applyForce(state, force, collisionPoint, true)
  return limit
end

function M.applySpringDampening(state, dampingForce, springForceDampingLimit, direction, collisionPoint, collisionPos, gtaDt)
  -- The suspension pass always supplies its pre-damping contact velocity.
  -- Its producer owns this field, so do not duplicate the contact-speed query.
  local collisionPosDot = V.dot(collisionPos, direction)
  local collisionPointSpeed = M.getSpeedAt(state,collisionPoint,state._springDampingVelocityScratch)
  local collisionPointSpeedDot = V.dot(collisionPointSpeed, direction)
  local ts = min(gtaDt, 3)
  local dampingForceTimeStep = clamp(ts * dampingForce, -tuningValue(state,'dampingFrameLimit'), tuningValue(state,'dampingFrameLimit'))
  local dampingSpeed = -(dampingForceTimeStep * collisionPosDot)

  if dampingSpeed > 0 and dampingSpeed + collisionPointSpeedDot > 0 then
    if collisionPointSpeedDot >= 0 then dampingSpeed = 0 else dampingSpeed = -collisionPointSpeedDot end
  elseif dampingSpeed < 0 and dampingSpeed + collisionPointSpeedDot < 0 then
    if collisionPointSpeedDot <= 0 then dampingSpeed = 0 else dampingSpeed = -collisionPointSpeedDot end
  end

  local com,r,f,u=state.centreOfMass,state.right,state.forward,state.up
  local distance=state._springDistanceScratch
  distance.x=collisionPoint.x-((r.x*com.x+f.x*com.y)+u.x*com.z)
  distance.y=collisionPoint.y-((r.y*com.x+f.y*com.y)+u.y*com.z)
  distance.z=collisionPoint.z-((r.z*com.x+f.z*com.y)+u.z*com.z)
  local springForceDamping = M.getMassAt(state, distance, direction) * dampingSpeed
  local cap = abs(springForceDampingLimit) * tuningValue(state,'dampingSpringCap')
  if springForceDamping > cap then springForceDamping = cap end
  local force=state._springForceScratch
  force.x,force.y,force.z=direction.x*springForceDamping,direction.y*springForceDamping,direction.z*springForceDamping
  M.applyForce(state, force, collisionPoint, true)
  return springForceDamping
end

function M.calculateDriveAcceleration(state, velocity, allDriveWheelsOnGround, gtaDt)
  local tr = state.handling.transmission
  local gasPedal = state.gasPedal
  local currentVelocity = velocity
  if currentVelocity < tr.maxReverseVelocity then return 0 end

  local guard = 0
  while currentVelocity <= tr.maxVelocity and guard < 16 do
    guard = guard + 1
    local gear = tr.gears[state.currentGear]
    local accelerate = false
    local shiftToLowerGear = false

    if currentVelocity > gear.changeUpVelocity then
      if state.currentGear == 0 and gasPedal <= 0 then
        accelerate = true
      elseif state.currentGear < tr.numGears then
        state.currentGear = state.currentGear + 1
      else
        accelerate = true
      end
    else
      if currentVelocity >= gear.changeDownVelocity
        or state.currentGear == 0
        or (state.currentGear == 1 and gasPedal >= 0) then
        accelerate = true
      end
      shiftToLowerGear = true
    end

    if accelerate then
      local speedMultiplier
      if tr.numGears == 1 then
        speedMultiplier = 1
      elseif state.currentGear >= 1 then
        local gearNumber = 1 - (state.currentGear - 1) / (tr.numGears - 1)
        gearNumber = gearNumber * gearNumber
        if state.handling.flags.oneGBoost then
          speedMultiplier = gearNumber * 5
        elseif state.handling.flags.twoGBoost then
          speedMultiplier = gearNumber * 4
        else
          speedMultiplier = gearNumber * 3
        end
        speedMultiplier = speedMultiplier + 1
      else
        speedMultiplier = 4.5
      end

      local driveAcceleration = speedMultiplier * tr.engineAcceleration * 0.4 * gasPedal * gtaDt

      if allDriveWheelsOnGround and allDriveWheelsOnGround > 0 then
        local maxVelocityChange = tr.maxVelocity / tr.numGears / 3
        local currentDownVelocityDiff, upDownVelocityDiff
        if state.currentGear ~= 0 then
          if state.currentGear == 1 then
            currentDownVelocityDiff = maxVelocityChange + currentVelocity
            upDownVelocityDiff = maxVelocityChange + tr.gears[1].changeUpVelocity
          else
            currentDownVelocityDiff = currentVelocity - gear.changeDownVelocity
            upDownVelocityDiff = gear.changeUpVelocity - gear.changeDownVelocity
          end
        else
          currentDownVelocityDiff = maxVelocityChange - currentVelocity
          upDownVelocityDiff = maxVelocityChange - tr.gears[0].changeDownVelocity
        end
        if abs(upDownVelocityDiff) < 1e-9 then upDownVelocityDiff = 1e-9 end
        local velocityDiffRatio = currentDownVelocityDiff / upDownVelocityDiff
        local inertiaMultiplier = velocityDiffRatio - state.inertia1
        local acceleration = clamp(1 - inertiaMultiplier * tr.engineInertia, 0.1, 1)
        state.inertia1 = velocityDiffRatio
        state.inertia2 = acceleration * (1 - M.constants.TRANSMISSION_SMOOTHER_FRAC)
          + M.constants.TRANSMISSION_SMOOTHER_FRAC * state.inertia2
        driveAcceleration = driveAcceleration * state.inertia2
      else
        state.inertia1 = min(state.inertia1 + abs(gasPedal) / max(tr.engineInertia, 0.001) * gtaDt * M.constants.TRANSMISSION_FREE_ACCELERATION, 1)
        state.inertia2 = 0.1
      end

      local gearMaxVelocity = gear.maxVelocity
      local changeInVelocity = 0
      if gearMaxVelocity >= 0 or currentVelocity >= gearMaxVelocity then
        if gearMaxVelocity <= 0 then return driveAcceleration end
        if currentVelocity <= gearMaxVelocity then return driveAcceleration end
        changeInVelocity = currentVelocity - gearMaxVelocity
      else
        changeInVelocity = gearMaxVelocity - currentVelocity
      end
      driveAcceleration = driveAcceleration * (1 - min(changeInVelocity / 0.05, 1))
      return driveAcceleration
    end

    if shiftToLowerGear and state.currentGear > 0 then state.currentGear = state.currentGear - 1 end
    allDriveWheelsOnGround = 0
    if currentVelocity < tr.maxReverseVelocity then return 0 end
  end
  return 0
end

local function isFrontDriven(state)
  return state.handling.driveType ~= 'R'
end
local function isRearDriven(state)
  return state.handling.driveType ~= 'F'
end

-- Direct Lua translation of the ordinary-car portion of CVehicle::ProcessWheel.
function M.processWheel(state, wheelFwd, wheelRight, wheelContactSpeed, wheelContactPoint, wheelsOnGround,
                        thrust, brake, adhesion, wheelId, gtaDt)
  if wheelsOnGround <= 0 then return end
  local prevState = state.wheelStates[wheelId] or M.WHEEL_STATE_NORMAL
  local bBraking = brake ~= 0
  local bDriving = (not bBraking) and thrust ~= 0
  local bAlreadySkidding = prevState ~= M.WHEEL_STATE_NORMAL

  local right = 0
  local fwd = 0
  local contactSpeedFwd = V.dot(wheelFwd, wheelContactSpeed)
  local contactSpeedRight = V.dot(wheelRight, wheelContactSpeed)

  adhesion = adhesion * gtaDt
  if prevState ~= M.WHEEL_STATE_NORMAL then
    adhesion = adhesion * state.handling.tractionLoss
    if prevState == M.WHEEL_STATE_SPINNING then
      adhesion = adhesion * (1 - abs(state.gasPedal) * M.constants.WS_ALREADY_SPINNING_LOSS)
    end
  end

  local longitudinalAdhesion=adhesion
  local tow=state._envTowLoad
  if tow and bDriving and adhesion>0 then
    local sign=thrust>0 and 1 or -1
    local resistance=math.max(0,-V.dot(tow,wheelFwd)*sign)
    local driven=state._envWheelCount==12 and state.numContactWheels or state.numDriveWheelsOnGround
    -- SI load to GTA velocity increment; split the budget across driven contacts.
    local demand=resistance*gtaDt/(2500*state.mass*math.max(1,driven))
    local power,traction=tow.tuning.power,tow.tuning.traction
    if power==0 then power=state.handling.towPower end
    thrust=thrust+sign*min(demand*power,abs(thrust)*(power-1))
    longitudinalAdhesion=adhesion+min(demand*traction,adhesion*(traction-1))
  end
  local wheelState = M.WHEEL_STATE_NORMAL
  local probe=state._envAircraftProbe
  local probeRow=probe and probe.wheels[wheelId]
  if probeRow then
    probeRow.tireForwardSpeedMps=contactSpeedFwd*50
    probeRow.tireLateralSpeedMps=contactSpeedRight*50
    probeRow.adhesionAfterSkid=adhesion
    probeRow.previousWheelState=prevState
    probeRow.thrust=thrust;probeRow.brake=brake
    probeRow.wheelsOnGround=wheelsOnGround
  end
  if contactSpeedRight ~= 0 then right = -(contactSpeedRight / wheelsOnGround) end

  if bDriving then
    fwd = thrust
    right = clamp(right, -adhesion, adhesion)
  elseif contactSpeedFwd ~= 0 then
    fwd = -contactSpeedFwd / wheelsOnGround
    if not bBraking and abs(state.gasPedal) < 0.01 then
      brake = M.constants.WHEEL_FRICTION / state.mass
    end
    if brake > adhesion then
      if abs(contactSpeedFwd) > 0.005 then wheelState = M.WHEEL_STATE_FIXED end
    else
      fwd = clamp(fwd, -brake, brake)
    end
  end

  local longitudinal=fwd
  if longitudinalAdhesion~=adhesion then longitudinal=fwd*adhesion/longitudinalAdhesion end
  local speedSq = right*right + longitudinal*longitudinal
  if speedSq > adhesion*adhesion then
    if wheelState ~= M.WHEEL_STATE_FIXED then
      local tractionLimit = M.constants.WS_TRAC_FRAC_LIMIT
      -- Original code doubles this for front wheels above its forward-speed threshold.
      if contactSpeedFwd > 0.15 and (wheelId == M.WHEEL_FL or wheelId == M.WHEEL_FR) then
        tractionLimit = tractionLimit * 2
      end
      if bDriving and tractionLimit * longitudinalAdhesion < abs(fwd) then
        wheelState = M.WHEEL_STATE_SPINNING
      else
        wheelState = M.WHEEL_STATE_SKIDDING
      end
    end

    local tractionLoss = state.handling.tractionLoss
    if bAlreadySkidding then
      tractionLoss = 1
    elseif wheelState == M.WHEEL_STATE_SPINNING then
      tractionLoss = tractionLoss * (1 - abs(state.gasPedal) * M.constants.WS_ALREADY_SPINNING_LOSS)
    end
    local l = sqrt(speedSq)
    if l > 1e-12 then
      fwd = fwd * adhesion * tractionLoss / l
      right = right * adhesion * tractionLoss / l
    end
  end

  state.wheelStates[wheelId] = wheelState
  if probeRow then
    probeRow.newWheelState=wheelState
    probeRow.appliedLongitudinalDeltaSpeed=fwd
    probeRow.appliedLateralDeltaSpeed=right
    probeRow.tireDeltaVelocityMps={wheelFwd.x*fwd*50+wheelRight.x*right*50,
      wheelFwd.y*fwd*50+wheelRight.y*right*50,
      wheelFwd.z*fwd*50+wheelRight.z*right*50}
    probeRow.tireAxesForward={wheelFwd.x,wheelFwd.y,wheelFwd.z}
    probeRow.tireAxesRight={wheelRight.x,wheelRight.y,wheelRight.z}
  end

  if fwd ~= 0 or right ~= 0 then
    local scratch = state._tireScratch
    local totalSpeed = scratch.total
    totalSpeed.x = wheelFwd.x*fwd + wheelRight.x*right
    totalSpeed.y = wheelFwd.y*fwd + wheelRight.y*right
    totalSpeed.z = wheelFwd.z*fwd + wheelRight.z*right
    local turnDirection = totalSpeed
    local separateTurnForce = false

    if state.handling.suspensionAntiDive * tuningValue(state,'antiDiveMultiplier') > 0 then
      if bBraking then
        separateTurnForce = true
        local turn = scratch.turn
        local reduction = state.handling.suspensionAntiDive * tuningValue(state,'antiDiveMultiplier') * fwd
        turn.x = totalSpeed.x - wheelFwd.x*reduction
        turn.y = totalSpeed.y - wheelFwd.y*reduction
        turn.z = totalSpeed.z - wheelFwd.z*reduction
        turnDirection = turn
      elseif bDriving then
        separateTurnForce = true
        local turn = scratch.turn
        local reduction = 0.5 * state.handling.suspensionAntiDive * tuningValue(state,'antiDiveMultiplier') * fwd
        turn.x = totalSpeed.x - wheelFwd.x*reduction
        turn.y = totalSpeed.y - wheelFwd.y*reduction
        turn.z = totalSpeed.z - wheelFwd.z*reduction
        turnDirection = turn
      end
    end

    local direction = scratch.direction
    local speed = sqrt(totalSpeed.x*totalSpeed.x + totalSpeed.y*totalSpeed.y + totalSpeed.z*totalSpeed.z)
    if speed < 1e-12 then direction.x,direction.y,direction.z,speed=0,0,0,0
    else direction.x,direction.y,direction.z=totalSpeed.x/speed,totalSpeed.y/speed,totalSpeed.z/speed end
    local turnDir, turnSpeed
    if separateTurnForce then
      turnDir = scratch.turnDirection
      turnSpeed = sqrt(turnDirection.x*turnDirection.x + turnDirection.y*turnDirection.y + turnDirection.z*turnDirection.z)
      if turnSpeed < 1e-12 then turnDir.x,turnDir.y,turnDir.z,turnSpeed=0,0,0,0
      else turnDir.x,turnDir.y,turnDir.z=turnDirection.x/turnSpeed,turnDirection.y/turnSpeed,turnDirection.z/turnSpeed end
    else
      turnDir, turnSpeed = direction, speed
    end

    local force = speed * state.mass
    local turnForce = turnSpeed * M.getMassAt(state, wheelContactPoint, turnDir)
    local move = scratch.moveForce
    move.x,move.y,move.z=direction.x*force,direction.y*force,direction.z*force
    M.applyMoveForce(state, move)
    local turn = scratch.turnForce
    turn.x,turn.y,turn.z=turnDir.x*turnForce,turnDir.y*turnForce,turnDir.z*turnForce
    if state._envTaxiRollTrace then state._envTaxiForceKind='tire';state._envTaxiForceWheel=wheelId end
    M.applyTurnForce(state, turn, wheelContactPoint)
    if state._envTaxiRollTrace then state._envTaxiForceKind=nil;state._envTaxiForceWheel=nil end
  end
end

local function projectedWheelAxes(state, normal, steerAngle)
  local f = state.forward
  local dot=f.x*normal.x+f.y*normal.y+f.z*normal.z
  local fx,fy,fz=f.x-normal.x*dot,f.y-normal.y*dot,f.z-normal.z*dot
  local fl=sqrt(fx*fx+fy*fy+fz*fz)
  if fl<1e-12 then fx,fy,fz=0,0,0
  else fx,fy,fz=fx/fl,fy/fl,fz/fl end
  local rx,ry,rz=fy*normal.z-fz*normal.y,fz*normal.x-fx*normal.z,fx*normal.y-fy*normal.x
  local rl=sqrt(rx*rx+ry*ry+rz*rz)
  if rl<1e-12 then rx,ry,rz=0,0,0
  else rx,ry,rz=rx/rl,ry/rl,rz/rl end
  if steerAngle and steerAngle > -100 then
    local sn,cs=sin(steerAngle),cos(steerAngle)
    local nfx,nfy,nfz=fx*cs-rx*sn,fy*cs-ry*sn,fz*cs-rz*sn
    rx,ry,rz=fx*sn+rx*cs,fy*sn+ry*cs,fz*sn+rz*cs
    fx,fy,fz=nfx,nfy,nfz
  end
  local scratch=state._tireScratch
  local forward,right=scratch.forward,scratch.right
  forward.x,forward.y,forward.z=fx,fy,fz
  right.x,right.y,right.z=rx,ry,rz
  return forward,right
end

function M.processWheelPair(state, leftId, rightId, steerAngle, contacts, traction, acceleration, brake, isFront, gtaDt)
  local driveWheels = isFront and isFrontDriven(state) or ((not isFront) and isRearDriven(state))
  local axleSuspBias = 2 * state.handling.suspensionBias
  if not isFront then axleSuspBias = 2 - axleSuspBias end

  if (not isFront) and state.handbrake and not (state.handling.flags.handbrakeRearWheelSteer or state._envTankRearSteer) then
    brake = 20000
  end

  local brakeBias = isFront and (2 * state.handling.brakeBias) or (2 - 2 * state.handling.brakeBias)
  local tractionBias = isFront and (2 * state.handling.tractionBias) or (2 - 2 * state.handling.tractionBias)

  for side=1,2 do
    local wheelId = side==1 and leftId or rightId
    local c = contacts[wheelId]
    if c and c.hit then
      local thrust = driveWheels and acceleration or 0
      local wheelSteerAngle=steerAngle
      local aircraftGear=state._envAircraftGearSteering
      if aircraftGear then
        local sign=aircraftGear.signs[wheelId]
        wheelSteerAngle=sign and state.effectiveSteerAngle*sign or -999
      end
      local wheelFwd, wheelRight = projectedWheelAxes(state, c.normal, wheelSteerAngle)
      local surfaceGrip=1
      if not isVehicleHost then
        local key=surfaceTypes.gripKeys[c.surfaceId or 0]
        surfaceGrip=key and tuningValue(state,key) or 1
      end
      local adhesion = state.surfaceAdhesion * traction * surfaceGrip
      -- Treat this proof-of-concept cuboid as the player-like/full-physics path.
      adhesion = adhesion * min(axleSuspBias * state.handling.suspensionForce * tuningValue(state,'tractionSuspensionMultiplier') * 4 * (1 - c.compression), 2)
      local probe=state._envAircraftProbe
      if probe then
        local row=probe.wheels[wheelId] or {};probe.wheels[wheelId]=row
        local multiplier=min(axleSuspBias * state.handling.suspensionForce
          * tuningValue(state,'tractionSuspensionMultiplier') * 4 * (1-c.compression),2)
        row.axle=isFront and 'front' or 'rear'
        row.wheelId=wheelId;row.appliedSteerAngleRad=wheelSteerAngle>-100 and wheelSteerAngle or 0
        row.steerDisabled=wheelSteerAngle<=-100
        row.suspensionBiasFactor=axleSuspBias
        row.suspensionForce=state.handling.suspensionForce
        row.tractionSuspensionMultiplier=tuningValue(state,'tractionSuspensionMultiplier')
        row.compressionTractionFactor=multiplier
        row.baseTraction=traction
        row.tractionBiasFactor=tractionBias
        row.surfaceId=c.surfaceId or 0
        row.surfaceGrip=surfaceGrip
        row.rawAdhesion=state.surfaceAdhesion * traction * surfaceGrip
        row.adhesionBeforeSkid=adhesion*tractionBias
        row.acceleration=acceleration
        row.brakeBias=brakeBias
      end
      M.processWheel(
        state,
        wheelFwd,
        wheelRight,
        c.contactSpeed,
        c.pointRel,
        state.numContactWheels,
        thrust,
        brake * brakeBias,
        adhesion * tractionBias,
        wheelId,
        gtaDt
      )
    end
  end
end

function M.updateControls(state, driveInput, brakeInput, steerInput, handbrake, gtaDt)
  driveInput = clamp(driveInput or 0, -1, 1)
  brakeInput = clamp(brakeInput or 0, 0, 1)
  steerInput = clamp(steerInput or 0, -1, 1)
  state.handbrake = not not handbrake

  -- GTA keyboard steering slew, then sign-preserving squared steering curve.
  state.rawSteer = clamp(state.rawSteer + (steerInput - state.rawSteer) / 5 * gtaDt, -1, 1)
  state.steerAngle = rad(state.handling.steeringLock * signPow2(state.rawSteer))
  if state.handling.flags.handbrakeRearWheelSteer or state._envTankRearSteer then
    -- The handbrake changes the TARGET, never the displayed or simulated angle
    -- instantaneously. Match the front axle's five-tick GTA steering response,
    -- including its sign-preserving squared steering curve. On release, return
    -- smoothly to center rather than snapping to zero.
    local rearTarget = state.handbrake and steerInput or 0
    local rearRaw = clamp(state.rearRawSteer + (rearTarget - state.rearRawSteer) / 5 * gtaDt, -1, 1)
    state.rearRawSteer = rearRaw
    state.rearSteerAngle = -rad(state.handling.steeringLock * signPow2(rearRaw))
  end

  local speedForward = V.dot(state.moveSpeed, state.forward)
  if brakeInput > 0 then
    state.brakePedal = brakeInput
    state.gasPedal = driveInput > 0 and driveInput or 0
  elseif abs(speedForward) < 0.01 then
    state.gasPedal = driveInput
    state.brakePedal = 0
  elseif speedForward >= 0 then
    if driveInput < 0 then
      state.gasPedal = 0
      state.brakePedal = abs(driveInput)
    else
      state.gasPedal = driveInput
      state.brakePedal = 0
    end
  else
    if driveInput >= 0 and (state.gasPedal <= 0.5 or speedForward <= -0.15) then
      state.gasPedal = 0
      state.brakePedal = driveInput
    else
      state.gasPedal = driveInput
      state.brakePedal = 0
    end
  end
end

-- DFF wheel dummies own the attachment positions, while the real tire center
-- moves between handling-defined extension and compression limits. Solve a
-- sphere against the sampled ground plane, not a ray ending at the fixed mesh.
function M.sampleAircraftWheelContact(state,wp,radius,wheelId,queryHeight,queryNormal,c)
  local h=state.handling
  local upper,lower=h.suspensionUpperLimit,h.suspensionLowerLimit
  local pos,r,f,u=state.pos,state.right,state.forward,state.up
  local ax=pos.x+r.x*wp.x+f.x*wp.y+u.x*wp.z
  local ay=pos.y+r.y*wp.x+f.y*wp.y+u.y*wp.z
  local az=pos.z+r.z*wp.x+f.z*wp.y+u.z*wp.z
  local sx,sy,sz=ax+u.x*upper,ay+u.y*upper,az+u.z*upper
  local ex,ey,ez=ax+u.x*lower,ay+u.y*lower,az+u.z*lower
  local dx,dy,dz=ex-sx,ey-sy,ez-sz
  local lengthSq=dx*dx+dy*dy+dz*dz
  local start,finish=c.start,c.finish
  start.x,start.y,start.z=sx-u.x*radius,sy-u.y*radius,sz-u.z*radius
  finish.x,finish.y,finish.z=ex-u.x*radius,ey-u.y*radius,ez-u.z*radius
  c.hit=false;c.compression=nil;c.suspensionOffset=nil;c.penetration=nil
  if lengthSq<1e-8 then return c end
  local height=queryHeight(wheelId,sx,sy,az)
  if not height then return c end
  local n=queryNormal(sx,sy,height)
  local denom=dx*n.x+dy*n.y+dz*n.z
  if denom>=-0.20*sqrt(lengthSq) then return c end
  local dist=(sz-height)*n.z
  local t=(radius-dist)/denom
  if t>1 then return c end
  t=clamp(t,0,1)
  local cx,cy=sx+dx*t,sy+dy*t
  local sampleX,sampleY=cx,cy
  height=queryHeight(wheelId,cx,cy,az)
  if not height then return c end
  n=queryNormal(cx,cy,height)
  denom=dx*n.x+dy*n.y+dz*n.z
  if denom>=-0.20*sqrt(lengthSq) then return c end
  local exactT=(radius-((sx-cx)*n.x+(sy-cy)*n.y+(sz-height)*n.z))/denom
  if exactT>1 then return c end
  t=clamp(exactT,0,1)
  cx,cy=sx+dx*t,sy+dy*t
  local cz=sz+dz*t
  local signed=(cx-sampleX)*n.x+(cy-sampleY)*n.y+(cz-height)*n.z
  -- The hit is the normal projection to the verified terrain tangent plane.
  local px,py,pz=cx-n.x*signed,cy-n.y*signed,cz-n.z*signed
  local point,rel,normal,center=c.point,c.pointRel,c.normal,c.wheelCenter
  point.x,point.y,point.z=px,py,pz
  rel.x,rel.y,rel.z=px-pos.x,py-pos.y,pz-pos.z
  normal.x,normal.y,normal.z=n.x,n.y,n.z
  center.x,center.y,center.z=cx,cy,cz
  start.x,start.y,start.z=sx-n.x*radius,sy-n.y*radius,sz-n.z*radius
  finish.x,finish.y,finish.z=ex-n.x*radius,ey-n.y*radius,ez-n.z*radius
  c.hit=true
  c.compression=t
  c.suspensionOffset=upper+(lower-upper)*t
  c.penetration=max(0,radius-signed)
  return c
end

-- Land-wheel suspension rays end at the tire tread; reconstruct hub height.
function M.landWheelCoordinates(w,radius,h,compression)
  local z=w.z+h.suspensionLowerLimit
  if compression~=nil then
    local t=max(0,min(1,compression))
    local upper=w.z+h.suspensionUpperLimit
    z=upper+(z-radius-upper)*t+radius
  end
  return w.x,w.y,z,radius
end

-- Shared automobile/rotorcraft suspension ray, preserving its existing
-- contact semantics separately from the DFF moving-tire aircraft solver.
-- One contact record per wheel per chassis. Reused only by its owner;
-- all output vectors are copied into stable records before returning.
function M.sampleWheelContact(state,wp,radius,wheelId,queryHeight,queryNormal)
  local contacts=state._landWheelContacts
  if not contacts then contacts={};state._landWheelContacts=contacts end
  local c=contacts[wheelId]
  if not c then
    c={hit=false,start=V.new(),finish=V.new(),_point=V.new(),
       _pointRel=V.new(),_normal=V.new(),_queryNormal=V.new()}
    contacts[wheelId]=c
  end
  c.hit=false;c.compression=nil
  -- The cached record must not advertise last frame's contact on a miss.
  c.point=nil;c.pointRel=nil;c.normal=nil
  local h=state.handling
  local pos,r,f,u=state.pos,state.right,state.forward,state.up
  local wx,wy,wz=wp.x,wp.y,wp.z
  local startZ=wz+h.suspensionUpperLimit
  local endZ=wz+h.suspensionLowerLimit-radius
  local sx=pos.x+r.x*wx+f.x*wy+u.x*startZ
  local sy=pos.y+r.y*wx+f.y*wy+u.y*startZ
  local sz=pos.z+r.z*wx+f.z*wy+u.z*startZ
  local ex=pos.x+r.x*wx+f.x*wy+u.x*endZ
  local ey=pos.y+r.y*wx+f.y*wy+u.y*endZ
  local ez=pos.z+r.z*wx+f.z*wy+u.z*endZ
  local start,finish=c.start,c.finish
  start.x,start.y,start.z=sx,sy,sz
  finish.x,finish.y,finish.z=ex,ey,ez
  local dx,dy,dz=ex-sx,ey-sy,ez-sz
  local len2=dx*dx+dy*dy+dz*dz
  if len2<1e-8 then return c end
  c.strokeLengthM=sqrt(len2)
  local centerZ=pos.z+r.z*wx+f.z*wy+u.z*wz
  local gz=queryHeight(wheelId,sx,sy,centerZ)
  if not gz then return c end
  local n=queryNormal(sx,sy,gz,c._queryNormal)
  local nx,ny,nz=n.x,n.y,n.z
  local denom=dx*nx+dy*ny+dz*nz
  local threshold=-0.20*sqrt(len2)
  if denom>=threshold then return c end
  local t=((gz-sz)*nz)/denom
  if t< -0.03 or t>1.03 then return c end
  local clamped=clamp(t,0,1)
  local px,py=sx+dx*clamped,sy+dy*clamped
  local gz2=queryHeight(wheelId,px,py,centerZ)
  if not gz2 then return c end
  n=queryNormal(px,py,gz2,c._queryNormal)
  nx,ny,nz=n.x,n.y,n.z
  denom=dx*nx+dy*ny+dz*nz
  if denom>=threshold then return c end
  t=((px-sx)*nx+(py-sy)*ny+(gz2-sz)*nz)/denom
  if t< -0.03 or t>1.03 then return c end
  t=clamp(t,0,1)
  local hx,hy,hz=sx+dx*t,sy+dy*t,sz+dz*t
  local errx,erry=hx-px,hy-py
  if errx*errx+erry*erry>0.09*0.09 then return c end
  -- Do not retain the provider's potentially pooled terrain-normal object.
  local point=c._point or V.new()
  local rel=c._pointRel or V.new()
  local normal=c._normal or V.new()
  c._point,c._pointRel,c._normal=point,rel,normal
  point.x,point.y,point.z=hx,hy,hz
  rel.x,rel.y,rel.z=hx-pos.x,hy-pos.y,hz-pos.z
  normal.x,normal.y,normal.z=nx,ny,nz
  c.point,c.pointRel,c.normal=point,rel,normal
  c.hit=true;c.compression=t
  return c
end

function M.applySuspension(state, contacts, gtaDt)
  local springLimits = state.springLimits
  local probe=state._envAircraftProbe
  local down = state._suspensionDown
  down.x,down.y,down.z=state.up.x*-1,state.up.y*-1,state.up.z*-1
  for i=1,(state._envWheelCount or 4) do
    local c = contacts[i]
    if c and c.hit and c.compression < 1 then
      local suspensionBias = (i == M.WHEEL_FL or i == M.WHEEL_FR)
        and state.handling.suspensionBias
        or (1 - state.handling.suspensionBias)
      local before=probe and {state.moveSpeed.x,state.moveSpeed.y,state.moveSpeed.z,
        state.turnSpeed.x,state.turnSpeed.y,state.turnSpeed.z} or nil
      if state._envTaxiRollTrace then state._envTaxiForceKind='spring';state._envTaxiForceWheel=i end
      springLimits[i] = M.applySpringCollisionAlt(
        state,
        state.handling.suspensionForce * tuningValue(state,'springMultiplier')
          / (state._envWheelCount and state._envWheelCount/4 or 1),
        down,
        c.pointRel,
        c.compression,
        suspensionBias,
        c.normal,
        gtaDt
      )
      if state._envTaxiRollTrace then state._envTaxiForceKind=nil;state._envTaxiForceWheel=nil end
      if probe then
        local row=probe.wheels[i] or {};probe.wheels[i]=row
        row.springApplied=true;row.springLimit= springLimits[i]
        row.springDeltaVelocityMps={(state.moveSpeed.x-before[1])*50,
          (state.moveSpeed.y-before[2])*50,(state.moveSpeed.z-before[3])*50}
        row.springDeltaAngularRadS={(state.turnSpeed.x-before[4])*50,
          (state.turnSpeed.y-before[5])*50,(state.turnSpeed.z-before[6])*50}
      end
    end
  end

  -- The SA automobile path refreshes the speed at each wheel contact after
  -- spring forces have changed the body's linear/angular velocity, then uses
  -- that velocity for spring damping.
  for i=1,(state._envWheelCount or 4) do
    local c = contacts[i]
    if c and c.hit then
      c.contactSpeed = M.getSpeedAt(state,c.pointRel,c.contactSpeed)
    end
  end

  for i=1,(state._envWheelCount or 4) do
    local c = contacts[i]
    if c and c.hit and c.compression < 1 then
      local direction=down
      if c.normal.z>0.35 then
        direction=state._suspensionNormal
        direction.x,direction.y,direction.z=c.normal.x*-1,c.normal.y*-1,c.normal.z*-1
      end
      local before=probe and {state.moveSpeed.x,state.moveSpeed.y,state.moveSpeed.z,
        state.turnSpeed.x,state.turnSpeed.y,state.turnSpeed.z} or nil
      if state._envTaxiRollTrace then state._envTaxiForceKind='damper';state._envTaxiForceWheel=i end
      local damperImpulse=M.applySpringDampening(
        state,
        state.handling.suspensionDamping * tuningValue(state,'dampingMultiplier')
          / (state._envWheelCount and state._envWheelCount/4 or 1),
        springLimits[i],
        direction,
        c.pointRel,
        c.contactSpeed,
        gtaDt
      )
      if state._envTaxiRollTrace then state._envTaxiForceKind=nil;state._envTaxiForceWheel=nil end
      if probe then
        local row=probe.wheels[i] or {};probe.wheels[i]=row
        row.damperApplied=true;row.damperImpulse=damperImpulse
        row.damperDeltaVelocityMps={(state.moveSpeed.x-before[1])*50,
          (state.moveSpeed.y-before[2])*50,(state.moveSpeed.z-before[3])*50}
        row.damperDeltaAngularRadS={(state.turnSpeed.x-before[4])*50,
          (state.turnSpeed.y-before[5])*50,(state.turnSpeed.z-before[6])*50}
      end
    end
  end
end

function M.applyTiresAndDrivetrain(state, contacts, gtaDt)
  state.numContactWheels = 0
  state.numDriveWheelsOnGround = 0

  for i=1,(state._envWheelCount or 4) do
    local c = contacts[i]
    if c and c.hit then
      state.wheelCounts[i] = 4
      state.numContactWheels = state.numContactWheels + 1
      if state.handling.driveType == '4'
        or (state._envWheelCount==12 and state.handling.driveType == '4')
        or (state.handling.driveType == 'F' and (i == M.WHEEL_FL or i == M.WHEEL_FR))
        or (state.handling.driveType == 'R' and (i == M.WHEEL_RL or i == M.WHEEL_RR)) then
        state.numDriveWheelsOnGround = state.numDriveWheelsOnGround + 1
      end
    else
      state.wheelCounts[i] = max((state.wheelCounts[i] or 0) - gtaDt, 0)
    end
  end

  if state.numContactWheels <= 0 then
    local flags=state.handling.flags
    state.effectiveSteerAngle=flags.steerRearWheels and 0 or state.steerAngle
    state.rearSteerEffectiveAngle=flags.steerRearWheels and -state.steerAngle
      or ((flags.handbrakeRearWheelSteer or state._envTankRearSteer) and state.rearSteerAngle or 0)
    state.rearSteerVisualAngle=state._envTankRearSteer and 0 or state.rearSteerEffectiveAngle
    return
  end

  for i=1,(state._envWheelCount or 4) do
    local c = contacts[i]
    if c and c.hit then c.contactSpeed = M.getSpeedAt(state,c.pointRel,c.contactSpeed) end
  end

  local speedForward = V.dot(state.moveSpeed, state.forward)
  local brake = state.handling.brakeDecelerationGame * state.brakePedal * gtaDt
  local acceleration = M.calculateDriveAcceleration(state, speedForward, state.numDriveWheelsOnGround, gtaDt)

  -- Full/player physics branch from CAutomobile::ProcessControl.
  local traction = state.handling.tractionMultiplier / 250
  traction = traction * 0.25

  -- GTA's speed-dependent steering limiter for the player path.
  local effectiveSteer = state.steerAngle
  local steerScaleApplied = 1
  if speedForward > 0.01 and contacts[M.WHEEL_FL] and contacts[M.WHEEL_FL].hit then
    local speedRight = V.dot(state.moveSpeed, state.right)
    local steerScale = state.surfaceAdhesion * traction * 16 / (speedForward * speedForward)
    steerScale = min(steerScale, 1)
    steerScale = asin(clamp(steerScale, -1, 1)) / max(rad(state.handling.steeringLock), 1e-6)
    if (effectiveSteer < 0 and speedRight > 0.05)
      or (effectiveSteer > 0 and speedRight < -0.05)
      or state.handbrake
      or steerScale > 1 then
      steerScale = 1
    end
    effectiveSteer = effectiveSteer * steerScale
    steerScaleApplied = steerScale
  end

  local flags=state.handling.flags
  local rearOnly=flags.steerRearWheels
  state.effectiveSteerAngle=rearOnly and 0 or effectiveSteer
  -- Rear-only steering substitutes for the front axle. Handbrake steering
  -- instead adds a separately filtered rear axle to normal front steering.
  local rearSteer=-999
  if rearOnly then
    rearSteer=-effectiveSteer
  elseif flags.handbrakeRearWheelSteer or state._envTankRearSteer then
    rearSteer=state.rearSteerAngle * steerScaleApplied
  end
  state.rearSteerEffectiveAngle=rearSteer>-100 and rearSteer or 0
  state.rearSteerVisualAngle=state._envTankRearSteer and 0 or state.rearSteerEffectiveAngle
  if state._envAircraftProbe then
    local p=state._envAircraftProbe
    p.inputSteerAngleRad=state.steerAngle
    p.frontSteerAngleRad=state.effectiveSteerAngle
    p.rearSteerAngleRad=rearSteer>-100 and rearSteer or 0
    p.rearSteerEnabled=rearSteer>-100
    p.tractionBase=traction;p.brakeBase=brake;p.accelerationBase=acceleration
    p.numContactWheels=state.numContactWheels
    p.numDriveWheelsOnGround=state.numDriveWheelsOnGround
    p.frontWheelIds={M.WHEEL_FL,M.WHEEL_FR}
    p.rearWheelIds={M.WHEEL_RL,M.WHEEL_RR}
  end
  if state._envWheelCount==12 then traction=traction/3;brake=brake/3;acceleration=acceleration/3 end
  if state.handling.flags.processRearWheelsFirst then
    M.processWheelPair(state, M.WHEEL_RL, M.WHEEL_RR, rearSteer, contacts, traction, acceleration, brake, false, gtaDt)
    M.processWheelPair(state, M.WHEEL_FL, M.WHEEL_FR, rearOnly and -999 or effectiveSteer, contacts, traction, acceleration, brake, true, gtaDt)
  else
    M.processWheelPair(state, M.WHEEL_FL, M.WHEEL_FR, rearOnly and -999 or effectiveSteer, contacts, traction, acceleration, brake, true, gtaDt)
    M.processWheelPair(state, M.WHEEL_RL, M.WHEEL_RR, rearSteer, contacts, traction, acceleration, brake, false, gtaDt)
  end
  -- Rhino: each interior pair has real tire impulses, independent normal and
  -- contact velocity. Spread the original four-wheel adhesion/braking budget
  -- across three times as many contacts, without touching ordinary cars.
  if state._envWheelCount==12 then
    local eachTraction=traction
    local eachBrake=brake
    for i=5,12,2 do
      M.processWheelPair(state,i,i+1,-999,contacts,eachTraction,acceleration,eachBrake,false,gtaDt)
    end
  end
end

-- Presentation-only tread speed (m/s). Never feeds back into tire forces.
-- The tire solver is authoritative for grip and lock; airborne wheels retain spin.
if not isVehicleHost then
function M.updateWheelTreadSpeeds(state, contacts, gtaDt)
  local rates=state.wheelTreadSpeeds
  if not rates then rates={0,0,0,0};state.wheelTreadSpeeds=rates end
  local dt=gtaDt/50
  local gas=state.gasPedal or 0
  local brake=state.brakePedal or 0
  local driveType=state.handling.driveType
  local steer=state.effectiveSteerAngle or state.steerAngle or 0
  local rearSteer=state.rearSteerEffectiveAngle or 0
  local frontCos,frontSin=cos(steer),sin(steer)
  local rearCos,rearSin=cos(rearSteer),sin(rearSteer)
  for i=1,(state._envWheelCount or 4) do
    local rear=i==M.WHEEL_RL or i==M.WHEEL_RR or i>4
    local driven=driveType=='4' or (rear and driveType=='R') or (not rear and driveType=='F')
    local previous=rates[i] or 0
    local c=contacts and contacts[i]
    local speed
    if c and c.hit then
      local v=c.contactSpeed or state.moveSpeed
      local cs,sn=rear and rearCos or frontCos,rear and rearSin or frontSin
      local aircraftGear=state._envAircraftGearSteering
      if aircraftGear then
        local sign=aircraftGear.signs[i]
        local angle=sign and steer*sign or 0
        cs,sn=cos(angle),sin(angle)
      end
      local fwd=(v.x*state.forward.x+v.y*state.forward.y+v.z*state.forward.z)*cs
        -(v.x*state.right.x+v.y*state.right.y+v.z*state.right.z)*sn
      local rolling=fwd*50
      local wheelState=state.wheelStates[i] or M.WHEEL_STATE_NORMAL
      if wheelState==M.WHEEL_STATE_FIXED or (rear and state.handbrake
        and not (state.handling.flags.handbrakeRearWheelSteer or state._envTankRearSteer)) then
        speed=0
      elseif wheelState==M.WHEEL_STATE_SPINNING and driven and abs(gas)>0.02 then
        local sign=gas<0 and -1 or 1
        local target=rolling+sign*(3+15*abs(gas))
        local fraction=min(1,dt*13)
        local start=gas<0 and min(previous,rolling) or max(previous,rolling)
        speed=start+(target-start)*fraction
      else
        speed=rolling
      end
    elseif (rear and state.handbrake and not (state.handling.flags.handbrakeRearWheelSteer or state._envTankRearSteer)) or brake>0.02 then
      local fraction=min(1,dt*(state.handbrake and 38 or 16)*max(0.2,brake))
      speed=previous*(1-fraction)
    elseif driven and abs(gas)>0.03 then
      speed=previous+gas*28*dt
    else
      speed=previous*pow(0.985,dt*30)
    end
    if abs(speed)<0.015 then speed=0 end
    rates[i]=clamp(speed,-55,55)
  end
end

end -- Manual GELua presentation-only tread speeds.

-- Audio-only tire slip. Tire force and traction states stay authoritative.
if not isVehicleHost then
function M.updateTireSlipAudio(state,contacts)
  local best,locked,lateral,spinning=0,0,0,0
  local rates=state.wheelTreadSpeeds
  local steer=state.effectiveSteerAngle or state.steerAngle or 0
  local rearSteer=state.rearSteerEffectiveAngle or 0
  for i=1,(state._envWheelCount or 4) do
    local c=contacts and contacts[i]
    if c then c.audioSlipMps=0 end
    if c and c.hit and c.contactSpeed then
      local mode=state.wheelStates[i] or M.WHEEL_STATE_NORMAL
      if mode~=M.WHEEL_STATE_NORMAL then
        local rear=i==M.WHEEL_RL or i==M.WHEEL_RR or i>4
        local angle=rear and rearSteer or steer
        local aircraftGear=state._envAircraftGearSteering
        if aircraftGear then
          local sign=aircraftGear.signs[i]
          angle=sign and steer*sign or 0
        end
        local cs,sn=cos(angle),sin(angle)
        local v=c.contactSpeed
        local f=(v.x*state.forward.x+v.y*state.forward.y+v.z*state.forward.z)*cs
          -(v.x*state.right.x+v.y*state.right.y+v.z*state.right.z)*sn
        local side=(v.x*state.forward.x+v.y*state.forward.y+v.z*state.forward.z)*sn
          +(v.x*state.right.x+v.y*state.right.y+v.z*state.right.z)*cs
        local forwardSpeed=f*50
        local sidewaysSpeed=abs(side*50)
        local slip=0
        if mode==M.WHEEL_STATE_FIXED then
          slip=sqrt(forwardSpeed*forwardSpeed+sidewaysSpeed*sidewaysSpeed)
        elseif mode==M.WHEEL_STATE_SPINNING then
          local drivenSlip=abs((rates and rates[i] or 0)-forwardSpeed)
          slip=max(drivenSlip,sidewaysSpeed)
        elseif mode==M.WHEEL_STATE_SKIDDING then
          slip=sidewaysSpeed
          if (state.brakePedal or 0)>0.05 then slip=max(slip,abs(forwardSpeed)*0.28) end
        end
        c.audioSlipMps=clamp(slip,0,35)
        if surfaceTypes.allowRoadEffects(c.surfaceId) then
          if mode==M.WHEEL_STATE_FIXED then locked=max(locked,slip)
          elseif mode==M.WHEEL_STATE_SPINNING then spinning=max(spinning,abs((rates and rates[i] or 0)-forwardSpeed)) end
          lateral=max(lateral,sidewaysSpeed)
          if slip>best then best=slip end
        end
      end
    end
  end
  state._envTireSlipMps=clamp(best,0,35)
  state._envTireSlipLockMps=clamp(locked,0,35)
  state._envTireSlipLateralMps=clamp(lateral,0,35)
  state._envTireSlipSpinMps=clamp(spinning,0,35)
end

end -- No per-physics tire-slip audio calculation in ambient VLua.

function M.integrate(state, gtaDt)
  M.applyMoveSpeed(state, gtaDt)
  M.applyTurnSpeed(state, gtaDt)
  local mv, tv = state.frictionMoveSpeed, state.frictionTurnSpeed
  mv.x, mv.y, mv.z = 0, 0, 0
  tv.x, tv.y, tv.z = 0, 0, 0
  state.ageTicks = state.ageTicks + 1
end

-- Lightweight world constraint. The SA wheel springs and handling run first;
-- this is only an inelastic floor boundary at each fully-compressed tire.
-- World sampling belongs to GE; this consumes the four verified footprints.
-- One center point protects the low chassis box on sharp crests when available.
local LIGHT_TIRE_SLOP=0.003
local LIGHT_TIRE_MAX_SHIFT=0.14 -- exceptional old penetration; ordinary crossings are millimetres
local LIGHT_TIRE_FOOTPRINT=1.5 -- max horizontal drift from a verified wheel sample
local LIGHT_TIRE_MAX_TILT=0.72

-- Damage consumes only real solver impulses. Sampling and attribution remain
-- outside this solver; sleeping and unarmed traffic pay no row-allocation cost.
function M.beginWorldDamage(state,enabled,soundEnabled)
  state._envWorldDamageEnabled=enabled==true
  state._envWorldSoundEnabled=soundEnabled==true
  if not isVehicleHost then
    state._envWheelLandingSpeed=0
    state._envWheelLandingImpulseNs=0
  end
  local rows=state._envWorldDamageContacts
  if rows then for i=#rows,1,-1 do rows[i]=nil end end
end
local function recordWorldDamage(state,x,y,z,nx,ny,nz,impulse,speed,underside)
  if not (state._envWorldDamageEnabled or state._envWorldSoundEnabled) or impulse<=0 or speed<0.028 then return end
  local rows=state._envWorldDamageContacts
  if not rows then rows={};state._envWorldDamageContacts=rows end
  if #rows>=16 then return end
  rows[#rows+1]={x,y,z,nx*impulse*50,ny*impulse*50,nz*impulse*50,speed*50,underside and 1 or 0}
end

-- A wheel impulse affects both linear velocity and pitch/roll. In SA units,
-- moveSpeed and turnSpeed both advance the state per gtaDt (normally 50 / Hz).
-- A positional correction is split through the same effective mass, without
-- adding bounce or damping tangential velocity.
local function lightWheelConstraint(state, lx,ly,lz, sx,sy,sz, nx,ny,nz,
                                    radius, gtaDt, bodyContact)
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local ox=(r.x*lx+f.x*ly)+u.x*lz
  local oy=(r.y*lx+f.y*ly)+u.y*lz
  local oz=(r.z*lx+f.z*ly)+u.z*lz
  local wx,wy,wz=p.x+ox,p.y+oy,p.z+oz
  local dx,dy=wx-sx,wy-sy
  if dx*dx+dy*dy>LIGHT_TIRE_FOOTPRINT*LIGHT_TIRE_FOOTPRINT then return 0 end
  local gap=dx*nx+dy*ny+(wz-sz)*nz-radius
  -- Skip remote wheel surfaces: only contacts or surfaces we can cross on
  -- the next step are constraints. Never glue a jumping car to the road.
  local com=state.centreOfMass
  local cx=(r.x*com.x+f.x*com.y)+u.x*com.z
  local cy=(r.y*com.x+f.y*com.y)+u.y*com.z
  local cz=(r.z*com.x+f.z*com.y)+u.z*com.z
  local rx,ry,rz=ox-cx,oy-cy,oz-cz
  local vx,vy,vz=state.moveSpeed.x,state.moveSpeed.y,state.moveSpeed.z
  local t=state.turnSpeed
  local vn=nx*(vx+t.y*rz-t.z*ry)+ny*(vy+t.z*rx-t.x*rz)+nz*(vz+t.x*ry-t.y*rx)
  if gap>tuningValue(state,'tireGroundSlopM') and (vn>=0 or gap+vn*gtaDt>tuningValue(state,'tireGroundSlopM')) then return 0 end
  local cpx=ry*nz-rz*ny
  local cpy=rz*nx-rx*nz
  local cpz=rx*ny-ry*nx
  local invM=1/state.mass
  local invI=1/state.turnMass
  local effective=invM+(cpx*cpx+cpy*cpy+cpz*cpz)*invI
  -- Speculative velocity constraint: stop the incoming point velocity at
  -- the known boundary, not the entire car's movement along the road.
  local target=gap>tuningValue(state,'tireGroundSlopM') and -(gap-tuningValue(state,'tireGroundSlopM'))/gtaDt or 0
  if vn<target then
    local impulse=(target-vn)/effective
    if bodyContact and gap<=0.035 then
      local up=state.up
      local com=state.centreOfMass
      local belly=up.x*nx+up.y*ny+up.z*nz>0.42
        and lz-(com and com.z or 0)<0.65
      recordWorldDamage(state,wx-nx*radius,wy-ny*radius,wz-nz*radius,
        nx,ny,nz,impulse,-vn,belly)
    end
    local v=state.moveSpeed
    local dv=impulse*invM
    v.x=v.x+nx*dv;v.y=v.y+ny*dv;v.z=v.z+nz*dv
    local da=impulse*invI
    t.x=t.x+cpx*da;t.y=t.y+cpy*da;t.z=t.z+cpz*da
  end
  if gap>=-tuningValue(state,'tireGroundSlopM') then return 0 end
  -- A split positional correction changes the *pose*, never moveSpeed;
  -- rotation is allowed at the supporting corner instead of lifting the
  -- entire chassis. Limit pathological preexisting intersections only.
  local shift=math.min(-gap-tuningValue(state,'tireGroundSlopM'),tuningValue(state,'tireGroundMaxShiftM'))
  local lambda=shift/effective
  local move=lambda*invM
  local qx,qy,qz=cpx*lambda*invI,cpy*lambda*invI,cpz*lambda*invI
  -- Keep the world center of mass fixed except for the linear correction.
  local worldCOMx=p.x+cx+nx*move
  local worldCOMy=p.y+cy+ny*move
  local worldCOMz=p.z+cz+nz*move
  local rX,rY,rZ=r.x,r.y,r.z
  local fX,fY,fZ=f.x,f.y,f.z
  local uX,uY,uZ=u.x,u.y,u.z
  r.x,r.y,r.z=rX+qy*rZ-qz*rY,rY+qz*rX-qx*rZ,rZ+qx*rY-qy*rX
  f.x,f.y,f.z=fX+qy*fZ-qz*fY,fY+qz*fX-qx*fZ,fZ+qx*fY-qy*fX
  u.x,u.y,u.z=uX+qy*uZ-qz*uY,uY+qz*uX-qx*uZ,uZ+qx*uY-qy*uX
  reorthogonalize(state)
  local cr,cf,cu=state.right,state.forward,state.up
  p.x=worldCOMx-(cr.x*com.x+cf.x*com.y+cu.x*com.z)
  p.y=worldCOMy-(cr.y*com.x+cf.y*com.y+cu.y*com.z)
  p.z=worldCOMz-(cr.z*com.x+cf.z*com.y+cu.z*com.z)
  return 1
end

-- Returns the number of wheel-only constraints that corrected penetration.
-- Samples are normalized on the GE/worker boundary, no extra raycasts here.
function M.constrainLightTires(state,wheels,radii,samples,normal,gtaDt,center)
  if not samples or not normal then return 0 end
  local nx,ny,nz=normal.x,normal.y,normal.z
  local u=state.up
  if nz<0.18 or u.x*nx+u.y*ny+u.z*nz<LIGHT_TIRE_MAX_TILT then return 0 end
  gtaDt=gtaDt or M.constants.GTA_TIME_STEP
  local upper=state.handling.suspensionUpperLimit
  local corrected=0
  -- Iterate twice because rotating around one supporting tire changes the
  -- gap at the other three; no persistent manifold or extra allocation.
  for pass=1,2 do
    for i=1,4 do
      local sample=samples[i]
      if sample.hit then
        local w=wheels[i]
        corrected=corrected+lightWheelConstraint(state,w.x,w.y,w.z+upper,
          sample.x,sample.y,sample.z,nx,ny,nz,radii[i],gtaDt)
      end
    end
  end
  -- Body-ground contact is owned exclusively by converter-authored COL
  -- primitives. Tires still supply independent wheel/suspension constraints.
  if state._envWorldTrace then state._envWorldTrace('wheel_ground_solver',{
    corrected=corrected,normal={nx,ny,nz},
    velocityMps={state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50}}) end
  return corrected
end

-- Orientation-independent GTA COL body-ground constraint. Wheel/suspension
-- remain separate. Choose the four lowest authored COL supports (spheres or
-- physical face vertices) in the vehicle's four longitudinal/lateral regions.
-- This replaces BOTH the proxy underside box and the hard-landing-only gate.
-- No new geometry, scene queries, surface packets, or per-step point tables.
local function groundCandidateDistance(wx,wy,wz,nx,ny,nz,radius,x,y,z,limit)
  local dx,dy=wx-x,wy-y
  local d=dx*dx+dy*dy
  if d>=limit or z>wz+0.22 then return nil end
  local gap=dx*nx+dy*ny+(wz-z)*nz-radius
  if gap < -0.62 then return nil end
  return d
end

local function colGroundPoint(state,lx,ly,lz,radius,samples,normal,center,gtaDt,bodySamples,quadrant,oracle)
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local wx=p.x+r.x*lx+f.x*ly+u.x*lz
  local wy=p.y+r.y*lx+f.y*ly+u.y*lz
  local wz=p.z+r.z*lx+f.z*ly+u.z*lz
  local sx,sy,sz,dist=nil,nil,nil,1.5*1.5
  local surfaceId
  local nx,ny,nz=normal.x,normal.y,normal.z
  local counters=state._envPhysicsStages
  if counters then counters.colPoints=(counters.colPoints or 0)+1 end
  if oracle then
    -- GE's local terrain oracle supplies the same authored support point with
    -- an exact height/normal; VLua's batched GE samples use the path below.
    sx,sy,sz,nx,ny,nz,surfaceId=oracle(state,quadrant,lx,ly,lz,radius,wx,wy,wz,gtaDt)
    if not sx then
      if counters then counters.colNoGround=(counters.colNoGround or 0)+1 end
      return 0
    end
  end
  -- A wheel/centre sample may belong to another level of the scene.
  if not oracle and center then
    local d=groundCandidateDistance(wx,wy,wz,nx,ny,nz,radius,center.x,center.y,center.z,dist)
    if d then sx,sy,sz,dist=center.x,center.y,center.z,d end
  end
  if not oracle and bodySamples then
    for i=1,4 do
      local sample=bodySamples[i]
      if sample and sample.hit then
        local d=groundCandidateDistance(wx,wy,wz,nx,ny,nz,radius,sample.x,sample.y,sample.z,dist)
        if d then sx,sy,sz,dist=sample.x,sample.y,sample.z,d end
      end
    end
  end
  if not oracle then for i=1,4 do
    local sample=samples[i]
    if sample and sample.hit then
      local d=groundCandidateDistance(wx,wy,wz,nx,ny,nz,radius,sample.x,sample.y,sample.z,dist)
      if d then sx,sy,sz,dist=sample.x,sample.y,sample.z,d end
    end
  end end
  if not sx then
    if counters then counters.colNoGround=(counters.colNoGround or 0)+1 end
    if state._envWorldTrace then state._envWorldTrace('authored_col_ground_point',{
      localPoint={lx,ly,lz},radiusM=radius,worldPoint={wx,wy,wz},
      rejected='no_reachable_ground_sample'}) end
    return 0
  end
  local gap=(wx-sx)*nx+(wy-sy)*ny+(wz-sz)*nz-radius
  -- A contact is *supporting* only at the surface, not while speculating
  -- in free fall. Pre-integration still predicts impact using point velocity.
  local support=gap<0.035 and 1 or 0
  -- Preserve the actual authored COL point that meets the floor. This is
  -- independent of optional debug capture and never fabricates a body-centre
  -- impact position. A farther-outboard contact is preferred for wing strikes.
  if support>0 then
    local prior=state._envDamageGroundContact
    local priority=math.abs(lx)+math.abs(ly)*0.015
    if not prior or priority>prior.priority then
      state._envDamageGroundContact={x=sx,y=sy,z=sz,
        localX=lx,localY=ly,localZ=lz,priority=priority}
    end
  end
  if counters and gap<0 then counters.colOverlaps=(counters.colOverlaps or 0)+1 end
  local velocityBefore=state._envWorldTrace and
    {state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50} or nil
  local corrected=lightWheelConstraint(state,lx,ly,lz,sx,sy,sz,nx,ny,nz,radius,gtaDt,true)
  if counters and corrected>0 then counters.colProjected=(counters.colProjected or 0)+corrected end
  if state._envWorldTrace then state._envWorldTrace('authored_col_ground_point',{
    localPoint={lx,ly,lz},worldPoint={wx,wy,wz},radiusM=radius,
    selectedSurface={sx,sy,sz},normal={nx,ny,nz},gapM=gap,
    support=support>0,corrected=corrected,velocityBeforeMps=velocityBefore,
    velocityAfterMps={state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50}}) end
  return support,surfaceId
end

local bodySlidingSettings=require("envTraffic/physics/bodySlidingSettings")

function M.constrainCOLGround(state,shape,samples,normal,center,gtaDt,bodySamples,oracle)
  state._envDamageGroundContact=nil
  if not shape or not samples or not normal or normal.z<0.18 then return 0 end
  gtaDt=gtaDt or M.constants.GTA_TIME_STEP
  local nx,ny,nz=normal.x,normal.y,normal.z
  local r,f,u=state.right,state.forward,state.up
  local bx=r.x*nx+r.y*ny+r.z*nz
  local by=f.x*nx+f.y*ny+f.z*nz
  local bz=u.x*nx+u.y*ny+u.z*nz
  -- Cache tiny selection buffers per vehicle. indices encode authored sphere
  -- or face vertices, never newly generated collision primitives.
  local ids=state._colGroundIds
  if not ids then ids={};state._colGroundIds=ids end
  local levels=state._colGroundLevels
  if not levels then levels={};state._colGroundLevels=levels end
  for q=1,4 do ids[q]=false;levels[q]=math.huge end
  local spheres=shape.spheres
  for i=1,#spheres do
    local sp=spheres[i]
    local lx,ly,lz,radius=sp[1],sp[2],sp[3],sp[4]
    local quadrant=(lx>=0 and 1 or 2)+(ly>=0 and 0 or 2)
    local h=bx*lx+by*ly+bz*lz-radius
    if h<levels[quadrant] then levels[quadrant]=h;ids[quadrant]=i end
  end
  local faces=shape.faces
  local ns=#spheres
  for i=1,#faces do
    local face=faces[i]
    for j=1,9,3 do
      local lx,ly,lz=face[j],face[j+1],face[j+2]
      local quadrant=(lx>=0 and 1 or 2)+(ly>=0 and 0 or 2)
      local h=bx*lx+by*ly+bz*lz
      if h<levels[quadrant] then levels[quadrant]=h;ids[quadrant]=ns+(i-1)*3+(j+2)/3 end
    end
  end
  local supported,softGroundWeight=0,0
  for q=1,4 do
    local id=ids[q]
    if id then
      local count,surfaceId
      if id<=ns then
        local sp=spheres[id]
        count,surfaceId=colGroundPoint(state,sp[1],sp[2],sp[3],sp[4],
          samples,normal,center,gtaDt,bodySamples,q,oracle)
      else
        local k=id-ns-1
        local face=faces[math.floor(k/3)+1]
        local j=(k%3)*3+1
        count,surfaceId=colGroundPoint(state,face[j],face[j+1],face[j+2],0,
          samples,normal,center,gtaDt,bodySamples,q,oracle)
      end
      supported=supported+count
      if count>0 and surfaceId then
        softGroundWeight=softGroundWeight+(surfaceTypes.undersideDragWeights[surfaceId] or 0)
      end
    end
  end
  -- One verified support owner, with no friction on speculative contact.
  local dot=u.x*nx+u.y*ny+u.z*nz
  if supported>0 then
    local v=state.moveSpeed
    local vn=v.x*nx+v.y*ny+v.z*nz
    if abs(vn)<0.02 then
      local config=bodySlidingSettings.get()
      local factor
      if state._envSlideKind=='boat' then
        factor=config.boatFactor
      elseif state._envSlideKind=='aircraft' then
        factor=config.aircraftFactor
        if state._envHeliRigidSkids then
          factor=factor*(config.heliSkidSlide or 1)
        end
        if dot>0.35 then
          factor=factor*(state._envBodyGearMissing and config.aircraftGearless or config.aircraftGearIntact)
        end
      elseif dot>0.35 then
        factor=config.carUnderside+config.carUndersideSoftGround*softGroundWeight/supported
      elseif dot< -0.35 then
        factor=config.carRoof
      else
        factor=config.carSide
      end
      local mass=state.mass or config.referenceMassKg
      if mass>0 then
        factor=factor*(config.referenceMassKg/mass)^config.massExponent
      end
      if factor>0 then
        local slip=1-pow(0.975,gtaDt/M.constants.GTA_TIME_STEP*factor)
        v.x=v.x-(v.x-nx*vn)*slip
        v.y=v.y-(v.y-ny*vn)*slip
        v.z=v.z-(v.z-nz*vn)*slip
      end
    end
  end
  if state._envWorldTrace then state._envWorldTrace('authored_col_ground_solver',{
    supported=supported,selectedIds={ids[1],ids[2],ids[3],ids[4]},
    localHeights={levels[1],levels[2],levels[3],levels[4]},
    normal={nx,ny,nz},upDot=dot,
    velocityMps={state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50}}) end
  return supported
end

-- Landing gear owns ordinary runway support. For aircraft with live tire
-- contacts, constrain only actual COL sphere penetrations, retaining the
-- same inelastic point impulse/pose correction as other authored COL ground.
-- The GE oracle owns surface verification; this solver owns response.
function M.constrainCOLSpherePenetrations(state,shape,gtaDt,oracle)
  local spheres=shape.spheres
  local groundSphereIndices=shape.groundSphereIndices
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local picked=state._envCOLPenetrationPoints
  if not picked then
    picked={{},{},{},{}}
    state._envCOLPenetrationPoints=picked
  end
  for q=1,4 do picked[q].depth=0 end
  for j=1,#groundSphereIndices do
    local i=groundSphereIndices[j]
    local sp=spheres[i]
    -- The source shape must remap indices when it removes COL spheres.
    -- Ignore a malformed/stale reference rather than throwing every tick.
    if sp then
      local lx,ly,lz,radius=sp[1],sp[2],sp[3],sp[4]
      local wx=p.x+r.x*lx+f.x*ly+u.x*lz
      local wy=p.y+r.y*lx+f.y*ly+u.y*lz
      local wz=p.z+r.z*lx+f.z*ly+u.z*lz
      local sx,sy,sz,nx,ny,nz=oracle(i,wx,wy,wz,radius)
      if sx then
        local gap=(wx-sx)*nx+(wy-sy)*ny+(wz-sz)*nz-radius
        if gap<-0.003 then
          local q=(lx>=0 and 1 or 2)+(ly>=0 and 0 or 2)
          local slot=picked[q]
          if gap<slot.depth then
            slot.depth=gap
            slot.index=i
            slot.sx,slot.sy,slot.sz=sx,sy,sz
            slot.nx,slot.ny,slot.nz=nx,ny,nz
          end
        end
      end
    end
  end
  local corrected=0
  for q=1,4 do
    local slot=picked[q]
    if slot.depth<0 then
      local sp=spheres[slot.index]
      local projected=lightWheelConstraint(state,sp[1],sp[2],sp[3],
        slot.sx,slot.sy,slot.sz,slot.nx,slot.ny,slot.nz,sp[4],gtaDt,true)
      corrected=corrected+projected
      if state._envWorldTrace then
        state._envWorldTrace('authored_col_ground_point',{
          localPoint={sp[1],sp[2],sp[3]},radiusM=sp[4],
          selectedSurface={slot.sx,slot.sy,slot.sz},
          normal={slot.nx,slot.ny,slot.nz},gapM=slot.depth,
          penetrationOnly=true,corrected=projected})
      end
    end
  end
  return corrected
end

-- Landing classification is separate from world damage: a hard suspension
-- catch can release latches, never mark a damage sensor. Ordinary bump travel
-- lacks the required preceding wheel-free interval.
local wheelLandingApproach
if not isVehicleHost then
wheelLandingApproach=function(state,contacts,gtaDt)
  local count,peak,normalZ=0,0,0
  for i=1,(state._envWheelCount or 4) do
    local c=contacts[i]
    if c and c.hit and c.compression and c.compression<1 and c.normal and c.pointRel then
      local normal=c.normal
      local alignment=state.up.x*normal.x+state.up.y*normal.y+state.up.z*normal.z
      if normal.z>=0.35 and alignment>=0.72 then
        count=count+1
        local vn=M.getSpeedAt(state,c.pointRel,state._springDampingVelocityScratch)
        peak=max(peak,-(vn.x*normal.x+vn.y*normal.y+vn.z*normal.z)*50)
        normalZ=max(normalZ,alignment)
      end
    end
  end
  local airborne=state._envLandingAirSeconds or 0
  if count==0 and (state._envPreviousBodySupport or 0)==0 then
    state._envLandingAirSeconds=min(2,airborne+gtaDt/50)
  else
    state._envLandingAirSeconds=0
  end
  return state._envWorldDamageEnabled and airborne>=0.12 and count>=2
    and normalZ>=0.72 and peak>=4.5 and peak or 0
end

-- World contact rows are collision-authoritative; wheel-only landing events
-- never enter the panel damage sensor path.
function M.wheelLandingShock(state)
  local speed,impulse=state._envWheelLandingSpeed or 0,state._envWheelLandingImpulseNs or 0
  if speed<4.5 or impulse<1800 then return nil end
  for i=1,#(state._envWorldDamageContacts or {}) do
    local row=state._envWorldDamageContacts[i]
    if row[6]>0 and row[6]>math.sqrt(row[4]^2+row[5]^2+row[6]^2)*0.7 then
      return nil -- a simultaneous chassis/floor crash is not wheel-only
    end
  end
  return impulse,speed
end

end -- Wheel-only landing damage detectors are manual GELua-only.

if not isVehicleHost then
-- World-anchored smooth noise: no RNG calls, per-frame new tables, or idle jitter.
-- The wheel slot salt prevents identical samples at coincident wheel positions.
local function sinkHash(x,y,salt)
  local n=bxor(x*1973,y*9277,salt*26699)
  n=bxor(n,lshift(n,13))
  n=bxor(n,rshift(n,17))
  n=bxor(n,lshift(n,5))
  return band(n,0x7fffffff)/2147483647
end
local function sinkNoise(x,y,salt)
  local ix,iy=floor(x),floor(y)
  local fx,fy=x-ix,y-iy
  fx=fx*fx*(3-2*fx)
  fy=fy*fy*(3-2*fy)
  local a=sinkHash(ix,iy,salt)
  local b=sinkHash(ix+1,iy,salt)
  local c=sinkHash(ix,iy+1,salt)
  local d=sinkHash(ix+1,iy+1,salt)
  return (a+(b-a)*fx)*(1-fy)+(c+(d-c)*fx)*fy
end

function M.applySurfaceUnevenness(state,contacts,gtaDt)
  local depths=state.surfaceSinkDepths
  local spacing=tuningValue(state,'surfaceSinkSpacingM')
  local blend=min(1,gtaDt*0.22)
  for i=1,(state._envWheelCount or 4) do
    local c=contacts[i]
    if c then
      c.rawCompression=c.compression
      local key=c.hit and c.normal and c.normal.z>0.45 and surfaceTypes.sinkKeys[c.surfaceId] or nil
      local amplitude=key and tuningValue(state,key) or 0
      if amplitude>0 and c.compression and c.strokeLengthM and c.strokeLengthM>0 then
        local p=c.point or state.pos
        local x,y
        if c.point then x,y=p.x,p.y
        else
          local rel=c.pointRel
          x,y=p.x+rel.x,p.y+rel.y
        end
        local coarse=sinkNoise(x/spacing,y/spacing,i)
        local fine=sinkNoise(x/(spacing*0.37),y/(spacing*0.37),i+11)
        local target=amplitude*(0.15+0.85*(coarse*0.65+fine*0.35))
        local smoothed=depths[i]+(target-depths[i])*blend
        depths[i]=smoothed
        c.surfaceSinkM=smoothed
        c.compression=min(1,c.compression+smoothed/c.strokeLengthM)
      else
        depths[i]=0
        c.surfaceSinkM=0
      end
    else
      depths[i]=0
    end
  end
end

end

function M.applyWheelContactStages(state,contacts,gtaDt)
  if not isVehicleHost then
    M.applySurfaceUnevenness(state,contacts,gtaDt)
    local wheelLandingSpeed=wheelLandingApproach(state,contacts,gtaDt)
    M.applySuspension(state,contacts,gtaDt)
    if wheelLandingSpeed>0 then
      local impulse=0
      for i=1,(state._envWheelCount or 4) do
        local c=contacts[i]
        if c and c.hit and c.compression and c.compression<1 then
          impulse=impulse+max(0,state.springLimits[i] or 0)*50
        end
      end
      if impulse>=1800 then
        state._envWheelLandingSpeed=wheelLandingSpeed
        state._envWheelLandingImpulseNs=impulse
      end
    end
  else
    M.applySuspension(state,contacts,gtaDt)
  end
  M.applyTiresAndDrivetrain(state, contacts, gtaDt)
  if not isVehicleHost then
    M.updateWheelTreadSpeeds(state,contacts,gtaDt)
    M.updateTireSlipAudio(state,contacts)
  end
end

function M.step(state, contacts, controls, gtaDt, lightGround, worldHits, groundPreIntegrate, rollRecoveryMode, buoyancyStep)
  local measure=state._envPhysicsMeasure
  local stages=measure and state._envPhysicsStages
  local measuredAt=stages and measure() or nil
  gtaDt = gtaDt or M.constants.GTA_TIME_STEP
  controls = controls or {}

  state._envTuning=tuningModels[state._envHandlingId] or tuningGlobal
  M.updateControls(state, controls.drive or 0, controls.brake or 0, controls.steer or 0, controls.handbrake, gtaDt)
  if measuredAt then local t=measure();stages.controls=(stages.controls or 0)+(t-measuredAt);measuredAt=t end

  -- Mirrors the important CPhysical::ProcessControl ordering before car-specific work.
  M.applyGravity(state, gtaDt)
  if measuredAt then local t=measure();stages.gravity=(stages.gravity or 0)+(t-measuredAt);measuredAt=t end
  M.applyAirResistance(state, gtaDt)
  if measuredAt then local t=measure();stages.air=(stages.air or 0)+(t-measuredAt);measuredAt=t end

  M.applyWheelContactStages(state,contacts,gtaDt)
  state._envTowLoad=nil
  if measuredAt then local t=measure();stages.suspension=(stages.suspension or 0)+(t-measuredAt);measuredAt=t end
  -- Solve wheel support before integration; an independent authored-COL
  -- ground pass below protects the chassis at any orientation.
  if lightGround then
    M.constrainLightTires(state,lightGround.wheels,lightGround.radii,
      lightGround.samples,lightGround.normal,gtaDt,lightGround.center)
  end
  -- V280: constraint before movement, using the verified GE world planes.
  -- Only an imminent crossing changes velocity; distant predicted contacts
  -- are retained without applying a force or artificial wall friction.
  if measuredAt then local t=measure();stages.groundPacket=(stages.groundPacket or 0)+(t-measuredAt);measuredAt=t end
  M.resolveChassisContacts(state,worldHits,gtaDt)
  if measuredAt then local t=measure();stages.world=(stages.world or 0)+(t-measuredAt);measuredAt=t end
  -- Manual GE ground prevention must run AFTER drivetrain, gravity, wheel,
  -- and wall impulses. Otherwise these stages can invalidate its speed bound.
  -- The pooled VLua path has its own ground data and does not use this hook.
  local groundBodySupport=0
  if isVehicleHost then
    if lightGround and lightGround.collision then
      groundBodySupport=M.constrainCOLGround(state,lightGround.collision,
        lightGround.samples,lightGround.normal,lightGround.center,gtaDt,lightGround.bodySamples)
      if stages then stages.preCOLContacts=(stages.preCOLContacts or 0)+groundBodySupport end
    end
  elseif groundPreIntegrate then
    groundBodySupport=groundPreIntegrate(false) or 0
  end
  if measuredAt then local t=measure();stages.groundPre=(stages.groundPre or 0)+(t-measuredAt);measuredAt=t end
  M.applyGroundRollRecovery(state,rollRecoveryMode,controls.steer,groundBodySupport,
    lightGround and lightGround.normal or state._envManualGroundNormal or ROLL_WORLD_UP,gtaDt)
  if measuredAt then local t=measure();stages.stabilization=(stages.stabilization or 0)+(t-measuredAt);measuredAt=t end
  if buoyancyStep then buoyancyStep(state,gtaDt) end
  M.integrate(state, gtaDt)
  if measuredAt then local t=measure();stages.integrate=(stages.integrate or 0)+(t-measuredAt);measuredAt=t end
end


-- Reintroduced fixed-world contact response (V189 manifold mathematics);
-- detection uses only converter-authored COL spheres, never generated shells.
-- Rigid chassis resting-contact solver, adapted from EnvPhys's manifold
-- principles to EnvTraffic's GTA-unit velocities and scalar turn inertia.
-- World queries own contact planes. This module alone owns contact impulses,
-- persistence, friction, and split positional correction.
local CONTACT_SLOP=0.018                 -- metres, avoids contact correction chatter
local CONTACT_LOST=0.012                 -- metres; reject phantom support above a surface
local CONTACT_CORRECTION=0.48           -- positional manifold correction, never impulse
local CONTACT_MAX_SHIFT=0.105           -- metres total translational correction per step
local CONTACT_WARM_SCALE=0.72
local CONTACT_FRICTION_STATIC=0.32
local CONTACT_FRICTION_DYNAMIC=0.22
local CONTACT_SLOW_TANGENT=0.012         -- GTA units, ~0.6 m/s
local CONTACT_IMPACT_THRESHOLD=0.085    -- GTA units, ~4.25 m/s
local CONTACT_RESTITUTION=0.055
local CONTACT_MAX_AGE=4                 -- ticks, bounded by the 10Hz GE oracle

-- V288: contact-response policy is defined in chassis coordinates, not
-- world Z. A belly scrape stays a belly scrape while the car pitches up a
-- halfpipe or rolls onto its side. This does NOT weaken normal collision
-- constraints: only restitution and friction vary with the local feature.
-- No allocations on the normal, non-recording physics path.
local function chassisContactPolicy(state,c,nx,ny,nz)
  local r,f,u=state.right,state.forward,state.up
  local localNX=nx*r.x+ny*r.y+nz*r.z
  local localNY=nx*f.x+ny*f.y+nz*f.z
  local localNZ=nx*u.x+ny*u.y+nz*u.z
  local relativeZ=c.lz-(state.centreOfMass and state.centreOfMass.z or 0)
  -- Projectiles keep the identical underside/roof/side classification and
  -- constraint solver, but expose their material restitution as an override.
  -- Vehicle bodies without the field retain their original coefficients.
  local projectileBounce=state._envContactRestitution
  -- Optional material friction for shared-solver projectile bodies. Normal
  -- cars retain their existing underside, side, and roof coefficients.
  local projectileFriction=state._envContactFriction
  local function friction(baseStatic,baseDynamic)
    if projectileFriction==nil then return baseStatic,baseDynamic end
    return projectileFriction,projectileFriction*0.85
  end
  -- Upward pressure against a low chassis point: bottom-out / belly slide.
  -- Front/side contact normals and higher body points remain impact contacts.
  if localNZ>0.42 and localNZ>abs(localNX)*0.70 and
     localNZ>abs(localNY)*0.70 and relativeZ<0.65 then
    local muS,muD=friction(CONTACT_FRICTION_STATIC,CONTACT_FRICTION_DYNAMIC)
    return 'underside',muS,muD,projectileBounce or 0,localNX,localNY,localNZ
  end
  -- Roof contact may still resist sliding while inverted. The test is
  -- relative to the car, never to gravity or the global up axis.
  if localNZ< -0.45 and relativeZ>0.35 then
    local muS,muD=friction(CONTACT_FRICTION_STATIC,CONTACT_FRICTION_DYNAMIC)
    return 'roof',muS,muD,
      projectileBounce or CONTACT_RESTITUTION,localNX,localNY,localNZ
  end
  -- Name the impact side using the authored anchor rather than world axes.
  -- For narrow corners, the contact position takes precedence over the
  -- incoming surface normal, so a front-corner scrape remains a front hit.
  local relativeX=c.lx-(state.centreOfMass and state.centreOfMass.x or 0)
  local relativeY=c.ly-(state.centreOfMass and state.centreOfMass.y or 0)
  local region
  if abs(relativeY)>0.45 and abs(relativeY)>=abs(relativeX)*1.15 then
    region=relativeY>0 and 'front' or 'rear'
  elseif abs(relativeX)>0.30 then
    region=relativeX>0 and 'right' or 'left'
  elseif abs(localNY)>abs(localNX) then
    region=localNY<0 and 'front' or 'rear'
  else
    region=localNX<0 and 'right' or 'left'
  end
  local muS,muD=friction(CONTACT_FRICTION_STATIC,CONTACT_FRICTION_DYNAMIC)
  return region,muS,muD,projectileBounce or CONTACT_RESTITUTION,
    localNX,localNY,localNZ
end

function M.clearChassisContacts(state)
  state.chassisManifold=nil
end

local function applyContactImpulse(state,rx,ry,rz,ix,iy,iz)
  local v,t=state.moveSpeed,state.turnSpeed
  local im=1/state.mass
  local it=1/state.turnMass
  v.x=v.x+ix*im;v.y=v.y+iy*im;v.z=v.z+iz*im
  t.x=t.x+(ry*iz-rz*iy)*it
  t.y=t.y+(rz*ix-rx*iz)*it
  t.z=t.z+(rx*iy-ry*ix)*it
  local trace=state._envTaxiRollTrace
  if trace then
    local f,u=state.forward,state.up
    local tx,ty,tz=ry*iz-rz*iy,rz*ix-rx*iz,rx*iy-ry*ix
    local row=trace.chassisImpulses
    if #row<48 then
      row[#row+1]={armFromCOM={rx,ry,rz},impulse={ix,iy,iz},
        rollTorque=tx*f.x+ty*f.y+tz*f.z,
        yawTorque=tx*u.x+ty*u.y+tz*u.z,
        rollRateDeltaRadS=(tx*f.x+ty*f.y+tz*f.z)*50*it,
        yawRateDeltaRadS=(tx*u.x+ty*u.y+tz*u.z)*50*it}
    else
      trace.truncatedChassisImpulses=(trace.truncatedChassisImpulses or 0)+1
    end
  end
end

local function pointVelocity(state,rx,ry,rz)
  local v,t=state.moveSpeed,state.turnSpeed
  return v.x+t.y*rz-t.z*ry,v.y+t.z*rx-t.x*rz,v.z+t.x*ry-t.y*rx
end

local function effectiveInverseMass(state,rx,ry,rz,nx,ny,nz)
  local cx=ry*nz-rz*ny
  local cy=rz*nx-rx*nz
  local cz=rx*ny-ry*nx
  return 1/state.mass+(cx*cx+cy*cy+cz*cz)/state.turnMass
end

local function refreshManifold(state,hits)
  local old=state.chassisManifold
  if #hits==0 then state.chassisManifold=nil;return end
  -- Two per-car buffers preserve last-tick warm-start points while the next
  -- manifold is refreshed. A single in-place point list would overwrite the
  -- impulse history we must compare against.
  local buffers=state._chassisManifoldBuffers
  if not buffers then
    buffers={{points={},spare={}},{points={},spare={}}}
    state._chassisManifoldBuffers=buffers
  end
  local nextManifold=old==buffers[1] and buffers[2] or buffers[1]
  local prev=old and old.points
  local points,spare=nextManifold.points,nextManifold.spare
  local count=0
  for i=1,#hits do
    local h=hits[i]
    local nx,ny,nz=h[1],h[2],h[3]
    local nl=nx*nx+ny*ny+nz*nz
    if nl>0.90 and nl<1.10 then
      count=count+1
      local p=points[count]
      if not p then
        local n=#spare
        p=spare[n] or {}
        if n>0 then spare[n]=nil end
        points[count]=p
      end
      p.nx,p.ny,p.nz=nx,ny,nz
      p.lx,p.ly,p.lz,p.plane=h[8],h[9],h[10],h[11]
      p.jn,p.jx,p.jy,p.jz=0,0,0,0
      if prev then
        for j=1,#prev do
          local q=prev[j]
          local ax,ay,az=p.lx-q.lx,p.ly-q.ly,p.lz-q.lz
          if ax*ax+ay*ay+az*az<0.09 and nx*q.nx+ny*q.ny+nz*q.nz>0.98
            and abs(p.plane-q.plane)<0.06 then
            p.jn=q.jn*CONTACT_WARM_SCALE
            p.jx=q.jx*CONTACT_WARM_SCALE
            p.jy=q.jy*CONTACT_WARM_SCALE
            p.jz=q.jz*CONTACT_WARM_SCALE
            break
          end
        end
      end
    end
  end
  for i=#points,count+1,-1 do
    spare[#spare+1]=points[i]
    points[i]=nil
  end
  if count==0 then state.chassisManifold=nil
  else
    nextManifold.age=0
    state.chassisManifold=nextManifold
  end
end

-- Called on EVERY physics step. Only a non-nil hits packet replaces world
-- contacts; nil means "no new engine sample", not "there is no contact".
function M.resolveChassisContacts(state,hits,gtaDt)
  local trace=state._envWorldTrace
  local pre=trace and {state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50,
    state.turnSpeed.x*50,state.turnSpeed.y*50,state.turnSpeed.z*50,
    state.pos.x,state.pos.y,state.pos.z} or nil
  if hits~=nil then refreshManifold(state,hits) end
  local manifold=state.chassisManifold
  if not manifold then
    if trace then trace('wall_manifold',{source=hits~=nil and 'new_packet' or 'cached',status='empty'}) end
    return 0
  end
  manifold.age=manifold.age+1
  if manifold.age>CONTACT_MAX_AGE then
    if trace then trace('wall_manifold',{status='expired',age=manifold.age,limit=CONTACT_MAX_AGE}) end
    state.chassisManifold=nil;return 0
  end
  gtaDt=gtaDt or M.constants.GTA_TIME_STEP
  local com=state.centreOfMass
  local r,f,u=state.right,state.forward,state.up
  local cx=r.x*com.x+f.x*com.y+u.x*com.z
  local cy=r.y*com.x+f.y*com.y+u.y*com.z
  local cz=r.z*com.x+f.z*com.y+u.z*com.z
  local p=state.pos
  local points=manifold.points
  local active=0
  local pending=false
  for i=1,#points do
    local c=points[i]
    local ax=(r.x*c.lx+f.x*c.ly)+u.x*c.lz
    local ay=(r.y*c.lx+f.y*c.ly)+u.y*c.lz
    local az=(r.z*c.lx+f.z*c.ly)+u.z*c.lz
    local wx,wy,wz=p.x+ax,p.y+ay,p.z+az
    local depth=c.plane-(c.nx*wx+c.ny*wy+c.nz*wz)
    c.depth=depth
    c.rx,c.ry,c.rz=ax-cx,ay-cy,az-cz
    c.contactRegion,c.staticMu,c.dynamicMu,c.restitution,
      c.localNX,c.localNY,c.localNZ=chassisContactPolicy(state,c,c.nx,c.ny,c.nz)
    -- A resting contact must remain at the actual surface. The old solver warm-started
    -- impulse support for anchors already above it, which could suspend cars.
    local vx,vy,vz=pointVelocity(state,c.rx,c.ry,c.rz)
    local normalSpeed=vx*c.nx+vy*c.ny+vz*c.nz
    -- The next integration must not cross the wall. Speculative normal
    -- contact activates only within one physics step of arrival, with no
    -- artificial restitution or friction while still separated.
    local crossing=depth<0 and normalSpeed< -0.002
      and depth-normalSpeed*gtaDt>=-CONTACT_SLOP
    c.speculative=depth< -CONTACT_LOST and crossing
    c.active=(depth>=-CONTACT_LOST and (depth>=0 or normalSpeed< -0.002)) or crossing
    if state._envWorldDamageEnabled or state._envWorldSoundEnabled then
      c._damageClosingSpeed=c.active and max(0,-normalSpeed) or 0
      c._damageInitialNormal=c.jn
    end
    if c.active then
      -- A speculative approach may inherit yesterday's friction from a
      -- coincident anchor. Clear it before warm-start so an early wall plane
      -- cannot slow motion parallel to that plane.
      if c.speculative then c.jx,c.jy,c.jz=0,0,0 end
      active=active+1
    else
      c.jn,c.jx,c.jy,c.jz=0,0,0,0
      if depth<0 and normalSpeed< -0.002 and depth-normalSpeed*gtaDt*3>=-CONTACT_SLOP then
        pending=true
      end
    end
  end
  if active==0 then
    if trace then
      local rejected={}
      for i=1,#points do local c=points[i]
        local vx,vy,vz=pointVelocity(state,c.rx,c.ry,c.rz)
        rejected[i]={depthM=c.depth,normalSpeedMps=(vx*c.nx+vy*c.ny+vz*c.nz)*50,
          localPoint={c.lx,c.ly,c.lz}} end
      trace('wall_manifold',{status=pending and 'approaching_pending' or 'inactive_cleared',
        age=manifold.age,points=rejected})
    end
    if not pending then state.chassisManifold=nil end
    return 0
  end

  -- EnvPhys-style sequential impulses: warm start once per simulation step,
  -- solve normal support and Coulomb friction as separate constraints.
  for i=1,#points do
    local c=points[i]
    if c.active and (c.jn>0 or c.jx~=0 or c.jy~=0 or c.jz~=0) then
      applyContactImpulse(state,c.rx,c.ry,c.rz,
        c.nx*c.jn+c.jx,c.ny*c.jn+c.jy,c.nz*c.jn+c.jz)
    end
  end
  for iter=1,3 do
    for i=1,#points do
      local c=points[i]
      if c.active then
        local nx,ny,nz=c.nx,c.ny,c.nz
        local rx,ry,rz=c.rx,c.ry,c.rz
        local vx,vy,vz=pointVelocity(state,rx,ry,rz)
        local vn=vx*nx+vy*ny+vz*nz
        local desired
        if c.speculative then
          -- Ordinary vehicle contacts stop at a predicted collision plane.
          -- A restitution-enabled physical projectile instead resolves the
          -- imminent crossing as an actual impact using the very same
          -- manifold normal impulse, before its small hull tunnels through.
          -- No projectile-specific floor response is computed elsewhere.
          if state._envContactRestitution and c.restitution>0 then
            desired=-vn*c.restitution
          else
            desired=c.depth/gtaDt
          end
        else
          desired=vn < -CONTACT_IMPACT_THRESHOLD and -vn*c.restitution or 0
        end
        local k=effectiveInverseMass(state,rx,ry,rz,nx,ny,nz)
        local old=c.jn
        c.jn=max(0,old+(desired-vn)/k)
        local delta=c.jn-old
        if delta~=0 then applyContactImpulse(state,rx,ry,rz,nx*delta,ny*delta,nz*delta) end
        vx,vy,vz=pointVelocity(state,rx,ry,rz)
        local normalSpeed=vx*nx+vy*ny+vz*nz
        local tx,ty,tz=vx-nx*normalSpeed,vy-ny*normalSpeed,vz-nz*normalSpeed
        local speed=sqrt(tx*tx+ty*ty+tz*tz)
        if speed>1e-10 and not c.speculative then
          local tangentX,tangentY,tangentZ=tx/speed,ty/speed,tz/speed
          local kt=effectiveInverseMass(state,rx,ry,rz,tangentX,tangentY,tangentZ)
          local dj=-speed/kt
          local jx=c.jx+tangentX*dj
          local jy=c.jy+tangentY*dj
          local jz=c.jz+tangentZ*dj
          -- The same material friction applies to all chassis faces.
          local mu=speed<CONTACT_SLOW_TANGENT and c.staticMu or c.dynamicMu
          local cap=mu*c.jn
          local magnitude=sqrt(jx*jx+jy*jy+jz*jz)
          if magnitude>cap and magnitude>0 then
            local factor=cap/magnitude
            jx,jy,jz=jx*factor,jy*factor,jz*factor
          end
          local fx,fy,fz=jx-c.jx,jy-c.jy,jz-c.jz
          c.jx,c.jy,c.jz=jx,jy,jz
          if fx~=0 or fy~=0 or fz~=0 then applyContactImpulse(state,rx,ry,rz,fx,fy,fz) end
        end
      end
    end
  end

  if state._envWorldDamageEnabled or state._envWorldSoundEnabled then
    for i=1,#points do
      local c=points[i]
      if c.active and (c._damageClosingSpeed or 0)>=0.028 then
        local delivered=c.jn-(c._damageInitialNormal or 0)
        if delivered>0 then
          local ax=r.x*c.lx+f.x*c.ly+u.x*c.lz
          local ay=r.y*c.lx+f.y*c.ly+u.y*c.lz
          local az=r.z*c.lx+f.z*c.ly+u.z*c.lz
          recordWorldDamage(state,p.x+ax,p.y+ay,p.z+az,c.nx,c.ny,c.nz,
            delivered,c._damageClosingSpeed,c.contactRegion=='underside')
        end
      end
    end
  end

  -- XPBD-style split projection over separated manifold anchors. A single
  -- deepest-point correction allows the other roof corners to sink at 20 Hz;
  -- projecting all active anchors distributes the required support while the
  -- angular Jacobian lets side-resting vehicles pivot around an edge.
  local budget=CONTACT_MAX_SHIFT
  local angularBudget=0.047
  for pass=1,2 do
    for i=1,#points do
      local c=points[i]
      if c.active and budget>1e-6 then
        local lx,ly,lz=c.lx,c.ly,c.lz
        local ax=r.x*lx+f.x*ly+u.x*lz
        local ay=r.y*lx+f.y*ly+u.y*lz
        local az=r.z*lx+f.z*ly+u.z*lz
        local depth=c.plane-(c.nx*(p.x+ax)+c.ny*(p.y+ay)+c.nz*(p.z+az))
        if depth>CONTACT_SLOP then
          local nx,ny,nz=c.nx,c.ny,c.nz
          local comx=r.x*com.x+f.x*com.y+u.x*com.z
          local comy=r.y*com.x+f.y*com.y+u.y*com.z
          local comz=r.z*com.x+f.z*com.y+u.z*com.z
          local rx,ry,rz=ax-comx,ay-comy,az-comz
          local k=effectiveInverseMass(state,rx,ry,rz,nx,ny,nz)
          local desired=min((depth-CONTACT_SLOP)*CONTACT_CORRECTION,0.05)
          local lambda=desired/k
          local tx=nx*lambda/state.mass
          local ty=ny*lambda/state.mass
          local tz=nz*lambda/state.mass
          local translation=sqrt(tx*tx+ty*ty+tz*tz)
          if translation>budget then
            local factor=budget/translation
            tx,ty,tz=tx*factor,ty*factor,tz*factor
            lambda=lambda*factor
            translation=budget
          end
          budget=budget-translation
          local wx=(ry*nz-rz*ny)*lambda/state.turnMass
          local wy=(rz*nx-rx*nz)*lambda/state.turnMass
          local wz=(rx*ny-ry*nx)*lambda/state.turnMass
          local angle=sqrt(wx*wx+wy*wy+wz*wz)
          if angle>angularBudget then
            local factor=angularBudget/angle
            wx,wy,wz=wx*factor,wy*factor,wz*factor
            angle=angularBudget
          end
          angularBudget=angularBudget-angle
          p.x=p.x+tx-wy*comz+wz*comy
          p.y=p.y+ty-wz*comx+wx*comz
          p.z=p.z+tz-wx*comy+wy*comx
          if angle>0 then
            local function rotate(v)
              local x,y,z=v.x,v.y,v.z
              v.x=x+wy*z-wz*y
              v.y=y+wz*x-wx*z
              v.z=z+wx*y-wy*x
            end
            rotate(r);rotate(f);rotate(u)
            reorthogonalize(state)
          end
        end
      end
    end
  end
  -- Shared contact-scoped rolling resistance: only genuinely supported
  -- upward-facing contacts, never speculative approaches or midair flight.
  -- This is separate from Coulomb sliding friction, which cannot dissipate
  -- ideal rolling by itself. Opt-in via rigid-body material state only.
  local rollingRate=state._envContactRollingResistance
  if rollingRate and rollingRate>0 then
    local supportNX,supportNY,supportNZ,supportCount=0,0,0,0
    for i=1,#points do
      local c=points[i]
      if c.active and not c.speculative and c.depth>=-CONTACT_LOST
        and c.nz>0.58 and c.jn>0 then
        supportNX=supportNX+c.nx
        supportNY=supportNY+c.ny
        supportNZ=supportNZ+c.nz
        supportCount=supportCount+1
      end
    end
    if supportCount>0 then
      local nx,ny,nz=supportNX/supportCount,supportNY/supportCount,supportNZ/supportCount
      local norm=sqrt(nx*nx+ny*ny+nz*nz)
      if norm>0.001 then
        nx,ny,nz=nx/norm,ny/norm,nz/norm
        local factor=math.exp(-rollingRate*max(0,gtaDt)/50)
        local v=state.moveSpeed
        local vn=v.x*nx+v.y*ny+v.z*nz
        v.x=nx*vn+(v.x-nx*vn)*factor
        v.y=ny*vn+(v.y-ny*vn)*factor
        v.z=nz*vn+(v.z-nz*vn)*factor
        local t=state.turnSpeed
        t.x,t.y,t.z=t.x*factor,t.y*factor,t.z*factor
      end
    end
  end
  if trace then
    local detail={status='solved' ,age=manifold.age,active=active,pending=pending,
      receivedHits=hits and #hits,source=hits~=nil and 'new_packet' or 'cached',
      positionBeforeM={pre[7],pre[8],pre[9]},
      velocityBeforeMps={pre[1],pre[2],pre[3]},angularBeforeRadS={pre[4],pre[5],pre[6]},
      positionAfterM={p.x,p.y,p.z},
      velocityAfterMps={state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50},
      forwardSpeedBeforeMps=pre[1]*f.x+pre[2]*f.y+pre[3]*f.z,
      forwardSpeedAfterMps=(state.moveSpeed.x*f.x+state.moveSpeed.y*f.y+state.moveSpeed.z*f.z)*50,
      forwardVelocityChangeMps=(state.moveSpeed.x*f.x+state.moveSpeed.y*f.y+state.moveSpeed.z*f.z)*50-
        (pre[1]*f.x+pre[2]*f.y+pre[3]*f.z),
      angularAfterRadS={state.turnSpeed.x*50,state.turnSpeed.y*50,state.turnSpeed.z*50},
      shiftBudgetRemainingM=budget,angularBudgetRemainingRad=angularBudget,points={}}
    for i=1,#points do
      local c=points[i]
      local vx,vy,vz=pointVelocity(state,c.rx,c.ry,c.rz)
      local vn=vx*c.nx+vy*c.ny+vz*c.nz
      local tangential=sqrt(max(0,vx*vx+vy*vy+vz*vz-vn*vn))
      detail.points[i]={active=c.active,speculative=c.speculative,
        localPoint={c.lx,c.ly,c.lz},normal={c.nx,c.ny,c.nz},
        depthM=c.depth,plane=c.plane,normalImpulseGTA=c.jn,
        frictionImpulseGTA={c.jx,c.jy,c.jz},
        contactRegion=c.contactRegion,
        localNormal={c.localNX,c.localNY,c.localNZ},
        localVelocityMps={
          (vx*r.x+vy*r.y+vz*r.z)*50,
          (vx*f.x+vy*f.y+vz*f.z)*50,
          (vx*u.x+vy*u.y+vz*u.z)*50},
        closingSpeedMps=max(0,-vn*50),
        tangentialSpeedMps=tangential*50,
        frictionCoefficient=(c.speculative and 0 or (tangential<CONTACT_SLOW_TANGENT and c.staticMu or c.dynamicMu))}
    end
    trace('wall_manifold',detail)
  end
  return active
end


function M.speedKmh(state)
  -- state.moveSpeed is GTA internal world-units per 1/50 s.
  return V.len(state.moveSpeed) * 50 * 3.6
end


-- Ground-only steering-torque rollover recovery shared by GE and VLua.
-- No direct basis/position writes; body contact must remain present for several ticks.
local ROLL_START_DOT=cos(rad(60))
local ROLL_RELEASE_DOT=cos(rad(23))
local ROLL_GROUND_DWELL=0.18
local ROLL_MIN_SIDE=0.12
function M.applyGroundRollRecovery(state,mode,steer,bodySupport,normal,gtaDt)
  if not state or not mode then return false end
  local up,right,forward=state.up,state.right,state.forward
  local nx,ny,nz=0,0,1
  if normal and normal.z and normal.z>=0.55 then
    local len=sqrt(normal.x*normal.x+normal.y*normal.y+normal.z*normal.z)
    if len>0.9 then nx,ny,nz=normal.x/len,normal.y/len,normal.z/len end
  else
    state._groundRollDwell=0;state._groundRollActive=false
    return false
  end
  local wheels=state.numContactWheels or 0
  local v=state.moveSpeed
  -- Body support is an actual near-contact from the authored COL floor solver.
  -- The speed gate excludes sliding crashes and active tumble-to-ground impacts.
  if (bodySupport or 0)<1 or wheels>=3 or
      (v.x*v.x+v.y*v.y+v.z*v.z)>0.01 then
    state._groundRollDwell=0;state._groundRollActive=false
    return false
  end
  local dot=clamp(up.x*nx+up.y*ny+up.z*nz,-1,1)
  if dot>=ROLL_RELEASE_DOT then
    state._groundRollDwell=0;state._groundRollActive=false
    return false
  end
  if not state._groundRollActive and dot>ROLL_START_DOT then
    state._groundRollDwell=0
    return false
  end
  local dt=clamp((tonumber(gtaDt) or M.constants.GTA_TIME_STEP)/50,0,0.1)
  state._groundRollDwell=min(0.5,(state._groundRollDwell or 0)+dt)
  if state._groundRollDwell<ROLL_GROUND_DWELL then return false end
  state._groundRollActive=true
  local direction,magnitude
  if mode=='steer' then
    local input=clamp(tonumber(steer) or 0,-1,1)
    magnitude=abs(input)
    if magnitude<0.12 then return false end
    direction=input>0 and 1 or -1
  elseif mode=='auto' then
    local side=right.x*nx+right.y*ny+right.z*nz
    if abs(side)>=ROLL_MIN_SIDE then
      direction=side>0 and 1 or -1
      state._groundRollDirection=direction
    else
      direction=state._groundRollDirection or 1
    end
    magnitude=1
  else return false end
  -- Rate feedback limits sustained roll speed while allowing impacts and the
  -- authored chassis contact solver to oppose the attempted movement.
  local angle=math.acos(dot)
  local targetRate=direction*min((mode=='steer' and 1.15 or 0.95)*magnitude,
    max(0,(angle-rad(18))*1.35)*magnitude)
  local t=state.turnSpeed
  local currentRate=(t.x*forward.x+t.y*forward.y+t.z*forward.z)*50
  local accel=(mode=='steer' and 8.0 or 6.0)*magnitude
  local deltaRate=clamp(targetRate-currentRate,-accel*dt,accel*dt)
  if abs(deltaRate)<1e-8 then return false end
  local com=state.centreOfMass
  local scratch=state._groundRollForceScratch
  if not scratch then scratch={point=V.new(),force=V.new()};state._groundRollForceScratch=scratch end
  local point,force=scratch.point,scratch.force
  point.x=right.x+right.x*com.x+forward.x*com.y+up.x*com.z
  point.y=right.y+right.y*com.x+forward.y*com.y+up.y*com.z
  point.z=right.z+right.z*com.x+forward.z*com.y+up.z*com.z
  local forceSize=-state.turnMass*deltaRate/50
  force.x,force.y,force.z=up.x*forceSize,up.y*forceSize,up.z*forceSize
  M.applyTurnForce(state,force,point)
  return true
end
-- Isolated full-throttle prediction on level asphalt, with equal static wheel load.
-- No scene queries, live-state mutation, chassis rotation or presentation work.
if not isVehicleHost then
function M.estimateStraightLinePerformance(source)
  local h=source.handling
  local state=M.newState(h,V.new(),V.new(0,1,0),V.new(0,0,1))
  state._envHandlingId=source._envHandlingId
  state._envTuning=tuningModels[state._envHandlingId] or tuningGlobal
  state._envWheelCount=source._envWheelCount
  state._envTankRearSteer=source._envTankRearSteer
  local contacts={}
  local spring=h.suspensionForce*tuningValue(state,'springMultiplier')*tuningValue(state,'springConversion')
  if spring<=0 then return nil,'No suspension support' end
  for i=1,(state._envWheelCount or 4) do
    local front=i==M.WHEEL_FL or i==M.WHEEL_FR
    local bias=front and h.suspensionBias or 1-h.suspensionBias
    -- Static gravity / four, with the same axle bias as applySuspension.
    local compression=bias>0 and 1-min(1,0.002/(spring*bias)) or 0
    contacts[i]={hit=true,normal=state.up,pointRel=state.centreOfMass,
      compression=compression,contactSpeed=V.new(),surfaceId=1}
    state.wheelStates[i]=M.WHEEL_STATE_NORMAL
  end
  local dt=1/M.constants.GTA_REFERENCE_FPS
  local gtaDt=M.constants.GTA_TIME_STEP
  local t,x,v=0,0,0
  local t60,t100,t8
  for i=1,120*M.constants.GTA_REFERENCE_FPS do
    M.updateControls(state,1,0,0,false,gtaDt)
    M.applyAirResistance(state,gtaDt)
    M.applyTiresAndDrivetrain(state,contacts,gtaDt)
    local nextV=state.moveSpeed.y*50
    local nextX=x+nextV*dt
    if nextV~=nextV or abs(nextV)==math.huge then return nil,'Nonfinite simulated speed' end
    if not t60 and nextV>=26.8224 then t60=t+dt*(26.8224-v)/(nextV-v) end
    if not t100 and nextV>=100/3.6 then t100=t+dt*(100/3.6-v)/(nextV-v) end
    if not t8 and nextX>=201.168 then t8=t+dt*(201.168-x)/(nextX-x) end
    if nextX>=402.336 then
      local f=(402.336-x)/(nextX-x)
      return {handling=h.name,time_1_4=t+dt*f,time_60=t60,time_100=t100,
        time_1_8=t8,velAt_1_4=v+(nextV-v)*f,steps=i}
    end
    t,x,v=t+dt,nextX,nextV
  end
  return nil,'Quarter mile not reached within 120 simulated seconds'
end
end
return M
end
