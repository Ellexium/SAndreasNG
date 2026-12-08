
-- ELLEXIUM ORBIT TRAILER MOVEMENT MODULE
-- Trailer attachment sizing + size-aware camera envelope + front-view trailer distance reduction.

-- Main camera usage:
--   local trailerMovement = require('ellexiumOrbitModules/trailerMovement')
--   trailerMovement.initState(self)
--   trailerMovement.ensureAttachmentBridgeLoaded(self)
--   trailerMovement.updateVehicleSizeEnvelope(data, self)
--   local reduction = trailerMovement.updateFrontDistanceReduction(self, rotX, dist, data.dt, context)

local M = {}

local util = require('ellexiumOrbitModules/util')
local safeNumber = util.safeNumber
local clamp = util.clamp
local getObjectIdSafe = util.getObjectIdSafe

local function resetEnvelopeState(self)
  if not self then return end

    self.vehicleSizeLength = 0
    self.vehicleSizeWidth = 0
    self.vehicleSizeHeight = 0
    self.vehicleSizeRadius = 0
    self.vehicleRearDistance = 0
    self.vehicleRearTop = 0
    self.attachedTrailerRearLength = 0
    self.attachedTrailerHeight = 0
    self.attachedTrailerIds = {}
    self.sizeAwareMinDist = nil
    self.sizeAwareDefaultDist = nil
    self.sizeAwareHeightAim = 0
    self._sizeAwareNotifyTimer = 0
    self._trailerEnvelopeNotifyTimer = 0
    self._trailerFrontDistanceReduction = 0
    self._trailerFrontDistanceFactor = 0
    self._trailerFrontDistanceLengthBoost = 1.0
    self._trailerFrontDistanceDynamicCap = 0
    self._trailerFrontDistanceReverseLatched = false
    self._trailerFrontDistanceReverseBlend = 0
    self._trailerFrontDistanceReverseViewActive = false
    self._trailerFrontDistanceReverseForwardSpeed = 0
    self._trailerFrontDistanceReverseSpeed2d = 0
    self._trailerFrontDistanceReverseTravelBlend = 0
    self._trailerFrontDistancePhysicalProgress = 0

  -- Debug / aim metadata only.
  -- Do not use trailer envelope data to move targetPos, camPos, or distance.
  if self.trailerEnvelopeCenterOffsetWorld then
    self.trailerEnvelopeCenterOffsetWorld:set(0, 0, 0)
  else
    self.trailerEnvelopeCenterOffsetWorld = vec3(0, 0, 0)
  end
  self._trailerEnvelopeDynamicMode = 'none'
  self._trailerEnvelopeCenterAhead = 0
  self._trailerEnvelopeCenterSide = 0
  self._trailerEnvelopeRearAhead = 0
  self._trailerEnvelopeRearSide = 0
  self._trailerEnvelopeJackknifeFactor = 0
  self._trailerEnvelopeAimSideTarget = 0
  self._trailerEnvelopeAimSide = 0
  self._trailerEnvelopeAimSideVelocity = 0
  self._trailerEnvelopeAimJackknifeBlend = 0
  self._trailerEnvelopeAimSideBlend = 0
    self._trailerSizingSource = 'none'
end

function M.initState(self)
  resetEnvelopeState(self)
end

function M.resetState(self)
  resetEnvelopeState(self)
end

local function findVehicleObjectById(vehId)
  vehId = tonumber(vehId)
  if vehId == nil then return nil end

  local objectCount = be and be.getObjectCount and be:getObjectCount() or 0

  for i = 0, objectCount - 1 do
    local obj = be:getObject(i)

    if obj and getObjectIdSafe(obj) == vehId then
      return obj
    end
  end

  return nil
end

local function getAttachmentBridge()
  if extensions and extensions.ellexiumCameraAttachmentBridge then
    return extensions.ellexiumCameraAttachmentBridge
  end

  if extensions and extensions.load then
    pcall(function()
      extensions.load('ellexiumCameraAttachmentBridge')
    end)
  end

  return extensions and extensions.ellexiumCameraAttachmentBridge or nil
