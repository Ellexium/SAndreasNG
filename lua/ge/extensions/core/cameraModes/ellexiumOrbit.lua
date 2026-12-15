-- This Source Code Form is subject to the terms of the bCDDL, v. 1.1.
-- If a copy of the bCDDL was not distributed with this
-- file, You can obtain one at http://beamng.com/bCDDL-1.1.txt

-- ELLEXIUM ORBIT CAMERA
-- Custom orbit-style camera that does not depend on BeamNG's stock "orbit" camera config injection.



local collision = require('core/cameraModes/collision')
local motionFollow = require('ellexiumOrbitModules/motionFollow')
local targetAuthority = require('ellexiumOrbitModules/targetAuthority')

local trailerMovement = require('ellexiumOrbitModules/trailerMovement')
local memory = require('ellexiumOrbitModules/memory')
local util = require('ellexiumOrbitModules/util')
local orbitSettings = require('ellexiumOrbitModules/settings')
local rollNudge = require('ellexiumOrbitModules/rollNudge')
local orbitCommands = require('ellexiumOrbitModules/commands')

-- Diagnostic build: capture the persisted order before native camera construction.
log('I','EllexiumOrbit.CameraOrder','MODULE_LOAD saved='..tostring(settings.getValue('cameraConfig')))

local C = {}
C.__index = C

local vecY = vec3(0, 1, 0)
local vecZ = vec3(0, 0, 1)

local ref, left, back = vec3(), vec3(), vec3()
local center = vec3()
local forwardDir, leftDir, upDir = vec3(), vec3(), vec3()
local flatForwardDir = vec3()
local pitchAwareForwardDir = vec3()
local bboxOffsetWorld = vec3()
local targetPos, calculatedCamPos, camPos = vec3(), vec3(), vec3()
local trailerAimTargetOffset = vec3()
local trailerAimTargetPos = vec3()
local focusOffset = vec3()
local cameraRightDir, cameraUpDir, cameraSideOffset = vec3(), vec3(), vec3()
local targetSideOffset, camSideOffset = vec3(), vec3()
local shakeOffset = vec3()
local shakeTargetOffset = vec3()
local cleanAimDir = vec3()
local actualCameraOffsetDir = vec3()

local resultRot = quat()
local tempQuat = quat()
local bbCenter = vec3()

local orbitScratch = {
  vecY = vecY,
  vecZ = vecZ,

  center = center,
  forwardDir = forwardDir,
  leftDir = leftDir,
  upDir = upDir,
  flatForwardDir = flatForwardDir,
  pitchAwareForwardDir = pitchAwareForwardDir,

  bboxOffsetWorld = bboxOffsetWorld,

  targetPos = targetPos,
  calculatedCamPos = calculatedCamPos,
  camPos = camPos,

  trailerAimTargetOffset = trailerAimTargetOffset,
  trailerAimTargetPos = trailerAimTargetPos,
  focusOffset = focusOffset,

  cameraRightDir = cameraRightDir,
  cameraUpDir = cameraUpDir,
  cameraSideOffset = cameraSideOffset,

  targetSideOffset = targetSideOffset,
  camSideOffset = camSideOffset,

  shakeOffset = shakeOffset,
  shakeTargetOffset = shakeTargetOffset,

  cleanAimDir = cleanAimDir,
  actualCameraOffsetDir = actualCameraOffsetDir,

  resultRot = resultRot
}
local activeEllexiumOrbitInstance = nil
local ellexiumOrbitRefreshRequested = false
local ellexiumOrbitResetAfterRefreshRequested = false
-- Only the explicitly transferred main-view pose survives a native camera cache rebuild.
local mainHandoff, handoffSerial = nil, 0

local safeNumber = util.safeNumber
local safeBool = util.safeBool
local length2 = util.length2
local signedUnit = util.signedUnit
local makeIdSet = util.makeIdSet


-- Optional EnvTraffic ProceduralMesh target support.
-- This camera remains a normal Ellexium camera mode. EnvTraffic is not required.
-- If its tiny target callback exists and is active, this instance temporarily
-- substitutes the procedural car for the JBeam vehicle passed by BeamNG.
-- The public capability is exposed by extensions.ellexiumOrbitCommands.


local envTrafficProxy = { jbeam = "envTrafficProceduralAdmiral" }
local envTrafficOobb = {}
local envTrafficTarget = nil

local envPos = vec3()
local envVel = vec3()
local envForward = vec3(0,1,0)
local envRight = vec3(1,0,0)
local envUp = vec3(0,0,1)
local envCenter = vec3()
local envHalf = vec3(1.02,2.19,0.70)

local function copyTargetVec(dst,src,dx,dy,dz)
  src=type(src)=="table" and src or {}
  dst:set(
    safeNumber(src.x,dx or 0),
    safeNumber(src.y,dy or 0),
    safeNumber(src.z,dz or 0)
  )
  return dst
end

local function readEnvTrafficTarget(player, vehicleId)
  local fn=_G and _G.envTrafficGetProceduralCameraTarget or nil
  if type(fn)~="function" then return nil end

  local ok,target=pcall(fn,player,vehicleId)
  if not ok or type(target)~="table" or target.active~=true then return nil end
  if type(target.pos)~="table" or type(target.forward)~="table"
      or type(target.right)~="table" or type(target.up)~="table" then
    return nil
  end

  return target
end

local function prepareEnvTrafficTarget(target)
  envTrafficTarget=target

  copyTargetVec(envPos,target.pos,0,0,0)
  copyTargetVec(envVel,target.vel,0,0,0)
  copyTargetVec(envForward,target.forward,0,1,0)
  copyTargetVec(envRight,target.right,1,0,0)
  copyTargetVec(envUp,target.up,0,0,1)

  if envForward:squaredLength()<0.000001 then envForward:set(0,1,0) else envForward:normalize() end
  if envRight:squaredLength()<0.000001 then envRight:set(1,0,0) else envRight:normalize() end
  if envUp:squaredLength()<0.000001 then envUp:set(0,0,1) else envUp:normalize() end

  local width=math.max(safeNumber(target.width,2.04),0.1)
  local length=math.max(safeNumber(target.length,4.38),0.1)
  local height=math.max(safeNumber(target.height,1.40),0.1)
  envHalf:set(width*0.5,length*0.5,height*0.5)

  envCenter:set(envUp)
  envCenter:setScaled(safeNumber(target.centerHeight,0.35))
  envCenter:setAdd(envPos)

  envTrafficProxy.jbeam=tostring(target.jbeam or "envTrafficProceduralAdmiral")
  return envTrafficProxy
end

function envTrafficOobb:getCenter()
  return vec3(envCenter)
end

function envTrafficOobb:getHalfExtents()
  return vec3(envHalf)
end

function envTrafficOobb:getAxis(index)
  if index==0 then return vec3(envRight) end
  if index==1 then return vec3(envForward) end
  return vec3(envUp)
end

function envTrafficProxy:getID() return -28028 end
function envTrafficProxy:getId() return -28028 end
function envTrafficProxy:getPosition() return vec3(envPos) end
function envTrafficProxy:getSpawnWorldOOBB() return envTrafficOobb end

function envTrafficProxy:getSpawnWorldOOBBRearPoint()
  return envCenter-envForward*envHalf.y
end

function envTrafficProxy:queueLuaCommand(_)
  -- Procedural cars have no Vehicle Lua VM. Ellexium subsystems that depend on
  -- VLua simply receive no vehicle-side update and use their existing fallbacks.
end

function envTrafficProxy:getNodePosition(id)
  local hl=math.max(envHalf.y,0.5)
  local hw=math.max(envHalf.x,0.35)

  -- Ellexium's node basis expects:
  -- ref  = front-right
  -- left = front-left
  -- back = rear-right
  -- These are local offsets. data.pos supplies the world translation.
  if id==2 then
    return envForward*hl-envRight*hw
  elseif id==3 then
    return envForward*(-hl)+envRight*hw
  end
  return envForward*hl+envRight*hw
end

function envTrafficProxy:getNodePositionXYZ(id)
  local p=self:getNodePosition(id)
  return p.x,p.y,p.z
end


local function flattenDirInto(out, src, fallback)
  local x = safeNumber(src and src.x, fallback and fallback.x or 0)
  local y = safeNumber(src and src.y, fallback and fallback.y or 1)

  out:set(x, y, 0)

  if out:squaredLength() < 0.000001 then
    if fallback then
      out:set(fallback.x or 0, fallback.y or 1, 0)
    else
      out:set(0, 1, 0)
    end
  end

  if out:squaredLength() < 0.000001 then
    out:set(0, 1, 0)
  else
    out:normalize()
  end

  return out
end

local function smoothFactor(current, target, rise, fall, dt)
  current = clamp(safeNumber(current, 0), 0, 1)
  target = clamp(safeNumber(target, 0), 0, 1)

  local safeDt = math.min(safeNumber(dt, 0.016), 0.05)
  local smoothing = target > current and rise or fall
  local lerp = 1 - math.exp(-math.max(safeNumber(smoothing, 8.0), 0.001) * safeDt)

  return current + (target - current) * lerp
end

local function angleDeg2(a, b)
  local ax = safeNumber(a and a.x, 0)
  local ay = safeNumber(a and a.y, 1)
  local bx = safeNumber(b and b.x, 0)
  local by = safeNumber(b and b.y, 1)

  local al = math.sqrt(ax * ax + ay * ay)
  local bl = math.sqrt(bx * bx + by * by)

  if al < 0.000001 or bl < 0.000001 then
    return 0
  end

  local d = clamp((ax * bx + ay * by) / (al * bl), -1, 1)
  return math.deg(math.acos(d))
end

local function wrappedAngleDiffDeg(a, b)
  local d = safeNumber(a, 0) - safeNumber(b, 0)

  while d > 180 do d = d - 360 end
  while d < -180 do d = d + 360 end

  return math.abs(d)
end


-- Code-only smoothing for the final automatic target after motionFollow and targetAuthority.
-- low-speed grab/release staircase.
local CODE_WANTED_TARGET_SMOOTH_ENABLED = false
local CODE_WANTED_TARGET_SMOOTH_MIN_DEG_PER_SEC = 95
local CODE_WANTED_TARGET_SMOOTH_MAX_DEG_PER_SEC = 260
local CODE_WANTED_TARGET_SMOOTH_SPEED_FOR_MAX = 3.20 -- m/s, about 11.5 km/h
local CODE_WANTED_TARGET_SMOOTH_AUTHORITY_WEIGHT = 0.55
local CODE_WANTED_TARGET_SMOOTH_Z_RATE = 10.0
local CODE_WANTED_TARGET_SMOOTH_SNAP_DEG = 150

local function signedYawDeltaDeg2(a, b)
  local ax = safeNumber(a and a.x, 0)
  local ay = safeNumber(a and a.y, 1)
  local bx = safeNumber(b and b.x, 0)
  local by = safeNumber(b and b.y, 1)

  local al = math.sqrt(ax * ax + ay * ay)
  local bl = math.sqrt(bx * bx + by * by)

  if al < 0.000001 or bl < 0.000001 then
    return 0
  end

  local yawA = math.deg(math.atan2(ax, ay))
  local yawB = math.deg(math.atan2(bx, by))
  local d = yawB - yawA

  while d > 180 do d = d - 360 end
  while d < -180 do d = d + 360 end

  return d
end

local function yawDegFromDir2(v, fallbackYaw)
  local x = safeNumber(v and v.x, 0)
  local y = safeNumber(v and v.y, 1)

  if math.abs(x) + math.abs(y) < 0.000001 then
    return safeNumber(fallbackYaw, 0)
  end

  return math.deg(math.atan2(x, y))
end

local function setDirFromYawPreserveZ(out, yawDeg, z)
  z = clamp(safeNumber(z, 0), -0.98, 0.98)
  local horizontalLen = math.sqrt(math.max(1 - z * z, 0.000001))
  local yawRad = math.rad(safeNumber(yawDeg, 0))

  out:set(
    math.sin(yawRad) * horizontalLen,
    math.cos(yawRad) * horizontalLen,
    z
  )

  if out:squaredLength() < 0.000001 then
    out:set(0, 1, 0)
  else
    out:normalize()
  end

  return out
end

local function pitchDegFromZ(z)
  return math.deg(math.asin(clamp(safeNumber(z, 0), -0.98, 0.98)))
end

local function zFromPitchDeg(pitchDeg)
  return clamp(math.sin(math.rad(safeNumber(pitchDeg, 0))), -0.98, 0.98)
end


local function smoothWantedTargetDir(self, data, rawWantedDir, context)
  if CODE_WANTED_TARGET_SMOOTH_ENABLED ~= true then
    return rawWantedDir
  end

  if not rawWantedDir then
    return rawWantedDir
  end

  local dt = util.getEffectDt(data, 0.016, 0.05)

  self._wantedTargetSmoothDir = self._wantedTargetSmoothDir or vec3(rawWantedDir)
  self._wantedTargetSmoothScratch = self._wantedTargetSmoothScratch or vec3(rawWantedDir)

  local shouldSnap = false

  if self._wantedTargetSmoothReady ~= true then
    shouldSnap = true
  end

  if safeNumber(self.cameraResetted, 0) > 0 then
    shouldSnap = true
  end

  if context and context.resetAutocenterBoostActive == true then
    shouldSnap = true
  end

  local currentToRawDeg = math.abs(signedYawDeltaDeg2(self._wantedTargetSmoothDir, rawWantedDir))

  -- If the stored target is wildly stale, do one clean rebase instead of forcing
  -- the camera to chase through a bad historical arc.
  if currentToRawDeg >= CODE_WANTED_TARGET_SMOOTH_SNAP_DEG then
    shouldSnap = true
  end

  if shouldSnap == true then
    self._wantedTargetSmoothDir:set(rawWantedDir)
    if self._wantedTargetSmoothDir:squaredLength() < 0.000001 then
      self._wantedTargetSmoothDir:set(0, 1, 0)
    else
      self._wantedTargetSmoothDir:normalize()
    end

    self._wantedTargetSmoothReady = true
    self._wantedTargetSmoothLastRawYawDeltaDeg = 0
    self._wantedTargetSmoothLastAppliedStepDeg = 0
    self._wantedTargetSmoothLastMaxStepDeg = 0
    self._wantedTargetSmoothLastActive = false

    return self._wantedTargetSmoothDir
  end

  local speed2d = 0
  if data and data.vel then
    local vx = safeNumber(data.vel.x, 0)
    local vy = safeNumber(data.vel.y, 0)
    speed2d = math.sqrt(vx * vx + vy * vy)
  end

  local speedFactor = clamp(speed2d / math.max(CODE_WANTED_TARGET_SMOOTH_SPEED_FOR_MAX, 0.001), 0, 1)
  speedFactor = speedFactor * speedFactor * (3 - 2 * speedFactor)

  local targetAuthorityAmount = clamp(
    safeNumber(context and context.targetAuthority, 1),
    0,
    1
  )

  local authorityFactor =
    (speedFactor * (1 - CODE_WANTED_TARGET_SMOOTH_AUTHORITY_WEIGHT))
    + (targetAuthorityAmount * CODE_WANTED_TARGET_SMOOTH_AUTHORITY_WEIGHT)

  authorityFactor = clamp(authorityFactor, 0, 1)

  local maxDegPerSec =
    CODE_WANTED_TARGET_SMOOTH_MIN_DEG_PER_SEC
    + (CODE_WANTED_TARGET_SMOOTH_MAX_DEG_PER_SEC - CODE_WANTED_TARGET_SMOOTH_MIN_DEG_PER_SEC) * authorityFactor

  local maxStep = math.max(maxDegPerSec * dt, 0.05)
  local rawDelta = signedYawDeltaDeg2(self._wantedTargetSmoothDir, rawWantedDir)
  local appliedStep = clamp(rawDelta, -maxStep, maxStep)

  local currentYaw = yawDegFromDir2(self._wantedTargetSmoothDir, yawDegFromDir2(rawWantedDir, 0))
  local newYaw = currentYaw + appliedStep

  local currentZ = safeNumber(self._wantedTargetSmoothDir.z, safeNumber(rawWantedDir.z, 0))
  local rawZ = safeNumber(rawWantedDir.z, currentZ)
  local zLerp = 1 - math.exp(-math.max(CODE_WANTED_TARGET_SMOOTH_Z_RATE, 0.001) * dt)
  local newZ = currentZ + (rawZ - currentZ) * zLerp

  self._wantedTargetSmoothScratch:set(self._wantedTargetSmoothDir)
  setDirFromYawPreserveZ(self._wantedTargetSmoothDir, newYaw, newZ)

  self._wantedTargetSmoothLastRawYawDeltaDeg = rawDelta
  self._wantedTargetSmoothLastAppliedStepDeg = appliedStep
  self._wantedTargetSmoothLastMaxStepDeg = maxStep
  self._wantedTargetSmoothLastActive = math.abs(rawDelta) > maxStep + 0.0001

  return self._wantedTargetSmoothDir
end

local function setVec3Scalars(out, src, fallbackX, fallbackY, fallbackZ)
  if not out then
    return false
  end

  local x = safeNumber(src and src.x, fallbackX or 0)
  local y = safeNumber(src and src.y, fallbackY or 1)
  local z = safeNumber(src and src.z, fallbackZ or 0)

  out:set(x, y, z)

  if out.squaredLength and out:squaredLength() > 0.000001 then
    out:normalize()
    return true
  end

  out:set(fallbackX or 0, fallbackY or 1, fallbackZ or 0)
  return false
