-- ELLEXIUM CAMERA ATTACHMENT BRIDGE
-- GE Lua extension.
--
-- Detects likely attached/connected vehicles such as trailers by using:
--   1. runtime OOBB data
--   2. coupler/hitch/fifthwheel-like node tags from core_vehicle_manager vdata
--   3. stable proximity and same-motion scoring
--
-- Put this file here:
-- lua/ge/extensions/ellexiumCameraAttachmentBridge.lua
--
-- Console:
-- extensions.load('ellexiumCameraAttachmentBridge')
-- extensions.reload('ellexiumCameraAttachmentBridge')
--
-- Debug:
-- extensions.ellexiumCameraAttachmentBridge.setNotify(true)

local M = {}

local previous = {}
local stableCandidates = {}

-- Stale train suppression:
-- core_trailerRespawn can still report a vehicle as part of the train after the
-- physical coupler/bumper/attached piece has separated. Once we decide that
-- pair is stale, keep it ignored until it gets close again or leaves the train.
local trainDetachCandidates = {}
local suppressedTrainPairs = {}


local latestEnvelopeByVehicleId = {}
local latestAttachedByVehicleId = {}
local smoothedEnvelopeByVehicleId = {}
local debouncedAttachedByVehicleId = {}

local notifyEnabled = true

-- Keep the old proximity/motion heuristic dormant by default.
-- core_trailerRespawn.getVehicleTrain is the robust source for real trailer attachment.
local heuristicFallbackEnabled = false

local SCAN_INTERVAL = 0.10
local scanTimer = 0

local ENVELOPE_SMOOTHING = 4.0
local ENVELOPE_DISTANCE_DEADBAND = 0.05
local ENVELOPE_SIZE_DEADBAND = 0.08

local MAX_CANDIDATE_DISTANCE = 18.0
local MAX_COUPLER_DISTANCE = 1.75
local MAX_ALIGNMENT_ANGLE_DOT = 0.45
local MAX_RELATIVE_SPEED = 1.50

-- Attach requires confidence.
local CONNECT_SCORE_THRESHOLD = 0.62
local MIN_STABLE_TIME = 0.45

-- Detach is intentionally much lazier than attach.
-- A connected trailer can swing hard in turns, causing relative OOBB-center speed
-- and coupler distance to look bad for a moment even though it is still connected.
local LATCH_KEEP_SCORE_THRESHOLD = 0.25
local LATCH_KEEP_COUPLER_DISTANCE = 3.00
local LATCH_KEEP_VEHICLE_DISTANCE = 13.0
local DISCONNECT_GRACE_TIME = 0.85

-- Final public attachment output debounce.
-- This is separate from candidate scoring and train stale suppression.
-- It prevents one-frame / short physics hiccups from making the camera flip
-- between solo and trailer combo.
local OUTPUT_ATTACH_CONFIRM_TIME = 0.00
local OUTPUT_DETACH_GRACE_TIME = 1.25

-- Last-chance train rescue is only allowed if the previously attached trailer
-- is still physically near the player. This prevents stale train IDs from being
-- rescued after the trailer has actually separated far away.
local OUTPUT_RESCUE_MAX_DISTANCE = 16.0

-- Always-on release guard for core_trailerRespawn train entries.
-- This does NOT attach by proximity. It only releases stale train entries.
local trainKeepDistance = 9.0
local trainReleaseDistance = 10.0
local trainReleaseGraceTime = 0.35
local trainUnsuppressDistance = 6.0

local function safeNumber(v, fallback)
  v = tonumber(v)
  if v == nil then return fallback end
  return v
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function length2(x, y)
  return math.sqrt(x * x + y * y)
end

local function length3(x, y, z)
  return math.sqrt(x * x + y * y + z * z)
end

local function normalize2(x, y, fallbackX, fallbackY)
  local len = length2(x, y)

  if len < 0.000001 then
    return fallbackX or 0, fallbackY or 1
  end

  return x / len, y / len
end

local function isFalseLike(v)
  return v == false or v == 0 or v == '0' or v == 'false' or v == 'False'
end

local function objectLooksVisible(obj)
  if not obj then return false end

  local okVisibleMethod, visibleMethodValue = pcall(function()
    if obj.isVisible then
      return obj:isVisible()
    end

    return nil
  end)

  if okVisibleMethod and visibleMethodValue ~= nil then
    return not isFalseLike(visibleMethodValue)
  end

  local okVisibleField, visibleFieldValue = pcall(function()
    if obj.getField then
      return obj:getField('visible', '')
    end

    return nil
  end)

  if okVisibleField and visibleFieldValue ~= nil and visibleFieldValue ~= '' then
    return not isFalseLike(visibleFieldValue)
  end

  local okHiddenMethod, hiddenMethodValue = pcall(function()
    if obj.isHidden then
      return obj:isHidden()
    end

    return nil
  end)

  if okHiddenMethod and hiddenMethodValue ~= nil then
    return isFalseLike(hiddenMethodValue)
  end

  local okHiddenField, hiddenFieldValue = pcall(function()
    if obj.getField then
      return obj:getField('hidden', '')
    end

    return nil
  end)

  if okHiddenField and hiddenFieldValue ~= nil and hiddenFieldValue ~= '' then
    return isFalseLike(hiddenFieldValue)
  end

  return true
end

local function getObjectId(obj)
  if not obj then return nil end

  local okId, id = pcall(function()
    if obj.getID then
      return obj:getID()
    end

    if obj.getId then
      return obj:getId()
    end

    return nil
  end)

  if okId then
    return tonumber(id)
  end

  return nil
end

local function getObjectJbeamName(obj)
  local ok, value = pcall(function()
    return obj.jbeam
  end)

  if ok and value ~= nil then
    return tostring(value)
  end

  return ''
