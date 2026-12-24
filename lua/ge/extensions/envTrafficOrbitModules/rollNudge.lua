-- ENVTRAFFIC ORBIT ROLL NUDGE MODULE
-- Adds a small human-stabilized camera roll layer.
--
-- Behavior:
--   base roll: softly follows a small amount of vehicle roll
--   rally kick: sudden vehicle roll velocity during rally briefly nudges camera roll
--   settle: kick decays back to base roll
--
-- This module only changes final camera rotation.
-- It never changes target, distance, FOV, or camera position.

local FIXED = require('envTrafficOrbitModules/constants')
local ROLL_NUDGE_DIRECTION = FIXED.envTrafficOrbitRollNudgeDirection
local ROLL_NUDGE_VIEW_DIRECTION_AWARE = FIXED.envTrafficOrbitRollNudgeViewDirectionAware
local ROLL_NUDGE_VIEW_DIRECTION_SMOOTHING = FIXED.envTrafficOrbitRollNudgeViewDirectionSmoothing
local ROLL_NUDGE_VIEW_DIRECTION_DEADZONE = FIXED.envTrafficOrbitRollNudgeViewDirectionDeadzone
local ROLL_NUDGE_BASE_STRENGTH = FIXED.envTrafficOrbitRollNudgeBaseStrength
local ROLL_NUDGE_BASE_SMOOTHING = FIXED.envTrafficOrbitRollNudgeBaseSmoothing
local ROLL_NUDGE_DEADZONE_ANGLE = FIXED.envTrafficOrbitRollNudgeDeadzoneAngle

local M = {}

local util = require('envTrafficOrbitModules/util')
local safeNumber = util.safeNumber
local getEffectDt = util.getEffectDt
local clamp = util.clamp

local rolledUp = vec3()
local crossTerm = vec3()
local axisTerm = vec3()
local axisDir = vec3()
local vehicleRightDir = vec3()
local flatAimDir = vec3()
local flatVehicleForwardDir = vec3()
local zeroVec = vec3(0, 0, 0)

local function smooth01(v)
  v = clamp(safeNumber(v, 0), 0, 1)
  return v * v * (3 - 2 * v)
end

local function radFromDeg(value, fallbackDeg)
  return math.rad(safeNumber(value, fallbackDeg or 0))
end

local function sign(v)
  if v < 0 then return -1 end
  if v > 0 then return 1 end
  return 0
end

local function applyDeadzoneSigned(value, deadzone)
  local v = safeNumber(value, 0)
  local d = math.max(safeNumber(deadzone, 0), 0)
  local a = math.abs(v)

  if a <= d then
    return 0
  end

  return sign(v) * (a - d)
end

local function signedDeadzoneUnit(value, deadzone)
  local v = clamp(safeNumber(value, 0), -1, 1)
  local d = clamp(safeNumber(deadzone, 0.10), 0, 0.95)
  local a = math.abs(v)

  if a <= d then
    return 0
  end

  return sign(v) * smooth01((a - d) / math.max(1 - d, 0.001))
end


function M.initState(self)
  if not self then return end


  self._rollNudgeBaseRoll = 0

  self._rollNudgeFinalRoll = 0
  self._rollNudgeViewDirectionFactor = 1
end

function M.resetState(self)
  M.initState(self)
end

