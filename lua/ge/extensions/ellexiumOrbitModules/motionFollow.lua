



-- ELLEXIUM ORBIT MOTION FOLLOW
--
-- Physical-travel camera target.
-- Reverse is no longer a binary mode, latch, or ownership state.
-- The rear-facing blend is an odometer:
--   backing up adds progress
--   moving forward removes progress
--   stopped holds progress
--
-- Slide/spin still use velocity direction, but the forward/rear handoff itself is
-- driven by distance traveled along the vehicle's physical forward axis.

local M = {}

local wantedDir = vec3(0, 1, 0)
local velocityDir = vec3(0, 1, 0)
local rearDir = vec3(0, -1, 0)
local blendedDir = vec3(0, 1, 0)
local tempPreferredDir = vec3(0, 1, 0)

local function safeNumber(v, fallback)
  v = tonumber(v)
  if v == nil then return fallback end
  if v ~= v then return fallback end
  if v == math.huge or v == -math.huge then return fallback end
  return v
end

local function clamp(v, lo, hi)
  v = safeNumber(v, lo)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function smooth01(v)
  v = clamp(v, 0, 1)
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

local function normalizeAngleRad(v)
  while v > math.pi do v = v - math.pi * 2 end
  while v < -math.pi do v = v + math.pi * 2 end
  return v
end

local function yawOfDir(v, fallbackYaw)
  local x = safeNumber(v and v.x, 0)
  local y = safeNumber(v and v.y, 1)

  if math.abs(x) + math.abs(y) < 0.000001 then
    return fallbackYaw or 0
  end

  return math.atan2(x, y)
end

local function dirFromYawPitch(out, yaw, z)
  local safeZ = clamp(safeNumber(z, 0), -0.98, 0.98)
  local xy = math.sqrt(math.max(1 - safeZ * safeZ, 0.000001))

  out:set(
    math.sin(yaw) * xy,
    math.cos(yaw) * xy,
    safeZ
  )

  if out:squaredLength() < 0.000001 then
    out:set(0, 1, 0)
  else
    out:normalize()
  end
end

local function normalize2Into(out, x, y, fallback)
  local len = math.sqrt(x * x + y * y)

  if len < 0.000001 then
    if fallback then
      out:set(fallback)
    else
      out:set(0, 1, 0)
    end
    return false
  end

  out:set(x / len, y / len, 0)
  return true
end

local function copyNormalizedInto(out, src, fallback)
  out:set(
    safeNumber(src and src.x, fallback and fallback.x or 0),
    safeNumber(src and src.y, fallback and fallback.y or 1),
    safeNumber(src and src.z, fallback and fallback.z or 0)
  )

  if out:squaredLength() < 0.000001 then
    if fallback then
      out:set(fallback)
    else
      out:set(0, 1, 0)
    end
  end

  if out:squaredLength() < 0.000001 then
    out:set(0, 1, 0)
  else
    out:normalize()
  end
end

local function blendVec(out, a, b, t, preferredDir)
  -- Stable yaw blend instead of raw vector lerp.
  -- Raw lerp between forward and rear degenerates around 0.5 because the vectors
  -- are opposites. This chooses a consistent side from the previous/camera basis.
  t = clamp(t, 0, 1)

  local aYaw = yawOfDir(a, 0)
  local bYaw = yawOfDir(b, aYaw)
  local delta = normalizeAngleRad(bYaw - aYaw)

  if math.abs(math.abs(delta) - math.pi) < math.rad(2.0) then
    local preferredYaw = yawOfDir(preferredDir or out, aYaw)
    local preferredDelta = normalizeAngleRad(preferredYaw - aYaw)
    local side = preferredDelta >= 0 and 1 or -1

    if math.abs(preferredDelta) < math.rad(2.0) then
      side = 1
    end

    delta = math.pi * side
  end

  local z = safeNumber(a and a.z, 0) + (safeNumber(b and b.z, 0) - safeNumber(a and a.z, 0)) * t
  dirFromYawPitch(out, aYaw + delta * t, z)
