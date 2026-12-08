-- Converter-defined headlight appearance. No model names or guessed classes.
-- Resolve once per catalog definition, not per render frame. Values from
-- vehicle.json/headlights.colors, exported from the converter CSV.
local M={}
local cached=setmetatable({},{__mode='k'})
local function safeRGB(c)
  if type(c)~='table' then return nil end
  local rgb=c.rgb
  if type(rgb)~='table' then
    local hex=type(c.hex)=='string' and c.hex or ''
    if not hex:match('^#%x%x%x%x%x%x$') then return nil end
    rgb={tonumber(hex:sub(2,3),16)/255,tonumber(hex:sub(4,5),16)/255,tonumber(hex:sub(6,7),16)/255}
  end
  local result={}
  for i=1,3 do
    local n=tonumber(rgb[i])
    if not n or n~=n or n<0 or n>1 then return nil end
    result[i]=n
  end
  return result
end
local function multiplier(value)
  local n=tonumber(value)
  if not n or n~=n or n<0 or n>10 then return 1 end
  return n
end
function M.resolve(def)
  if type(def)~='table' then return nil end
  local old=cached[def]
  if old~=nil then return old end
  local data=def.headlights
  if type(data)~='table' or data.enabled~=true then cached[def]=false;return nil end
  local colors=type(data.colors)=='table' and data.colors or {}
  local low=safeRGB(colors.lowBeam)
  local emissive=safeRGB(colors.emissive)
  if not low and not emissive then cached[def]=false;return nil end
  local multipliers=type(data.intensityMultipliers)=='table' and data.intensityMultipliers or {}
  local result={
    lowBeamRGB=low,
    emissiveRGB=emissive or low,
    lowBeamMultiplier=multiplier(multipliers.lowBeam),
    highBeamRGB=safeRGB(colors.highBeam),
    highBeamMultiplier=multiplier(multipliers.highBeam),
  }
  if low then result.spotlightColor=string.format('%.6f %.6f %.6f 1',low[1],low[2],low[3]) end
  cached[def]=result
  return result
end
return M