end

function M.ensureAttachmentBridgeLoaded(self)
  local bridge = getAttachmentBridge()

  if bridge then
    if self then
      self._attachmentBridgeLoaded = true
    end

    return bridge
  end

  if self then
    self._attachmentBridgeLoaded = false
  end

  return nil
end

local function smootherStep01(x)
  x = clamp(x or 0, 0, 1)
  return x * x * x * (x * (x * 6 - 15) + 10)
end

local function smoothRange01(value, startValue, fullValue)
  local startV = startValue or 0
  local fullV = fullValue or 1

  if fullV <= startV + 0.0001 then
    return value >= fullV and 1 or 0
  end

  return smootherStep01((value - startV) / (fullV - startV))
end

local function updateScalarSpring(current, velocity, target, dt, spring, damping)
  current = current or 0
  velocity = velocity or 0
  target = target or 0
  dt = math.min(math.max(dt or 0.016, 0.001), 0.05)

  spring = math.max(spring or 88, 0)
  damping = math.max(damping or 18, 0)

  local accel = (target - current) * spring - velocity * damping
  velocity = velocity + accel * dt
  current = current + velocity * dt

  if math.abs(target) < 0.0001 and math.abs(current) < 0.0001 and math.abs(velocity) < 0.0001 then
    current = 0
    velocity = 0
  end

  return current, velocity
end

local function getCombinedTrailerEnvelope(data, attachedIds)
  if attachedIds == 0 then return nil end
  if not data or not data.veh then
    return nil
  end

  local bridge = getAttachmentBridge()

  if not bridge or not bridge.getCombinedEnvelope then
    return nil
  end

  local okEnv, env = pcall(function()
    return bridge.getCombinedEnvelope(data.veh, data.dt or 0.016)
  end)

  if okEnv and type(env) == 'table' and env.mode == 'combined' then
    return env
  end

  return nil
end

local function getAttachedTrailerSizing(data, self)
  -- Camera-owned scratch. Never clear bridge-owned attachedIds arrays.
  local out = self._trailerSizingScratch
  if not out then
    out = { attachedIds = {}, extraRearLength = 0, maxAttachedWidth = 0, maxAttachedHeight = 0 }
    self._trailerSizingScratch = out
    self._trailerSizingIdsScratch = out.attachedIds
  end
  local ids = self._trailerSizingIdsScratch
  for i = #ids, 1, -1 do ids[i] = nil end
  out.attachedIds = ids
  out.extraRearLength = 0
  out.maxAttachedWidth = 0
  out.maxAttachedHeight = 0
  self._trailerDetectedAttachmentCount = 0

  if not data or not data.veh then
    return out
  end

  local bridge = getAttachmentBridge()

  if not bridge or not bridge.getAttachedIds then
    return out
  end

  local okIds, attachedIds = pcall(function()
    return bridge.getAttachedIds(data.veh)
  end)

  if not okIds or type(attachedIds) ~= 'table' or #attachedIds == 0 then
    return out
  end

  self._trailerDetectedAttachmentCount = #attachedIds
  for _, attachedId in ipairs(attachedIds) do
    local attachedObj = findVehicleObjectById(attachedId)

    if attachedObj then
      local okBb, bb = pcall(function()
        return attachedObj:getSpawnWorldOOBB()
      end)

      if okBb and bb then
        local okHalf, half = pcall(function()
          return bb:getHalfExtents()
        end)

        if okHalf and half then
          local sizeX = math.abs((half.x or 0) * 2)
          local sizeY = math.abs((half.y or 0) * 2)
          local sizeZ = math.abs((half.z or 0) * 2)

          local attachedLength = math.max(sizeX, sizeY)
          local attachedWidth = math.min(sizeX, sizeY)
          local attachedHeight = sizeZ

          table.insert(out.attachedIds, tonumber(attachedId))

          -- Treat attached trailer length as rear length only.
          -- Main vehicle remains the camera target.
          out.extraRearLength = out.extraRearLength + attachedLength

          out.maxAttachedWidth = math.max(out.maxAttachedWidth, attachedWidth)
          out.maxAttachedHeight = math.max(out.maxAttachedHeight, attachedHeight)
        end
      end
    end
  end

  return out