end

local function smoothStep(current, target, riseLerp, fallLerp)
  current = safeNumber(current, 0)
  target = safeNumber(target, 0)
  local lerp = target > current and riseLerp or fallLerp
  return current + (target - current) * lerp
end

local function setLastPos(self, data)
  if not self._motionFollowLastPos then
    self._motionFollowLastPos = vec3()
  end

  if data and data.pos then
    self._motionFollowLastPos:set(data.pos)
    self._motionFollowLastPosReady = true
  else
    self._motionFollowLastPosReady = false
  end
end

function M.initState(self)
  self._motionFollowResult = self._motionFollowResult or {}
  self.motionFollowFactor = 0
  self.motionFollowReverseFactor = 0
  self.motionFollowSlideFactor = 0
  self.motionFollowSpinFactor = 0
  self.motionFollowYawFollowMultiplier = 1

  self._motionFollowNotifyTimer = 0

  self._motionFollowPhysicalReverseProgress = 0
  self._motionFollowPhysicalReverseWasEnabled = nil
  self._motionFollowManualCameraSuppressed = false
  self._motionFollowManualCameraAuthority = 1
  self._motionFollowLastPos = vec3()
  self._motionFollowLastPosReady = false

  self._motionFollowLastVelocityDir = vec3(0, 1, 0)
  self._motionFollowLastWantedDir = vec3(0, 1, 0)
  self._motionFollowLastRawTargetDir = vec3(0, 1, 0)
end

function M.resetState(self)
  M.initState(self)
end