function M.update(data, self, ctx)
  ctx = ctx or {}

  if not self then return end

  local dt = getEffectDt(data)
  local safeDt = math.max(dt, 0.001)

  if ctx.completeHorizonRoll then
    -- Measure the vehicle up vector in the camera's horizon plane.
    -- The signed shortest angular error crosses the inversion seam continuously.
    axisDir:set(ctx.aimDir)
    axisDir:normalize()
    vehicleRightDir:setCross(axisDir, ctx.vecZ)
    local target = self._rollNudgeFinalRoll
    if self.rollNudgeStrength == 0 then
      target = 0
    elseif vehicleRightDir:squaredLength() > 0.000001 then
      vehicleRightDir:normalize()
      axisTerm:setCross(vehicleRightDir, axisDir)
      local side = ctx.upDir:dot(vehicleRightDir)
      local vertical = ctx.upDir:dot(axisTerm)
      if side * side + vertical * vertical > 0.000001 then
        target = math.atan2(side, vertical)
      end
    end
    local delta = (target - self._rollNudgeFinalRoll + math.pi) % (2 * math.pi) - math.pi
    local response = self.rollNudgeStrength == 0 and 7 or 7 * self.rollNudgeStrength
    self._rollNudgeFinalRoll = (self._rollNudgeFinalRoll + delta * (1 - math.exp(-response * safeDt)) + math.pi) % (2 * math.pi) - math.pi
    self._rollNudgeBaseRoll = 0
    return
  end

    local upDir = ctx.upDir or zeroVec
    local aimDir = ctx.aimDir or zeroVec
    local vehicleForwardInput = ctx.vehicleForwardDir or zeroVec

    local vehicleRoll = 0
    local viewDirectionTarget = 1

    -- Measure roll in vehicle space, not camera space.
    -- This prevents the raw roll value from flipping just because the camera moved around the car.
    if upDir.squaredLength and vehicleForwardInput.squaredLength
    and upDir:squaredLength() > 0.000001
    and vehicleForwardInput:squaredLength() > 0.000001 then

    flatVehicleForwardDir:set(vehicleForwardInput.x or 0, vehicleForwardInput.y or 0, 0)

    if flatVehicleForwardDir:squaredLength() < 0.000001 then
        flatVehicleForwardDir:set(vehicleForwardInput)
    end

    if flatVehicleForwardDir:squaredLength() > 0.000001 then
        flatVehicleForwardDir:normalize()

        vehicleRightDir:setCross(flatVehicleForwardDir, ctx.vecZ or vec3(0, 0, 1))

        if vehicleRightDir:squaredLength() > 0.000001 then
        vehicleRightDir:normalize()

        local sideUp = clamp(upDir:dot(vehicleRightDir), -1, 1)
        vehicleRoll = math.asin(sideUp)
        end
    end
    end

    -- Now decide how that vehicle roll should appear on the screen.
    -- Looking from behind/with the vehicle: +1.
    -- Looking from the side: fades toward 0.
    -- Looking from the front/reverse: -1.
    if ROLL_NUDGE_VIEW_DIRECTION_AWARE == true
    and aimDir.squaredLength
    and flatVehicleForwardDir.squaredLength
    and aimDir:squaredLength() > 0.000001
    and flatVehicleForwardDir:squaredLength() > 0.000001 then

    flatAimDir:set(aimDir.x or 0, aimDir.y or 0, 0)

    if flatAimDir:squaredLength() > 0.000001 then
        flatAimDir:normalize()

        local viewDot = clamp(flatAimDir:dot(flatVehicleForwardDir), -1, 1)
        viewDirectionTarget = signedDeadzoneUnit(
        viewDot,
        ROLL_NUDGE_VIEW_DIRECTION_DEADZONE
        )
    end
    end

    local viewLerp = 1 - math.exp(-math.max(ROLL_NUDGE_VIEW_DIRECTION_SMOOTHING, 0.001) * safeDt)
    self._rollNudgeViewDirectionFactor = safeNumber(self._rollNudgeViewDirectionFactor, viewDirectionTarget)
    + (viewDirectionTarget - safeNumber(self._rollNudgeViewDirectionFactor, viewDirectionTarget)) * viewLerp

    vehicleRoll = vehicleRoll * safeNumber(self._rollNudgeViewDirectionFactor, 1)

  local deadzone = radFromDeg(ROLL_NUDGE_DEADZONE_ANGLE, 0.25)
  local baseInput = applyDeadzoneSigned(vehicleRoll, deadzone)

  local baseMax = self.maximumCameraRoll * (2.2 / 4.5)
  local baseTarget = clamp(
    baseInput * ROLL_NUDGE_BASE_STRENGTH,
    -baseMax,
    baseMax
  )


  local baseLerp = 1 - math.exp(-math.max(ROLL_NUDGE_BASE_SMOOTHING, 0.001) * safeDt)
  self._rollNudgeBaseRoll = self._rollNudgeBaseRoll
    + (baseTarget - self._rollNudgeBaseRoll) * baseLerp

  local maxTotal = self.maximumCameraRoll
  local direction = clamp(ROLL_NUDGE_DIRECTION, -1, 1)
  local strength = self.rollNudgeStrength

  self._rollNudgeFinalRoll = clamp(
    self._rollNudgeBaseRoll * strength * direction,
    -maxTotal,
    maxTotal
  )


end

function M.apply(rot, self, ctx)
  ctx = ctx or {}

  if not rot or not self then
    return
  end

  local finalRoll = self._rollNudgeFinalRoll

  if math.abs(finalRoll) <= 0.000001 then
    return
  end

  local aimDir = ctx.aimDir or zeroVec
  if not aimDir.squaredLength or aimDir:squaredLength() < 0.000001 then
    return
  end

  axisDir:set(aimDir)
  axisDir:normalize()

  local worldUp = ctx.vecZ or vec3(0, 0, 1)

  -- Rotate the up vector around the camera aim axis.
  -- Then rebuild the rotation from the same aim direction, but with rolled up.
  local cosR = math.cos(finalRoll)
  local sinR = math.sin(finalRoll)
  local dot = axisDir:dot(worldUp)

  rolledUp:set(worldUp)
  rolledUp:setScaled(cosR)

  crossTerm:setCross(axisDir, worldUp)
  crossTerm:setScaled(sinR)
  rolledUp:setAdd(crossTerm)

  axisTerm:set(axisDir)
  axisTerm:setScaled(dot * (1 - cosR))
  rolledUp:setAdd(axisTerm)

  if rolledUp:squaredLength() < 0.000001 then
    rolledUp:set(worldUp)
  else
    rolledUp:normalize()
  end

  rot:setFromDir(axisDir, rolledUp)
end

return M