end

local function normalize3Scalars(x, y, z, fallbackX, fallbackY, fallbackZ)
  x = safeNumber(x, fallbackX or 0)
  y = safeNumber(y, fallbackY or 1)
  z = safeNumber(z, fallbackZ or 0)

  local len = math.sqrt(x * x + y * y + z * z)

  if len < 0.000001 then
    return fallbackX or 0, fallbackY or 1, fallbackZ or 0, false
  end

  return x / len, y / len, z / len, true
end

-- Preserve the exact world-space orbit boom while transferring it from one
-- automatic camera-forward basis to another. This is used when manual input
-- ends: the automatic basis can snap to its current target without moving the
-- visible camera, so no paused autocenter debt remains to play afterward.
local function rebaseOrbitRotationBetweenForwardBases(self, fromForward, toForward)
  if not self or not self.camRot or not fromForward or not toForward then
    return false
  end

  local fromFx, fromFy, fromFz, fromOk = normalize3Scalars(
    fromForward.x, fromForward.y, fromForward.z, 0, 1, 0
  )
  local toFx, toFy, toFz, toOk = normalize3Scalars(
    toForward.x, toForward.y, toForward.z, 0, 1, 0
  )

  if fromOk ~= true or toOk ~= true then
    return false
  end

  local function makeBasis(fx, fy, fz)
    -- right = forward x world-up
    local rx, ry, rz = fy, -fx, 0
    rx, ry, rz = normalize3Scalars(rx, ry, rz, 1, 0, 0)

    -- up = right x forward
    local ux = ry * fz - rz * fy
    local uy = rz * fx - rx * fz
    local uz = rx * fy - ry * fx
    ux, uy, uz = normalize3Scalars(ux, uy, uz, 0, 0, 1)

    return rx, ry, rz, ux, uy, uz
  end

  local fromRx, fromRy, fromRz, fromUx, fromUy, fromUz = makeBasis(fromFx, fromFy, fromFz)
  local toRx, toRy, toRz, toUx, toUy, toUz = makeBasis(toFx, toFy, toFz)

  local yaw = math.rad(safeNumber(self.camRot.x, 0))
  local pitch = math.rad(safeNumber(self.camRot.y, 0))
  local cosPitch = math.cos(pitch)

  local localX = math.sin(yaw) * cosPitch
  local localY = -math.cos(yaw) * cosPitch
  local localZ = -math.sin(pitch)

  -- Current world-space boom direction.
  local worldX = fromRx * localX + fromFx * localY + fromUx * localZ
  local worldY = fromRy * localX + fromFy * localY + fromUy * localZ
  local worldZ = fromRz * localX + fromFz * localY + fromUz * localZ
  worldX, worldY, worldZ = normalize3Scalars(worldX, worldY, worldZ, 0, -1, 0)

  -- Express that same boom in the new basis.
  local newLocalX = worldX * toRx + worldY * toRy + worldZ * toRz
  local newLocalY = worldX * toFx + worldY * toFy + worldZ * toFz
  local newLocalZ = clamp(worldX * toUx + worldY * toUy + worldZ * toUz, -0.999, 0.999)

  local newYawDeg = math.deg(math.atan2(newLocalX, -newLocalY))
  local newPitchDeg = math.deg(-math.asin(newLocalZ))

  while newYawDeg > 180 do newYawDeg = newYawDeg - 360 end
  while newYawDeg < -180 do newYawDeg = newYawDeg + 360 end

  self.camRot.x = newYawDeg
  self.camRot.y = clamp(newPitchDeg, -85, 85)

  if self.camLastRot and self.camLastRot.set then
    self.camLastRot:set(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
  end

  return true
end

-- Choose a continuous point on the offset ring, using the current orbit as the preferred view.
local function aimOrbitAtPosition(self, focus, aim, forward, dt)
  local dx, dy, dz = focus.x-aim.x, focus.y-aim.y, focus.z-aim.z
  local range = math.sqrt(dx*dx+dy*dy+dz*dz)
  if range < 0.000001 then return false end
  local nx, ny, nz = dx/range, dy/range, dz/range

  local rx, ry, rz = normalize3Scalars(forward.y, -forward.x, 0, 1, 0, 0)
  local ux, uy, uz = normalize3Scalars(
    ry*forward.z-rz*forward.y,
    rz*forward.x-rx*forward.z,
    rx*forward.y-ry*forward.x, 0, 0, 1)

  local yaw = self.rotationSmoothing and self.camLastRot.x or math.rad(self.camRot.x)
  local pitch = self.rotationSmoothing and self.camLastRot.y or math.rad(self.camRot.y)
  local bx, by, bz = math.sin(yaw)*math.cos(pitch), -math.cos(yaw)*math.cos(pitch), -math.sin(pitch)
  local wx = rx*bx+forward.x*by+ux*bz
  local wy = ry*bx+forward.y*by+uy*bz
  local wz = rz*bx+forward.z*by+uz*bz
  local dot = wx*nx+wy*ny+wz*nz
  local px, py, pz, preferred = normalize3Scalars(wx-dot*nx, wy-dot*ny, wz-dot*nz, 0, 0, 0)

  local ring = self._remoteAimRing
  local tx, ty, tz, valid
  if ring then
    -- Transport the previous ring direction into the new target-bearing plane.
    local d = ring.x*nx+ring.y*ny+ring.z*nz
    tx, ty, tz, valid = normalize3Scalars(ring.x-d*nx, ring.y-d*ny, ring.z-d*nz, 0, 0, 0)
  else
    ring = {}
    self._remoteAimRing = ring
  end
  if not valid then
    if preferred then
      tx, ty, tz = px, py, pz
    else
      tx, ty, tz, valid = normalize3Scalars(-nz*nx, -nz*ny, 1-nz*nz, 0, 0, 0)
      if not valid then tx, ty, tz = rx, ry, rz end
    end
  elseif preferred then
    local cx, cy, cz = ny*tz-nz*ty, nz*tx-nx*tz, nx*ty-ny*tx
    local sinAngle = cx*px+cy*py+cz*pz
    local cosAngle = tx*px+ty*py+tz*pz
    local turn = math.atan2(sinAngle, cosAngle)
    -- At an antipodal tie, take the upper arc rather than an arbitrary shoulder flip.
    if cosAngle < -0.999999 and math.abs(sinAngle) < 0.000001 then
      turn = cz >= 0 and math.pi or -math.pi
    end
    local step = math.rad(120)*math.min(math.max(dt,0),0.05)
    turn = clamp(turn,-step,step)
    local c, s = math.cos(turn), math.sin(turn)
    tx, ty, tz = tx*c+cx*s, ty*c+cy*s, tz*c+cz*s
  end
  ring.x, ring.y, ring.z = tx, ty, tz

  -- Approximate a ring at 70% of the half-frame, accounting for orbit distance.
  local alpha = math.atan(0.70*math.tan(math.rad(clamp(self.currentFov,1,170))*0.5))
  local offset = math.min(math.rad(75), alpha+math.asin(math.min(1,self.camLastDist/range*math.sin(alpha))))
  local c, s = math.cos(offset), math.sin(offset)
  wx, wy, wz = nx*c+tx*s, ny*c+ty*s, nz*c+tz*s
  bx = wx*rx+wy*ry+wz*rz
  by = wx*forward.x+wy*forward.y+wz*forward.z
  bz = wx*ux+wy*uy+wz*uz
  if bx*bx+by*by > 0.000001 then
    self.camRot.x = math.deg(math.atan2(bx,-by))
  end
  self.camRot.y = clamp(math.deg(-math.asin(clamp(bz,-1,1))),-85,85)
  return true
end

local function smooth01(v)
  v = clamp(safeNumber(v, 0), 0, 1)
  return v * v * (3 - 2 * v)
end

local function range01(value, startValue, fullValue)
  local startV = safeNumber(startValue, 0)
  local fullV = safeNumber(fullValue, 1)

  if fullV <= startV + 0.0001 then
    return value >= fullV and 1 or 0
  end

  return smooth01((safeNumber(value, 0) - startV) / (fullV - startV))
end


local function springScalar(current, velocity, target, spring, damping, dt)
  current = safeNumber(current, 0)
  velocity = safeNumber(velocity, 0)
  target = safeNumber(target, 0)

  local safeDt = math.min(math.max(safeNumber(dt, 0.016), 0), 0.05)
  local k = math.max(safeNumber(spring, 55), 0)
  local d = math.max(safeNumber(damping, 12), 0)

  local accel = (target - current) * k - velocity * d
  velocity = velocity + accel * safeDt
  current = current + velocity * safeDt

  return current, velocity
end


local function getLowSpeedAutocenterMultiplier(data, self)
  if self.lowSpeedAutocenterEnabled ~= true then
    return 1
  end

  local vx = safeNumber(data and data.vel and data.vel.x, 0)
  local vy = safeNumber(data and data.vel and data.vel.y, 0)
  local speed2d = math.sqrt(vx * vx + vy * vy)

  local minMultiplier = clamp(
    safeNumber(self.lowSpeedAutocenterMinMultiplier, 0),
    0,
    1
  )

  local factor = range01(
    speed2d,
    safeNumber(self.lowSpeedAutocenterStartSpeed, 0.20),
    safeNumber(self.lowSpeedAutocenterFullSpeed, 8.0)
  )

  local curve = math.max(safeNumber(self.lowSpeedAutocenterCurve, 1.35), 0.001)
  factor = math.pow(factor, curve)

  return minMultiplier + (1 - minMultiplier) * factor
end

local function getLowSpeedAutomaticRotationMultiplier(data, self)
  if self.lowSpeedAutomaticRotationCapEnabled ~= true then
    return 1
  end

  local vx = safeNumber(data and data.vel and data.vel.x, 0)
  local vy = safeNumber(data and data.vel and data.vel.y, 0)
  local speed2d = math.sqrt(vx * vx + vy * vy)

  local floorSpeed = safeNumber(self.lowSpeedAutomaticRotationFloorSpeed, 1.3889)
  local clearSpeed = safeNumber(self.lowSpeedAutomaticRotationClearSpeed, 2.40)

  local factor = range01(speed2d, floorSpeed, clearSpeed)

  local curve = math.max(
    safeNumber(self.lowSpeedAutomaticRotationCurve, 1.65),
    0.001
  )

  factor = math.pow(clamp(factor, 0, 1), curve)

  local minMultiplier = clamp(
    safeNumber(self.lowSpeedAutomaticRotationMinMultiplier, 0),
    0,
    1
  )

  return minMultiplier + (1 - minMultiplier) * factor
end

local function getVehicleYawFollowSpeedMultiplier(data, self)
  if self.vehicleYawFollowSpeedBasedEnabled ~= true then
    return 1
  end

  local vx = safeNumber(data and data.vel and data.vel.x, 0)
  local vy = safeNumber(data and data.vel and data.vel.y, 0)
  local speed2d = math.sqrt(vx * vx + vy * vy)

  local fullSpeed = math.max(
    safeNumber(self.vehicleYawFollowFullSpeed, 20.0),
    0.001
  )

  local speedFactor = clamp(speed2d / fullSpeed, 0, 1)
  local curve = math.max(
    safeNumber(self.vehicleYawFollowSpeedCurve, 1.0),
    0.001
  )

  speedFactor = math.pow(speedFactor, curve)

  local minMultiplier = clamp(
    safeNumber(self.vehicleYawFollowMinMultiplier, 0.25),
    0,
    1
  )

  return minMultiplier + (1 - minMultiplier) * speedFactor
end

local function triggerResetAutocenterBoost(self, reason)
  self._resetAutocenterBoostTimer = math.max(
    safeNumber(self._resetAutocenterBoostTimer, 0),
    safeNumber(self.resetAutocenterBoostTime, 0.45)
  )

  self._resetAutocenterBoostReason = tostring(reason or 'reset')
end

local function requestPausedCatchupFrame(self, reason, frames)
  -- When the sim is paused, most simulation-driven camera anchors are frozen
  -- after the first paused frame. Resets can still move the vehicle instantly,
  -- so request paused catch-up updates until the visible solve has actually
  -- settled near the current/default reset target. This prevents reset presses
  -- from inching the camera toward the car one small paused frame at a time.
  local requestedFrames = math.max(safeNumber(frames, 1), 1)

  self._ellexiumOrbitForcePausedCatchupFrames = math.max(
    safeNumber(self._ellexiumOrbitForcePausedCatchupFrames, 0),
    requestedFrames
  )

  self._ellexiumOrbitPausedCatchupSettleFramesLeft = math.max(
    safeNumber(self._ellexiumOrbitPausedCatchupSettleFramesLeft, 0),
    45
  )

  self._ellexiumOrbitPausedCatchupMinFramesLeft = math.max(
    safeNumber(self._ellexiumOrbitPausedCatchupMinFramesLeft, 0),
    requestedFrames
  )

  self._ellexiumOrbitForcePausedCatchupReason = tostring(reason or 'reset')
  self._ellexiumOrbitPausedCatchupSettleReason = tostring(reason or 'reset')
  self._ellexiumOrbitPausedCatchupLastVisualError = math.huge
end

local function updateResetAutocenterBoost(self, data)
  local dt = safeNumber(data and data.dt, 0.016)

  self._resetAutocenterBoostTimer = math.max(
    safeNumber(self._resetAutocenterBoostTimer, 0) - dt,
    0
  )

  return self._resetAutocenterBoostTimer > 0
end

local function setQuatFromDirUpScalars(out, dir, up)
  if not out or not dir then
    return false
  end

  local fx, fy, fz, okForward = normalize3Scalars(
    dir.x,
    dir.y,
    dir.z,
    0,
    1,
    0
  )

  if okForward ~= true then
    out:set(0, 0, 0, 1)
    return false
  end

  local ux, uy, uz = normalize3Scalars(
    up and up.x or 0,
    up and up.y or 0,
    up and up.z or 1,
    0,
    0,
    1
  )

  local forwardUpDot = fx * ux + fy * uy + fz * uz

  -- If forward is almost parallel to up, choose a safe alternate up.
  if math.abs(forwardUpDot) > 0.9999 then
    ux, uy, uz = 1, 0, 0
  end

  -- Match mathlib LuaQuat:setFromDir basis:
  -- row 1 = forward dir
  -- row 0 = forward cross up
  -- row 2 = right cross forward
  local rx = fy * uz - fz * uy
  local ry = fz * ux - fx * uz
  local rz = fx * uy - fy * ux

  rx, ry, rz = normalize3Scalars(rx, ry, rz, 1, 0, 0)

  local u2x = ry * fz - rz * fy
  local u2y = rz * fx - rx * fz
  local u2z = rx * fy - ry * fx

  u2x, u2y, u2z = normalize3Scalars(u2x, u2y, u2z, 0, 0, 1)

  local m00, m01, m02 = rx, ry, rz
  local m10, m11, m12 = fx, fy, fz
  local m20, m21, m22 = u2x, u2y, u2z

  local qx, qy, qz, qw
  local trace = m00 + m11 + m22

  if trace > 0 then
    local s = math.sqrt(trace + 1)
    qw = s * 0.5
    s = 0.5 / s
    qx = (m21 - m12) * s
    qy = (m02 - m20) * s
    qz = (m10 - m01) * s
  elseif m00 > m11 and m00 > m22 then
    local s = math.sqrt(1 + m00 - m11 - m22)
    qx = s * 0.5
    s = 0.5 / s
    qy = (m01 + m10) * s
    qz = (m02 + m20) * s
    qw = (m21 - m12) * s
  elseif m11 > m22 then
    local s = math.sqrt(1 + m11 - m00 - m22)
    qy = s * 0.5
    s = 0.5 / s
    qx = (m01 + m10) * s
    qz = (m12 + m21) * s
    qw = (m02 - m20) * s
  else
    local s = math.sqrt(1 + m22 - m00 - m11)
    qz = s * 0.5
    s = 0.5 / s
    qx = (m02 + m20) * s
    qy = (m12 + m21) * s
    qw = (m10 - m01) * s
  end

  local qLen = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)

  if qLen < 0.000001 then
    out:set(0, 0, 0, 1)
    return false
  end

  out:set(qx / qLen, qy / qLen, qz / qLen, qw / qLen)
  return true
end

local function getAirspeedBridge()
  if extensions and extensions.ellexiumCameraSpeedBridge then
    return extensions.ellexiumCameraSpeedBridge
  end

  if extensions and extensions.load then
    pcall(function()
      extensions.load('ellexiumCameraSpeedBridge')
    end)
  end

  return extensions and extensions.ellexiumCameraSpeedBridge or nil
end

local function ensureAirspeedBridgeLoaded(self)
  local bridge = getAirspeedBridge()

  if bridge then
    if self and self._airspeedBridgeLoaded ~= true then
      ui_message('Airspeed bridge loaded', 1.5, 'info', 'info')
    end

    if self then
      self._airspeedBridgeLoaded = true
    end

    return bridge
  end

  if self then
    self._airspeedBridgeLoaded = false
  end

  return nil
end

local function getVehicleIdFromData(data)
  local vehId = nil

  pcall(function()
    if data and data.veh and data.veh.getID then
      vehId = data.veh:getID()
    end
  end)

  return tonumber(vehId)
end


