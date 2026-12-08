-- Instance-owned glass tint; native skin and PM glass share color and opacity.
local M={}
local function glassStage(def,stage)
  local name=(def.name or def.mapTo or ''):lower()
  local map=(stage.baseColorMap or ''):lower()
  if name:find('carplate',1,true) or name:find('carpback',1,true) or
      map:find('vehiclelights',1,true) then return false end
  if name:find('glass',1,true) or name:find('windscreen',1,true) or
      name:find('windshield',1,true) or name:find('window',1,true) then return true end
  -- GTA SA's transparent generic atlas is used for the original windows.
  local opacity=tonumber(stage.opacityFactor)
  return map:find('vehiclegeneric256',1,true)~=nil and def.translucent==true and
    opacity~=nil and opacity>0.1 and opacity<0.85
end
function M.hasGlass(def)
  for _,stage in ipairs(def.Stages or {}) do
    if glassStage(def,stage) then return true end
  end
  return false
end
function M.hasAny(defs)
  for _,def in pairs(defs or {}) do if M.hasGlass(def) then return true end end
  return false
end
local tintBaseMap='/art/envtraffic/glass_tint_white.color.png'
local function tintFields(stage,tint)
  local original=stage.baseColorFactor or {1,1,1,1}
  local opacity=stage.opacityFactor or 1
  local rgb=tint.color
  if tint.darkness==0 and rgb[1]==255 and rgb[2]==255 and rgb[3]==255 then
    return original,opacity,stage.baseColorMap
  end
  -- The GTA generic atlas is an albedo multiplier, not a tint mask.
  -- A white map lets RGB own the glass color while opacity owns tint strength.
  return {rgb[1]/255,rgb[2]/255,rgb[3]/255,original[4] or 1},
    opacity+(math.max(opacity,0.99)-opacity)*tint.darkness,tintBaseMap
end
function M.tintDefinition(def,tint)
  local count=0
  for _,stage in ipairs(def.Stages or {}) do
    if glassStage(def,stage) then
      stage.baseColorFactor,stage.opacityFactor,stage.baseColorMap=tintFields(stage,tint)
      count=count+1
    end
  end
  return count
end
function M.tintRuntime(name,def,tint)
  if not M.hasGlass(def) then return false end
  local mat=scenetree.findObject(name)
  if not mat then return false end
  for i,stage in ipairs(def.Stages or {}) do
    if glassStage(def,stage) then
      local factor,opacity,map=tintFields(stage,tint)
      mat:setField('baseColorMap',i-1,map or '')
      mat:setField('baseColorFactor',i-1,table.concat(factor,' '))
      mat:setField('opacityFactor',i-1,tostring(opacity))
    end
  end
  mat:flush();mat:reload()
  return true
end
return M
