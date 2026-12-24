-- Camera target authority: reset basis and low-speed hold.
-- Result record is owned by the camera instance and read synchronously.

local FIXED = require('envTrafficOrbitModules/constants')
local TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_ENABLED = FIXED.envTrafficOrbitTargetAuthorityLowSpeedCameraBlendEnabled
local TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_FULL_SPEED = FIXED.envTrafficOrbitTargetAuthorityLowSpeedCameraBlendFullSpeed
local TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_CLEAR_SPEED = FIXED.envTrafficOrbitTargetAuthorityLowSpeedCameraBlendClearSpeed
local TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_CURVE = FIXED.envTrafficOrbitTargetAuthorityLowSpeedCameraBlendCurve
local TARGET_AUTHORITY_CAMERA_BLEND_SMOOTHING = FIXED.envTrafficOrbitTargetAuthorityCameraBlendSmoothing
local TARGET_AUTHORITY_PARK_CAMERA_HOLD_SPEED = FIXED.envTrafficOrbitTargetAuthorityParkCameraHoldSpeed
local TARGET_AUTHORITY_PARK_CAMERA_HOLD_MIN_BLEND = FIXED.envTrafficOrbitTargetAuthorityParkCameraHoldMinBlend
local TARGET_AUTHORITY_LOW_SPEED_MIN_MEANINGFUL_BLEND = FIXED.envTrafficOrbitTargetAuthorityLowSpeedMinMeaningfulBlend
local MOTION_FOLLOW_PHYSICAL_REVERSE_MIN_ACTIVE_PROGRESS = FIXED.envTrafficOrbitMotionFollowPhysicalReverseMinActiveProgress

local M = {}

local util = require('envTrafficOrbitModules/util')
local safeNumber = util.safeNumber

local outTargetDir = vec3()
local baseTargetDir = vec3()
local cameraHoldDir = vec3()

local function clampLocal(v, lo, hi)
  v = tonumber(v) or 0
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function smooth01(v)
  v = clampLocal(v, 0, 1)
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

local function getSpeed2d(data)
  local vx = safeNumber(data and data.vel and data.vel.x, 0)
  local vy = safeNumber(data and data.vel and data.vel.y, 0)
  return math.sqrt(vx * vx + vy * vy)
end

local function setNormalizedOrFallback(out, src, fallbackX, fallbackY, fallbackZ)
  if not out then
    return false
  end

  out:set(
    safeNumber(src and src.x, fallbackX or 0),
    safeNumber(src and src.y, fallbackY or 1),
    safeNumber(src and src.z, fallbackZ or 0)
  )

  if out:squaredLength() < 0.000001 then
    out:set(fallbackX or 0, fallbackY or 1, fallbackZ or 0)
  end

  if out:squaredLength() < 0.000001 then
    out:set(0, 1, 0)
    return false
  end

  out:normalize()
  return true
end

local function blendNormalized(out, a, b, amount)
  amount = clampLocal(amount, 0, 1)

  local ax = safeNumber(a and a.x, 0)
  local ay = safeNumber(a and a.y, 1)
  local az = safeNumber(a and a.z, 0)

  local bx = safeNumber(b and b.x, ax)
  local by = safeNumber(b and b.y, ay)
  local bz = safeNumber(b and b.z, az)

  out:set(
    ax + (bx - ax) * amount,
    ay + (by - ay) * amount,
    az + (bz - az) * amount
  )

  if out:squaredLength() < 0.000001 then
    out:set(a or b or baseTargetDir)
  end

  if out:squaredLength() < 0.000001 then
    out:set(0, 1, 0)
  else
    out:normalize()
  end

  return out
end

function M.initState(self)
  self._targetAuthorityResult = self._targetAuthorityResult or {}
  self._targetAuthoritySmoothedCameraBlend = 0
end

function M.resetState(self)
  self._targetAuthoritySmoothedCameraBlend = 0
end