end

local function getVehicleData(vehId)
  local ok, data = pcall(function()
    if extensions
      and extensions.core_vehicle_manager
      and extensions.core_vehicle_manager.getVehicleData then
      return extensions.core_vehicle_manager.getVehicleData(vehId)
    end

    return nil
  end)

  if ok and type(data) == 'table' then
    return data
  end

  return nil
end

local function isCouplerLikeNode(node)
  if type(node) ~= 'table' then return false end

  local text = string.lower(
    tostring(node.couplerTag or '')
    .. ' '
    .. tostring(node.tag or '')
    .. ' '
    .. tostring(node.name or '')
    .. ' '
    .. tostring(node.id or '')
  )

  if text:find('fifthwheel', 1, true) then return true end
  if text:find('fifth_wheel', 1, true) then return true end
  if text:find('tow', 1, true) then return true end
  if text:find('hitch', 1, true) then return true end
  if text:find('coupler', 1, true) then return true end
  if text:find('trailer', 1, true) then return true end
  if text:find('gooseneck', 1, true) then return true end
  if text:find('kingpin', 1, true) then return true end

  return false
end

local function getCouplerNodes(obj, vehId)
  local out = {}
  local vData = getVehicleData(vehId)

  if not vData or not vData.vdata or type(vData.vdata.nodes) ~= 'table' then
    return out
  end

  local okPos, vehPos = pcall(function()
    return obj:getPosition()
  end)

  if not okPos or not vehPos then
    vehPos = vec3(0, 0, 0)
  end

  for nodeKey, node in pairs(vData.vdata.nodes) do
    if isCouplerLikeNode(node) then
      local cid = node.cid or nodeKey
      local okNodePos, nodePos = pcall(function()
        return obj:getNodePosition(cid)
      end)

      if okNodePos and nodePos then
        table.insert(out, {
          key = tostring(nodeKey),
          cid = cid,
          tag = tostring(node.tag or ''),
          couplerTag = tostring(node.couplerTag or ''),
          name = tostring(node.name or ''),
          x = (vehPos.x or 0) + (nodePos.x or 0),
          y = (vehPos.y or 0) + (nodePos.y or 0),
          z = (vehPos.z or 0) + (nodePos.z or 0)
        })
      end
    end
  end

  return out
end

local function getObjectEnvelopeRecord(obj)
  local vehId = getObjectId(obj)
  if not vehId then return nil end

  local okBb, bb = pcall(function()
    return obj:getSpawnWorldOOBB()
  end)

  if not okBb or not bb then return nil end

  local c = bb:getCenter()
  local half = bb:getHalfExtents()
  local axis0 = bb:getAxis(0)
  local axis1 = bb:getAxis(1)

  if not c or not half then return nil end

  local a0x, a0y = 0, 1
  if axis0 then
    a0x, a0y = normalize2(axis0.x or 0, axis0.y or 0, 0, 1)
  end

  local a1x, a1y = 1, 0
  if axis1 then
    a1x, a1y = normalize2(axis1.x or 0, axis1.y or 0, 1, 0)
  else
    a1x, a1y = a0y, -a0x
  end

  local halfX = math.abs(half.x or 0)
  local halfY = math.abs(half.y or 0)
  local halfZ = math.abs(half.z or 0)

  local sx = halfX * 2
  local sy = halfY * 2
  local sz = halfZ * 2

  local fx, fy = a0x, a0y
  local lengthAxisX, lengthAxisY = a0x, a0y
  local widthAxisX, widthAxisY = a1x, a1y

  if sy > sx then
    fx, fy = a1x, a1y
    lengthAxisX, lengthAxisY = a1x, a1y
    widthAxisX, widthAxisY = a0x, a0y
  end

  return {
    id = vehId,
    obj = obj,

    x = c.x or 0,
    y = c.y or 0,
    z = c.z or 0,

    fx = fx,
    fy = fy,

    oobbAxis0X = a0x,
    oobbAxis0Y = a0y,
    oobbAxis1X = a1x,
    oobbAxis1Y = a1y,
    oobbHalfX = halfX,
    oobbHalfY = halfY,
    oobbHalfZ = halfZ,

    lengthAxisX = lengthAxisX,
    lengthAxisY = lengthAxisY,
    widthAxisX = widthAxisX,
    widthAxisY = widthAxisY,

    sizeX = sx,
    sizeY = sy,
    sizeZ = sz,
    length = math.max(sx, sy),
    width = math.min(sx, sy),
    height = sz,

    radius = math.max(
      math.max(sx, sy) * 0.50,
      math.min(sx, sy) * 0.80,
      sz * 0.90
    )
  }
end

-- The ordinary train path needs geometry only. Candidate-specific metadata is
-- populated solely when the optional heuristic is enabled.
local function getObjectRecord(obj, dt)
  local rec = getObjectEnvelopeRecord(obj)
  if not rec then return nil end
  if not heuristicFallbackEnabled then return rec end

  rec.visible = objectLooksVisible(obj)
  rec.jbeam = getObjectJbeamName(obj)
  rec.couplers = getCouplerNodes(obj, rec.id)
  rec.vx, rec.vy, rec.vz = 0, 0, 0
  rec.hasVelocity = false

  local prev = previous[rec.id]
  if prev and dt > 0.000001 then
    rec.vx = (rec.x - prev.x) / dt
    rec.vy = (rec.y - prev.y) / dt
    rec.vz = (rec.z - prev.z) / dt
    rec.hasVelocity = true
  end
  return rec
end

local function rememberRecords(records)
  for vehId, rec in pairs(records) do
    previous[vehId] = {
      x = rec.x,
      y = rec.y,
      z = rec.z
    }
  end
end