end

function M.updateVehicleSizeEnvelope(data, self)
  if not self then
    return false
  end

  -- Reset first so stale trailer/size data cannot survive a failed solve.
  self.vehicleSizeLength = 0
  self.vehicleSizeWidth = 0
  self.vehicleSizeHeight = 0
  self.vehicleSizeRadius = 0
  self.vehicleRearDistance = 0
  self.vehicleRearTop = 0
  self.attachedTrailerRearLength = 0
  self.attachedTrailerHeight = 0
  self.attachedTrailerIds = self._trailerEmptyIds
  if not self.attachedTrailerIds then
    self.attachedTrailerIds = {}
    self._trailerEmptyIds = self.attachedTrailerIds
  end
  self.sizeAwareMinDist = nil
  self.sizeAwareDefaultDist = nil
  self.sizeAwareHeightAim = 0

  if self.sizeAwareEnabled ~= true then
    return false
  end

  if not data or not data.veh then
    return false
  end

  local okBb, bb = pcall(function()
    return data.veh:getSpawnWorldOOBB()
  end)

  if not okBb or not bb then
    return false
  end

  local okHalf, half = pcall(function()
    return bb:getHalfExtents()
  end)

  if not okHalf or not half then
    return false
  end

  local sizeX = math.abs((half.x or 0) * 2)
  local sizeY = math.abs((half.y or 0) * 2)
  local sizeZ = math.abs((half.z or 0) * 2)

  local mainLength = math.max(sizeX, sizeY)
  local mainWidth = math.min(sizeX, sizeY)
  local mainHeight = sizeZ

  local trailerSizing = getAttachedTrailerSizing(data, self)
  local combinedEnvelope = getCombinedTrailerEnvelope(data, self._trailerDetectedAttachmentCount)

  local attachedRearLength = trailerSizing.extraRearLength or 0
  local attachedHeight = trailerSizing.maxAttachedHeight or 0
  local attachedWidth = trailerSizing.maxAttachedWidth or 0

  -- If the old per-object trailer sizing path fails but the attachment bridge
  -- has a combined trailer envelope, recover a conservative trailer length from
  -- that envelope. Important: this is only used as a length/height/width fallback.
  -- Do NOT use combinedRearDistance for distance, because jackknifing can shorten it.
  self._trailerSizingSource = 'object'

  if combinedEnvelope ~= nil and attachedRearLength <= 0.001 then
    self._trailerSizingSource = 'envelopeFallback'
    local envLength = math.max(combinedEnvelope.combinedLength or 0, 0)
    local envWidth = math.max(combinedEnvelope.combinedWidth or 0, 0)
    local envHeight = math.max(combinedEnvelope.combinedHeight or 0, 0)

    attachedRearLength = math.max(envLength - mainLength, 0)
    attachedWidth = math.max(attachedWidth, envWidth)
    attachedHeight = math.max(attachedHeight, envHeight)

    if type(combinedEnvelope.attachedIds) == 'table' and #combinedEnvelope.attachedIds > 0 then
      trailerSizing.attachedIds = combinedEnvelope.attachedIds
    end
  end

  local mainCenterPoint = nil

  pcall(function()
    local vehId = data.veh:getID()
    local c = vec3()
    c:set(be:getObjectOOBBCenterXYZ(vehId))
    mainCenterPoint = c
  end)

  -- Enhanced-Chase-style size anchor:
  -- distance from OOBB center to rear point.
  local mainRearDistance = 0

  if self.sizeAwareRearBasedEnabled == true then
    local okRear, rearPoint = pcall(function()
      return data.veh:getSpawnWorldOOBBRearPoint()
    end)

    if okRear and rearPoint and mainCenterPoint then
      mainRearDistance = math.abs(rearPoint:distance(mainCenterPoint))
    end
  end

  if mainRearDistance <= 0.001 then
    mainRearDistance = mainLength * 0.50
  end

  -- Fallback: old straight-trailer behavior.
  local length = mainLength + attachedRearLength
  local width = math.max(mainWidth, attachedWidth)
  local height = math.max(mainHeight, attachedHeight)
  local rearDistance = mainRearDistance + attachedRearLength

  self._trailerEnvelopeDynamicMode = 'fallbackLengthSum'
  self._trailerEnvelopeCenterAhead = 0
  self._trailerEnvelopeCenterSide = 0
  self._trailerEnvelopeRearAhead = -rearDistance
  self._trailerEnvelopeRearSide = 0
  self._trailerEnvelopeJackknifeFactor = 0

  if self.trailerEnvelopeCenterOffsetWorld then
    self.trailerEnvelopeCenterOffsetWorld:set(0, 0, 0)
  else
    if self.trailerEnvelopeCenterOffsetWorld then
    self.trailerEnvelopeCenterOffsetWorld:set(0, 0, 0)
  else
    self.trailerEnvelopeCenterOffsetWorld = vec3(0, 0, 0)
  end
  end

  -- Dynamic trailer envelope:
  -- Use the projected envelope ONLY for composition/debug target offset.
  -- Do NOT let jackknife-shortened projected length/rear distance alter the
  -- size-aware distance guard. That was causing the camera distance to be shaved
  -- down and clip into the trailer.
  if combinedEnvelope ~= nil then
    self.attachedTrailerIds = combinedEnvelope.attachedIds or trailerSizing.attachedIds or {}

    self._trailerEnvelopeDynamicMode = tostring(combinedEnvelope.dynamicMode or combinedEnvelope.mode or 'combined')
    self._trailerEnvelopeCenterAhead = combinedEnvelope.dynamicCenterAhead or 0
    self._trailerEnvelopeCenterSide = combinedEnvelope.dynamicCenterSide or 0
    self._trailerEnvelopeRearAhead = combinedEnvelope.dynamicRearAhead or -rearDistance
    self._trailerEnvelopeRearSide = combinedEnvelope.dynamicRearSide or 0
    self._trailerEnvelopeJackknifeFactor = combinedEnvelope.dynamicJackknifeFactor or 0
    -- Keep dynamic envelope values for debug, but do not move the camera target
    -- toward the trailer envelope center. That creates visible acceleration lag,
    -- especially from side camera angles.
    if self.trailerEnvelopeCenterOffsetWorld then
      self.trailerEnvelopeCenterOffsetWorld:set(0, 0, 0)
    end
  else
    self.attachedTrailerIds = trailerSizing.attachedIds or {}

    if self.trailerEnvelopeCenterOffsetWorld then
      self.trailerEnvelopeCenterOffsetWorld:set(0, 0, 0)
    end
  end

  self.attachedTrailerRearLength = attachedRearLength
  self.attachedTrailerHeight = attachedHeight

  local radius = math.max(
    length * 0.50,
    width * 0.80,
    height * 0.90
  )

  local rearTop = rearDistance * (self.sizeAwareRearTopFactor or 0.34)

  self.vehicleSizeLength = length
  self.vehicleSizeWidth = width
  self.vehicleSizeHeight = height
  self.vehicleSizeRadius = radius
  self.vehicleRearDistance = rearDistance
  self.vehicleRearTop = rearTop

  local minMult = math.max(self.sizeAwareMinDistanceMultiplier or 0.80, 0)
  local defaultMult = math.max(self.sizeAwareDefaultDistanceMultiplier or 0.95, minMult)

  local radiusMinDist = radius * minMult
  local radiusDefaultDist = radius * defaultMult

  local baseDistance = self.defaultDistance or 0
  local baseMinDistance = self.camMinDist or 0

  local rearReference = math.max(self.sizeAwareRearReferenceDistance or 2.3, 0)
  local extraRearDistance = math.max(rearDistance - rearReference, 0)

  local hasTrailerTrain = #(self.attachedTrailerIds or {}) > 0 or attachedRearLength > 0.001

  self._sizeAwareDistanceMode = hasTrailerTrain and 'train-clearance' or 'solo-legacy'
  self._sizeAwareTrainRearEnvelopeDistance = 0
  self._sizeAwareTrainClearanceDistance = 0
  self._sizeAwareTrainMinClearanceDistance = 0

  if hasTrailerTrain == true then
    -- Trailer/train-only clearance model.
    -- Solo vehicles intentionally keep the old size-aware formula below.
    -- This gives trailer trains a direct mental model:
    --   camera distance = rear edge of the detected train + desired open clearance.
    local trainClearance = math.max(self.sizeAwareTrainClearanceDistance or 3.0, 0)
    local trainMinClearance = math.max(self.sizeAwareTrainMinClearanceDistance or 0.0, 0)

    local trainRearEnvelopeDistance = math.max(rearDistance, 0)

    local clearanceDefaultDist = trainRearEnvelopeDistance + trainClearance
    local clearanceMinDist = trainRearEnvelopeDistance + trainMinClearance

    self.sizeAwareMinDist = math.max(baseMinDistance, clearanceMinDist)
    self.sizeAwareDefaultDist = math.max(baseDistance, clearanceDefaultDist, self.sizeAwareMinDist or 0)

    self._sizeAwareTrainRearEnvelopeDistance = trainRearEnvelopeDistance
    self._sizeAwareTrainClearanceDistance = trainClearance
    self._sizeAwareTrainMinClearanceDistance = trainMinClearance
  else
    -- Solo vehicle path: preserve the original size-aware behavior exactly.
    -- Do not let the train-clearance settings affect ordinary cars.
    local rearDistanceMult = math.max(self.sizeAwareRearDistanceMultiplier or 1.55, 0)

    local rearContribution = extraRearDistance * rearDistanceMult

    -- Long-vehicle taper:
    -- Without this, very long buses can get pushed back too aggressively.
    local longRearTaperStart = 4.0
    local longRearTaperMultiplier = 0.20

    if extraRearDistance > longRearTaperStart then
      rearContribution = rearContribution - ((extraRearDistance - longRearTaperStart) * longRearTaperMultiplier)
    end

    rearContribution = math.max(rearContribution, 0)

    -- Tall-vehicle bonus:
    -- catches vehicles where rear length alone underestimates bulk.
    local heightReference = 3.0
    local heightMultiplier = 0.35
    local heightContribution = math.max(height - heightReference, 0) * heightMultiplier

    local idealDefaultDist = baseDistance + rearContribution + heightContribution

    local idealMinDist = math.max(
      baseMinDistance,
      idealDefaultDist - math.max(1.40, idealDefaultDist * 0.18)
    )

    self.sizeAwareMinDist = math.max(baseMinDistance, radiusMinDist, idealMinDist)
    self.sizeAwareDefaultDist = math.max(baseDistance, radiusDefaultDist, idealDefaultDist)
  end

  local heightAim = height * (self.sizeAwareHeightAimFactor or 0.08)
  local rearHeightAim = rearTop * (self.sizeAwareRearTargetTopFactor or 0.45)

  self.sizeAwareHeightAim = clamp(
    math.max(heightAim, rearHeightAim),
    0,
    math.max(self.sizeAwareHeightAimMax or 0.70, self.sizeAwareRearHeightAimMax or 1.20)
  )

  if self.sizeAwareNotify == true then
    self._sizeAwareNotifyTimer = math.max((self._sizeAwareNotifyTimer or 0) - (data.dt or 0), 0)

    if self._sizeAwareNotifyTimer <= 0 then
      ui_message(
        string.format(
          'Size %.1fx%.1fx%.1f | mode %s | trailerRear +%.1f trailerH %.1f ids %s | rear %.1f clearance %.1f minClr %.1f | min %.1f default %.1f aim +%.2f',
          length,
          width,
          height,
          tostring(self._sizeAwareDistanceMode or 'unknown'),
          self.attachedTrailerRearLength or 0,
          self.attachedTrailerHeight or 0,
          table.concat(self.attachedTrailerIds or {}, ','),
          rearDistance,
          self._sizeAwareTrainClearanceDistance or 0,
          self._sizeAwareTrainMinClearanceDistance or 0,
          self.sizeAwareMinDist or 0,
          self.sizeAwareDefaultDist or 0,
          self.sizeAwareHeightAim or 0
        ),
        1.25,
        'info',
        'info'
      )

      self._sizeAwareNotifyTimer = 1.5
    end
  end

  -- Trailer envelope aim side.
  -- This is a scalar in the main vehicle's right/left axis, not a world-space target.
  -- No hard jackknife threshold. No sudden wake-up.
  -- The target fades in continuously from trailer angle/side offset, then a
  -- physical spring follows that target, matching the turn-offset feel.
  local aimSideTarget = 0
  local jackBlend = 0
  local sideBlend = 0

  if self.trailerEnvelopeAimEnabled == true and #(self.attachedTrailerIds or {}) > 0 then
    local side = self._trailerEnvelopeCenterSide or 0
    local sideAbs = math.abs(side)

    local deadzone = math.max(self.trailerEnvelopeAimDeadzone or 0.10, 0)
    local deadzoneBlend = math.max(self.trailerEnvelopeAimDeadzoneBlend or 0.55, 0.001)

    local jack = clamp(self._trailerEnvelopeJackknifeFactor or 0, 0, 1)
    local jackStart = clamp(self.trailerEnvelopeAimJackknifeStart or 0.00, 0, 1)
    local jackFull = clamp(self.trailerEnvelopeAimJackknifeFull or 0.45, jackStart + 0.001, 1)

    local strength = math.max(self.trailerEnvelopeAimStrength or 0.55, 0)
    local force = math.max(self.trailerEnvelopeAimForce or 1.0, 0)
    local maxSide = math.max(self.trailerEnvelopeAimMaxSide or 1.15, 0)

    -- Smoothly increases as the trailer articulates.
    -- No binary "jackknife detected" step.
    jackBlend = smoothRange01(jack, jackStart, jackFull)

    -- Smoothly increases as the envelope side offset becomes meaningful.
    -- No binary side deadzone step.
    sideBlend = smoothRange01(sideAbs, deadzone, deadzone + deadzoneBlend)

    local signedSide = side >= 0 and 1 or -1
    local usableSide = sideAbs * sideBlend

    aimSideTarget = signedSide * math.min(
      usableSide * strength * force * jackBlend,
      maxSide
    )
  end

  self._trailerEnvelopeAimSideTarget = aimSideTarget
  self._trailerEnvelopeAimJackknifeBlend = jackBlend
  self._trailerEnvelopeAimSideBlend = sideBlend

  self._trailerEnvelopeAimSide, self._trailerEnvelopeAimSideVelocity =
    updateScalarSpring(
      self._trailerEnvelopeAimSide or 0,
      self._trailerEnvelopeAimSideVelocity or 0,
      aimSideTarget,
      data.dt or 0.016,
      self.trailerEnvelopeAimSpring or 88,
      self.trailerEnvelopeAimDamping or 18
    )
        
  if self.trailerEnvelopeNotify == true and #(self.attachedTrailerIds or {}) > 0 then
    self._trailerEnvelopeNotifyTimer = math.max((self._trailerEnvelopeNotifyTimer or 0) - (data.dt or 0), 0)

    if self._trailerEnvelopeNotifyTimer <= 0 then
      local centerOffsetLen = 0

      if self.trailerEnvelopeCenterOffsetWorld then
        centerOffsetLen = self.trailerEnvelopeCenterOffsetWorld:length()
      end

      ui_message(
        string.format(
            'Trailer env %s/%s | ids %s | len %.1f width %.1f rear %.1f | trailerRear %.1f | cA %.1f cS %.1f | rA %.1f rS %.1f | jack %.2f blend %.2f sideBlend %.2f | aim %.2f -> %.2f v %.2f',
            tostring(self._trailerEnvelopeDynamicMode or 'none'),
            tostring(self._trailerSizingSource or 'none'),
            table.concat(self.attachedTrailerIds or {}, ','),
            self.vehicleSizeLength or 0,
            self.vehicleSizeWidth or 0,
            self.vehicleRearDistance or 0,
            self.attachedTrailerRearLength or 0,
            self._trailerEnvelopeCenterAhead or 0,
            self._trailerEnvelopeCenterSide or 0,
            self._trailerEnvelopeRearAhead or 0,
            self._trailerEnvelopeRearSide or 0,
            self._trailerEnvelopeJackknifeFactor or 0,
            self._trailerEnvelopeAimJackknifeBlend or 0,
            self._trailerEnvelopeAimSideBlend or 0,
            self._trailerEnvelopeAimSideTarget or 0,
            self._trailerEnvelopeAimSide or 0,
            self._trailerEnvelopeAimSideVelocity or 0
        ),
        1.0,
        'link',
        'link'
      )

      self._trailerEnvelopeNotifyTimer = self.trailerEnvelopeNotifyCooldown or 0.75
    end
  end

  return true
