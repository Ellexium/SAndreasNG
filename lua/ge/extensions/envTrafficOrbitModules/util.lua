-- ENVTRAFFIC ORBIT UTIL MODULE
-- Shared small helpers for envTrafficOrbit and its feature modules.
--
-- Usage:
--   local util = require('envTrafficOrbitModules/util')
--   local safeNumber = util.safeNumber

local M = {}

function M.safeNumber(value, fallback)
  value = tonumber(value)
  if value == nil then return fallback end
  return value
end

function M.clamp(value, minValue, maxValue)
  value = M.safeNumber(value, 0)
  minValue = M.safeNumber(minValue, 0)
  maxValue = M.safeNumber(maxValue, 1)

  if value < minValue then return minValue end
  if value > maxValue then return maxValue end
  return value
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

-- Camera effects use simulation-scaled frame time, capped at 50 ms.
function M.updateEffectTiming(data)
  local frameDtRaw = math.max(M.safeNumber(data.dt, 0.016), 0)
  local effectDt = math.min(frameDtRaw, 0.05)
  local simDt = M.safeNumber(data.dtSim, nil)
  if simDt and simDt > 0.000001 then
    local scale = M.clamp(simDt / math.max(frameDtRaw, 0.000001), 0.05, 4.0)
    effectDt = math.min(effectDt * scale, 0.05)
  end
  data._envTrafficOrbitEffectDt = effectDt
  return effectDt
end

function M.getEffectDt(data)
  return data._envTrafficOrbitEffectDt
end

return M