function M.update(data, self, ctx)
  ctx = ctx or {}

  local bodyForward = ctx.pitchAwareForwardDir or ctx.flatForwardDir
  local flatForward = ctx.flatForwardDir or bodyForward
  local leftDir = ctx.leftDir
  local cameraForwardDir = ctx.cameraForwardDir

  if not bodyForward then
    wantedDir:set(0, 1, 0)
    local result = self._motionFollowResult
    result.wantedCameraForwardDir = wantedDir
    result.yawFollowMultiplier = 1
    result.physicalReverseProgress = 0
    result.manualCameraSuppressed = false
    result.manualSuppressYawDeltaDeg = 0
    result.physicalReverseCameraAuthority = 1
    return result
  end

  wantedDir:set(bodyForward)

  if wantedDir:squaredLength() < 0.000001 then
    wantedDir:set(0, 1, 0)
  else
    wantedDir:normalize()
  end

  if self._motionFollowLastWantedDir == nil then
    self._motionFollowLastWantedDir = vec3(wantedDir)
  end

  if self._motionFollowLastVelocityDir == nil then
    self._motionFollowLastVelocityDir = vec3(wantedDir)
  end

  if self._motionFollowLastRawTargetDir == nil then
    self._motionFollowLastRawTargetDir = vec3(wantedDir)
  end

  if self.motionFollowEnabled ~= true then
    self._motionFollowLastWantedDir:set(wantedDir)
    self._motionFollowLastRawTargetDir:set(wantedDir)
    setLastPos(self, data)

    local result = self._motionFollowResult
    result.wantedCameraForwardDir = wantedDir
    result.yawFollowMultiplier = 1
    result.physicalReverseProgress = 0
    result.manualCameraSuppressed = false
    result.manualSuppressYawDeltaDeg = 0
    result.physicalReverseCameraAuthority = 1
    return result
  end

  local vx = safeNumber(data and data.vel and data.vel.x, 0)
  local vy = safeNumber(data and data.vel and data.vel.y, 0)
  local speed2d = math.sqrt(vx * vx + vy * vy)

  local safeDt = math.min(safeNumber(data and data.dt, 0.016), 0.05)
  local riseLerp = 1 - math.exp(-safeNumber(self.motionFollowRiseSmoothing, 8.0) * safeDt)
  local fallLerp = 1 - math.exp(-safeNumber(self.motionFollowFallSmoothing, 4.0) * safeDt)

  local fx = safeNumber(flatForward and flatForward.x, 0)
  local fy = safeNumber(flatForward and flatForward.y, 1)
  local fLen = math.sqrt(fx * fx + fy * fy)

  if fLen < 0.000001 then
    fx, fy = 0, 1
  else
    fx, fy = fx / fLen, fy / fLen
  end

  local lx = safeNumber(leftDir and leftDir.x, -fy)
  local ly = safeNumber(leftDir and leftDir.y, fx)

  local forwardSpeed = vx * fx + vy * fy
  local sideSpeed = vx * lx + vy * ly

  local motionMinSpeed = safeNumber(self.motionFollowMinSpeed, 1.5)
  local velocityReliableMinSpeed = math.min(motionMinSpeed, safeNumber(self.motionFollowVelocityReliableMinSpeed, 0.35))
  local hasReliableVelocity = speed2d >= velocityReliableMinSpeed

  if hasReliableVelocity == true then
    normalize2Into(velocityDir, vx, vy, self._motionFollowLastVelocityDir or flatForward)
    self._motionFollowLastVelocityDir:set(velocityDir)
  else
    copyNormalizedInto(velocityDir, self._motionFollowLastVelocityDir, flatForward)
  end

  local signedTravel = 0
  local absTravel = 0
  local physicalMovedThisFrame = false
  local physicalReason = 'held'
  local physicalEnabled = self.motionFollowPhysicalReverseEnabled ~= false
  local physicalReverseDisabled = physicalEnabled ~= true

  if physicalEnabled == true and data and data.pos then
    if self._motionFollowLastPosReady == true and self._motionFollowLastPos then
      local dx = safeNumber(data.pos.x, 0) - safeNumber(self._motionFollowLastPos.x, 0)
      local dy = safeNumber(data.pos.y, 0) - safeNumber(self._motionFollowLastPos.y, 0)
      signedTravel = dx * fx + dy * fy
      absTravel = math.abs(signedTravel)
    end

    setLastPos(self, data)
  elseif data and data.pos then
    -- Keep the odometer origin warm while disabled so re-enabling reverse later
    -- does not consume one giant position delta. No reverse progress is accrued.
    setLastPos(self, data)
  else
    self._motionFollowLastPosReady = false
  end

  local reverseProgress = physicalReverseDisabled == true
    and 0
    or clamp(safeNumber(self._motionFollowPhysicalReverseProgress, 0), 0, 1)

  local travelDeadMeters = math.max(safeNumber(self.motionFollowPhysicalReverseDeadMeters, 0.004), 0)
  local reverseInMeters = math.max(safeNumber(self.motionFollowPhysicalReverseInMeters, 2.20), 0.001)
  local reverseOutMeters = math.max(safeNumber(self.motionFollowPhysicalReverseOutMeters, 2.80), 0.001)
  local manualDistanceLocked = ctx.physicalReverseDistanceLockedUntilReset == true

  if physicalReverseDisabled == true or manualDistanceLocked == true then
    reverseInMeters = math.huge
    reverseOutMeters = math.huge
  end

  local maxTravelPerFrame = math.max(safeNumber(self.motionFollowPhysicalReverseMaxTravelPerFrame, 1.25), 0.05)

  if physicalEnabled == true and absTravel > travelDeadMeters then
    local clampedTravel = clamp(signedTravel, -maxTravelPerFrame, maxTravelPerFrame)

    if clampedTravel < 0 then
      reverseProgress = reverseProgress + ((-clampedTravel) / reverseInMeters)
      physicalReason = 'backwardDistance'
    else
      reverseProgress = reverseProgress - (clampedTravel / reverseOutMeters)
      physicalReason = 'forwardDistance'
    end

    physicalMovedThisFrame = true
  end

  reverseProgress = clamp(reverseProgress, 0, 1)

  if physicalReverseDisabled == true then
    reverseProgress = 0
    physicalMovedThisFrame = false
    physicalReason = 'disabled'

    -- If the switch is turned off while reverse progress/target smoothing exists,
    -- clear the reverse target debt immediately. Normal autocenter remains alive.
    if self._motionFollowPhysicalReverseWasEnabled ~= false then
      if cameraForwardDir and cameraForwardDir.squaredLength and cameraForwardDir:squaredLength() > 0.000001 then
        self._motionFollowLastWantedDir:set(cameraForwardDir)
        self._motionFollowLastWantedDir:normalize()
      else
        self._motionFollowLastWantedDir:set(bodyForward)
        self._motionFollowLastWantedDir:normalize()
      end
    end
  end

  self._motionFollowPhysicalReverseWasEnabled = physicalEnabled == true
  self._motionFollowPhysicalReverseProgress = reverseProgress

  -- User-control authority gate.
  -- Important distinction:
  --   * Active hand movement may briefly mute automatic target steering.
  --   * A camera that merely sits away from default should NOT permanently mute
  --     follow, otherwise the car can drive/spin under the camera forever.
  -- The user's manual orbit angle lives in camRot. After the handoff/rebase, the
  -- vehicle-facing basis is allowed to follow again while camRot preserves the
  -- user's chosen manual view offset.
  local manualSuppressEnabled = self.motionFollowManualSuppressEnabled == true
  local manualSuppressActiveInput = self.motionFollowManualSuppressActiveInput ~= false
  local manualSuppressAwayFromDefault = self.motionFollowManualSuppressAwayFromDefault == true
  local manualYawDeltaDeg = math.abs(safeNumber(ctx.manualCameraYawDeltaDeg, 0))
  local manualYawThreshold = math.max(safeNumber(self.motionFollowManualSuppressYawDeg, 8.0), 0)
  local manualHoldTime = math.max(safeNumber(self.motionFollowManualSuppressHoldTime, 0.16), 0)

  self._motionFollowManualSuppressHoldTimer = safeNumber(self._motionFollowManualSuppressHoldTimer, 0)

  if manualSuppressEnabled == true
    and manualSuppressActiveInput == true
    and ctx.manualCameraInput == true then

    self._motionFollowManualSuppressHoldTimer = math.max(
      self._motionFollowManualSuppressHoldTimer,
      manualHoldTime
    )
  else
    self._motionFollowManualSuppressHoldTimer = math.max(
      self._motionFollowManualSuppressHoldTimer - safeDt,
      0
    )
  end

  local manualCameraSuppressed = manualSuppressEnabled == true
    and (
      self._motionFollowManualSuppressHoldTimer > 0
      or (manualSuppressAwayFromDefault == true and manualYawDeltaDeg > manualYawThreshold)
    )

  local physicalReverseCameraAuthority = manualCameraSuppressed == true and 0 or 1

  self._motionFollowManualCameraSuppressed = manualCameraSuppressed == true
  self._motionFollowManualCameraAuthority = physicalReverseCameraAuthority
  self._motionFollowManualSuppressHoldTimerDebug = self._motionFollowManualSuppressHoldTimer
  self._motionFollowManualSuppressAwayFromDefaultDebug = manualSuppressAwayFromDefault == true

  local reverseRatio = 0
  local lateralRatio = 0
  local forwardAbsRatio = 1
  local slipAngle = 0

  local reverseMinSpeed = math.max(safeNumber(self.motionFollowReverseMinSpeed, 0.25), 0)

  if speed2d >= reverseMinSpeed then
    reverseRatio = clamp(math.max(-forwardSpeed, 0) / math.max(speed2d, 0.001), 0, 1)
  end

  if speed2d >= motionMinSpeed then
    lateralRatio = clamp(math.abs(sideSpeed) / math.max(speed2d, 0.001), 0, 1)
    forwardAbsRatio = clamp(math.abs(forwardSpeed) / math.max(speed2d, 0.001), 0, 1)
    slipAngle = math.deg(math.atan2(math.abs(sideSpeed), math.max(math.abs(forwardSpeed), 0.001)))
  end

  -- If the reverse switch is disabled, or if the user has moved yaw away from
  -- the spawned/default yaw, do not let reverse progress act as a visible target
  -- source. This removes reverse target debt without disabling normal
  -- forward/autocenter authority.
  local visibleReverseProgress = (physicalReverseDisabled == true or manualDistanceLocked == true)
    and 0
    or reverseProgress

  local reverseFactor = visibleReverseProgress
  local slideFactor = 0
  local spinFactor = 0
  self._motionFollowSlideSpeedGate = 0
  self._motionFollowSlideMinSpeedDebug = safeNumber(self.motionFollowSlideMinSpeed, 8.0)
  self._motionFollowSlideFullSpeedDebug = safeNumber(self.motionFollowSlideFullSpeed, 18.0)
  self._motionFollowSlideSpeedCurveDebug = safeNumber(self.motionFollowSlideSpeedCurve, 2.0)

  if speed2d >= motionMinSpeed then
    local lateralFactor = range01(
      lateralRatio,
      safeNumber(self.motionFollowLateralStartRatio, 0.22),
      safeNumber(self.motionFollowLateralFullRatio, 0.72)
    )

    local slipFactor = range01(
      slipAngle,
      safeNumber(self.motionFollowSlipStartAngle, 14.0),
      safeNumber(self.motionFollowSlipFullAngle, 75.0)
    )

    local rawSlideFactor = math.max(lateralFactor, slipFactor)

    -- Slide speed gate:
    -- The log showed slow/medium forward motion with a huge lateral ratio being
    -- treated like a full drift, which made physicalMotionTarget pull the camera
    -- across the car even though spinFactor was nearly zero. Gate slide authority
    -- by actual 2D speed so low-speed sideways motion does not become a full
    -- motion-target redirect. Spin remains separate and still uses its own gate.
    local slideMinSpeed = math.max(safeNumber(self.motionFollowSlideMinSpeed, 8.0), 0)
    local slideFullSpeed = math.max(
      safeNumber(self.motionFollowSlideFullSpeed, 18.0),
      slideMinSpeed + 0.001
    )
    local slideSpeedGate = range01(speed2d, slideMinSpeed, slideFullSpeed)
    local slideSpeedCurve = math.max(safeNumber(self.motionFollowSlideSpeedCurve, 2.0), 0.001)
    slideSpeedGate = math.pow(clamp(slideSpeedGate, 0, 1), slideSpeedCurve)

    slideFactor = rawSlideFactor * slideSpeedGate
    self._motionFollowSlideSpeedGate = slideSpeedGate
    self._motionFollowSlideMinSpeedDebug = slideMinSpeed
    self._motionFollowSlideFullSpeedDebug = slideFullSpeed
    self._motionFollowSlideSpeedCurveDebug = slideSpeedCurve

    if speed2d >= safeNumber(self.motionFollowSpinMinSpeed, 4.0) then
      spinFactor = math.max(
        range01(slipAngle, safeNumber(self.motionFollowSpinStartAngle, 35.0), safeNumber(self.motionFollowSpinFullAngle, 115.0)),
        range01(1 - forwardAbsRatio, 0.35, 0.88)
      )
    end
  end

  -- Reverse progress is already physical and should not be eased by time. Slide
  -- and spin are still noisy velocity conditions, so keep smoothing for those.
  self.motionFollowReverseFactor = reverseFactor
  self.motionFollowSlideFactor = smoothStep(self.motionFollowSlideFactor or 0, slideFactor, riseLerp, fallLerp)
  self.motionFollowSpinFactor = smoothStep(self.motionFollowSpinFactor or 0, spinFactor, riseLerp, fallLerp)

  local overallFactor = math.max(
    self.motionFollowReverseFactor or 0,
    self.motionFollowSlideFactor or 0,
    self.motionFollowSpinFactor or 0
  )

  self.motionFollowFactor = overallFactor

  -- Reverse should flip yaw/XY, not invert the hill pitch contribution.
  -- Scaling the full pitch-aware forward vector by -1 made rear targets point
  -- with the opposite Z on hills, which encouraged later pitch-preserve hacks
  -- and could make pitch follow feel trapped after reverse work.
  rearDir:set(
    -safeNumber(bodyForward and bodyForward.x, 0),
    -safeNumber(bodyForward and bodyForward.y, 1),
    safeNumber(bodyForward and bodyForward.z, 0)
  )

  if rearDir:squaredLength() < 0.000001 then
    rearDir:set(0, -1, 0)
  else
    rearDir:normalize()
  end

  local progressCurve = math.max(safeNumber(self.motionFollowPhysicalReverseCurve, 1.0), 0.001)
  local reverseBias = math.pow(visibleReverseProgress, progressCurve)

  local velocityBias = clamp(
    math.max(self.motionFollowSlideFactor or 0, self.motionFollowSpinFactor or 0)
      * safeNumber(self.motionFollowVelocityBias, 0.65),
    0,
    1
  )

  tempPreferredDir:set(self._motionFollowLastWantedDir or cameraForwardDir or bodyForward)
  if tempPreferredDir:squaredLength() < 0.000001 then
    tempPreferredDir:set(cameraForwardDir or bodyForward)
  end
  if tempPreferredDir:squaredLength() < 0.000001 then
    tempPreferredDir:set(0, 1, 0)
  else
    tempPreferredDir:normalize()
  end

  blendVec(blendedDir, bodyForward, rearDir, reverseBias, tempPreferredDir)

  local spinHold = clamp((self.motionFollowSpinFactor or 0) * safeNumber(self.motionFollowSpinHoldStrength, 0.35), 0, 1)

  if cameraForwardDir and spinHold > 0.0001 then
    blendVec(blendedDir, blendedDir, cameraForwardDir, spinHold, tempPreferredDir)
  end

  blendVec(wantedDir, blendedDir, velocityDir, velocityBias, self._motionFollowLastWantedDir or cameraForwardDir)

  local targetSmoothing = safeNumber(self.motionFollowTargetSmoothing, 10.0)
  local targetLerp = 1 - math.exp(-math.max(targetSmoothing, 0.001) * safeDt)

  if speed2d < motionMinSpeed then
    local lowSpeedTargetSmoothing = safeNumber(self.motionFollowLowSpeedTargetSmoothing, 4.5)
    targetLerp = 1 - math.exp(-math.max(lowSpeedTargetSmoothing, 0.001) * safeDt)
  end

  -- When the physical odometer did not change this frame, do not let target
  -- smoothing create a fake continued reverse/forward rotation. The target was
  -- already solved from the held progress value.
  if physicalMovedThisFrame ~= true
    and manualDistanceLocked ~= true
    and self.motionFollowPhysicalReverseHoldTargetWhenStopped ~= false
    and speed2d <= safeNumber(self.motionFollowPhysicalReverseStopHoldSpeed, 0.12) then

    targetLerp = 0
  end

  -- The lock starts because the user moved yaw. On that first locked frame, the
  -- old smoothed target may still be a reverse target. Rebase once so target
  -- smoothing cannot drag that stale rear target into the new normal path.
  if manualDistanceLocked == true and self._motionFollowReverseDistanceLockWasActive ~= true then
    if cameraForwardDir and cameraForwardDir.squaredLength and cameraForwardDir:squaredLength() > 0.000001 then
      self._motionFollowLastWantedDir:set(cameraForwardDir)
      self._motionFollowLastWantedDir:normalize()
    else
      self._motionFollowLastWantedDir:set(bodyForward)
      self._motionFollowLastWantedDir:normalize()
    end
  end

  self._motionFollowReverseDistanceLockWasActive = manualDistanceLocked == true

  blendVec(wantedDir, self._motionFollowLastWantedDir, wantedDir, targetLerp, self._motionFollowLastWantedDir)

  if manualCameraSuppressed == true then
    -- The user owns orbit yaw. Keep the physical progress updated internally,
    -- but make the automatic target equal the current camera basis so there is
    -- no pull-back toward either forward or rear.
    if cameraForwardDir and cameraForwardDir.squaredLength and cameraForwardDir:squaredLength() > 0.000001 then
      wantedDir:set(cameraForwardDir)
      wantedDir:normalize()
    end
  end

  self._motionFollowLastWantedDir:set(wantedDir)
  self._motionFollowLastRawTargetDir:set(wantedDir)

  local yawFollowMultiplier = 1
  local loosenFactor = math.max(self.motionFollowSlideFactor or 0, self.motionFollowSpinFactor or 0)
  local minMultiplier = safeNumber(self.motionFollowMinYawFollowMultiplier, 0.08)
  yawFollowMultiplier = 1 + (minMultiplier - 1) * clamp(loosenFactor, 0, 1)

  if reverseProgress > 0.65 and (self.motionFollowSlideFactor or 0) < 0.35 then
    yawFollowMultiplier = math.max(yawFollowMultiplier, safeNumber(self.motionFollowReverseYawFollowMultiplier, 0.85))
  end

  -- The odometer philosophy: if the vehicle is not physically covering distance,
  -- the automatic yaw should not keep paying down old reverse/forward debt.
  if self.motionFollowPhysicalReverseHoldYawWhenStopped ~= false
    and physicalMovedThisFrame ~= true
    and speed2d <= safeNumber(self.motionFollowPhysicalReverseStopHoldSpeed, 0.12)
    and reverseProgress > safeNumber(self.motionFollowPhysicalReverseMinActiveProgress, 0.01) then

    yawFollowMultiplier = 0
  end

  if manualCameraSuppressed == true then
    yawFollowMultiplier = 0
  end

  self.motionFollowYawFollowMultiplier = yawFollowMultiplier

  if self.motionFollowNotify == true and ui_message then
    self._motionFollowNotifyTimer = math.max((self._motionFollowNotifyTimer or 0) - safeDt, 0)

    if self._motionFollowNotifyTimer <= 0 then
      ui_message(
        string.format(
          '[MOTION] %.1fm/s | fwd %.1f side %.1f | travel %.3f | phys %.2f | man %s %.0f hold %.2f | lat %.2f slip %.0f | slideGate %.2f | yaw %.2f',
          speed2d,
          forwardSpeed,
          sideSpeed,
          signedTravel,
          reverseProgress,
          manualCameraSuppressed and 'Y' or 'N',
          manualYawDeltaDeg,
          self._motionFollowManualSuppressHoldTimer or 0,
          lateralRatio,
          slipAngle,
          self._motionFollowSlideSpeedGate or 0,
          yawFollowMultiplier
        ),
        0.9,
        'settings_input_component',
        'settings_input_component'
      )

      self._motionFollowNotifyTimer = safeNumber(self.motionFollowNotifyCooldown, 0.35)
    end
  end


  local result = self._motionFollowResult
  result.wantedCameraForwardDir = wantedDir
  result.yawFollowMultiplier = yawFollowMultiplier
  result.physicalReverseProgress = reverseProgress
  result.manualCameraSuppressed = manualCameraSuppressed == true
  result.manualSuppressYawDeltaDeg = manualYawDeltaDeg
  result.physicalReverseCameraAuthority = physicalReverseCameraAuthority
  return result
end

return M