local function resetFovPositionDeltaSpeedState(self)
  if not self then
    return
  end

  self._fovPositionDeltaSpeedReady = false
  self._fovPositionDeltaSpeedSampleReady = false
  self._fovPositionDeltaSpeed = nil
  self._fovPositionDeltaSpeedSource = nil
  self._fovPositionDeltaSpeedRejected = false
  self._fovPositionDeltaSpeedRejectReason = ''

  if self._fovPositionDeltaSpeedLastPos then
    self._fovPositionDeltaSpeedLastPos:set(0, 0, 0)
  end

  if self._fovPositionDeltaSpeedSamplePos then
    self._fovPositionDeltaSpeedSamplePos:set(0, 0, 0)
  end
end

local function getPositionDeltaSpeedForFov(data, self)
  if not data or not data.pos or not self then
    return nil, 'none'
  end

  -- Use render/camera frame time for position delta. This is intentionally not
  -- effectDt, because we are measuring how far the replay/camera sample moved
  -- between visible frames. effectDt is for spring/timer simulation.
  local rawDt = safeNumber(data.dt, 0.016)
  if rawDt <= 0.000001 then
    return nil, 'positionDeltaNoDt'
  end

  local dt = math.min(math.max(rawDt, 1 / 240), 0.10)
  local px = safeNumber(data.pos.x, 0)
  local py = safeNumber(data.pos.y, 0)
  local pz = safeNumber(data.pos.z, 0)

  self._fovPositionDeltaSpeedLastPos = self._fovPositionDeltaSpeedLastPos or vec3()
  self._fovPositionDeltaSpeedSamplePos = self._fovPositionDeltaSpeedSamplePos or vec3()

  -- FOV and camera shake share the same speed source,
  -- speed lift, focus height, and speed shake. Cache the result for the current
  -- data.pos sample so the first caller does not consume the movement and make
  -- later callers see zero speed in the same frame.
  if self._fovPositionDeltaSpeedSampleReady == true then
    local sx = safeNumber(self._fovPositionDeltaSpeedSamplePos.x, 0)
    local sy = safeNumber(self._fovPositionDeltaSpeedSamplePos.y, 0)
    local sz = safeNumber(self._fovPositionDeltaSpeedSamplePos.z, 0)
    local sdx = px - sx
    local sdy = py - sy
    local sdz = pz - sz

    if (sdx * sdx + sdy * sdy + sdz * sdz) <= 0.00000025 then
      return self._fovPositionDeltaSpeed, self._fovPositionDeltaSpeedSource or 'positionDeltaCached'
    end
  end

  self._fovPositionDeltaSpeedSamplePos:set(px, py, pz)
  self._fovPositionDeltaSpeedSampleReady = true

  if self._fovPositionDeltaSpeedReady ~= true then
    self._fovPositionDeltaSpeedLastPos:set(px, py, pz)
    self._fovPositionDeltaSpeedReady = true
    self._fovPositionDeltaSpeed = nil
    self._fovPositionDeltaSpeedSource = 'positionDeltaPrimed'
    return nil, 'positionDeltaPrimed'
  end

  local lx = safeNumber(self._fovPositionDeltaSpeedLastPos.x, px)
  local ly = safeNumber(self._fovPositionDeltaSpeedLastPos.y, py)
  local lz = safeNumber(self._fovPositionDeltaSpeedLastPos.z, pz)
  local dx = px - lx
  local dy = py - ly
  local dz = pz - lz
  local dist = math.sqrt(dx * dx + dy * dy + dz * dz)

  self._fovPositionDeltaSpeedLastPos:set(px, py, pz)

  -- Reset/respawn/teleport guards. A huge one-frame position jump should not
  -- widen FOV like the car briefly reached jet speed.
  local speed = dist / dt
  local maxReplayDerivedSpeed = 140.0
  local maxReplayFrameTravel = 12.0

  if dist > maxReplayFrameTravel or speed > maxReplayDerivedSpeed then
    self._fovPositionDeltaSpeedReady = false
    self._fovPositionDeltaSpeed = nil
    self._fovPositionDeltaSpeedSource = 'positionDeltaRejectedTeleport'
    self._fovPositionDeltaSpeedRejected = true
    self._fovPositionDeltaSpeedRejectReason = string.format('dist %.2f speed %.2f', dist, speed)
    return nil, 'positionDeltaRejectedTeleport'
  end

  self._fovPositionDeltaSpeed = math.abs(speed)
  self._fovPositionDeltaSpeedSource = 'positionDeltaReplayFallback'
  self._fovPositionDeltaSpeedRejected = false
  self._fovPositionDeltaSpeedRejectReason = ''

  return self._fovPositionDeltaSpeed, self._fovPositionDeltaSpeedSource
end



local function copyOrbitVec(v,fallbackX,fallbackY,fallbackZ)
  if v then
    return {
      x=safeNumber(v.x,fallbackX or 0),
      y=safeNumber(v.y,fallbackY or 0),
      z=safeNumber(v.z,fallbackZ or 0),
    }
  end
  return {x=fallbackX or 0,y=fallbackY or 0,z=fallbackZ or 0}
end

local function applyPlainOrbitVec(dst,src,fx,fy,fz)
  src=src or {}
  if dst and dst.set then
    dst:set(
      safeNumber(src.x,fx or 0),
      safeNumber(src.y,fy or 0),
      safeNumber(src.z,fz or 0)
    )
    return dst
  end
  return vec3(
    safeNumber(src.x,fx or 0),
    safeNumber(src.y,fy or 0),
    safeNumber(src.z,fz or 0)
  )
end

local function getProceduralMinimumDistance(self)
  return math.max(safeNumber(self.camMinDist, 2.0), 2.0)
end

-- GELua camera ownership: distinguish individual instances, including different
-- vehicles that share a model. A generation token prevents reused IDs from
-- inheriting a destroyed vehicle's orbit when the producer provides one.
local function proceduralTargetKey(target)
  if not target then return nil end
  local kind=tostring(target.kind or 'unknown')
  local id=target.instanceId
  if id==nil then id=target.id end
  if id==nil then id=target.jbeam or 'singleton' end
  return kind..':'..tostring(id)..':'..tostring(target.generation or 0)
end

local function initialProceduralDistance(self,target,minDist)
  -- A bounding sphere encloses the width, longitudinal extent and height.
  -- Using half-FOV yields a consistent first-attach frame for small RC models
  -- and large aircraft alike. Manual zoom replaces this initial suggestion.
  local width=math.max(safeNumber(target and target.width,2.04),0.1)
  local length=math.max(safeNumber(target and target.length,4.38),0.1)
  local height=math.max(safeNumber(target and target.height,1.4),0.1)
  local radius=0.5*math.sqrt(width*width+length*length+height*height)
  local fov=clamp(safeNumber(self.fov,65),25,115)
  local distance=radius/math.tan(math.rad(fov)*0.5)*1.15+height*0.15
  return math.max(distance,minDist)
end

-- The normal orbit distance is the floor for size-aware framing.
local function sizeAwareResetDistance(self)
  local normalDistance=safeNumber(self.defaultDistance,5.1)
  if self.sizeAwareEnabled==true and self.sizeAwareDefaultDist~=nil then
    return math.max(normalDistance,self.sizeAwareDefaultDist)
  end
  return normalDistance
end

local function applyProceduralSizeEnvelope(self,target)
  local width=math.max(safeNumber(target and target.width,2.04),0.1)
  local length=math.max(safeNumber(target and target.length,4.38),0.1)
  local height=math.max(safeNumber(target and target.height,1.40),0.1)
  local radius=math.max(length*0.5,width*0.80,height*0.90)
  local rearDistance=length*0.5

  self.vehicleSizeLength=length
  self.vehicleSizeWidth=width
  self.vehicleSizeHeight=height
  self.vehicleSizeRadius=radius
  self.vehicleRearDistance=rearDistance
  self.vehicleRearTop=rearDistance*0.34
  self.attachedTrailerRearLength=0
  self.attachedTrailerHeight=0
  self._proceduralEmptyTrailerIds = self._proceduralEmptyTrailerIds or {}
  self.attachedTrailerIds = self._proceduralEmptyTrailerIds
  self._trailerSizingSource="envTraffic-fixed"
  self._sizeAwareDistanceMode="envTraffic-sedan"
  self._trailerEnvelopeDynamicMode="none"
  self._trailerEnvelopeCenterAhead=0
  self._trailerEnvelopeCenterSide=0
  self._trailerEnvelopeRearAhead=-rearDistance
  self._trailerEnvelopeRearSide=0
  self._trailerEnvelopeJackknifeFactor=0

  if self.trailerEnvelopeCenterOffsetWorld then
    self.trailerEnvelopeCenterOffsetWorld:set(0,0,0)
  end

  local minDist=getProceduralMinimumDistance(self)
  local defaultDist=initialProceduralDistance(self,target,minDist)

  self.sizeAwareMinDist=minDist
  self.sizeAwareDefaultDist=defaultDist
  self.sizeAwareHeightAim=clamp(height*0.08,0,0.35)
end

local function saveProceduralOrbitState(self, data)
  if not self or self._envTrafficTargetActive~=true then return end

  local minDist=getProceduralMinimumDistance(self)
  local saved={
    camDist=math.max(safeNumber(self.camDist,self.defaultDistance or 5.1),minDist),
    camRot=copyOrbitVec(self.camRot,0,-17,0),
  }
  self._envTrafficProceduralOrbitState=saved
  local key=self._envTrafficActiveTargetKey
  if key then
    self._envTrafficProceduralOrbitStates=self._envTrafficProceduralOrbitStates or {}
    self._envTrafficProceduralOrbitStates[key]=saved
  end
  if mainHandoff and data and data.renderView=="main" and self._handoffSerial==mainHandoff.serial then
    mainHandoff.pose=saved
  end
end

-- Native split teardown can discard the main camera cache more than once.
-- The transfer belongs to the logical target, not a particular camera object.
function C:queueProceduralHandoff(player, host, actor, distance, rotation)
  handoffSerial=handoffSerial+1
  mainHandoff={player=player,host=host,actor=actor,serial=handoffSerial,
    pose={camDist=distance,camRot=copyOrbitVec(rotation,0,-17,0)}}
end

-- A completed multiseat session requests the ordinary camera reset, not
-- a fixed distance. Consume only after the final procedural target attaches.
function C:queueProceduralRecenter(player,host,actor)
  handoffSerial=handoffSerial+1
  mainHandoff={player=player,host=host,actor=actor,serial=handoffSerial,recenter=true}
end

function C:getProceduralHandoffPose(player,host,actor,context)
  local h=mainHandoff
  if context==nil and h and h.pose and h.player==player and h.host==host and h.actor==actor and self._handoffSerial~=h.serial then
    return h.pose.camDist,h.pose.camRot
  end
  return self.camDist,self.camRot
end

local function handoffForFrame(data,target)
  local h=mainHandoff
  if not h or data.renderView~="main" then return end
  if data.player~=h.player or data.vid~=h.host or (target and target.instanceId~=h.actor) then
    mainHandoff=nil
    return
  end
  if target then return h end
end

local function applyProceduralHandoff(self,h,target)
  if not h or self._handoffSerial==h.serial then return end
  if h.recenter then
    h.recenter=nil
    self._handoffSerial=h.serial
    -- This is an explicit recenter, not a configurator-induced reset.
    self._suppressNextConfiguratorReset=false
    core_camera.clearInputs(MoveManager)
    self:reset()
    -- reset clears the sizing envelope; rebuild it before caching the reset
    -- distance, including when the next native frame recreates this instance.
    applyProceduralSizeEnvelope(self,target)
    self.camDist=sizeAwareResetDistance(self)
    h.pose={camDist=self.camDist,camRot=copyOrbitVec(self.camRot,0,-17,0)}
    return true
  end
  local pose=h.pose
  self.camDist=math.max(pose.camDist,getProceduralMinimumDistance(self))
  self.camLastDist=self.camDist
  self.camRot=applyPlainOrbitVec(self.camRot,pose.camRot,0,-17,0)
  self.camLastRot:set(math.rad(self.camRot.x),math.rad(self.camRot.y),0)
  self.cameraResetted=0
  memory.resetForVehicleSwitched(self)
  self._handoffSerial=h.serial
  return true
end

local function enterProceduralOrbitState(self,target)
  if not self then return end

  local nextKey=proceduralTargetKey(target)
  if self._envTrafficTargetActive==true then
    if self._envTrafficActiveTargetKey==nextKey then
      if self.vehicleSizeWidth ~= math.max(safeNumber(target.width,2.04),0.1)
          or self.vehicleSizeLength ~= math.max(safeNumber(target.length,4.38),0.1)
          or self.vehicleSizeHeight ~= math.max(safeNumber(target.height,1.40),0.1) then
        applyProceduralSizeEnvelope(self,target)
      end
      return
    end
    -- Tab switched between two GELua targets without leaving orbit mode.
    -- Retain the native camera's backup and store the outgoing target first.
    saveProceduralOrbitState(self)
  else
    self._envTrafficSavedNormalOrbitState={
      camDist=safeNumber(self.camDist,self.defaultDistance or 5.1),
      camLastDist=safeNumber(self.camLastDist,self.camDist or self.defaultDistance or 5.1),
      camRot=copyOrbitVec(self.camRot,0,-17,0),
      camLastRot=copyOrbitVec(self.camLastRot,0,math.rad(-17),0),
    }
  end
  self._envTrafficActiveTargetKey=nextKey
  self._remoteAimRing=nil

  trailerMovement.resetState(self)
  applyProceduralSizeEnvelope(self,target)

  local minDist=getProceduralMinimumDistance(self)
  self._envTrafficProceduralOrbitStates=self._envTrafficProceduralOrbitStates or {}
  local saved=nextKey and self._envTrafficProceduralOrbitStates[nextKey] or nil
  local dist=math.max(safeNumber(saved and saved.camDist,sizeAwareResetDistance(self)), minDist)

  self.camDist=dist
  self.camLastDist=dist

  local rot=saved and saved.camRot or nil
  if rot then
    self.camRot=applyPlainOrbitVec(self.camRot,rot,0,-17,0)
  else
    local defaultRot=self.defaultRotation or vec3(0,-17,0)
    self.camRot=applyPlainOrbitVec(
      self.camRot,
      {x=safeNumber(defaultRot.x,0),y=safeNumber(defaultRot.y,-17),z=0},
      0,-17,0
    )
  end

  self.camLastRot=applyPlainOrbitVec(
    self.camLastRot,
    {
      x=math.rad(safeNumber(self.camRot.x,0)),
      y=math.rad(safeNumber(self.camRot.y,-17)),
      z=0
    },
    0,math.rad(-17),0
  )

  -- Tab can change the target's heading by 180 degrees. Rebase the orbit
  -- forward basis to the new vehicle, not the previous vehicle's heading.
  -- Restored camRot stays relative to this new basis.
  local heading=target and target.forward or nil
  if heading then
    self.cameraForwardDir:set(safeNumber(heading.x,0),safeNumber(heading.y,1),0)
    if self.cameraForwardDir:squaredLength()<0.000001 then
      self.cameraForwardDir:set(0,1,0)
    else
      self.cameraForwardDir:normalize()
    end
    if self._wantedTargetSmoothDir and self._wantedTargetSmoothDir.set then
      self._wantedTargetSmoothDir:set(self.cameraForwardDir)
    end
  end

  self.bboxOffsetReady=false
  self._configuratorSoftRefreshPending=true
  self._wantedTargetSmoothReady=false
  self._ellexiumOrbitLastDataPosReady=false
  self.cameraResetted=0

  if memory and memory.resetForVehicleSwitched then
    memory.resetForVehicleSwitched(self)
  end

  self._envTrafficTargetActive=true
end

local function exitProceduralOrbitState(self)
  if not self or self._envTrafficTargetActive~=true then return end

  saveProceduralOrbitState(self)

  local saved=self._envTrafficSavedNormalOrbitState
  trailerMovement.resetState(self)

  if saved then
    self.camDist=safeNumber(saved.camDist,self.defaultDistance or 5.1)
    self.camLastDist=safeNumber(saved.camLastDist,self.camDist)
    self.camRot=applyPlainOrbitVec(self.camRot,saved.camRot,0,-17,0)
    self.camLastRot=applyPlainOrbitVec(
      self.camLastRot,
      saved.camLastRot,
      math.rad(safeNumber(self.camRot.x,0)),
      math.rad(safeNumber(self.camRot.y,-17)),
      0
    )
  else
    self.camDist=safeNumber(self.defaultDistance,5.1)
    self.camLastDist=self.camDist
  end

  self._envTrafficSavedNormalOrbitState=nil
  self._envTrafficActiveTargetKey=nil
  self._envTrafficTargetActive=false
  self.bboxOffsetReady=false
  self._configuratorSoftRefreshPending=true
  self._wantedTargetSmoothReady=false
  self._ellexiumOrbitLastDataPosReady=false

  if memory and memory.resetForVehicleSwitched then
    memory.resetForVehicleSwitched(self)
  end
end