end

function M.getFrontDistanceFactor(rotX)
  -- Camera local yaw meaning in this orbit:
  -- rotX ~= 0 degrees   -> behind/rear view
  -- rotX ~= 180 degrees -> front view
  --
  -- cos(0) = 1, so factor 0 at rear.
  -- cos(pi) = -1, so factor 1 at front.
  local factor = (1 - math.cos(rotX or 0)) * 0.5

  -- Smoothstep curve:
  -- keeps rear view stable, ramps more naturally toward the front.
  factor = clamp(factor, 0, 1)
  return factor * factor * (3 - 2 * factor)
end

local function getPhysicalFrontDistanceFactor(context)
  if type(context) ~= 'table' then
    return nil
  end

  local localBoom = context.localBoomDir
  local cameraForward = context.cameraForwardDir
  local vehicleForward = context.flatForwardDir or context.vehicleForwardDir

  if not localBoom or not cameraForward or not vehicleForward then
    return nil
  end

  local boomX = safeNumber(localBoom.x, 0)
  local boomY = safeNumber(localBoom.y, -1)

  local camForwardX = safeNumber(cameraForward.x, 0)
  local camForwardY = safeNumber(cameraForward.y, 1)
  local camForwardLen = math.sqrt(camForwardX * camForwardX + camForwardY * camForwardY)

  if camForwardLen < 0.000001 then
    return nil
  end

  camForwardX = camForwardX / camForwardLen
  camForwardY = camForwardY / camForwardLen

  -- Same convention as ellexiumOrbit.lua:
  -- cameraRightDir:setCross(cameraForwardDir, vecZ)
  local camRightX = camForwardY
  local camRightY = -camForwardX

  local worldBoomX = camRightX * boomX + camForwardX * boomY
  local worldBoomY = camRightY * boomX + camForwardY * boomY
  local worldBoomLen = math.sqrt(worldBoomX * worldBoomX + worldBoomY * worldBoomY)

  if worldBoomLen < 0.000001 then
    return nil
  end

  worldBoomX = worldBoomX / worldBoomLen
  worldBoomY = worldBoomY / worldBoomLen

  local vehicleForwardX = safeNumber(vehicleForward.x, 0)
  local vehicleForwardY = safeNumber(vehicleForward.y, 1)
  local vehicleForwardLen = math.sqrt(vehicleForwardX * vehicleForwardX + vehicleForwardY * vehicleForwardY)

  if vehicleForwardLen < 0.000001 then
    return nil
  end

  vehicleForwardX = vehicleForwardX / vehicleForwardLen
  vehicleForwardY = vehicleForwardY / vehicleForwardLen

  -- Dot = -1 means physically on the rear/trailer side.
  -- Dot =  1 means physically on the truck-front side.
  -- This keeps the normal front-view reduction, but makes it respect the actual
  -- visible camera side after motion-follow has rotated the camera basis.
  local frontDot = clamp(worldBoomX * vehicleForwardX + worldBoomY * vehicleForwardY, -1, 1)
  local factor = (frontDot + 1) * 0.5

  factor = clamp(factor, 0, 1)
  return factor * factor * (3 - 2 * factor)