local function getClosestCouplerDistance(a, b)
  if not a.couplers or not b.couplers then return math.huge, nil, nil end
  if #a.couplers == 0 or #b.couplers == 0 then return math.huge, nil, nil end

  local bestDist = math.huge
  local bestA = nil
  local bestB = nil

  for _, ca in ipairs(a.couplers) do
    for _, cb in ipairs(b.couplers) do
      local dx = (cb.x or 0) - (ca.x or 0)
      local dy = (cb.y or 0) - (ca.y or 0)
      local dz = (cb.z or 0) - (ca.z or 0)
      local dist = length3(dx, dy, dz)

      if dist < bestDist then
        bestDist = dist
        bestA = ca
        bestB = cb
      end
    end
  end

  return bestDist, bestA, bestB
end

local function getTrailerRespawnTrainIds(playerId)
  local tr = extensions and extensions.core_trailerRespawn
  if not tr or not tr.getVehicleTrain then
    return nil
  end

  local okTrain, train = pcall(function()
    return tr.getVehicleTrain(playerId)
  end)

  if not okTrain or type(train) ~= 'table' then
    return nil
  end

  local ids = {}

  for id, isInTrain in pairs(train) do
    local numericId = tonumber(id)

    if numericId ~= nil and numericId ~= tonumber(playerId) and isInTrain == true then
      table.insert(ids, numericId)
    end
  end

  table.sort(ids)

  if #ids == 0 then
    return nil
  end

  return ids
end

local function getRecordDistance2d(a, b)
  if not a or not b then
    return math.huge
  end

  return length2(
    (b.x or 0) - (a.x or 0),
    (b.y or 0) - (a.y or 0)
  )
end




local function getTrainPairKey(playerId, attachedId)
  return tostring(playerId) .. ':' .. tostring(attachedId)
end

local function clearUnusedTrainSuppression(playerId, trainIds)
  local active = {}

  for _, id in ipairs(trainIds or {}) do
    active[getTrainPairKey(playerId, id)] = true
  end

  for key, _ in pairs(trainDetachCandidates) do
    if not active[key] then
      trainDetachCandidates[key] = nil
    end
  end

  for key, _ in pairs(suppressedTrainPairs) do
    if not active[key] then
      suppressedTrainPairs[key] = nil
    end
  end
end

local function shouldUseTrainAttachment(playerId, attachedId, playerRec, attachedRec, dt)
  local key = getTrainPairKey(playerId, attachedId)
  local dist = getRecordDistance2d(playerRec, attachedRec)

  trainDetachCandidates[key] = trainDetachCandidates[key] or {
    farTime = 0
  }

  local state = trainDetachCandidates[key]

  -- If previously suppressed, stay suppressed until it is physically close again.
  -- This prevents attach/suppress/attach/suppress loops when core_trailerRespawn
  -- still reports a stale broken-off object in the train.
  if suppressedTrainPairs[key] == true then
    if dist <= trainUnsuppressDistance then
      suppressedTrainPairs[key] = nil
      state.farTime = 0
      return true, dist, 0, false
    end

    return false, dist, state.farTime or 0, true
  end

  -- Definitely close enough, keep it and clear suspicion.
  if dist <= trainKeepDistance then
    state.farTime = 0
    return true, dist, 0, false
  end

  -- Clearly far, count time toward stale release.
  if dist >= trainReleaseDistance then
    state.farTime = (state.farTime or 0) + (dt or 0)
  else
    -- Middle band: decay suspicion instead of snapping.
    state.farTime = math.max((state.farTime or 0) - ((dt or 0) * 0.5), 0)
  end

  if notifyEnabled == true and ui_message and state.farTime > 0 then
    state.notifyTimer = math.max((state.notifyTimer or 0) - (dt or 0), 0)

    if state.notifyTimer <= 0 then
      ui_message(
        string.format(
          'Trailer stale watch: %s | dist %.1f / %.1f | grace %.2f / %.2fs',
          tostring(attachedId),
          dist or 0,
          trainReleaseDistance,
          state.farTime or 0,
          trainReleaseGraceTime
        ),
        0.9,
        'link',
        'link'
      )

      state.notifyTimer = 0.75
    end
  end

  if state.farTime >= trainReleaseGraceTime then
    suppressedTrainPairs[key] = true

    if notifyEnabled == true and ui_message then
      ui_message(
        string.format(
          'Stale trailer suppressed: %s | dist %.1f / %.1f | grace %.2f / %.2fs | reattach %.1f',
          tostring(attachedId),
          dist or 0,
          trainReleaseDistance,
          state.farTime or 0,
          trainReleaseGraceTime,
          trainUnsuppressDistance
        ),
        3.0,
        'link_off',
        'link_off'
      )
    end

    return false, dist, state.farTime, true
  end

  return true, dist, state.farTime, false
end