local function getCameraSpeedForFov(data, self)
  if data and data._ellexiumEnvTrafficTarget ~= nil then
    local direct=safeNumber(data.speed,nil)
    if direct==nil and data.vel then direct=data.vel:length() end
    return math.abs(direct or 0),"envTrafficProcedural"
  end

  local positionDeltaSpeed, positionDeltaSource = getPositionDeltaSpeedForFov(data, self)
  local bridge = getAirspeedBridge()

  if bridge and data and data.veh then
    pcall(function()
      bridge.requestVehicleSpeed(data.veh)
    end)

    local vehId = nil
    pcall(function()
      vehId = data.veh:getID()
    end)

    if vehId then
      local bridgedSpeed = safeNumber(bridge.getSpeed(vehId), nil)
      if bridgedSpeed ~= nil then
        bridgedSpeed = math.abs(bridgedSpeed)

        -- Built-in BeamNG replay can leave the vehicle-side airspeed bridge stale
        -- or zero while the camera data.pos is visibly moving through recorded
        -- frames. In that case, use camera position delta as temporary airspeed
        -- for FOV / speed-feel consumers. Normal live driving still prefers the
        -- bridged vehicle electrics speed.
        if positionDeltaSpeed ~= nil
            and bridgedSpeed < 0.25
            and positionDeltaSpeed > 0.75 then
          return math.abs(positionDeltaSpeed), positionDeltaSource or 'positionDeltaReplayFallback'
        end

        return bridgedSpeed, 'airspeedBridge'
      end
    end
  end

  -- Fallback only if the bridge has not warmed up yet.
  local fallbackSpeed = safeNumber(data and data.speed, nil)
  if fallbackSpeed == nil and data and data.vel then
    fallbackSpeed = data.vel:length()
  end

  if positionDeltaSpeed ~= nil then
    local fallbackAbs = fallbackSpeed ~= nil and math.abs(fallbackSpeed) or nil

    if fallbackAbs == nil
        or (fallbackAbs < 0.25 and positionDeltaSpeed > 0.75) then
      return math.abs(positionDeltaSpeed), positionDeltaSource or 'positionDeltaReplayFallback'
    end
  end

  return math.abs(fallbackSpeed or 0), 'cameraData'
end


function C:init()
  self._handoffSerial=nil
  self.disabledByDefault = false

  self.cameraResetted = 3
  self.cameraForwardDir = vec3(0, 1, 0)
  self.bboxOffsetLocal = vec3()
  self.shakeSmoothedOffset = vec3()
  self.collision = collision()
  self.collision:init()

  self.camRot = vec3(0, -17, 0)
  self.camLastRot = vec3(0, math.rad(-17), 0)
  self.camDist = 5.1
  self.camLastDist = 5.1
  self.camMinDist = orbitSettings.DISTANCE_MIN
  self.defaultRotation = vec3(0, -17, 0)
  self.defaultDistance = 5.1
  self.fov = 65
  self.currentFov = 65
  self.visualSpeed = 0
  self.speedLiftOffset = 0
  self.speedFocusHeightOffset = 0
  self._resetAutocenterBoostTimer = 0
  self._resetAutocenterBoostWasActive = false
  self._smoothedMotionYawFollowMultiplier = 1
  self._wantedTargetSmoothDir = vec3(0, 1, 0)
  self._wantedTargetSmoothScratch = vec3(0, 1, 0)
  self._wantedTargetSmoothReady = false
  self._wantedTargetSmoothLastRawYawDeltaDeg = 0
  self._wantedTargetSmoothLastAppliedStepDeg = 0
  self._wantedTargetSmoothLastMaxStepDeg = 0
  self._wantedTargetSmoothLastActive = false
  self._reversePitchFlipBlend = 0
  self._reversePitchFlipTarget = 0
  self._reversePitchFlipForwardSpeed = 0
  self._reversePitchFlipSpeedFactor = 0
  self._reversePitchFlipProgressFactor = 0
  self._reversePitchFlipSign = 1
  self._reversePitchFlipPitchZ = 0

  -- Reverse camera ownership guard.
  -- If the user has manually placed the orbit anywhere away from their default
  -- yaw, reverse-specific camera ownership is not allowed to take over.
  self._reverseCameraUserSuppressed = false
  self._reverseCameraDefaultDeltaDeg = 0
  self._reverseCameraAtDefault = true
  self._reverseCameraAllowed = true
  self._reverseCameraForwardSpeed = 0
  self._reverseCameraLastManualInput = false
  self._manualAutocenterReleaseTimer = 0
  self._manualAutocenterReleaseWasActive = false
  self._manualAutocenterReleaseYawVelocity = 0
  self._manualAutocenterReleasePitchVelocity = 0
  self._suppressNextConfiguratorReset = false
  self._suppressNextConfiguratorResetClock = nil
  self._motionFollowPhysicalReverseDistanceLockedUntilReset = false
  resetFovPositionDeltaSpeedState(self)
  self._ellexiumOrbitWasSimPaused = false
  self._ellexiumOrbitLastUpdateClock = nil
  self._ellexiumOrbitForcePausedCatchupFrames = 0
  self._ellexiumOrbitForcePausedCatchupReason = ''
  self._ellexiumOrbitPausedCatchupSettleFramesLeft = 0
  self._ellexiumOrbitPausedCatchupMinFramesLeft = 0
  self._ellexiumOrbitPausedCatchupSettleReason = ''
  self._ellexiumOrbitPausedCatchupLastVisualError = 0
  self._ellexiumOrbitLastDataPos = vec3()
  self._ellexiumOrbitLastDataPosReady = false
  self._fovPositionDeltaSpeedLastPos = vec3()
  self._fovPositionDeltaSpeedSamplePos = vec3()
  resetFovPositionDeltaSpeedState(self)
  
  motionFollow.initState(self)
  targetAuthority.initState(self)
  rollNudge.initState(self)

  trailerMovement.initState(self)

  memory.initState(self)

  self.bboxOffsetReady = false
  self.lastTargetPos = vec3()
  self.lastCamPos = vec3()


  ensureAirspeedBridgeLoaded(self)
  trailerMovement.ensureAttachmentBridgeLoaded(self)
  orbitSettings.ensureLoaded(self)

  self:onSettingsChanged()
end

function C:onSettingsChanged()
  orbitSettings.applyToCamera(self, {
    ensureAirspeedBridgeLoaded = ensureAirspeedBridgeLoaded,
    ensureAttachmentBridgeLoaded = trailerMovement.ensureAttachmentBridgeLoaded
  })
end

function C:onVehicleCameraConfigChanged()

  -- BeamNG follows configurator changes with C:reset(). Arm a one-shot guard so
  -- that reset can be identified and ignored without affecting ordinary vehicle
  -- resets or the user's camera-reset button.
  self._suppressNextConfiguratorReset = true
  self._suppressNextConfiguratorResetClock = os and os.clock and os.clock() or 0


  -- Preserve the current orbit and automatic basis. Only refresh data that can
  -- genuinely become stale when vehicle parts or configurations change.
  self:onSettingsChanged()
  self.bboxOffsetReady = false
  resetFovPositionDeltaSpeedState(self)
  trailerMovement.resetState(self)
end

function C:onVehicleSwitched()
  self.bboxOffsetReady = false
  resetFovPositionDeltaSpeedState(self)
  trailerMovement.resetState(self)
  rollNudge.resetState(self)
end

function C:onVehicleReset()
  -- Some BeamNG reset paths do not run the normal camera reset path. Keep this
  -- light: request paused catch-up, invalidate the vehicle-size anchor, and
  requestPausedCatchupFrame(self, 'vehicle-reset', 2)
  self.bboxOffsetReady = false
end

function C:onVehicleResetted()
  self:onVehicleReset()
end

function C:onVehicleRespawned()
  self:onVehicleReset()
end

function C:reset()

  local resetClockNow = os and os.clock and os.clock() or 0
  local configuratorResetAge = resetClockNow - safeNumber(
    self._suppressNextConfiguratorResetClock,
    -1000
  )

  if self._suppressNextConfiguratorReset == true
      and configuratorResetAge >= 0
      and configuratorResetAge <= 2.0 then
    self._suppressNextConfiguratorReset = false
    self._suppressNextConfiguratorResetClock = nil

    -- Keep the user's exact orbit placement, but clear transient simulation
    -- state that becomes invalid when BeamNG rebuilds the vehicle. Without this
    -- soft refresh, old vertical velocities and spring offsets can keep driving
    -- the camera after the configuration has changed.
    self.bboxOffsetReady = false
    resetFovPositionDeltaSpeedState(self)

    self.speedLiftOffset = 0
    self.speedFocusHeightOffset = 0

    shakeTargetOffset:set(0, 0, 0)
    self.shakeSmoothedOffset:set(0, 0, 0)
    self._shakeTime = 0

    rollNudge.resetState(self)
    trailerMovement.resetState(self)

    -- Prevent position smoothing from pulling toward the pre-rebuild vehicle
    -- anchor. The next solved frame becomes the new smoothing origin.
    self._configuratorSoftRefreshPending = true
    return
  end

  -- A stale guard must never consume a later intentional reset.
  self._suppressNextConfiguratorReset = false
  self._suppressNextConfiguratorResetClock = nil

  self.cameraResetted = self.cameraResetted + 3
  triggerResetAutocenterBoost(self, 'manual-reset')
  requestPausedCatchupFrame(self, 'manual-reset', 2)
  self._smoothedMotionYawFollowMultiplier = 1
  self._wantedTargetSmoothReady = false
  self._wantedTargetSmoothLastActive = false
  self._crashTumblePitchGuardTimer = 0
  self._crashTumblePitchGuardActive = false
  self._crashTumblePitchGuardTriggered = false
  self._crashTumblePitchGuardClamped = false
  self._reversePitchFlipBlend = 0
  self._reversePitchFlipTarget = 0
  self._reversePitchFlipForwardSpeed = 0
  self._reversePitchFlipSpeedFactor = 0
  self._reversePitchFlipProgressFactor = 0
  self._reversePitchFlipSign = 1
  self._reversePitchFlipPitchZ = 0
  self._reverseCameraUserSuppressed = false
  self._reverseCameraDefaultDeltaDeg = 0
  self._reverseCameraAtDefault = true
  self._reverseCameraAllowed = true
  self._reverseCameraForwardSpeed = 0
  self._reverseCameraLastManualInput = false
  self._manualAutocenterReleaseTimer = 0
  self._manualAutocenterReleaseWasActive = false
  self._manualAutocenterReleaseYawVelocity = 0
  self._manualAutocenterReleasePitchVelocity = 0
  self._motionFollowPhysicalReverseDistanceLockedUntilReset = false
  resetFovPositionDeltaSpeedState(self)
  
  self.bboxOffsetReady = false
  trailerMovement.resetState(self)
  self.defaultRotation = self.defaultRotation or vec3(0, -12, 0)
  self.defaultDistance = safeNumber(self.defaultDistance, 5.8)

  -- Set reset targets only. Do not touch camLastRot/camLastDist here.
  -- Existing rotation/distance smoothing will ease the visible camera into these.
  if self.camRot == nil then
    self.camRot = vec3(self.defaultRotation)
  else
    self.camRot:set(self.defaultRotation)
  end

  self.camDist = sizeAwareResetDistance(self)
  self.currentFov = self.fov
  self.visualSpeed = 0
  self.speedLiftOffset = 0
  self.speedFocusHeightOffset = 0
  motionFollow.resetState(self)
  targetAuthority.resetState(self)

  rollNudge.resetState(self)


  shakeTargetOffset:set(0, 0, 0)
  self.shakeSmoothedOffset:set(0, 0, 0)


  self._shakeTime = 0


  memory.resetForManualReset(self)

  self.collision:init()
end

function C:setRotation(rot)
  self.camRot = vec3(rot)
end

function C:setFOV(fov)
  self.fov = fov
end

function C:setDistance(d)
  self.camDist = safeNumber(d, self.camDist or self.defaultDistance or 5.8)
end

function C:setDefaultDistance(d)
  self.defaultDistance = safeNumber(d, self.defaultDistance or 5.8)
end

function C:setDefaultRotation(rot)
  -- BeamNG may call this with nil/partial data during vehicle replacement.
  -- Never allow defaultRotation to become nil, because reset/update calls
  -- self.camRot:set(self.defaultRotation).
  if rot == nil then
    self.defaultRotation = self.defaultRotation or vec3(0, -12, 0)
    return
  end

  local ok, newRot = pcall(function()
    return vec3(rot)
  end)

  if ok and newRot then
    self.defaultRotation = newRot
  else
    self.defaultRotation = self.defaultRotation or vec3(0, -12, 0)
  end
end

function C:setRefNodes(centerNodeID, leftNodeID, backNodeID, dynamicFovRearNodeID)
  self.refNodes = self.refNodes or {}
  self.refNodes.ref = centerNodeID
  self.refNodes.left = leftNodeID
  self.refNodes.back = backNodeID
  self.rearNodeID = dynamicFovRearNodeID
end

local function readRefNodes(data, self)
  if not self.refNodes or not self.refNodes.ref or not self.refNodes.left or not self.refNodes.back then
    return false
  end

  ref:set(data.veh:getNodePosition(self.refNodes.ref))
  left:set(data.veh:getNodePosition(self.refNodes.left))
  back:set(data.veh:getNodePosition(self.refNodes.back))

  center:setLerp(back, left, 0.5)

  forwardDir:set(ref - back)
  if forwardDir:squaredLength() < 0.000001 then return false end
  forwardDir:normalize()

  leftDir:set(left - ref)
  if leftDir:squaredLength() < 0.000001 then return false end
  leftDir:normalize()

  upDir:setCross(forwardDir, leftDir)
  if upDir:squaredLength() < 0.000001 then
    upDir:set(vecZ)
  else
    upDir:normalize()
  end

  -- Horizon-locked yaw basis:
  -- keep yaw from the vehicle, but remove roll and control how much pitch affects the camera.
  flatForwardDir:set(forwardDir.x, forwardDir.y, 0)
  if flatForwardDir:squaredLength() < 0.000001 then
    flatForwardDir:set(vecY)
  else
    flatForwardDir:normalize()
  end

  -- Pitch-aware camera basis:
  -- blend some of the vehicle's pitch back in so hills do not make the camera stare
  -- at the roof, rear, or underside. We still stay roll-free by using world Z as up.
  local pitchFollow = clamp(safeNumber(self.vehiclePitchFollow, 0.35), 0, 4)
  local maxPitchZ = clamp(safeNumber(self.vehiclePitchMaxZ, 0.45), 0, 0.95)

  local pitchZBase = clamp(forwardDir.z or 0, -maxPitchZ, maxPitchZ) * pitchFollow

  -- Reverse pitch flip:
  -- When the car backs downhill, the vehicle nose still points uphill, so the normal
  -- pitch contribution can push the reverse-facing camera basis toward/under the car.
  -- Ease from normal pitch (+1) to inverted pitch (-1) as reverse travel becomes real.
  local reversePitchStrength = clamp(safeNumber(self.reversePitchFlipStrength, 1), 0, 1)
  local reversePitchBlend = 0
  local reversePitchTarget = 0
  local reversePitchForwardSpeed = 0
  local reversePitchSpeedFactor = 0
  local reversePitchProgressFactor = 0

  if reversePitchStrength > 0.0001 then
    local vx = safeNumber(data and data.vel and data.vel.x, 0)
    local vy = safeNumber(data and data.vel and data.vel.y, 0)
    reversePitchForwardSpeed = vx * safeNumber(flatForwardDir and flatForwardDir.x, 0)
      + vy * safeNumber(flatForwardDir and flatForwardDir.y, 1)

    local reverseSpeed = math.max(-reversePitchForwardSpeed, 0)
    local startSpeed = math.max(safeNumber(self.reversePitchFlipStartSpeed, 0.20), 0)
    local fullSpeed = math.max(safeNumber(self.reversePitchFlipFullSpeed, 1.75), startSpeed + 0.001)

    reversePitchSpeedFactor = range01(reverseSpeed, startSpeed, fullSpeed)

    -- Use the physical reverse odometer as a memory source so the pitch does not
    -- immediately snap back when reverse motion pauses on a slope.
    if self.motionFollowPhysicalReverseEnabled ~= false then
      reversePitchProgressFactor = clamp(
        safeNumber(self._motionFollowPhysicalReverseProgress, 0),
        0,
        1
      )
    else
      reversePitchProgressFactor = 0
    end

    reversePitchTarget = math.max(reversePitchSpeedFactor, reversePitchProgressFactor) * reversePitchStrength
  end

  local previousReversePitchBlend = clamp(safeNumber(self._reversePitchFlipBlend, reversePitchTarget), 0, 1)
  local reversePitchSmoothing = math.max(safeNumber(self.reversePitchFlipSmoothing, 5.0), 0.001)
  local reversePitchDt = math.min(safeNumber(data and data.dt, 0.016), 0.05)
  local reversePitchLerp = 1 - math.exp(-reversePitchSmoothing * reversePitchDt)

  reversePitchBlend = previousReversePitchBlend + (reversePitchTarget - previousReversePitchBlend) * reversePitchLerp
  reversePitchBlend = clamp(reversePitchBlend, 0, 1)

  local reversePitchSign = 1 - (2 * reversePitchBlend)
  local pitchZ = pitchZBase * reversePitchSign

  self._reversePitchFlipBlend = reversePitchBlend
  self._reversePitchFlipTarget = reversePitchTarget
  self._reversePitchFlipForwardSpeed = reversePitchForwardSpeed
  self._reversePitchFlipSpeedFactor = reversePitchSpeedFactor
  self._reversePitchFlipProgressFactor = reversePitchProgressFactor
  self._reversePitchFlipSign = reversePitchSign
  self._reversePitchFlipPitchZ = pitchZ

  pitchAwareForwardDir:set(flatForwardDir.x, flatForwardDir.y, pitchZ)

  if pitchAwareForwardDir:squaredLength() < 0.000001 then
    pitchAwareForwardDir:set(flatForwardDir)
  else
    pitchAwareForwardDir:normalize()
  end

  return true