end

function M.updateFrontDistanceReduction(self, rotX, currentDist, dt, context)
  if not self then
    return 0
  end

  local targetReduction = 0
  local factor = 0
  local dynamicCap = 0
  local lengthBoost = 1.0

  local safeDt = math.min(dt or 0.016, 0.05)

  -- Front-view reduction only.
  -- Reverse progress, reverse latching, and reverse factor flipping are disabled
  -- so trailer distance can no longer autozoom just because the vehicle is backing up.
  self._trailerFrontDistanceReverseTravelBlend = 0
  self._trailerFrontDistanceReverseBlend = 0
  self._trailerFrontDistanceReverseLatched = false
  self._trailerFrontDistanceReverseViewActive = false
  self._trailerFrontDistanceReverseForwardSpeed = 0
  self._trailerFrontDistanceReverseSpeed2d = 0
  self._trailerFrontDistancePhysicalProgress = 0

  if self.trailerFrontDistanceEnabled == true
    and (self.attachedTrailerRearLength or 0) > 0.001
    and self.sizeAwareEnabled == true then

    factor = getPhysicalFrontDistanceFactor(context) or M.getFrontDistanceFactor(rotX)

    local baseDistance = self.defaultDistance or 0
    local sizeAwareDefault = self.sizeAwareDefaultDist or baseDistance

    -- Only reduce the trailer/size-aware extra, not the whole user zoom.
    local sizeAwareExtra = math.max(sizeAwareDefault - baseDistance, 0)

    local trailerLength = math.max(self.attachedTrailerRearLength or 0, 0)
    local baseStrength = math.max(self.trailerFrontDistanceStrength or 0.65, 0)

    dynamicCap = math.max(self.trailerFrontDistanceMaxReduction or 4.5, 0)

    if self.trailerFrontDistanceLengthAwareEnabled == true then
      local referenceLength = math.max(self.trailerFrontDistanceLengthReference or 7.0, 0.001)
      local overReference = math.max(trailerLength - referenceLength, 0)

      -- 0 for short/normal trailers, approaches 1 for very long trailers.
      local longFactor = clamp(overReference / referenceLength, 0, 1)
      longFactor = math.pow(longFactor, math.max(self.trailerFrontDistanceLengthBoostExponent or 0.80, 0.001))

      lengthBoost = 1.0 + (longFactor * math.max(self.trailerFrontDistanceLengthBoostMax or 0.75, 0))

      -- Let the hard cap grow for long trailers, otherwise the effect still feels fixed.
      dynamicCap = dynamicCap + (overReference * math.max(self.trailerFrontDistanceLengthCapPerMeter or 0.35, 0))
    end

    local trailerBasedLimit = trailerLength * baseStrength * lengthBoost

    local maxReduction = math.min(
      dynamicCap,
      trailerBasedLimit,
      sizeAwareExtra
    )

    targetReduction = maxReduction * factor
  end

  local smoothing = math.max(self.trailerFrontDistanceSmoothing or 10.0, 0.001)
  local lerp = 1 - math.exp(-smoothing * safeDt)

  self._trailerFrontDistanceReduction =
    (self._trailerFrontDistanceReduction or 0)
    + (targetReduction - (self._trailerFrontDistanceReduction or 0)) * lerp

  self._trailerFrontDistanceFactor = factor
  self._trailerFrontDistanceLengthBoost = lengthBoost
  self._trailerFrontDistanceDynamicCap = dynamicCap

  return self._trailerFrontDistanceReduction or 0
end

return M