function M.update(data, self, ctx)
  ctx = ctx or {}

  local motionTargetDir = ctx.motionTargetDir or ctx.wantedCameraForwardDir or ctx.pitchAwareForwardDir
  local cameraForwardDir = ctx.cameraForwardDir
  local flatForwardDir = ctx.flatForwardDir
  local pitchAwareForwardDir = ctx.pitchAwareForwardDir or flatForwardDir
  local motionFollowResult = ctx.motionFollowResult or {}
  local resetAutocenterBoostActive = ctx.resetAutocenterBoostActive == true

  local speed2d = getSpeed2d(data)
  local physicalProgress = clampLocal(
    safeNumber(motionFollowResult.physicalReverseProgress, 0),
    0,
    1
  )


  setNormalizedOrFallback(
    baseTargetDir,
    motionTargetDir,
    safeNumber(pitchAwareForwardDir and pitchAwareForwardDir.x, 0),
    safeNumber(pitchAwareForwardDir and pitchAwareForwardDir.y, 1),
    safeNumber(pitchAwareForwardDir and pitchAwareForwardDir.z, 0)
  )

  -- Reset/recovery is still allowed to own the target completely.
  if resetAutocenterBoostActive == true then
    setNormalizedOrFallback(
      outTargetDir,
      pitchAwareForwardDir,
      safeNumber(flatForwardDir and flatForwardDir.x, 0),
      safeNumber(flatForwardDir and flatForwardDir.y, 1),
      0
    )
    self._targetAuthoritySmoothedCameraBlend = 0

    local result = self._targetAuthorityResult
    result.wantedCameraForwardDir = outTargetDir
    result.targetAuthority = 1
    result.lowSpeedCameraBlend = 0
    return result
  end

  local cameraBlend = 0

  if TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_ENABLED ~= false then

    cameraBlend = 1 - range01(
      speed2d,
      TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_FULL_SPEED,
      TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_CLEAR_SPEED
    )

    local curve = math.max(
      TARGET_AUTHORITY_LOW_SPEED_CAMERA_BLEND_CURVE,
      0.001
    )

    cameraBlend = math.pow(clampLocal(cameraBlend, 0, 1), curve)

    -- Physical reverse progress owns its own target. At low speed we do not blend
    -- that target toward the current camera, because that reintroduces the old
    -- “arguments” as a slow yaw walk. The camera can still hold because
    -- motionFollow can return yawFollowMultiplier=0 when the vehicle is stopped.
    if physicalProgress > MOTION_FOLLOW_PHYSICAL_REVERSE_MIN_ACTIVE_PROGRESS then
      cameraBlend = 0
    elseif speed2d <= TARGET_AUTHORITY_PARK_CAMERA_HOLD_SPEED
      and cameraBlend >= TARGET_AUTHORITY_PARK_CAMERA_HOLD_MIN_BLEND then

      cameraBlend = 1
      self._targetAuthoritySmoothedCameraBlend = 1
    end
  end

  local rawCameraBlend = cameraBlend
  local blendSmoothing = math.max(
    TARGET_AUTHORITY_CAMERA_BLEND_SMOOTHING,
    0.001
  )

  local safeDt = math.min(safeNumber(data and data.dt, 0.016), 0.05)
  local previousBlend = safeNumber(self._targetAuthoritySmoothedCameraBlend, rawCameraBlend)
  local blendLerp = 1 - math.exp(-blendSmoothing * safeDt)

  cameraBlend = previousBlend + (rawCameraBlend - previousBlend) * blendLerp
  cameraBlend = clampLocal(cameraBlend, 0, 1)

  if cameraBlend < TARGET_AUTHORITY_LOW_SPEED_MIN_MEANINGFUL_BLEND then
    cameraBlend = 0
  end

  self._targetAuthoritySmoothedCameraBlend = cameraBlend

  if cameraBlend > 0.0001 then
    setNormalizedOrFallback(
      cameraHoldDir,
      cameraForwardDir,
      safeNumber(baseTargetDir.x, 0),
      safeNumber(baseTargetDir.y, 1),
      safeNumber(baseTargetDir.z, 0)
    )

    blendNormalized(outTargetDir, baseTargetDir, cameraHoldDir, cameraBlend)
  else
    outTargetDir:set(baseTargetDir)
  end

  if outTargetDir:squaredLength() < 0.000001 then
    outTargetDir:set(pitchAwareForwardDir or flatForwardDir or baseTargetDir)
  end

  -- Do not hard-preserve cameraForwardDir.z here.
  -- That stale-Z preserve made targetAuthority a pitch lock: the hill-aware
  -- pitch target could be calculated correctly, then immediately overwritten
  -- by the current camera pitch, so pitch follow would react briefly and get
  -- trapped. Low-speed camera hold already blends toward cameraHoldDir above,
  -- including its Z, so simple normalization is enough.
  if outTargetDir:squaredLength() < 0.000001 then
    outTargetDir:set(0, 1, 0)
  else
    outTargetDir:normalize()
  end

  local result = self._targetAuthorityResult
  result.wantedCameraForwardDir = outTargetDir
  result.targetAuthority = 1 - cameraBlend
  result.lowSpeedCameraBlend = cameraBlend
  return result
end

return M