end

local function updateBoundingBoxOffset(data, self)
  if data and data._ellexiumEnvTrafficTarget ~= nil then
    local target=data._ellexiumEnvTrafficTarget

    if self.vehicleSizeWidth ~= math.max(safeNumber(target.width,2.04),0.1)
        or self.vehicleSizeLength ~= math.max(safeNumber(target.length,4.38),0.1)
        or self.vehicleSizeHeight ~= math.max(safeNumber(target.height,1.40),0.1) then
      applyProceduralSizeEnvelope(self,target)
    end

    self.bboxOffsetLocal:set(0,0,clamp(safeNumber(target.centerHeight,0.35),-1.0,1.0))
    local vehicleRotWithUp=quatFromDir(forwardDir,upDir)
    bboxOffsetWorld:set(self.bboxOffsetLocal:rotated(vehicleRotWithUp))
    self.bboxOffsetReady=true
    return true
  end

  -- Enhanced Chase's key idea:
  -- calculate a stable vehicle center from the OOBB center relative to ref/left/back nodes.
  -- This replaces stock orbit's hidden mode-name-specific offset injection.

  if not data or not data.veh or not data.pos then
    self.bboxOffsetLocal:set(0, 0, 0)
    bboxOffsetWorld:set(0, 0, 0)
    self.bboxOffsetReady = false
    return false
  end

  trailerMovement.updateVehicleSizeEnvelope(data, self)

  local okQuat = pcall(function()
    tempQuat:setFromDir(forwardDir)
  end)

  if not okQuat then
    self.bboxOffsetLocal:set(0, 0, 0)
    bboxOffsetWorld:set(0, 0, 0)
    self.bboxOffsetReady = false
    return false
  end

  local reverseVehicleRot = tempQuat:conjugated()

  if not self.bboxOffsetReady or self.cameraResetted > 0 then
    local okBb = pcall(function()
      local vehId = data.veh:getID()
      bbCenter:set(be:getObjectOOBBCenterXYZ(vehId))
      self.bboxOffsetLocal:set((bbCenter - (data.pos + center)):rotated(reverseVehicleRot))
    end)

    if not okBb then
      self.bboxOffsetLocal:set(0, 0, 0)
      bboxOffsetWorld:set(0, 0, 0)
      self.bboxOffsetReady = false
      return false
    end

    self.bboxOffsetReady = true
  end

  local okWorld = pcall(function()
    local vehicleRotWithUp = quatFromDir(forwardDir, upDir)
    bboxOffsetWorld:set(self.bboxOffsetLocal:rotated(vehicleRotWithUp))
  end)

  if not okWorld then
    bboxOffsetWorld:set(0, 0, 0)
    self.bboxOffsetReady = false
    return false
  end

  return true
end

function C:refreshSettings()
  -- Force the JSON-backed settings layer to re-read the file.
  orbitSettings.forceReload(self)

  -- Re-apply settings to this camera instance.
  self:onSettingsChanged()

  log('I', 'ellexiumOrbit', 'Settings refreshed from ' .. tostring(orbitSettings.FILE))

  if ui_message then
    ui_message('Ellexium Orbit settings refreshed', 1.5, 'info', 'info')
  end

  return true
end

local updatePack = {
  motionFollow = motionFollow,
  targetAuthority = targetAuthority,
  trailerMovement = trailerMovement,
  memory = memory,
  rollNudge = rollNudge,

  readRefNodes = readRefNodes,
  updateBoundingBoxOffset = updateBoundingBoxOffset,
  getCameraSpeedForFov = getCameraSpeedForFov,
  getLowSpeedAutocenterMultiplier = getLowSpeedAutocenterMultiplier,
  getLowSpeedAutomaticRotationMultiplier = getLowSpeedAutomaticRotationMultiplier,
  getVehicleYawFollowSpeedMultiplier = getVehicleYawFollowSpeedMultiplier,
  updateResetAutocenterBoost = updateResetAutocenterBoost,
  angleDeg2 = angleDeg2,
  setVec3Scalars = setVec3Scalars,
  setQuatFromDirUpScalars = setQuatFromDirUpScalars,
  updateEffectTiming = util.updateEffectTiming,
  getEffectDt = util.getEffectDt,

  safeNumber = safeNumber,
}

local envTrafficRefNodes = {ref=1, left=2, back=3}
local function restoreEnvTrafficTarget(data, self, originalPos, originalVel, originalSpeed, originalVeh, originalTarget, originalRefNodes)
  data.pos = originalPos
  data.vel = originalVel
  data.speed = originalSpeed
  data.veh = originalVeh
  data._ellexiumEnvTrafficTarget = originalTarget
  self.refNodes = originalRefNodes
end