local function buildTrailerRespawnRows(playerId, records, dt, ids)
  if ids == nil then ids = getTrailerRespawnTrainIds(playerId) end
  local rows = {}

  if not ids then
    clearUnusedTrainSuppression(playerId, {})
    return rows
  end

  clearUnusedTrainSuppression(playerId, ids)

  local playerRec = records[playerId]

  if not playerRec then
    return rows
  end

  for _, attachedId in ipairs(ids) do
    local rec = records[attachedId]

    if rec then
      local useIt = shouldUseTrainAttachment(playerId, attachedId, playerRec, rec, dt)
      if useIt then
        rows[#rows + 1] = { id = attachedId, record = rec, confidence = 1.0 }
      end
    end
  end

  return rows
end

local function scoreCandidate(player, other)
  if not player or not other then return 0, {} end
  if other.id == player.id then return 0, { reason = 'same vehicle' } end
  if other.visible ~= true then return 0, { reason = 'not visible' } end

  local dx = other.x - player.x
  local dy = other.y - player.y
  local dz = other.z - player.z
  local dist2d = length2(dx, dy)

  if dist2d > MAX_CANDIDATE_DISTANCE then
    return 0, { reason = 'too far', dist = dist2d }
  end

  local dot = math.abs((player.fx or 0) * (other.fx or 0) + (player.fy or 0) * (other.fy or 0))

  if dot < MAX_ALIGNMENT_ANGLE_DOT then
    return 0, { reason = 'not aligned', dot = dot }
  end

  local closestCouplerDist, playerCoupler, otherCoupler = getClosestCouplerDistance(player, other)

  local couplerScore = 0
  if closestCouplerDist < math.huge then
    couplerScore = clamp(1 - (closestCouplerDist / MAX_COUPLER_DISTANCE), 0, 1)
  end

  local relSpeed = 0
  local motionScore = 0

  if player.hasVelocity and other.hasVelocity then
    local rvx = (other.vx or 0) - (player.vx or 0)
    local rvy = (other.vy or 0) - (player.vy or 0)
    local rvz = (other.vz or 0) - (player.vz or 0)

    relSpeed = length3(rvx, rvy, rvz)
    motionScore = clamp(1 - (relSpeed / MAX_RELATIVE_SPEED), 0, 1)
  end

  local proximityScore = clamp(1 - (dist2d / MAX_CANDIDATE_DISTANCE), 0, 1)

  local tagText = string.lower(tostring(other.jbeam or ''))
  local trailerNameScore = 0

  if tagText:find('trailer', 1, true)
    or tagText:find('semi', 1, true)
    or tagText:find('dolly', 1, true) then
    trailerNameScore = 0.15
  end

  -- Coupler evidence is strongest. Same-motion evidence prevents random parked/traffic vehicles
  -- from being counted when coupler tags are missing or too generic.
  local score =
    (couplerScore * 0.55)
    + (motionScore * 0.25)
    + (proximityScore * 0.15)
    + trailerNameScore

  score = clamp(score, 0, 1)

  return score, {
    reason = 'candidate',
    dist = dist2d,
    dz = dz,
    dot = dot,
    closestCouplerDist = closestCouplerDist,
    playerCoupler = playerCoupler,
    otherCoupler = otherCoupler,
    couplerScore = couplerScore,
    motionScore = motionScore,
    proximityScore = proximityScore,
    relSpeed = relSpeed,
    trailerNameScore = trailerNameScore
  }
end



local function buildSoloEnvelope(player)
  if not player then return nil end

  return {
    ok = true,
    mode = 'solo',
    confidence = 1,
    mainVehicleId = player.id,
    attachedIds = {},

    combinedLength = player.length,
    combinedWidth = player.width,
    combinedHeight = player.height,
    combinedRadius = player.radius,

    -- For solo mode, the camera file already has better rear-point logic.
    -- This bridge still returns a useful fallback.
    combinedRearDistance = player.length * 0.50,

    center = {
      x = player.x,
      y = player.y,
      z = player.z
    }
  }
end

local function buildCombinedEnvelope(player, attachedRows)
  if not player then return nil end

  local fwdX, fwdY = normalize2(player.fx or 0, player.fy or 0, 0, 1)
  local rightX, rightY = fwdY, -fwdX

  local minAhead = 0
  local maxAhead = 0
  local minSide = 0
  local maxSide = 0
  local minZ = player.z - (player.height or 0) * 0.5
  local maxZ = player.z + (player.height or 0) * 0.5

  local attachedIds = {}
  local rearMostAhead = math.huge
  local rearMostSide = 0
  local rearMostX = player.x or 0
  local rearMostY = player.y or 0
  local rearMostZ = player.z or 0
  local maxJackknifeFactor = 0

  local function includeProjectedPoint(x, y, z, trackRear)
    local rx = (x or 0) - (player.x or 0)
    local ry = (y or 0) - (player.y or 0)

    local ahead = rx * fwdX + ry * fwdY
    local side = rx * rightX + ry * rightY

    minAhead = math.min(minAhead, ahead)
    maxAhead = math.max(maxAhead, ahead)

    minSide = math.min(minSide, side)
    maxSide = math.max(maxSide, side)

    minZ = math.min(minZ, z or minZ)
    maxZ = math.max(maxZ, z or maxZ)

    if trackRear == true and ahead < rearMostAhead then
      rearMostAhead = ahead
      rearMostSide = side
      rearMostX = x or rearMostX
      rearMostY = y or rearMostY
      rearMostZ = z or rearMostZ
    end
  end

  local function includeProjectedOobb(rec, trackRear)
    if not rec then return end

    local cx = rec.x or 0
    local cy = rec.y or 0
    local cz = rec.z or 0

    local axis0X = rec.oobbAxis0X or rec.fx or 0
    local axis0Y = rec.oobbAxis0Y or rec.fy or 1
    local axis1X = rec.oobbAxis1X or axis0Y
    local axis1Y = rec.oobbAxis1Y or -axis0X

    local halfX = math.max(rec.oobbHalfX or ((rec.length or 0) * 0.5), 0)
    local halfY = math.max(rec.oobbHalfY or ((rec.width or 0) * 0.5), 0)
    local halfZ = math.max(rec.oobbHalfZ or ((rec.height or 0) * 0.5), 0)

    for sx = -1, 1, 2 do
      for sy = -1, 1, 2 do
        local px = cx + axis0X * halfX * sx + axis1X * halfY * sy
        local py = cy + axis0Y * halfX * sx + axis1Y * halfY * sy

        includeProjectedPoint(px, py, cz - halfZ, trackRear)
        includeProjectedPoint(px, py, cz + halfZ, trackRear)
      end
    end

    if trackRear == true then
      local lx, ly = normalize2(rec.lengthAxisX or rec.fx or 0, rec.lengthAxisY or rec.fy or 1, 0, 1)
      local alignment = math.abs((lx * fwdX) + (ly * fwdY))
      maxJackknifeFactor = math.max(maxJackknifeFactor, clamp(1 - alignment, 0, 1))
    end
  end

  -- Include the truck using its actual projected OOBB corners.
  includeProjectedOobb(player, false)

  -- Include attached trailers using their actual projected OOBB corners.
  -- This is the important jackknife fix: the trailer footprint is measured in
  -- the truck's forward/right basis after the trailer has swung sideways.
  for _, row in ipairs(attachedRows or {}) do
    local rec = row.record or row

    if rec then
      table.insert(attachedIds, rec.id)
      includeProjectedOobb(rec, true)
    end
  end

  local length = math.max(maxAhead - minAhead, player.length or 0)
  local width = math.max(maxSide - minSide, player.width or 0)
  local height = math.max(maxZ - minZ, player.height or 0)
  local radius = math.max(length * 0.50, width * 0.80, height * 0.90)

  local centerAhead = (minAhead + maxAhead) * 0.5
  local centerSide = (minSide + maxSide) * 0.5
  local centerZ = (minZ + maxZ) * 0.5

  local centerX = (player.x or 0) + fwdX * centerAhead + rightX * centerSide
  local centerY = (player.y or 0) + fwdY * centerAhead + rightY * centerSide

  local rearDistance = math.max(0, -minAhead)

  if rearMostAhead == math.huge then
    rearMostAhead = -rearDistance
    rearMostSide = centerSide
  end

  return {
    ok = true,
    mode = 'combined',
    dynamicMode = 'projectedOobbCorners',
    confidence = attachedRows[1] and (attachedRows[1].confidence or 1) or 0,
    mainVehicleId = player.id,
    attachedIds = attachedIds,

    combinedLength = length,
    combinedWidth = width,
    combinedHeight = height,
    combinedRadius = radius,
    combinedRearDistance = rearDistance,

    dynamicCenterAhead = centerAhead,
    dynamicCenterSide = centerSide,
    dynamicRearAhead = rearMostAhead,
    dynamicRearSide = rearMostSide,
    dynamicRearPoint = {
      x = rearMostX,
      y = rearMostY,
      z = rearMostZ
    },
    dynamicJackknifeFactor = maxJackknifeFactor,

    center = {
      x = centerX,
      y = centerY,
      z = centerZ
    }
  }
end

local function smoothNumber(prev, target, lerp, deadband)
  prev = safeNumber(prev, target)
  target = safeNumber(target, prev)

  if math.abs(target - prev) <= (deadband or 0) then
    return prev
  end

  return prev + (target - prev) * lerp
end

local function smoothEnvelopeForCamera(playerId, env, dt)
  if not env or env.mode ~= 'combined' then
    smoothedEnvelopeByVehicleId[playerId] = nil
    return env
  end

  local prev = smoothedEnvelopeByVehicleId[playerId]
  local safeDt = math.min(dt or 0.016, 0.10)
  local lerp = 1 - math.exp(-ENVELOPE_SMOOTHING * safeDt)

  if not prev then
    smoothedEnvelopeByVehicleId[playerId] = env
    return env
  end

  local out = {
    ok = env.ok,
    mode = env.mode,
    dynamicMode = env.dynamicMode,
    confidence = env.confidence,
    mainVehicleId = env.mainVehicleId,
    attachedIds = env.attachedIds,

    combinedLength = smoothNumber(prev.combinedLength, env.combinedLength, lerp, ENVELOPE_SIZE_DEADBAND),
    combinedWidth = smoothNumber(prev.combinedWidth, env.combinedWidth, lerp, ENVELOPE_SIZE_DEADBAND),
    combinedHeight = smoothNumber(prev.combinedHeight, env.combinedHeight, lerp, ENVELOPE_SIZE_DEADBAND),
    combinedRadius = smoothNumber(prev.combinedRadius, env.combinedRadius, lerp, ENVELOPE_SIZE_DEADBAND),
    combinedRearDistance = smoothNumber(prev.combinedRearDistance, env.combinedRearDistance, lerp, ENVELOPE_DISTANCE_DEADBAND),

    -- Dynamic trailer envelope metadata.
    -- These drive aim/debug only, never camera body position or distance.
    dynamicCenterAhead = smoothNumber(
      prev.dynamicCenterAhead,
      env.dynamicCenterAhead,
      lerp,
      ENVELOPE_DISTANCE_DEADBAND
    ),

    dynamicCenterSide = smoothNumber(
      prev.dynamicCenterSide,
      env.dynamicCenterSide,
      lerp,
      ENVELOPE_DISTANCE_DEADBAND
    ),

    dynamicRearAhead = smoothNumber(
      prev.dynamicRearAhead,
      env.dynamicRearAhead,
      lerp,
      ENVELOPE_DISTANCE_DEADBAND
    ),

    dynamicRearSide = smoothNumber(
      prev.dynamicRearSide,
      env.dynamicRearSide,
      lerp,
      ENVELOPE_DISTANCE_DEADBAND
    ),

    dynamicJackknifeFactor = smoothNumber(
      prev.dynamicJackknifeFactor,
      env.dynamicJackknifeFactor,
      lerp,
      0.005
    ),

    dynamicRearPoint = env.dynamicRearPoint,

    center = {
      x = smoothNumber(prev.center and prev.center.x, env.center and env.center.x, lerp, ENVELOPE_DISTANCE_DEADBAND),
      y = smoothNumber(prev.center and prev.center.y, env.center and env.center.y, lerp, ENVELOPE_DISTANCE_DEADBAND),
      z = smoothNumber(prev.center and prev.center.z, env.center and env.center.z, lerp, ENVELOPE_DISTANCE_DEADBAND)
    }
  }

  smoothedEnvelopeByVehicleId[playerId] = out
  return out
end

local function fireAttachNotification(playerId, oldIds, newIds)
  if notifyEnabled ~= true then return end

  local oldFirst = oldIds and oldIds[1]
  local newFirst = newIds and newIds[1]

  if oldFirst == newFirst then return end

  if newFirst and not oldFirst then
    ui_message(
      'Ellexium trailer train detected: ' .. tostring(newFirst),
      2.0,
      'link',
      'link'
    )
  elseif oldFirst and not newFirst then
    ui_message(
      'Ellexium trailer/attached vehicle disconnected',
      2.0,
      'link_off',
      'link_off'
    )
  elseif oldFirst ~= newFirst then
    ui_message(
      'Ellexium attached vehicle changed: ' .. tostring(newFirst),
      2.0,
      'link',
      'link'
    )
  end
end

local function copyIdList(list)
  local out = {}

  for _, id in ipairs(list or {}) do
    local n = tonumber(id)

    if n ~= nil then
      table.insert(out, n)
    end
  end

  table.sort(out)

  return out
end

local function idListsEqual(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

local function listContainsId(list, id)
  id = tonumber(id)

  for _, value in ipairs(list or {}) do
    if tonumber(value) == id then
      return true
    end
  end

  return false
end

local function getTrainIdsStillContainingPublished(playerId, publishedIds, records)
  local trainIds = getTrailerRespawnTrainIds(playerId)

  if type(trainIds) ~= 'table' or #trainIds == 0 then
    return {}, {}
  end

  local playerRec = records and records[tonumber(playerId)]
  local rescued = {}
  local rejected = {}

  for _, publishedId in ipairs(publishedIds or {}) do
    local numericPublishedId = tonumber(publishedId)

    if numericPublishedId ~= nil and listContainsId(trainIds, numericPublishedId) then
      local attachedRec = records and records[numericPublishedId]
      local dist = math.huge

      if playerRec and attachedRec then
        dist = getRecordDistance2d(playerRec, attachedRec)
      end

      if dist <= OUTPUT_RESCUE_MAX_DISTANCE then
        table.insert(rescued, numericPublishedId)
      else
        table.insert(rejected, {
          id = numericPublishedId,
          dist = dist
        })
      end
    end
  end

  table.sort(rescued)

  return rescued, rejected
end

local function updateDebouncedAttachedIds(playerId, rawAttachedIds, dt, records)
  playerId = tonumber(playerId)

  if playerId == nil then
    return copyIdList(rawAttachedIds)
  end

  local rawIds = copyIdList(rawAttachedIds)
  local state = debouncedAttachedByVehicleId[playerId]

  if not state then
    state = {
      publishedIds = copyIdList(rawIds),
      pendingIds = copyIdList(rawIds),
      pendingTime = 0,
      detachGraceTime = 0
    }

    debouncedAttachedByVehicleId[playerId] = state
    return state.publishedIds
  end

  local publishedIds = state.publishedIds or {}
  local rawHasAttached = #rawIds > 0
  local publishedHasAttached = #publishedIds > 0

  -- Raw matches the currently published state, so everything is stable.
  if idListsEqual(rawIds, publishedIds) then
    state.pendingIds = rawIds
    state.pendingTime = 0
    state.detachGraceTime = 0
    return state.publishedIds
  end

  -- If we are currently publishing an attached trailer and raw briefly goes empty,
  -- keep publishing the trailer for a grace window.
  if publishedHasAttached == true and rawHasAttached ~= true then
    state.detachGraceTime = (state.detachGraceTime or 0) + (dt or 0)

    if state.detachGraceTime < OUTPUT_DETACH_GRACE_TIME then
      return state.publishedIds
    end

    -- Last-chance train check:
    -- If raw rows went empty, but core_trailerRespawn still says the previously
    -- published trailer is in the train, treat this as a false negative and keep it.
    local rescuedIds, rejectedRescueRows = getTrainIdsStillContainingPublished(playerId, state.publishedIds or {}, records)

    if #rescuedIds > 0 then
      state.publishedIds = rescuedIds
      state.pendingIds = rescuedIds
      state.pendingTime = 0
      state.detachGraceTime = 0

      if notifyEnabled == true and ui_message then
        ui_message(
          'Ellexium trailer detach rescued by train check: ' .. table.concat(rescuedIds, ','),
          1.2,
          'link',
          'link'
        )
      end

      return state.publishedIds
    end

    if notifyEnabled == true and ui_message and type(rejectedRescueRows) == 'table' and #rejectedRescueRows > 0 then
        local row = rejectedRescueRows[1]

        ui_message(
            string.format(
            'Ellexium train rescue rejected: %s too far %.1fm / %.1fm',
            tostring(row.id),
            row.dist or 0,
            OUTPUT_RESCUE_MAX_DISTANCE
            ),
            1.4,
            'link_off',
            'link_off'
        )
    end


    state.publishedIds = {}
    state.pendingIds = {}
    state.pendingTime = 0
    state.detachGraceTime = 0
    return state.publishedIds
  end

  -- Raw has an attachment again. Cancel any detach grace.
  if rawHasAttached == true then
    state.detachGraceTime = 0
  end

  if not idListsEqual(rawIds, state.pendingIds) then
    state.pendingIds = rawIds
    state.pendingTime = 0
  else
    state.pendingTime = (state.pendingTime or 0) + (dt or 0)
  end

  -- Attach can publish immediately by default.
  -- If later you want attach confirmation, raise OUTPUT_ATTACH_CONFIRM_TIME.
  if state.pendingTime >= OUTPUT_ATTACH_CONFIRM_TIME then
    state.publishedIds = state.pendingIds
    state.pendingTime = 0
  end

  return state.publishedIds
end

local function candidateStillLatched(score, detail)
  detail = detail or {}

  local dist = safeNumber(detail.dist, math.huge)
  local couplerDist = safeNumber(detail.closestCouplerDist, math.huge)

  -- Any one of these is enough to keep a previously attached trailer latched.
  -- This prevents hard turns from causing fake disconnects.
  if score >= LATCH_KEEP_SCORE_THRESHOLD then
    return true
  end

  if couplerDist <= LATCH_KEEP_COUPLER_DISTANCE then
    return true
  end

  if dist <= LATCH_KEEP_VEHICLE_DISTANCE then
    return true
  end

  return false
end

local function scan(dt)
  local playerId = be:getPlayerVehicleID(0)
  if not playerId then return end

  -- Without heuristic matching, only train members and published debounce
  -- members can affect camera framing. Do not inspect unrelated traffic.
  local trainIds
  local wanted
  if not heuristicFallbackEnabled then
    trainIds = getTrailerRespawnTrainIds(playerId)
    wanted = { [playerId] = true }
    for _, id in ipairs(trainIds or {}) do wanted[id] = true end
    for _, id in ipairs(latestAttachedByVehicleId[playerId] or {}) do wanted[id] = true end
  end

  local objectCount = be:getObjectCount() or 0
  local records = {}
  for i = 0, objectCount - 1 do
    local obj = be:getObject(i)
    if obj then
      local id = getObjectId(obj)
      if id and (not wanted or wanted[id]) then
        local rec = getObjectRecord(obj, dt)
        if rec then records[rec.id] = rec end
      end
    end
  end

  if heuristicFallbackEnabled then rememberRecords(records) end
  local player = records[playerId]
  if not player then return end

  local scored
  if heuristicFallbackEnabled == true then
    scored = {}

    for vehId, other in pairs(records) do
      if vehId ~= playerId then
        local score, detail = scoreCandidate(player, other)
        local key = tostring(playerId) .. ':' .. tostring(vehId)

        stableCandidates[key] = stableCandidates[key] or {
          stableTime = 0,
          lostTime = 0
        }

        local state = stableCandidates[key]

        local currentlyAttached = listContainsId(latestAttachedByVehicleId[playerId], vehId)
        local keepLatched = currentlyAttached and candidateStillLatched(score, detail)

        if score >= CONNECT_SCORE_THRESHOLD or keepLatched == true then
          state.stableTime = (state.stableTime or 0) + dt
          state.lostTime = 0
        else
          state.lostTime = (state.lostTime or 0) + dt

          if state.lostTime > DISCONNECT_GRACE_TIME then
            state.stableTime = 0
          end
        end


        if state.stableTime >= MIN_STABLE_TIME and state.lostTime <= DISCONNECT_GRACE_TIME then
          table.insert(scored, {
            id = vehId,
            record = other,
            score = score,
            confidence = keepLatched and math.max(clamp(score, 0, 1), 0.75) or clamp(score, 0, 1),
            stableTime = state.stableTime,
            latched = keepLatched == true,
            detail = detail
          })
        end
      end
    end

    table.sort(scored, function(a, b)
      if a.latched ~= b.latched then
        return a.latched == true
      end

      if a.confidence == b.confidence then
        return (a.detail.dist or 0) < (b.detail.dist or 0)
      end

      return a.confidence > b.confidence
    end)

  end

  -- Prefer BeamNG's own trailer train registry when available.
  -- This is much more reliable than the proximity/motion heuristic.
  local attachedRows = buildTrailerRespawnRows(playerId, records, dt, trainIds)

  -- Optional fallback only.
  -- Disabled by default because proximity/motion heuristics can mistake nearby trailers
  -- for attached trailers.
  if heuristicFallbackEnabled == true and #attachedRows == 0 and scored[1] then
    table.insert(attachedRows, scored[1])
  end

  local oldAttached = latestAttachedByVehicleId[playerId] or {}
  local rawAttached = {}

  for _, row in ipairs(attachedRows) do
    table.insert(rawAttached, row.id)
  end

  local newAttached = updateDebouncedAttachedIds(playerId, rawAttached, dt, records)

  latestAttachedByVehicleId[playerId] = newAttached

  local debouncedAttachedRows = {}

  if #newAttached > 0 then
    for _, wantedId in ipairs(newAttached) do
      for _, row in ipairs(attachedRows) do
        if tonumber(row.id) == tonumber(wantedId) then
          table.insert(debouncedAttachedRows, row)
          break
        end
      end
    end

    -- If raw rows disappeared briefly but debounce is keeping the trailer attached,
    -- rebuild rows from current object records so the envelope does not collapse.
    if #debouncedAttachedRows == 0 then
      for _, wantedId in ipairs(newAttached) do
        local rec = records[tonumber(wantedId)]

        if rec then
          debouncedAttachedRows[#debouncedAttachedRows + 1] = {
            id = wantedId, record = rec, confidence = 1.0
          }
        end
      end
    end
  end

  if #debouncedAttachedRows > 0 then
    local rawEnvelope = buildCombinedEnvelope(player, debouncedAttachedRows)
    latestEnvelopeByVehicleId[playerId] = smoothEnvelopeForCamera(playerId, rawEnvelope, dt)
  else
    smoothedEnvelopeByVehicleId[playerId] = nil
    latestEnvelopeByVehicleId[playerId] = buildSoloEnvelope(player)
  end

  fireAttachNotification(playerId, oldAttached, newAttached)


end

local function onUpdate(dtReal, dtSim, dtRaw)
  local dt = safeNumber(dtSim, 0)
  if dt <= 0 then dt = safeNumber(dtReal, 0) end
  if dt <= 0 then dt = 0.016 end

  scanTimer = scanTimer + dt

  if scanTimer >= SCAN_INTERVAL then
    scan(scanTimer)
    scanTimer = 0
  end
end

function M.getCombinedEnvelope(vehicleOrId, dt)
  local vehId = tonumber(vehicleOrId)

  if vehId == nil and vehicleOrId then
    vehId = getObjectId(vehicleOrId)
  end

  if vehId == nil then
    vehId = be:getPlayerVehicleID(0)
  end

  if vehId == nil then
    return nil
  end

  -- Attachment detection remains debounced/timer-based, but the envelope geometry
  -- must not be 10hz. Rebuild the current player + trailer OOBB projection live
  -- when the camera asks for it, otherwise the camera target jitters while the
  -- trailer swings between bridge scans.
  local attachedIds = latestAttachedByVehicleId[vehId] or {}
  local wanted = { [vehId] = true }
  for _, id in ipairs(attachedIds) do wanted[id] = true end

  local records = {}
  for i = 0, (be:getObjectCount() or 0) - 1 do
    local obj = be:getObject(i)
    if obj then
      local id = getObjectId(obj)
      if id and wanted[id] then
        local rec = getObjectEnvelopeRecord(obj)
        if rec then records[id] = rec end
      end
    end
  end

  local player = records[vehId]
  if not player then return latestEnvelopeByVehicleId[vehId] end

  if #attachedIds == 0 then
    smoothedEnvelopeByVehicleId[vehId] = nil
    latestEnvelopeByVehicleId[vehId] = buildSoloEnvelope(player)
    return latestEnvelopeByVehicleId[vehId]
  end

  -- The geometry builder accepts records directly. No intermediary row,
  -- confidence, or diagnostic-detail tables are needed for live updates.
  local attachedRows = {}
  for _, id in ipairs(attachedIds) do
    local rec = records[id]
    if rec then attachedRows[#attachedRows + 1] = rec end
  end

  if #attachedRows == 0 then
    return latestEnvelopeByVehicleId[vehId] or buildSoloEnvelope(player)
  end

  local rawEnvelope = buildCombinedEnvelope(player, attachedRows)
  latestEnvelopeByVehicleId[vehId] = smoothEnvelopeForCamera(
    vehId,
    rawEnvelope,
    math.min(dt or 0.016, 0.05)
  )

  return latestEnvelopeByVehicleId[vehId]
end

function M.getAttachedIds(vehicleOrId)
  local vehId = tonumber(vehicleOrId)

  if vehId == nil and vehicleOrId then
    vehId = getObjectId(vehicleOrId)
  end

  if vehId == nil then
    vehId = be:getPlayerVehicleID(0)
  end

  if vehId == nil then
    return {}
  end

  return latestAttachedByVehicleId[vehId] or {}
end

function M.setNotify(value)
  notifyEnabled = value == true

  if ui_message then
    ui_message('Attachment bridge notify: ' .. tostring(notifyEnabled), 1.5, 'info', 'info')
  end
end

function M.setHeuristicFallback(value)
  heuristicFallbackEnabled = value == true
  if not heuristicFallbackEnabled then stableCandidates = {} end

  if ui_message then
    ui_message('Attachment heuristic fallback: ' .. tostring(heuristicFallbackEnabled), 1.5, 'info', 'info')
  end

  log('I', 'EllexiumAttachmentBridge', 'heuristicFallbackEnabled=' .. tostring(heuristicFallbackEnabled))
end

function M.getHeuristicFallback()
  return heuristicFallbackEnabled
end

function M.getState(vehicleOrId)
  local vehId = tonumber(vehicleOrId)

  if vehId == nil and vehicleOrId then
    vehId = getObjectId(vehicleOrId)
  end

  if vehId == nil then
    vehId = be:getPlayerVehicleID(0)
  end

  if vehId == nil then
    return {
      ok = false,
      reason = 'no player vehicle id'
    }
  end

  return {
    ok = true,
    vehicleId = vehId,
    attachedIds = latestAttachedByVehicleId[vehId] or {},
    envelope = latestEnvelopeByVehicleId[vehId],
    notifyEnabled = notifyEnabled,
    heuristicFallbackEnabled = heuristicFallbackEnabled
  }
end

function M.setTrainReleaseTuning(keepDistance, releaseDistance, graceTime, unsuppressDistance)
  trainKeepDistance = safeNumber(keepDistance, trainKeepDistance)
  trainReleaseDistance = safeNumber(releaseDistance, trainReleaseDistance)
  trainReleaseGraceTime = safeNumber(graceTime, trainReleaseGraceTime)
  trainUnsuppressDistance = safeNumber(unsuppressDistance, trainUnsuppressDistance)

  if ui_message then
    ui_message(
      string.format(
        'Train release tuning | keep %.1f | release %.1f | grace %.2f | reattach %.1f',
        trainKeepDistance,
        trainReleaseDistance,
        trainReleaseGraceTime,
        trainUnsuppressDistance
      ),
      2.5,
      'info',
      'info'
    )
  end

  return true
end

function M.clear()
  previous = {}
  stableCandidates = {}
  trainDetachCandidates = {}
  suppressedTrainPairs = {}
  latestEnvelopeByVehicleId = {}
  latestAttachedByVehicleId = {}
  smoothedEnvelopeByVehicleId = {}
  debouncedAttachedByVehicleId = {}
  scanTimer = 0
end

function M.onVehicleSwitched()
  M.clear()
end

function M.onVehicleSpawned()
  M.clear()
end

function M.onVehicleDestroyed()
  M.clear()
end

function M.onExtensionLoaded()
  log('I', 'EllexiumAttachmentBridge', 'loaded')
end

function M.onExtensionUnloaded()
  log('I', 'EllexiumAttachmentBridge', 'unloaded')
end

M.onUpdate = onUpdate

return M