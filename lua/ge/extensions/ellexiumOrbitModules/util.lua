-- ELLEXIUM ORBIT UTIL MODULE
-- Shared small helpers for ellexiumOrbit and its feature modules.
--
-- Usage:
--   local util = require('ellexiumOrbitModules/util')
--   local safeNumber = util.safeNumber
--   local length2 = util.length2

local M = {}

function M.safeNumber(value, fallback)
  value = tonumber(value)
  if value == nil then return fallback end
  return value
end

function M.safeBool(value, fallback)
  if value == nil then return fallback end
  return value == true
end

function M.clamp(value, minValue, maxValue)
  value = M.safeNumber(value, 0)
  minValue = M.safeNumber(minValue, 0)
  maxValue = M.safeNumber(maxValue, 1)

  if value < minValue then return minValue end
  if value > maxValue then return maxValue end
  return value
end

function M.length2(x, y)
  x = M.safeNumber(x, 0)
  y = M.safeNumber(y, 0)

  return math.sqrt(x * x + y * y)
end

function M.length3(x, y, z)
  x = M.safeNumber(x, 0)
  y = M.safeNumber(y, 0)
  z = M.safeNumber(z, 0)

  return math.sqrt(x * x + y * y + z * z)
end

function M.signedUnit(value)
  if M.safeNumber(value, 0) < 0 then return -1 end
  return 1
end

function M.makeIdSet(ids)
  local out = {}

  for _, id in ipairs(ids or {}) do
    local n = tonumber(id)

    if n ~= nil then
      out[n] = true
    end
  end

  return out
end

function M.copyIdList(list)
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

function M.idListsEqual(a, b)
  a = M.copyIdList(a)
  b = M.copyIdList(b)

  if #a ~= #b then
    return false
  end

  for i = 1, #a do
    if tonumber(a[i]) ~= tonumber(b[i]) then
      return false
    end
  end

  return true
end

function M.isFalseLike(value)
  return value == false
    or value == 0
    or value == '0'
    or value == 'false'
    or value == 'False'
end

function M.safeFileToken(value)
  value = tostring(value or '')
  value = value:gsub('\\', '/')
  value = value:gsub('^.+/', '')
  value = value:gsub('%.pc$', '')
  value = value:gsub('%.json$', '')
  value = value:gsub('[^%w%._%-]+', '_')
  value = value:gsub('_+', '_')
  value = value:gsub('^_+', '')
  value = value:gsub('_+$', '')

  if value == '' then
    return 'unknown'
  end

  return value
end

function M.getPathFileNameWithoutExtension(path)
  path = tostring(path or '')
  path = path:gsub('\\', '/')
  path = path:gsub('^.+/', '')
  path = path:gsub('%.[^%.]+$', '')

  if path == '' then
    return nil
  end

  return path
end

function M.getObjectIdSafe(obj)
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

function M.copyVec3ToPlain(v)
  return {
    x = tonumber(v and v.x) or 0,
    y = tonumber(v and v.y) or 0,
    z = tonumber(v and v.z) or 0
  }
end

function M.plainToVec3(t, fallback)
  if type(t) ~= 'table' then
    return vec3(fallback or vec3(0, -12, 0))
  end

  return vec3(
    M.safeNumber(t.x, fallback and fallback.x or 0),
    M.safeNumber(t.y, fallback and fallback.y or -12),
    M.safeNumber(t.z, fallback and fallback.z or 0)
  )
end

function M.makeAttachedIdsToken(ids)
  local numeric = M.copyIdList(ids)

  if #numeric == 0 then
    return 'solo'
  end

  local parts = {}

  for _, id in ipairs(numeric) do
    table.insert(parts, tostring(id))
  end

  return table.concat(parts, '_')
end

function M.getFrameDt(data, fallback, maxDt)
  local dt = M.safeNumber(data and data.dt, fallback or 0.016)

  if dt < 0 then dt = 0 end

  local cap = M.safeNumber(maxDt, 0.05)
  if cap > 0 then
    dt = math.min(dt, cap)
  end

  return dt
end

function M.computeEffectTiming(data, options)
  options = options or {}

  local frameDtRaw = M.safeNumber(data and data.dt, 0.016)
  if frameDtRaw < 0 then frameDtRaw = 0 end

  local frameDt = frameDtRaw
  local frameCap = M.safeNumber(options.frameMaxDt, 0.05)
  if frameCap > 0 then
    frameDt = math.min(frameDt, frameCap)
  end

  local simDtRaw = M.safeNumber(data and data.dtSim, nil)
  local hasSimDt = simDtRaw ~= nil and simDtRaw > 0.000001
  local simSpeedScale = 1
  local source = 'dt'
  local effectDt = frameDt

  if hasSimDt == true then
    local divisor = math.max(frameDtRaw, 0.000001)
    simSpeedScale = simDtRaw / divisor

    local minScale = M.safeNumber(options.minScale, 0.05)
    local maxScale = M.safeNumber(options.maxScale, 4.00)
    simSpeedScale = M.clamp(simSpeedScale, minScale, maxScale)

    effectDt = frameDt * simSpeedScale
    source = 'dtSim'
  end

  local effectCap = M.safeNumber(options.maxDt, 0.05)
  if effectCap > 0 then
    effectDt = math.min(effectDt, effectCap)
  end

  effectDt = math.max(effectDt, 0)

  return {
    frameDt = frameDt,
    frameDtRaw = frameDtRaw,
    simDt = simDtRaw,
    effectDt = effectDt,
    simSpeedScale = simSpeedScale,
    source = source
  }
end

function M.updateEffectTiming(data, self, options)
  local timing = M.computeEffectTiming(data, options)

  if data then
    data._ellexiumOrbitEffectTiming = timing
    data._ellexiumOrbitEffectDt = timing.effectDt
    data._ellexiumOrbitFrameDt = timing.frameDt
    data._ellexiumOrbitSimSpeedScale = timing.simSpeedScale
    data._ellexiumOrbitEffectDtSource = timing.source
  end

  if self then
    self._ellexiumOrbitEffectDt = timing.effectDt
    self._ellexiumOrbitFrameDt = timing.frameDt
    self._ellexiumOrbitSimSpeedScale = timing.simSpeedScale
    self._ellexiumOrbitEffectDtSource = timing.source
  end

  return timing
end

function M.getEffectDt(data, fallback, maxDt)
  local cached = M.safeNumber(data and data._ellexiumOrbitEffectDt, nil)

  if cached ~= nil then
    if cached < 0 then cached = 0 end

    local cap = M.safeNumber(maxDt, 0.05)
    if cap > 0 then
      cached = math.min(cached, cap)
    end

    return cached
  end

  return M.computeEffectTiming(data, { maxDt = maxDt or 0.05 }).effectDt
end

function M.getEffectSpeedScale(data, fallback)
  return M.safeNumber(data and data._ellexiumOrbitSimSpeedScale, fallback or 1)
end

return M