function C:update(data)
  local U = updatePack
  local S = orbitScratch

  local vecZ = S.vecZ
  local center = S.center
  local forwardDir = S.forwardDir
  local leftDir = S.leftDir
  local upDir = S.upDir
  local flatForwardDir = S.flatForwardDir
  local pitchAwareForwardDir = S.pitchAwareForwardDir
  local cameraForwardDir = self.cameraForwardDir

  local bboxOffsetWorld = S.bboxOffsetWorld

  local targetPos = S.targetPos
  local calculatedCamPos = S.calculatedCamPos
  local camPos = S.camPos

  local trailerAimTargetOffset = S.trailerAimTargetOffset
  local trailerAimTargetPos = S.trailerAimTargetPos
  local focusOffset = S.focusOffset

  local cameraRightDir = S.cameraRightDir
  local cameraUpDir = S.cameraUpDir
  local cameraSideOffset = S.cameraSideOffset
  local targetSideOffset = S.targetSideOffset
  local camSideOffset = S.camSideOffset

  local shakeOffset = S.shakeOffset
  local shakeTargetOffset = S.shakeTargetOffset
  local shakeSmoothedOffset = self.shakeSmoothedOffset

  local cleanAimDir = S.cleanAimDir
  local actualCameraOffsetDir = S.actualCameraOffsetDir
  local resultRot = S.resultRot

  local safeNumber = U.safeNumber

  local envOriginalPos, envOriginalVel, envOriginalSpeed, envOriginalVeh
  local envOriginalTarget, envOriginalRefNodes
  local target=readEnvTrafficTarget(data.player,data.vid)
  local handoff=handoffForFrame(data,target)
  local envOverride=false

  if target~=nil then
    enterProceduralOrbitState(self,target)
  else
    exitProceduralOrbitState(self)
  end

  if target~=nil and data~=nil then
    envOriginalPos=data.pos
    envOriginalVel=data.vel
    envOriginalSpeed=data.speed
    envOriginalVeh=data.veh
    envOriginalTarget=data._ellexiumEnvTrafficTarget
    envOriginalRefNodes=self.refNodes

    prepareEnvTrafficTarget(target)

    data.pos=envPos
    data.vel=envVel
    data.speed=math.abs(safeNumber(target.speed,envVel:length()))
    data.veh=envTrafficProxy
    data._ellexiumEnvTrafficTarget=target
    self.refNodes=envTrafficRefNodes
    envOverride=true
  end

  data.res.collisionCompatible = true

  -- BeamNG can continue calling camera updates while the simulation is paused.
  -- In that state, keep manual orbit/input alive, but do not let simulation-driven
  -- target anchors or shake/kick systems continue advancing.
  local simDt = safeNumber(data and data.dtSim, nil)
  local simPaused = simDt ~= nil and simDt <= 0.000001

  -- Pause catch-up behavior:
  -- Run simulation-driven camera systems for exactly one update after the sim
  -- enters pause, and also after returning to this camera following a noticeable
  -- update gap while still paused. After that, freeze target/effects/FOV so the
  -- paused camera does not drift or breathe.
  local pauseClockNow = os and os.clock and os.clock() or nil
  local pausedUpdateGap = 0

  if pauseClockNow ~= nil and self._ellexiumOrbitLastUpdateClock ~= nil then
    pausedUpdateGap = pauseClockNow - self._ellexiumOrbitLastUpdateClock
  end

  local forcedPausedCatchupFrames = safeNumber(self._ellexiumOrbitForcePausedCatchupFrames, 0)
  local pausedCatchupSettleFramesLeft = safeNumber(self._ellexiumOrbitPausedCatchupSettleFramesLeft, 0)
  local forcePausedCatchupFrame = simPaused == true and forcedPausedCatchupFrames > 0
  local settlePausedCatchupFrame = simPaused == true and pausedCatchupSettleFramesLeft > 0
  local vehicleMovedWhilePaused = false

  if simPaused == true
      and self._ellexiumOrbitLastDataPosReady == true
      and self._ellexiumOrbitLastDataPos ~= nil
      and data ~= nil
      and data.pos ~= nil then
    local dx = safeNumber(data.pos.x, 0) - safeNumber(self._ellexiumOrbitLastDataPos.x, 0)
    local dy = safeNumber(data.pos.y, 0) - safeNumber(self._ellexiumOrbitLastDataPos.y, 0)
    local dz = safeNumber(data.pos.z, 0) - safeNumber(self._ellexiumOrbitLastDataPos.z, 0)

    -- Vehicle reset/respawn while paused commonly teleports data.pos while
    -- dtSim stays zero. Treat a noticeable paused teleport as a one-frame
    -- catch-up request so targetPos/camPos re-anchor to the new car location.
    vehicleMovedWhilePaused = (dx * dx + dy * dy + dz * dz) > 0.0625
  end

  local runPausedCatchupFrame = simPaused == true
    and (
      self._ellexiumOrbitWasSimPaused ~= true
      or pausedUpdateGap > 0.50
      or forcePausedCatchupFrame == true
      or settlePausedCatchupFrame == true
      or vehicleMovedWhilePaused == true
      -- A newly selected procedural rig has a fresh focus even if physics is paused.
      or (envOverride == true and self._configuratorSoftRefreshPending == true)
    )

  local runSimCameraEffects = simPaused ~= true or runPausedCatchupFrame == true

  local originalDataDt = data.dt
  local pausedCatchupArtificialDt = false

  if simPaused == true and runPausedCatchupFrame == true then
    -- Physics is paused, but reset/catch-up needs one visual camera step.
    -- Some paused updates report dt as zero or near-zero, which makes rotation,
    -- FOV, and reset easing barely move. Use a small camera-only dt while this
    -- update is intentionally allowed to catch up.
    local catchupDt = math.max(safeNumber(data.dt, 0), 1 / 60)

    if catchupDt ~= data.dt then
      data.dt = catchupDt
      pausedCatchupArtificialDt = true
    end
  end

  local effectTiming = U.updateEffectTiming(data, self, {
    maxDt = 0.05,
    minScale = 0.05,
    maxScale = 4.00
  })
  local effectDt = safeNumber(effectTiming and effectTiming.effectDt, math.min(safeNumber(data and data.dt, 0.016), 0.05))

  if simPaused == true and runSimCameraEffects == true and forcedPausedCatchupFrames > 0 then
    self._ellexiumOrbitForcePausedCatchupFrames = math.max(forcedPausedCatchupFrames - 1, 0)
  elseif simPaused ~= true then
    self._ellexiumOrbitForcePausedCatchupFrames = 0
  end


  if ellexiumOrbitRefreshRequested == true then
    ellexiumOrbitRefreshRequested = false
    self:refreshSettings()

    if ellexiumOrbitResetAfterRefreshRequested == true then
      ellexiumOrbitResetAfterRefreshRequested = false
      self:reset()
    end
  elseif self._ellexiumOrbitSettingsRevisionApplied ~= ellexiumOrbitSettingsRevision then
    -- Another camera instance may have changed a global setting while this
    -- vehicle was inactive. Refresh when this instance becomes active again.
    self:onSettingsChanged()
    end

  if not U.readRefNodes(data, self) then
    -- Fallback for the rare case where ref nodes are unavailable.
    data.res.pos:set(data.pos)
    if data.res.rot and data.res.rot.set then
      data.res.rot:set(0, 0, 0, 1)
    else
      data.res.rot = quat(0, 0, 0, 1)
    end
    data.res.fov = self.fov
    if pausedCatchupArtificialDt == true then
      data.dt = originalDataDt
    end
    if envOverride==true then saveProceduralOrbitState(self, data) end
    if envOverride then
    restoreEnvTrafficTarget(data, self, envOriginalPos, envOriginalVel, envOriginalSpeed, envOriginalVeh, envOriginalTarget, envOriginalRefNodes)
  end
    return false
  end

  if not U.updateBoundingBoxOffset(data, self) then
    data.res.pos:set(data.pos)
    if data.res.rot and data.res.rot.set then
      data.res.rot:set(0, 0, 0, 1)
    else
      data.res.rot = quat(0, 0, 0, 1)
    end
    data.res.fov = self.fov
    if pausedCatchupArtificialDt == true then
      data.dt = originalDataDt
    end
    if envOverride==true then saveProceduralOrbitState(self, data) end
    if envOverride then
    restoreEnvTrafficTarget(data, self, envOriginalPos, envOriginalVel, envOriginalSpeed, envOriginalVeh, envOriginalTarget, envOriginalRefNodes)
  end
    return false
  end

  if envOverride~=true then
    U.memory.updateCombination(self,data)
  else
    local minDist=getProceduralMinimumDistance(self)
    self.camDist=math.max(safeNumber(self.camDist,self.defaultDistance or 5.1),minDist)
    self.camLastDist=math.max(safeNumber(self.camLastDist,self.camDist),minDist)
  end


  local frameSpeed, frameSpeedSource = U.getCameraSpeedForFov(data, self)



  if runSimCameraEffects ~= true and self.lastTargetPos ~= nil then
    targetPos:set(self.lastTargetPos)
  else
    targetPos:set(data.pos)
    targetPos:setAdd(center)
    targetPos:setAdd(bboxOffsetWorld)


    -- Custom visual focus point.
    -- Stock orbit gets a per-vehicle offset injected by BeamNG. This custom mode does not,
    -- so we add our own small forward/height bias to make the focus feel closer to the
    -- vehicle center instead of the rear/ref-node area.
    focusOffset:set(pitchAwareForwardDir)
    focusOffset:setScaled(self.focusForwardOffset)
    targetPos:setAdd(focusOffset)

    local speedFocusHeightOffset = 0

    local focusSpeed = math.abs(safeNumber(frameSpeed, 0))
    local focusSpeedSource = frameSpeedSource or 'unknown'

    local focusSpeedFactor = clamp(
      focusSpeed / math.max(safeNumber(self.speedFocusHeightMaxSpeed, 33.33), 0.001),
      0,
      1
    )

    -- Match speed lift / dynamic FOV's softer speed ramp.
    focusSpeedFactor = math.pow(focusSpeedFactor, 1.35)

    local wantedSpeedFocusHeightOffset = focusSpeedFactor * safeNumber(self.speedFocusHeightAdd, 0)
    self.speedFocusHeightOffset = safeNumber(self.speedFocusHeightOffset, 0)

    local safeFocusDt = effectDt
    local focusHeightLerp = 1 - math.exp(
      -math.max(safeNumber(self.speedFocusHeightSmoothing, 2.4), 0.001) * safeFocusDt
    )

    self.speedFocusHeightOffset = self.speedFocusHeightOffset
      + (wantedSpeedFocusHeightOffset - self.speedFocusHeightOffset) * focusHeightLerp

    speedFocusHeightOffset = self.speedFocusHeightOffset
    self._lastSpeedFocusHeightSource = focusSpeedSource
    self._lastSpeedFocusHeightSpeed = focusSpeed
    self._lastSpeedFocusHeightOffset = speedFocusHeightOffset
    focusOffset:set(vecZ)
    focusOffset:setScaled(
      (self.focusHeightOffset or 0)
      + (self.sizeAwareHeightAim or 0)
      + speedFocusHeightOffset
    )
    targetPos:setAdd(focusOffset)

  end


  if self.cameraResetted > 0 then
    U.memory.applyResetFrame(self, data)

    self.lastTargetPos:set(targetPos)
    core_camera.clearInputs(MoveManager)
  end

  local appliedHandoff=handoff and applyProceduralHandoff(self,handoff,target)

  local yawInput = 0.1 * (MoveManager.yawRight - MoveManager.yawLeft)
  local pitchInput = 0.1 * (MoveManager.pitchDown - MoveManager.pitchUp)
  local dtfactor = data.dt * 1000

  -- Manual orbit spike guard.
  -- MoveManager relative input can occasionally arrive as a large accumulated
  -- delta after an update hitch or between separate manual grabs. Keep normal
  -- input untouched, but cap the maximum angular step using a degrees-per-second
  -- budget so the protection feels consistent across frame rates.
  local rawMouseYaw = MoveManager.yawRelative * 10 * self.mouseSensitivity + yawInput * dtfactor
  local rawMousePitch = -MoveManager.pitchRelative * 10 * self.mouseSensitivity + pitchInput * dtfactor

  local manualInputDt = clamp(
    safeNumber(data and data.dt, 1 / 60),
    1 / 240,
    1 / 30
  )

  local maxManualYawStep = 900 * manualInputDt
  local maxManualPitchStep = 600 * manualInputDt

  local mouseYaw = clamp(rawMouseYaw, -maxManualYawStep, maxManualYawStep)
  local mousePitch = clamp(rawMousePitch, -maxManualPitchStep, maxManualPitchStep)

  self._manualInputRawYaw = rawMouseYaw
  self._manualInputRawPitch = rawMousePitch
  self._manualInputAppliedYaw = mouseYaw
  self._manualInputAppliedPitch = mousePitch
  self._manualInputYawClamped = math.abs(rawMouseYaw - mouseYaw) > 0.000001
  self._manualInputPitchClamped = math.abs(rawMousePitch - mousePitch) > 0.000001
  self._manualInputDt = manualInputDt
  self._manualInputMaxYawStep = maxManualYawStep
  self._manualInputMaxPitchStep = maxManualPitchStep

  local manualCameraInput = mouseYaw ~= 0 or mousePitch ~= 0
  local manualCameraInputStarted = manualCameraInput == true and self._reverseCameraLastManualInput ~= true
  local manualCameraInputEnded = manualCameraInput ~= true and self._reverseCameraLastManualInput == true
  local manualReleaseDt = math.min(math.max(safeNumber(data and data.dt, 0.016), 0), 0.05)

  if self.autocenterSuppressDuringManualInput == true then
    if manualCameraInput == true then
      self._manualAutocenterReleaseTimer = math.max(
        safeNumber(self.autocenterManualReleaseHoldTime, 0.35),
        0
      )
      self._manualAutocenterReleaseWasActive = true

      if manualReleaseDt > 0.000001 then
        self._manualAutocenterReleaseYawVelocity = -mouseYaw / manualReleaseDt
        self._manualAutocenterReleasePitchVelocity = -mousePitch / manualReleaseDt
      end
    elseif safeNumber(self._manualAutocenterReleaseTimer, 0) > 0 then
      local releaseSmoothing = math.max(
        safeNumber(self.autocenterManualReleaseSmoothing, 12.0),
        0.001
      )
      local decay = math.exp(-releaseSmoothing * manualReleaseDt)
      local yawVelocity = safeNumber(self._manualAutocenterReleaseYawVelocity, 0) * decay
      local pitchVelocity = safeNumber(self._manualAutocenterReleasePitchVelocity, 0) * decay

      self._manualAutocenterReleaseYawVelocity = yawVelocity
      self._manualAutocenterReleasePitchVelocity = pitchVelocity
      self._manualAutocenterReleaseTimer = math.max(
        safeNumber(self._manualAutocenterReleaseTimer, 0) - manualReleaseDt,
        0
      )

      -- Continue the final manual movement as a rapidly decaying coast. This keeps
      -- release from looking like a one-frame stop while autocenter remains blocked.
      self.camRot.x = self.camRot.x + yawVelocity * manualReleaseDt
      self.camRot.y = self.camRot.y + pitchVelocity * manualReleaseDt
    end
  else
    self._manualAutocenterReleaseTimer = 0
    self._manualAutocenterReleaseWasActive = false
    self._manualAutocenterReleaseYawVelocity = 0
    self._manualAutocenterReleasePitchVelocity = 0
  end

  local manualAutocenterReleaseActive = self.autocenterSuppressDuringManualInput == true
    and safeNumber(self._manualAutocenterReleaseTimer, 0) > 0
  local manualAutocenterReleaseEnded = self.autocenterSuppressDuringManualInput == true
    and self._manualAutocenterReleaseWasActive == true
    and manualCameraInput ~= true
    and manualAutocenterReleaseActive ~= true

  local reverseVisualRebasedThisFrame = false
  local manualAutocenterDebtCancelledThisFrame = false

  -- If reverse automation has flipped the camera basis, the visible orbit position
  -- and the user's physical/manual orbit yaw can disagree. When the user first
  -- touches the camera in that state, bake the currently rendered world-space
  -- camera boom into camRot/camLastRot. This uses the actual last solved camera
  -- position instead of trying to infer from the reverse-flipped basis.
  if manualCameraInputStarted == true then
    local basisFlipDeg = U.angleDeg2(cameraForwardDir, flatForwardDir)

    local visibleBoomOk = false
    local boomX, boomY, boomZ = 0, 0, 0
    local boomLen = 0

    if basisFlipDeg >= 90
      and self.lastCamPos
      and self.lastTargetPos then

      boomX = safeNumber(self.lastCamPos.x, 0) - safeNumber(self.lastTargetPos.x, 0)
      boomY = safeNumber(self.lastCamPos.y, 0) - safeNumber(self.lastTargetPos.y, 0)
      boomZ = safeNumber(self.lastCamPos.z, 0) - safeNumber(self.lastTargetPos.z, 0)
      boomLen = math.sqrt(boomX * boomX + boomY * boomY + boomZ * boomZ)

      visibleBoomOk = boomLen > 0.05
    end

    if visibleBoomOk == true then
      boomX = boomX / boomLen
      boomY = boomY / boomLen
      boomZ = boomZ / boomLen

      local forwardX = safeNumber(flatForwardDir and flatForwardDir.x, 0)
      local forwardY = safeNumber(flatForwardDir and flatForwardDir.y, 1)
      local forwardLen = math.sqrt(forwardX * forwardX + forwardY * forwardY)

      if forwardLen < 0.000001 then
        forwardX = 0
        forwardY = 1
        forwardLen = 1
      end

      forwardX = forwardX / forwardLen
      forwardY = forwardY / forwardLen

      -- Same basis convention as cameraRightDir:setCross(cameraForwardDir, vecZ).
      -- With a normal forward basis, right=(forward x worldUp).
      local rightX = forwardY
      local rightY = -forwardX

      -- Original orbit boom local terms:
      --   localX =  sin(rotX) * cos(rotY)
      --   localY = -cos(rotX) * cos(rotY)
      --   localZ = -sin(rotY)
      -- So rotX = atan2(localX, -localY), rotY = -asin(localZ).
      local localX = boomX * rightX + boomY * rightY
      local localY = boomX * forwardX + boomY * forwardY
      local localZ = clamp(boomZ, -0.999, 0.999)

      local rebasedYawDeg = math.deg(math.atan2(localX, -localY))
      local rebasedPitchDeg = math.deg(-math.asin(localZ))

      while rebasedYawDeg > 180 do rebasedYawDeg = rebasedYawDeg - 360 end
      while rebasedYawDeg < -180 do rebasedYawDeg = rebasedYawDeg + 360 end

      self.camRot.x = rebasedYawDeg
      self.camRot.y = clamp(rebasedPitchDeg, -85, 85)

      if self.camLastRot and self.camLastRot.set then
        self.camLastRot:set(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
      end

      -- Make distance physical too. This prevents rotation smoothing from preserving
      -- the visible yaw while distance smoothing pulls from an unrelated old solve.
      -- Front-view trailer distance reduction is no longer reverse-only debt. Keep
      -- it alive during manual takeover so the visible distance does not pulse out
      -- for one frame and then zoom back in. Store the underlying physical/user
      -- distance while leaving the current visual front reduction intact.

      -- it silently converts a rendered, offset-laden world-space measurement into persistent user camera distance
      -- don't uncomment this
      -- local visibleTrailerReduction = math.max(safeNumber(self._trailerFrontDistanceReduction, 0), 0)
      -- self.camDist = math.max(boomLen + visibleTrailerReduction, 0.05)
      -- self.camLastDist = self.camDist

      -- Since the visible boom has now been baked into camRot in the normal
      -- vehicle-forward basis, immediately restore the basis to normal. The next
      -- boom solve should reproduce the same visible camera position, not apply
      -- the reverse flip a second time.
      cameraForwardDir:set(forwardX, forwardY, 0)

      if cameraForwardDir:squaredLength() < 0.000001 then
        cameraForwardDir:set(flatForwardDir)
      else
        cameraForwardDir:normalize()
      end

      self._wantedTargetSmoothReady = false
      self._reverseCameraUserSuppressed = true
      reverseVisualRebasedThisFrame = true
    end
  end

  if manualCameraInput == true then
    self.camRot.x = self.camRot.x - mouseYaw
    self.camRot.y = self.camRot.y - mousePitch
    U.memory.saveCurrent(self, data, 'manual-rotation')
  end

  self._reverseCameraLastManualInput = manualCameraInput == true

  -- Reverse ownership died here.
  --
  -- What remains is user-control authority: when the user has manually placed
  -- the orbit away from default, the physical reverse odometer may keep tracking
  -- but it is not allowed to steer the visible camera.
  local manualCameraYaw = safeNumber(self.camRot and self.camRot.x, 0)
  local manualCameraDefaultYaw = safeNumber(self.defaultRotation and self.defaultRotation.x, 0)
  local manualCameraDefaultDelta = manualCameraYaw - manualCameraDefaultYaw

  while manualCameraDefaultDelta > 180 do manualCameraDefaultDelta = manualCameraDefaultDelta - 360 end
  while manualCameraDefaultDelta < -180 do manualCameraDefaultDelta = manualCameraDefaultDelta + 360 end

  -- Lock the physical reverse in/out distances to infinity once the orbit yaw is
  -- away from the spawned/default yaw. Only reset()/vehicle/config reset clears it.
  if math.abs(manualCameraDefaultDelta) > 0.001 then
    self._motionFollowPhysicalReverseDistanceLockedUntilReset = true
  end

  local manualSuppressYawDeg = math.max(safeNumber(self.motionFollowManualSuppressYawDeg, 8.0), 0)
  local manualSuppressAwayFromDefault = self.motionFollowManualSuppressAwayFromDefault == true
  local manualCameraSuppressedForDebug = self.motionFollowManualSuppressEnabled == true
    and (
      (self.motionFollowManualSuppressActiveInput ~= false and manualCameraInput == true)
      or (manualSuppressAwayFromDefault == true and math.abs(manualCameraDefaultDelta) > manualSuppressYawDeg)
      or safeNumber(self._motionFollowManualSuppressHoldTimerDebug, 0) > 0
    )

  local reverseGuardVx = safeNumber(data and data.vel and data.vel.x, 0)
  local reverseGuardVy = safeNumber(data and data.vel and data.vel.y, 0)
  local reverseCameraForwardSpeed =
    reverseGuardVx * safeNumber(flatForwardDir and flatForwardDir.x, 0)
    + reverseGuardVy * safeNumber(flatForwardDir and flatForwardDir.y, 1)

  local reverseCameraDefaultDelta = manualCameraDefaultDelta
  local reverseCameraAtDefault = manualCameraSuppressedForDebug ~= true
  local reverseCameraAllowed = manualCameraSuppressedForDebug ~= true

  self._reverseCameraUserSuppressed = manualCameraSuppressedForDebug == true
  self._reverseCameraForwardReleaseTimer = 0
  self._reverseCameraDefaultDeltaDeg = reverseCameraDefaultDelta
  self._reverseCameraAtDefault = reverseCameraAtDefault
  self._reverseCameraAllowed = reverseCameraAllowed
  self._reverseCameraForwardSpeed = reverseCameraForwardSpeed

  -- Motion-aware chase basis.
  -- No reverse mode. No reverse ownership. The forward/rear handoff is driven by
  -- physical distance traveled along the vehicle nose axis.
  local motionContext = self._motionFrameContext
  if not motionContext then
    motionContext = {}
    self._motionFrameContext = motionContext
  end
  motionContext.flatForwardDir = flatForwardDir
  motionContext.pitchAwareForwardDir = pitchAwareForwardDir
  motionContext.leftDir = leftDir
  motionContext.cameraForwardDir = cameraForwardDir
  motionContext.manualCameraInput = manualCameraInput == true
  motionContext.manualCameraYawDeltaDeg = manualCameraDefaultDelta
  motionContext.reverseCameraAllowed = reverseCameraAllowed
  motionContext.reverseCameraAtDefault = reverseCameraAtDefault
  motionContext.reverseCameraUserSuppressed = self._reverseCameraUserSuppressed == true
  motionContext.reverseCameraDefaultDeltaDeg = reverseCameraDefaultDelta
  motionContext.physicalReverseDistanceLockedUntilReset = self._motionFollowPhysicalReverseDistanceLockedUntilReset == true
  local motionFollowResult = U.motionFollow.update(data, self, motionContext)

  local wantedCameraForwardDir = motionFollowResult.wantedCameraForwardDir or pitchAwareForwardDir
  local motionYawFollowMultiplier = motionFollowResult.yawFollowMultiplier or 1
  local physicalReverseCameraAuthority = clamp(
    safeNumber(motionFollowResult and motionFollowResult.physicalReverseCameraAuthority, 1),
    0,
    1
  )

  local resetAutocenterBoostActive = U.updateResetAutocenterBoost(self, data)


  -- Owned frame context: the authority consumer only reads these fields synchronously.
  local authorityContext = self._authorityFrameContext
  if not authorityContext then
    authorityContext = {}
    self._authorityFrameContext = authorityContext
  end
  authorityContext.motionTargetDir = wantedCameraForwardDir
  authorityContext.cameraForwardDir = cameraForwardDir
  authorityContext.flatForwardDir = flatForwardDir
  authorityContext.pitchAwareForwardDir = pitchAwareForwardDir
  authorityContext.motionFollowResult = motionFollowResult
  authorityContext.resetAutocenterBoostActive = resetAutocenterBoostActive
  authorityContext.manualCameraSuppressed = motionFollowResult and motionFollowResult.manualCameraSuppressed == true
  authorityContext.manualSuppressYawDeltaDeg = motionFollowResult and motionFollowResult.manualSuppressYawDeltaDeg or manualCameraDefaultDelta
  authorityContext.physicalReverseCameraAuthority = physicalReverseCameraAuthority
  authorityContext.reverseCameraAllowed = reverseCameraAllowed
  authorityContext.reverseCameraAtDefault = reverseCameraAtDefault
  authorityContext.reverseCameraUserSuppressed = self._reverseCameraUserSuppressed == true
  authorityContext.reverseCameraDefaultDeltaDeg = reverseCameraDefaultDelta
  local targetAuthorityResult = U.targetAuthority.update(data, self, authorityContext)

  wantedCameraForwardDir = targetAuthorityResult.wantedCameraForwardDir or wantedCameraForwardDir

  local rawWantedCameraForwardDirAfterAuthority = self._rawAuthorityDirScratch
  if not rawWantedCameraForwardDirAfterAuthority then
    rawWantedCameraForwardDirAfterAuthority = vec3()
    self._rawAuthorityDirScratch = rawWantedCameraForwardDirAfterAuthority
  end
  rawWantedCameraForwardDirAfterAuthority:set(wantedCameraForwardDir)

  local smoothContext = self._smoothFrameContext
  if not smoothContext then
    smoothContext = {}
    self._smoothFrameContext = smoothContext
  end
  smoothContext.targetAuthority = targetAuthorityResult and targetAuthorityResult.targetAuthority or 1
  smoothContext.lowSpeedCameraBlend = targetAuthorityResult and targetAuthorityResult.lowSpeedCameraBlend or 0
  smoothContext.resetAutocenterBoostActive = resetAutocenterBoostActive
  wantedCameraForwardDir = smoothWantedTargetDir(self, data, wantedCameraForwardDir, smoothContext) or wantedCameraForwardDir

  -- Releasing manual input cancels, rather than resumes, any autocenter movement
  -- that accumulated while input was held. Transfer the final user orbit into
  -- the current automatic target basis, then make that basis current. Because
  -- camRot is rebased at the same time, the visible camera does not move at the
  -- release boundary and there is no old basis gap left to chase afterward.
  if self.autocenterSuppressDuringManualInput == true
      and manualAutocenterReleaseEnded == true
      and resetAutocenterBoostActive ~= true
      and self._manualResetEaseActive ~= true then

    local debtCancelTarget = rawWantedCameraForwardDirAfterAuthority or wantedCameraForwardDir

    if debtCancelTarget and rebaseOrbitRotationBetweenForwardBases(
        self,
        cameraForwardDir,
        debtCancelTarget
      ) == true then
      cameraForwardDir:set(debtCancelTarget)

      if cameraForwardDir:squaredLength() < 0.000001 then
        cameraForwardDir:set(flatForwardDir)
      else
        cameraForwardDir:normalize()
      end

      -- Also clear optional wanted-target smoothing history so it cannot release
      -- a second layer of delayed movement on following frames.
      self._wantedTargetSmoothDir:set(cameraForwardDir)
      self._wantedTargetSmoothReady = true
      self._wantedTargetSmoothLastRawYawDeltaDeg = 0
      self._wantedTargetSmoothLastAppliedStepDeg = 0
      self._wantedTargetSmoothLastMaxStepDeg = 0
      self._wantedTargetSmoothLastActive = false

      wantedCameraForwardDir = cameraForwardDir
      self._manualAutocenterReleaseWasActive = false
      self._manualAutocenterReleaseYawVelocity = 0
      self._manualAutocenterReleasePitchVelocity = 0
      manualAutocenterDebtCancelledThisFrame = true
    end
  end

  -- F7 aligns every GELua vehicle to the captured freecam heading. Each
  -- category publishes a distinct camera-target kind, but all share the same
  -- one-shot orbit rebase and smoothing-history reset as procedural cars.
  local geluaF7Target = target and (
      target.kind == 'envTrafficProceduralCar'
      or target.kind == 'envTrafficProceduralHelicopter'
      or target.kind == 'envTrafficCatalogAirplane'
      or target.kind == 'envTrafficCatalogHovercraft'
      or target.kind == 'envTrafficCatalogBoat')
  if geluaF7Target and _G.envTrafficF7OrbitAlignPending == true then
    _G.envTrafficF7OrbitAlignPending = nil
    -- Reset both the orbit offset AND its world-space forward basis. Resetting
    -- camRot alone leaves the previously tracked direction (often 90 degrees
    -- away) in cameraForwardDir, so the camera still faces the old heading.
    cameraForwardDir:set(flatForwardDir)
    wantedCameraForwardDir = cameraForwardDir
    if self._wantedTargetSmoothDir and self._wantedTargetSmoothDir.set then
      self._wantedTargetSmoothDir:set(flatForwardDir)
    end
    self.camRot.x = 0
    self.camRot.y = -17
    if self.camLastRot and self.camLastRot.set then
      self.camLastRot:set(0, math.rad(-17), 0)
    end
    self._manualAutocenterReleaseYawVelocity = 0
    self._manualAutocenterReleasePitchVelocity = 0
    self._manualAutocenterReleaseTimer = 0
  end

  self.camRot.y = math.min(math.max(self.camRot.y, -85), 85)

  if self.camRot.x > 180 then
    self.camRot.x = self.camRot.x - 360
  elseif self.camRot.x < -180 then
    self.camRot.x = self.camRot.x + 360
  end

  local zoomChange = MoveManager.zoomIn - MoveManager.zoomOut
  if zoomChange ~= 0 then
    local zoomAmount = zoomChange * dtfactor * 0.004 * self.zoomSensitivity

    if zoomChange ~= 0 and self.collision:collidingCamDistance() then
      if zoomChange < 0 then
        self.camDist = self.collision:collidingCamDistance() + zoomAmount
      end
    else
      self.camDist = self.camDist + zoomAmount
    end

    local effectiveMinDist = self.camMinDist

    if self.sizeAwareEnabled == true then
      effectiveMinDist = math.max(effectiveMinDist or 0, self.sizeAwareMinDist or 0)
    end

    self.camDist = math.max(self.camDist, effectiveMinDist)
    U.memory.saveCurrent(self, data, 'manual-zoom')
  end

  local remoteAimLocked = envOverride and target.remoteAimPosition
    and aimOrbitAtPosition(self, targetPos, target.remoteAimPosition, cameraForwardDir, data.dt)
  if not remoteAimLocked then self._remoteAimRing = nil end

  local rotX = math.rad(self.camRot.x)
  local rotY = math.rad(self.camRot.y)
  local dist = self.camDist
  local physicalSmoothedDist = dist

  if self.rotationSmoothing then
    local ratio = 1 / math.max(data.dt * self.rotationSmoothingSpeed, 0.0001)
    local srdif = -sign(self.camLastRot.x - rotX)
    if math.abs(self.camLastRot.x + srdif * 2 * math.pi - rotX) < math.abs(self.camLastRot.x - rotX) then
      self.camLastRot.x = self.camLastRot.x + srdif * 2 * math.pi
    end
    rotX = 1 / (ratio + 1) * rotX + (ratio / (ratio + 1)) * self.camLastRot.x
    rotY = 1 / (ratio + 1) * rotY + (ratio / (ratio + 1)) * self.camLastRot.y
    dist = 1 / (ratio + 1) * self.camDist + (ratio / (ratio + 1)) * self.camLastDist
  end

  -- Keep the smoothed orbit distance in physical/user space. Trailer reverse
  -- close-in is a visual-only reduction applied later. If camLastDist stores
  -- the reduced visual distance, smoothing keeps feeding that shortened value
  -- back after manual takeover and makes the zoom feel stuck.
  physicalSmoothedDist = dist

  calculatedCamPos:set(
    math.sin(rotX) * math.cos(rotY),
    -math.cos(rotX) * math.cos(rotY),
    -math.sin(rotY)
  )

  -- Final hard distance guard.
  -- No speed-based distance pullback. Speed feeling is handled by dynamic FOV only.
  local effectiveMinDist = self.camMinDist

  if self.sizeAwareEnabled == true then
    effectiveMinDist = math.max(effectiveMinDist or 0, self.sizeAwareMinDist or 0)
  end

  -- Trailer front-view distance reduction only.
  -- Reverse no longer feeds trailer autozoom. The reduction is driven by the
  -- actual physical boom side relative to the vehicle nose, with raw orbit yaw
  -- as a fallback. This keeps the normal front reduction but prevents
  -- trailer-added rear distance from feeling like it belongs in front of the
  -- truck when motion-follow has rotated the camera basis during reversing.
  physicalSmoothedDist = math.max(physicalSmoothedDist, effectiveMinDist)
  dist = physicalSmoothedDist

  local trailerFrontContext = self._trailerFrontFrameContext
  if not trailerFrontContext then
    trailerFrontContext = {
      localBoomDir = calculatedCamPos,
      cameraForwardDir = cameraForwardDir,
      flatForwardDir = flatForwardDir
    }
    self._trailerFrontFrameContext = trailerFrontContext
  end
  local trailerFrontReduction = U.trailerMovement.updateFrontDistanceReduction(self, rotX, dist, data.dt, trailerFrontContext)

  if trailerFrontReduction > 0.0001 then
    -- Reduce the min guard by the same amount, otherwise the trailer-aware minimum
    -- would immediately clamp the visual distance back out again.
    local reducedMinDist = math.max(
      self.camMinDist or 0,
      (effectiveMinDist or 0) - trailerFrontReduction
    )

    dist = math.max(dist - trailerFrontReduction, reducedMinDist)
  else
    dist = math.max(dist, effectiveMinDist)
  end

  if runSimCameraEffects == true then
    if cameraForwardDir:squaredLength() < 0.000001 then
      cameraForwardDir:set(wantedCameraForwardDir)
    else
      local autocenterStrength = clamp(safeNumber(self.autocenterStrength, 1), 0, 1)
      local lowSpeedAutocenterMultiplier = U.getLowSpeedAutocenterMultiplier(data, self)
      local lowSpeedAutomaticRotationMultiplier =
        U.getLowSpeedAutomaticRotationMultiplier(data, self)
      local vehicleYawFollowSpeedMultiplier =
        U.getVehicleYawFollowSpeedMultiplier(data, self)
      local rawEffectiveMotionYawFollowMultiplier = safeNumber(motionYawFollowMultiplier, 1)

      local multiplierSmoothing = math.max(
        safeNumber(self.autocenterYawFollowMultiplierSmoothing, 8.0),
        0.001
      )

      local previousMotionYawFollowMultiplier = safeNumber(
        self._smoothedMotionYawFollowMultiplier,
        rawEffectiveMotionYawFollowMultiplier
      )

      local multiplierLerp = 1 - math.exp(
        -multiplierSmoothing * math.min(safeNumber(data.dt, 0.016), 0.05)
      )

      local effectiveMotionYawFollowMultiplier =
        previousMotionYawFollowMultiplier
        + (rawEffectiveMotionYawFollowMultiplier - previousMotionYawFollowMultiplier) * multiplierLerp

      self._smoothedMotionYawFollowMultiplier = effectiveMotionYawFollowMultiplier


      if resetAutocenterBoostActive == true then
        -- Reset / recovery boost:
        -- temporarily restore aggressive autocentering without changing the user's saved settings.
        autocenterStrength = 1
        lowSpeedAutocenterMultiplier = 1
        lowSpeedAutomaticRotationMultiplier = 1
        effectiveMotionYawFollowMultiplier = 1

        
        -- targetAuthority already chose the reset target before interpolation.
        -- Keep this as a safety fallback only.
        wantedCameraForwardDir = wantedCameraForwardDir or pitchAwareForwardDir
      end


    local followSpeed =
      self.vehicleYawFollow
      * vehicleYawFollowSpeedMultiplier
      * effectiveMotionYawFollowMultiplier
      * autocenterStrength
      * lowSpeedAutocenterMultiplier
      * lowSpeedAutomaticRotationMultiplier


      if resetAutocenterBoostActive == true then
        -- Reset boost speed follows orbit sensitivity.
        -- Lower mouse/orbit sensitivity = slower visual reset.
        -- Higher mouse/orbit sensitivity = faster visual reset.
        local resetSensitivity = clamp(safeNumber(self.mouseSensitivity, 1.0), 0.05, 3.0)

        local resetBoostYawFollow =
          safeNumber(self.vehicleYawFollow, 2.0)
          * 14.0
          * resetSensitivity

        followSpeed = math.max(
          followSpeed,
          resetBoostYawFollow
        )

      elseif self._manualResetEaseActive == true then
        -- Existing manual reset recovery can still help, but it should not be the only path.
        followSpeed = math.max(
          followSpeed,
          safeNumber(self.manualResetForwardSmoothing, 9.0)
        )

      end

      -- Give active manual orbit input complete control over the visible yaw basis.
      -- Motion-follow and target-authority may continue calculating their desired target,
      -- but the final autocenter interpolation is frozen until the user releases input.
      -- Reset/recovery easing intentionally remains authoritative.
      if self.autocenterSuppressDuringManualInput == true
          and (manualCameraInput == true or manualAutocenterReleaseActive == true)
          and resetAutocenterBoostActive ~= true
          and self._manualResetEaseActive ~= true then
        followSpeed = 0
      end

      -- The lock supplies orbit angles in this basis, just like manual input.
      if remoteAimLocked then followSpeed = 0 end

      local safeFollowDt = math.min(safeNumber(data.dt, 0.016), 0.05)
      local followAmount = 1 - math.exp(-math.max(safeNumber(followSpeed, 0), 0) * safeFollowDt)

      local fromX = safeNumber(cameraForwardDir.x, 0)
      local fromY = safeNumber(cameraForwardDir.y, 1)
      local fromZ = safeNumber(cameraForwardDir.z, 0)


      local toX = safeNumber(wantedCameraForwardDir and wantedCameraForwardDir.x, fromX)
      local toY = safeNumber(wantedCameraForwardDir and wantedCameraForwardDir.y, fromY)
      local toZ = safeNumber(wantedCameraForwardDir and wantedCameraForwardDir.z, fromZ)



      -- Yaw-step interpolation instead of raw XY vector lerp.
      -- Raw vector lerp behaves badly when from/to are nearly opposite: it shrinks
      -- through the middle first, then normalization can make the visible yaw feel
      -- like it jolts before the turn starts. Yaw stepping keeps a 180-degree
      -- handoff moving immediately and predictably.
      local newX = fromX + (toX - fromX) * followAmount
      local newY = fromY + (toY - fromY) * followAmount
      local newZ = fromZ + (toZ - fromZ) * followAmount

      local fromHorizontalLen = math.sqrt(fromX * fromX + fromY * fromY)
      local toHorizontalLen = math.sqrt(toX * toX + toY * toY)

      if fromHorizontalLen > 0.000001 and toHorizontalLen > 0.000001 then
        local fromYaw = math.atan2(fromX, fromY)
        local toYaw = math.atan2(toX, toY)
        local yawDelta = toYaw - fromYaw

        while yawDelta > math.pi do yawDelta = yawDelta - math.pi * 2 end
        while yawDelta < -math.pi do yawDelta = yawDelta + math.pi * 2 end

        local newYaw = fromYaw + yawDelta * followAmount
        local newHorizontalLen = math.sqrt(math.max(1 - newZ * newZ, 0.000001))

        newX = math.sin(newYaw) * newHorizontalLen
        newY = math.cos(newYaw) * newHorizontalLen
      end


      cameraForwardDir:set(newX, newY, newZ)

      if cameraForwardDir:squaredLength() < 0.000001 then
        U.setVec3Scalars(cameraForwardDir, pitchAwareForwardDir, 0, 1, 0)
      else
        cameraForwardDir:normalize()
      end
    end
  end
  -- Build the orbit boom using scalar basis math instead of:
  --   tempQuat:setFromDir(cameraForwardDir, vecZ)
  --   calculatedCamPos:setRotate(tempQuat)
  --
  -- Those mathlib paths use nested push3() temp vectors. During reverse/J-turn
  -- handoff, the gameplay drift extension can run in the same frame and expose
  -- push3 stack imbalance as mathlib.lua:701.
  local localBoomX = safeNumber(calculatedCamPos.x, 0)
  local localBoomY = safeNumber(calculatedCamPos.y, -1)
  local localBoomZ = safeNumber(calculatedCamPos.z, 0)

  cameraRightDir:setCross(cameraForwardDir, vecZ)

  if cameraRightDir:squaredLength() < 0.000001 then
    cameraRightDir:set(1, 0, 0)
  else
    cameraRightDir:normalize()
  end

  cameraUpDir:setCross(cameraRightDir, cameraForwardDir)

  if cameraUpDir:squaredLength() < 0.000001 then
    cameraUpDir:set(vecZ)
  else
    cameraUpDir:normalize()
  end

  calculatedCamPos:set(
    (cameraRightDir.x or 0) * localBoomX
      + (cameraForwardDir.x or 0) * localBoomY
      + (cameraUpDir.x or 0) * localBoomZ,

    (cameraRightDir.y or 0) * localBoomX
      + (cameraForwardDir.y or 0) * localBoomY
      + (cameraUpDir.y or 0) * localBoomZ,

    (cameraRightDir.z or 0) * localBoomX
      + (cameraForwardDir.z or 0) * localBoomY
      + (cameraUpDir.z or 0) * localBoomZ
  )

  -- Dynamic FOV dolly-zoom compensation.
  -- Normal dynamic FOV only changes projection, which can make the whole vehicle feel
  -- farther away. This optional visual-only compensation moves the camera boom closer
  -- as FOV widens, using the classic dolly-zoom distance ratio:
  --   newDist = oldDist * tan(baseFov/2) / tan(currentFov/2)
  -- Strength blends from old behavior (0) to full compensation (1).
  if self.dynamicFovEnabled == true then
    local dollyZoomFeel = clamp(safeNumber(self.dynamicFovDollyZoomFeel, 0), 0, 1)

    if dollyZoomFeel > 0.0001 then
      local baseFovForDolly = clamp(safeNumber(self.fov, 65), 1, 170)
      local currentFovForDolly = clamp(safeNumber(self.currentFov, baseFovForDolly), 1, 170)

      if currentFovForDolly > baseFovForDolly + 0.001 then
        local baseTan = math.tan(math.rad(baseFovForDolly) * 0.5)
        local currentTan = math.tan(math.rad(currentFovForDolly) * 0.5)

        if currentTan > 0.000001 and baseTan > 0.000001 then
          local fullDollyFactor = clamp(baseTan / currentTan, 0.05, 1)
          local dollyFactor = 1 + (fullDollyFactor - 1) * dollyZoomFeel
          local visualMinDist = math.max(safeNumber(self.camMinDist, 0.05), 0.05)

          dist = math.max(dist * dollyFactor, visualMinDist)
          self._lastDynamicFovDollyFactor = dollyFactor
          self._lastDynamicFovDollyDistance = dist
        else
          self._lastDynamicFovDollyFactor = 1
          self._lastDynamicFovDollyDistance = dist
        end
      else
        self._lastDynamicFovDollyFactor = 1
        self._lastDynamicFovDollyDistance = dist
      end
    else
      self._lastDynamicFovDollyFactor = 1
      self._lastDynamicFovDollyDistance = dist
    end
  else
    self._lastDynamicFovDollyFactor = 1
    self._lastDynamicFovDollyDistance = dist
  end

  calculatedCamPos:setScaled(dist)

  -- GTA-style off-center shoulder offset.
  -- Turn Offset / turnLean has been removed. G-force offset bias now owns the dynamic
  -- cornering/body-load feel, while this path keeps only the user-defined static
  -- side offset.

  -- User-defined side offset should be physically vehicle-relative, not camera-relative.
  -- Positive/negative sideOffset now stays on the same real side of the vehicle
  -- even when reverse rotates the camera basis.
  local userSideOffsetAmount = safeNumber(self.sideOffset, 0)
  local forwardX = safeNumber(flatForwardDir and flatForwardDir.x, 0)
  local forwardY = safeNumber(flatForwardDir and flatForwardDir.y, 1)
  local forwardLen = math.sqrt(forwardX * forwardX + forwardY * forwardY)

  if forwardLen < 0.000001 then
    forwardX = safeNumber(cameraForwardDir and cameraForwardDir.x, 0)
    forwardY = safeNumber(cameraForwardDir and cameraForwardDir.y, 1)
    forwardLen = math.sqrt(forwardX * forwardX + forwardY * forwardY)
  end

  if forwardLen < 0.000001 then
    forwardX = 0
    forwardY = 1
    forwardLen = 1
  end

  forwardX = forwardX / forwardLen
  forwardY = forwardY / forwardLen

  -- Same convention as cameraRightDir:setCross(cameraForwardDir, vecZ),
  -- but scalar-only so we avoid BeamNG mathlib setCross/set(vec) weirdness.
  local physicalRightX = forwardY
  local physicalRightY = -forwardX
  local physicalRightZ = 0

  cameraSideOffset:set(
    physicalRightX * userSideOffsetAmount,
    physicalRightY * userSideOffsetAmount,
    physicalRightZ * userSideOffsetAmount
  )


  -- Split the side offset into a look-target shift and a camera-position shift.
  -- Avoid inline vec3 * number expressions here because BeamNG's vec3 math can
  -- throw "attempt to index local 'x'" during vehicle reload/spawn.
  targetSideOffset:set(cameraSideOffset)
  targetSideOffset:setScaled(self.targetSideOffsetFactor)

  camSideOffset:set(cameraSideOffset)
  camSideOffset:setScaled(1 - self.targetSideOffsetFactor)

  if runSimCameraEffects == true then
    targetPos:setAdd(targetSideOffset)
  end

  camPos:set(targetPos)
  camPos:setAdd(calculatedCamPos)
  camPos:setAdd(camSideOffset)


  -- Speed-based camera lift.
  -- Uses the same bridged airspeed source as dynamic FOV / speed shake.
  if runSimCameraEffects == true then
    local liftSpeed = math.abs(frameSpeed or 0)
    local liftSpeedSource = frameSpeedSource or 'unknown'

    local liftFactor = clamp(liftSpeed / math.max(self.speedLiftMaxSpeed, 0.001), 0, 1)

    -- Smooth ease-in, similar to dynamic FOV but a touch softer.
    liftFactor = math.pow(liftFactor, 1.35)

    local wantedLiftOffset = liftFactor * self.speedLiftMaxAdd
    self.speedLiftOffset = self.speedLiftOffset or 0

    local safeDt = effectDt
    local liftLerp = 1 - math.exp(-self.speedLiftSmoothing * safeDt)
    self.speedLiftOffset = self.speedLiftOffset + (wantedLiftOffset - self.speedLiftOffset) * liftLerp

    focusOffset:set(vecZ)
    focusOffset:setScaled(self.speedLiftOffset)
    camPos:setAdd(focusOffset)

    self._lastSpeedLiftSource = liftSpeedSource
    self._lastSpeedLiftSpeed = liftSpeed
  else
    self.speedLiftOffset = 0
  end

  if self._configuratorSoftRefreshPending == true then
    -- Accept the first post-rebuild solve directly. This avoids blending from
    -- the old vehicle geometry into the new target and creating a vertical bob.
    self.lastCamPos:set(camPos)
    self.lastTargetPos:set(targetPos)
    self._configuratorSoftRefreshPending = false
  elseif self.positionSmoothing and self.cameraResetted == 0 then
    local posRatio = clamp(data.dt * self.positionSmoothingSpeed, 0, 1)
    camPos:setLerp(self.lastCamPos, camPos, posRatio)
  end



  -- Keep the normal orbit history independent of the temporary rear view.
  self.lastCamPos:set(camPos)
  if data.lookBack then
    local horizontalDist = dist * math.cos(rotY)
    camPos:set(
      targetPos.x + forwardX * horizontalDist + camSideOffset.x,
      targetPos.y + forwardY * horizontalDist + camSideOffset.y,
      targetPos.z - dist * math.sin(rotY) + camSideOffset.z + self.speedLiftOffset
    )
  end

  -- Trailer envelope aim bias.
  -- This does not move targetPos or camPos. It only changes the point used for
  -- resultRot, so the camera can visually favor the wide side of a jackknifed
  -- truck/trailer train without acceleration/body lag.
  trailerAimTargetPos:set(targetPos)

  if self.trailerEnvelopeAimEnabled == true then
    local aimSide = self._trailerEnvelopeAimSide or 0

    if math.abs(aimSide) > 0.0001 then
      -- Use physical vehicle-right for trailer/jackknife aim.
      -- Do not use cameraRightDir here: when the user grabs the camera during
      -- reverse, the manual rebase restores cameraForwardDir to normal, which
      -- flips cameraRightDir and causes the trailer aim offset to snap sides.
      local trailerAimPhysicalRightX = safeNumber(flatForwardDir and flatForwardDir.y, 1)
      local trailerAimPhysicalRightY = -safeNumber(flatForwardDir and flatForwardDir.x, 0)
      local trailerAimPhysicalRightLen = math.sqrt(
        trailerAimPhysicalRightX * trailerAimPhysicalRightX
        + trailerAimPhysicalRightY * trailerAimPhysicalRightY
      )

      if trailerAimPhysicalRightLen < 0.000001 then
        trailerAimTargetOffset:set(cameraRightDir)
      else
        trailerAimTargetOffset:set(
          trailerAimPhysicalRightX / trailerAimPhysicalRightLen,
          trailerAimPhysicalRightY / trailerAimPhysicalRightLen,
          0
        )
      end
      -- Physical vehicle-right already keeps the trailer/jackknife aim on the
      -- correct real side during reverse and manual grab.
      -- Do not apply an additional reverse sign flip here, or the correction
      -- gets inverted again.
      local appliedAimSide = -aimSide

      trailerAimTargetOffset:setScaled(appliedAimSide)

      self._trailerEnvelopeAimFrontViewFactor = 0
      self._trailerEnvelopeAimReverseFlipLatched = false
      self._trailerEnvelopeAimReverseFlipLatchedDebug = false
      self._trailerEnvelopeAimReverseFlipBlend = 0
      self._trailerEnvelopeAimReverseFlipBlendDebug = 0
      self._trailerEnvelopeAimForwardReleaseTimer = 0
      self._trailerEnvelopeAimAppliedSide = appliedAimSide

      trailerAimTargetPos:setAdd(trailerAimTargetOffset)
    end
  end

  -- Calculate aim from the clean, non-shaken camera position.
  -- The shake below only offsets final position, so the camera keeps looking along the chosen aim.
  cleanAimDir:set(
    (trailerAimTargetPos.x or 0) - (camPos.x or 0),
    (trailerAimTargetPos.y or 0) - (camPos.y or 0),
    (trailerAimTargetPos.z or 0) - (camPos.z or 0)
  )

  if cleanAimDir:squaredLength() < 0.000001 then
    U.setVec3Scalars(cleanAimDir, cameraForwardDir, 0, 1, 0)
  else
    cleanAimDir:normalize()
  end

  U.setQuatFromDirUpScalars(resultRot, cleanAimDir, vecZ)

  actualCameraOffsetDir:set(calculatedCamPos)

  if actualCameraOffsetDir:squaredLength() > 0.000001 then
    actualCameraOffsetDir:normalize()
  end

  data.res.pos:set(camPos)



  -- Heavy handheld speed-based X/Y sway.
  -- Applied after aim is calculated, so the camera keeps looking straight ahead.
  -- Use the same bridged airspeed source as dynamic FOV.
  -- This avoids idle / camera-data noise from data.speed or data.vel.
  local speed, speedSource = frameSpeed, frameSpeedSource
  speed = math.abs(speed or 0)
  self._lastShakeSpeedSource = speedSource
  self._lastShakeRawSpeed = speed

  if runSimCameraEffects ~= true then
    shakeTargetOffset:set(0, 0, 0)
    shakeSmoothedOffset:set(0, 0, 0)
  else

    -- Deadzone so idle/creep/noisy speed does not create camera shake.
    local speedShakeStartSpeed = self.speedShakeStartSpeed or 3.0

    local shakeAmount = 0
    if speed > speedShakeStartSpeed then
      shakeAmount = clamp(
        (speed - speedShakeStartSpeed) / math.max(self.speedShakeMaxSpeed - speedShakeStartSpeed, 0.001),
        0,
        1
      )
    end

    -- Ease in gently with speed so it does not twitch at low speed.
    -- Higher curve = more biased toward the top end of the speed range.
    shakeAmount = math.pow(
      shakeAmount,
      math.max(self.speedShakeCurvePower or 2.0, 0.001)
    ) * self.speedShakeStrength


    self._shakeTime = (self._shakeTime or 0) + effectDt
    local shakeTime = self._shakeTime

    -- Low-frequency layered motion, more like a person fighting camera weight.
    local swayX =
      math.sin(shakeTime * self.speedShakeFrequency * 6.28318) * 0.70 +
      math.sin((shakeTime * self.speedShakeFrequency * 0.43 + 1.7) * 6.28318) * 0.30

    local swayY =
      math.sin((shakeTime * self.speedShakeFrequency * 0.78 + 0.41) * 6.28318) * 0.65 +
      math.sin((shakeTime * self.speedShakeFrequency * 0.31 + 2.4) * 6.28318) * 0.35

    shakeTargetOffset:set(0, 0, 0)

    if shakeAmount <= 0.000001 then
      shakeSmoothedOffset:set(0, 0, 0)
    end

    -- X axis: camera right.
    shakeOffset:set(cameraRightDir)
    shakeOffset:setScaled(swayX * shakeAmount)
    shakeTargetOffset:setAdd(shakeOffset)

    -- Y axis: horizon-up/screen-up-ish.
    shakeOffset:set(vecZ)
    shakeOffset:setScaled(swayY * shakeAmount * 0.65)
    shakeTargetOffset:setAdd(shakeOffset)

    -- Smooth the sway so it feels like a heavy camera, not vibration.
    local safeShakeDt = effectDt
    local shakeLerp = 1 - math.exp(-math.max(safeNumber(self.speedShakeSmoothing, 0), 0) * safeShakeDt)
    shakeSmoothedOffset:setLerp(shakeSmoothedOffset, shakeTargetOffset, shakeLerp)

    data.res.pos:setAdd(shakeSmoothedOffset)
  end


  -- Human-stabilized roll nudge follows a small amount of vehicle roll.
  U.rollNudge.update(data, self, {
    upDir = upDir,
    cameraRightDir = cameraRightDir,
    vehicleForwardDir = flatForwardDir,
    aimDir = cleanAimDir,
    vecZ = vecZ
  })

  U.rollNudge.apply(resultRot, self, {
    aimDir = cleanAimDir,
    vecZ = vecZ
  })

  data.res.rot:set(resultRot)

  local finalFov = self.fov

  if runSimCameraEffects ~= true then
    -- While physics is paused, keep the last visible FOV exactly where it is.
    -- Do not resample speed, ease visualSpeed, or let currentFov breathe back toward base.
    self.visualSpeed = self.visualSpeed or 0
    self.currentFov = self.currentFov or self.fov
  else
    -- Smoothed visual speed for camera effects.
    -- Prefer bridged Vehicle Lua electrics.values.airspeed instead of camera update velocity.
    local rawSpeed, speedSource = frameSpeed, frameSpeedSource
    self.visualSpeed = self.visualSpeed or rawSpeed
    self._lastFovSpeedSource = speedSource
    self._lastFovRawSpeed = rawSpeed

    if self.dynamicFovNotify == true then
      self._dynamicFovNotifyTimer = math.max((self._dynamicFovNotifyTimer or 0) - data.dt, 0)

      if self._dynamicFovNotifyTimer <= 0 then
        ui_message(
          string.format(
            'FOV speed: %s | raw %.2f | visual %.2f | fov %.2f',
            tostring(speedSource),
            tonumber(rawSpeed) or 0,
            tonumber(self.visualSpeed) or 0,
            tonumber(self.currentFov) or 0
          ),
          0.9,
          'info',
          'info'
        )

        self._dynamicFovNotifyTimer = self.dynamicFovNotifyCooldown or 1.0
      end
    end

    local safeDt = effectDt

    -- If physics pause or a transient update reports near-zero speed while we were moving,
    -- ease down very slowly instead of snapping the FOV back to base.
    local speedSmoothing
    if rawSpeed > self.visualSpeed then
      speedSmoothing = self.visualSpeedRiseSmoothing
    else
      speedSmoothing = self.visualSpeedFallSmoothing

      if rawSpeed < 0.25 and self.visualSpeed > 5 then
        speedSmoothing = math.min(speedSmoothing, 0.18)
      end
    end

    local speedLerp = 1 - math.exp(-speedSmoothing * safeDt)
    self.visualSpeed = self.visualSpeed + (rawSpeed - self.visualSpeed) * speedLerp

    if self.dynamicFovEnabled == true then
      local speedFactor = clamp(self.visualSpeed / math.max(self.dynamicFovMaxSpeed, 0.001), 0, 1)

      -- Smooth ease-in so it does not feel linear/twitchy.
      -- More noticeable earlier than squared easing, but still smooth.
      speedFactor = math.pow(speedFactor, 1.35)

      finalFov = self.fov + speedFactor * self.dynamicFovMaxAdd
    end

    self.currentFov = self.currentFov or self.fov
    local fovLerp = 1 - math.exp(-self.dynamicFovSmoothing * effectDt)
    self.currentFov = self.currentFov + (finalFov - self.currentFov) * fovLerp
  end

  data.res.fov = self.currentFov
  data.res.targetPos:set(targetPos)



  if simPaused == true and runPausedCatchupFrame == true then
    local remainingSettleFrames = safeNumber(self._ellexiumOrbitPausedCatchupSettleFramesLeft, 0)

    if remainingSettleFrames > 0 then
      local desiredRotXDeg = safeNumber(self.camRot and self.camRot.x, 0)
      local desiredRotYDeg = safeNumber(self.camRot and self.camRot.y, 0)
      local currentRotXDeg = math.deg(safeNumber(rotX, 0))
      local currentRotYDeg = math.deg(safeNumber(rotY, 0))

      local yawErrorDeg = wrappedAngleDiffDeg(currentRotXDeg, desiredRotXDeg)
      local pitchErrorDeg = math.abs(currentRotYDeg - desiredRotYDeg)
      local forwardErrorDeg = U.angleDeg2(cameraForwardDir, wantedCameraForwardDir)
      local distanceError = math.abs(safeNumber(physicalSmoothedDist, 0) - safeNumber(self.camDist, 0))

      local visualError = math.max(
        yawErrorDeg / 2.0,
        pitchErrorDeg / 1.0,
        forwardErrorDeg / 2.0,
        distanceError / 0.05
      )

      self._ellexiumOrbitPausedCatchupLastVisualError = visualError
      self._ellexiumOrbitPausedCatchupLastYawErrorDeg = yawErrorDeg
      self._ellexiumOrbitPausedCatchupLastPitchErrorDeg = pitchErrorDeg
      self._ellexiumOrbitPausedCatchupLastForwardErrorDeg = forwardErrorDeg
      self._ellexiumOrbitPausedCatchupLastDistanceError = distanceError

      self._ellexiumOrbitPausedCatchupMinFramesLeft = math.max(
        safeNumber(self._ellexiumOrbitPausedCatchupMinFramesLeft, 0) - 1,
        0
      )

      local visuallySettled = yawErrorDeg <= 2.0
        and pitchErrorDeg <= 1.0
        and forwardErrorDeg <= 2.0
        and distanceError <= 0.05

      if visuallySettled == true
          and safeNumber(self._ellexiumOrbitPausedCatchupMinFramesLeft, 0) <= 0 then
        self._ellexiumOrbitPausedCatchupSettleFramesLeft = 0
      else
        self._ellexiumOrbitPausedCatchupSettleFramesLeft = math.max(remainingSettleFrames - 1, 0)
      end
    end
  elseif simPaused ~= true then
    self._ellexiumOrbitPausedCatchupSettleFramesLeft = 0
    self._ellexiumOrbitPausedCatchupMinFramesLeft = 0
    self._ellexiumOrbitPausedCatchupLastVisualError = 0
  end

  U.memory.updateSaveTimer(self, data)

  self.lastTargetPos:set(targetPos)
  self.camLastRot:set(rotX, rotY, 0)
  self.camLastDist = physicalSmoothedDist
  self.cameraResetted = math.max(self.cameraResetted - 1, 0)

  if data ~= nil and data.pos ~= nil then
    self._ellexiumOrbitLastDataPos = self._ellexiumOrbitLastDataPos or vec3()
    self._ellexiumOrbitLastDataPos:set(data.pos)
    self._ellexiumOrbitLastDataPosReady = true
  end

  self._ellexiumOrbitWasSimPaused = simPaused == true
  self._ellexiumOrbitLastUpdateClock = pauseClockNow

  U.memory.updateManualResetCommit(self, data)
  U.memory.clearResetSuppressIfSettled(self)

  if self.cameraResetted <= 0 then
    self._cameraResetSuppressMemoryRestore = false
  end


  self.collision:update(data)
  if appliedHandoff then
    local dx,dy,dz=data.res.pos.x-targetPos.x,data.res.pos.y-targetPos.y,data.res.pos.z-targetPos.z
    log('I','EllexiumOrbit.Handoff',string.format('RENDER_POSE player=%d host=%d actor=%d distance=%.3f smoothed=%.3f rendered=%.3f fov=%.3f',handoff.player,handoff.host,handoff.actor,self.camDist,self.camLastDist,math.sqrt(dx*dx+dy*dy+dz*dz),data.res.fov))
  end

  if pausedCatchupArtificialDt == true then
    data.dt = originalDataDt
  end


  if envOverride==true then saveProceduralOrbitState(self, data) end
  if envOverride then
    restoreEnvTrafficTarget(data, self, envOriginalPos, envOriginalVel, envOriginalSpeed, envOriginalVeh, envOriginalTarget, envOriginalRefNodes)
  end
  return true
end

orbitCommands.register({
  getActiveInstance = function()
    return activeEllexiumOrbitInstance
  end,

  requestSettingsRefresh = function(resetAfterRefresh)
    ellexiumOrbitRefreshRequested = true
    if resetAfterRefresh == true then
      ellexiumOrbitResetAfterRefreshRequested = true
    end
  end
})

-- Publish the capability as soon as the mode is loaded, not only when selected.
-- The extension has no update hook and does not instantiate a camera.
if extensions and not extensions.ellexiumOrbitCommands then
  extensions.load('ellexiumOrbitCommands')
end

return function(...)
  local o = ... or {}
  setmetatable(o, C)
  o:init()

  activeEllexiumOrbitInstance = o

  -- Recover if the public extension was unloaded independently of the camera.
  if extensions and not extensions.ellexiumOrbitCommands then
    extensions.load('ellexiumOrbitCommands')
  end

  return o
end
