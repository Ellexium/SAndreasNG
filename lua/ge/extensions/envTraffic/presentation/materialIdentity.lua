local M={}
local compiled=require('envTraffic/presentation/compiledPM')
function M.paintSlot(material)
  if type(material)~='table' then return nil end
  if material._envtPaintSlot then return material._envtPaintSlot end
  for _,stage in ipairs(material.Stages or {}) do
    local path=tostring(stage.colorPaletteMap or '')
    local slot=path:match('gta_paint_slot([1-4])_p%.color%.png')
    if slot then return tonumber(slot) end
  end
  return nil
end
-- Conservative exporter texture-role suffixes, not arbitrary vehicle-local textures.
local exteriorSuffix={body=true,bodywork=true,bodypanel=true,bodypanels=true,
  tarp=true,cammo=true,camo=true,camouflage=true,livery=true,upfit=true,
  hull=true,fuselage=true}
local function localTexture(path)
  if type(path)~='string' then return nil end
  path=path:lower()
  if path:find('/shared/',1,true) or path:sub(1,7)=='shared/' then return nil end
  return path:match('textures/([^/]+)%.color%.png$')
end
local function exteriorTexture(path)
  local stem=localTexture(path)
  if not stem then return false end
  local role=stem:match('%d+([a-z]+)%d*$') or stem:match('^([a-z]+)%d*$')
  return exteriorSuffix[role]
end
function M.isFixedPaint(def)
  local source=tostring(def.name or def.mapTo or ''):lower()
  return source:find('vehiclegrunge256',1,true)~=nil
end
-- V6 native baking removes the source material name from textureless fixed
-- paint. Only recover an exact three-field source stage, never a colour guess.
local function fixedSignature(def)
  local stages=def.Stages or {}
  local stage=stages[1]
  if not stage then return nil end
  local color=stage.baseColorFactor
  if type(color)~='table' or #color~=4 or color[4]~=1 or
      type(stage.metallicFactor)~='number' or type(stage.roughnessFactor)~='number' then return nil end
  for key in pairs(stage) do
    if key~='baseColorFactor' and key~='metallicFactor' and key~='roughnessFactor' then return nil end
  end
  for i=2,#stages do if next(stages[i]) then return nil end end
  return string.format('%.17g:%.17g:%.17g:%.17g:%.17g',color[1],color[2],color[3],stage.metallicFactor,stage.roughnessFactor)
end
-- Named protected surfaces are an explicit policy, not paint-slot ownership.
local function protectedTexture(path)
  if type(path)~='string' then return false end
  local name=path:match('[^/\\]+$')
  if not name then return false end
  name=name:lower()
  return name:find('trim',1,true) or name:find('interior',1,true) or name:find('paint',1,true)
end
-- Skin-only textures still require corroborating exterior geometry usage.
local function skinTexture(stem)
  return stem and stem:match('skin%d*$')
end
local function collectTextures(mesh,defs,native,usage,value)
  for _,section in ipairs(mesh.sections) do
    local def=defs[section.material] or native[section.material]
    if def then
      for _,stage in ipairs(def.Stages or {}) do
        local stem=localTexture(stage.baseColorMap)
        if skinTexture(stem) and not protectedTexture(stage.baseColorMap) and usage[stem]~=false then usage[stem]=value end
      end
    end
  end
end
-- Cold registration: section headers only, using the existing compiled PM cache.
function M.buildEvidence(defs,geometry,native)
  local out={textures={},fixed={}}
  if geometry then
    native=native or {}
    local usage=out.textures
    collectTextures(geometry.body,defs,native,usage,true)
    for id,panel in pairs(geometry.damagePanels) do
      if id=='bonnet' or id=='boot' or id:match('^door_') or id:match('^bump_') then
        if panel.ok then collectTextures(panel.ok,defs,native,usage,true) end
        if panel.dam then collectTextures(panel.dam,defs,native,usage,true) end
      end
    end
    for _,mesh in pairs(geometry.wheels) do collectTextures(mesh,defs,native,usage,false) end
    for _,mesh in pairs(geometry.manualWheels) do collectTextures(mesh,defs,native,usage,false) end
    if geometry.steeringWheel then collectTextures(geometry.steeringWheel,defs,native,usage,false) end
  end
  for _,def in pairs(defs) do
    local signature=fixedSignature(def)
    if signature then
      -- A matching non-paint source makes this signature ambiguous permanently.
      if not M.isFixedPaint(def) then out.fixed[signature]=false
      elseif out.fixed[signature]==nil then out.fixed[signature]=true end
    end
  end
  return out
end
function M.forModel(hybrid,defs,native)
  if not hybrid or not hybrid.sourceMaterials then return nil end
  if not hybrid.materialSentinelEvidence then
    hybrid.materialSentinelEvidence=M.buildEvidence(defs or assert(jsonReadFile(hybrid.sourceMaterials)),
      compiled.load(hybrid),native or assert(jsonReadFile(hybrid.nativeMaterials)))
  end
  return hybrid.materialSentinelEvidence
end
function M.motionBlurSentinel(def,painted,evidence)
  if painted==false then return 7 end
  if painted or M.paintSlot(def) or M.isFixedPaint(def) then return 3 end
  for _,stage in ipairs(def.Stages or {}) do
    local path=stage.baseColorMap
    if protectedTexture(path) or exteriorTexture(path) or (evidence and evidence.textures[localTexture(path)]) then return 3 end
  end
  if evidence and evidence.fixed[fixedSignature(def)] then return 3 end
  return 7
end
return M
