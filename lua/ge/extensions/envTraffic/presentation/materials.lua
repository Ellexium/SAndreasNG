-- Converter material paths are relative to the physical export folder.
-- Model IDs remain independent of Studio-friendly folder names.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local glass=require('envTraffic/presentation/glassTint')
local cache=setmetatable({},{__mode="v"})
local root='/EnvTraffic_Vehicles/'
local top={'dynamicCubemap','doubleSided','translucent','translucentBlendOp','translucentRecvShadows','castShadows','activeLayers','alphaRef','alphaTest'}
local stages={'baseColorFactor','baseColorMap','normalMap','roughnessMap','roughnessFactor','metallicFactor','metallicMap','normalMapUseUV','retroreflectivity','opacityFactor','opacityMap','opacityMapUseUV','colorPaletteMap','colorPaletteMapUseUV','clearCoatFactor','clearCoatRoughnessFactor','detailNormalMap','detailNormalMapStrength','detailScale','normalDetailMapUseUV','diffuseMapUseUV','emissiveFactor','emissiveIntensityNits','emissiveMap'}
local texfields={baseColorMap=true,normalMap=true,roughnessMap=true,opacityMap=true,colorPaletteMap=true,detailNormalMap=true,emissiveMap=true}
local function texturePath(base,value)
  if type(value)~='string' or value=='' then return value end
  if value:sub(1,1)=='/' then return value end
  local shared=value:match('^%.%./SHARED/(.+)$')
  if shared then return root..'SHARED/'..shared end
  if value:find('..',1,true) or value:find('\\') or value:find(':',1,true) then return nil end
  return base..value
end
function M.clear() cache=setmetatable({},{__mode="v"}) end
function M.load(model)
  if cache[model]~=nil then return cache[model] end
  local def=catalog.getDefinition(model)
  if not def then cache[model]=false;return nil end
  local ok,value=pcall(function() return jsonReadFile(def.materials) end)
  if not ok or type(value)~='table' then cache[model]=false;return nil end
  local base=def.materials:match('^(.*/)[^/]+$')
  -- This table is read exclusively here and is not shared with the editor.
  for _,material in pairs(value) do
    if type(material)=='table' then
      for _,stage in ipairs(material.Stages or {}) do
        if type(stage)=='table' then
          for key in pairs(texfields) do
            if stage[key]~=nil then stage[key]=texturePath(base,stage[key]) end
          end
        end
      end
    end
  end
  cache[model]=value
  return value
end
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
local function str(value)
  if type(value)=='boolean' then return value and '1' or '0' end
  if type(value)=='number' or type(value)=='string' then return tostring(value) end
  if type(value)=='table' then
    local out={};for i=1,#value do out[i]=tostring(value[i]) end
    return table.concat(out,' ')
  end
end
-- ProceduralMesh has no vehicle paint instance. V069 treated the GTA
-- vehiclegrunge body slots as independent glossy PBR paint, never dirt.
-- Reuse that same *paint* finish, while carcols supplies a per-car RGB tint.
-- Other exported textures/PBR authoring remain authoritative.
local legacyBodyPaint={metallic=0.72,roughness=0.24,clearCoat=1.0,clearCoatRoughness=0.04}
local legacyPaintColor={0.12,0.34,0.72}
local function grungePaint(def)
  local source=tostring(def.name or def.mapTo or ''):lower()
  return source:find('vehiclegrunge256',1,true)~=nil
end
local function carColor(rgb)
  if type(rgb)~='table' then return nil end
  local result={}
  for i=1,3 do
    local n=tonumber(rgb[i])
    if not n or n~=n or n<0 or n>255 then return nil end
    result[i]=n/255
  end
  return result
end
-- Shared opaque G-buffer sentinel, compatible with HOTW's material-aware blur.
function M.tagMotionBlur(mat)
  mat:setField('subSurface',0,'1')
  mat:setField('subSurfaceIntensity',0,'0.011764705882352941')
end
function M.register(name,def,owned,runtime,paintRGB,nativePaintFinish,forceDoubleSided,matteRotor,protectMotionBlur,paintOriginals)
  if type(def)~='table' then return nil end
  if scenetree.findObject(name) then return name end
  local mat=createObject(def.class or 'Material')
  if not mat then return nil end
  local function set(field,stage,value)
    local s=str(value)
    if s then pcall(function() mat:setField(field,stage,s) end) end
  end
  set('mapTo',0,name)
  set('version',0,def.version or 1.5)
  for _,field in ipairs(top) do if def[field]~=nil then set(field,0,def[field]) end end
  if forceDoubleSided and not (def.translucent==true and glass.hasGlass(def)) then
    set('doubleSided',0,1)
  end
  if matteRotor then set('dynamicCubemap',0,false) end
  local isGrunge=grungePaint(def)
  local paintSlot=M.paintSlot(def)
  -- Helicopters supply one RGB triplet per authored GTA paint slot.
  -- Cars continue supplying a single RGB triplet for their material instance.
  local selectedRGB=paintRGB
  if type(paintRGB)=='table' and type(paintRGB[1])=='table' then
    selectedRGB=paintRGB[paintSlot or 1] or paintRGB[1]
  end
  local color=carColor(selectedRGB)
  for i,stage in ipairs(def.Stages or {}) do
    if type(stage)=='table' then
      local paint=paintSlot~=nil and
        (type(stage.colorPaletteMap)=='string' or def._envtPaintStage==i)
      -- Even when no carcols entry exists, the grunge body is a painted panel.
      -- V069 gave those panels an opaque blue glossy substitute.
      local standalonePaint=paint and (color or isGrunge)
      for _,field in ipairs(stages) do
        local value=stage[field]
        if standalonePaint and field=='colorPaletteMap' then
          -- The GTA palette is a vehicle-instance mask, not a PM paint input.
          -- Once a real RGB is applied (or for the V069 fallback), remove it.
          value=nil
        elseif standalonePaint and field=='baseColorFactor' then
          local tint=color or legacyPaintColor
          local original=type(value)=='table' and value or {1,1,1,1}
          value={tint[1]*(tonumber(original[1]) or 1),tint[2]*(tonumber(original[2]) or 1),
            tint[3]*(tonumber(original[3]) or 1),tonumber(original[4]) or 1}
        elseif isGrunge and paint and field=='metallicFactor' then
          value=legacyBodyPaint.metallic
        end
        if matteRotor then
          if field=='metallicFactor' or field=='clearCoatFactor' then value=0
          elseif field=='roughnessFactor' then value=1
          elseif field=='roughnessMap' then value=nil end
        end
        if value~=nil then set(field,i-1,value) end
      end
      if standalonePaint then
        -- Recover V069's working standalone gloss. Never flatten the authored
        -- roughness maps or substitute a different vehicle's later V072 finish.
        if stage.baseColorFactor==nil then
          local tint=color or legacyPaintColor
          set('baseColorFactor',i-1,{tint[1],tint[2],tint[3],1})
        end
        if stage.roughnessFactor==nil and stage.roughnessMap==nil then
          set('roughnessFactor',i-1,legacyBodyPaint.roughness)
        end
        if stage.clearCoatFactor==nil then
          set('clearCoatFactor',i-1,legacyBodyPaint.clearCoat)
        end
        if stage.clearCoatRoughnessFactor==nil then
          set('clearCoatRoughnessFactor',i-1,legacyBodyPaint.clearCoatRoughness)
        end
        if isGrunge and stage.metallicFactor==nil then
          set('metallicFactor',i-1,legacyBodyPaint.metallic)
        end
      end
      if matteRotor then
        -- Rotor-only matte finish. Apply after paint fallback so no gloss leaks in.
        set('metallicFactor',i-1,0)
        set('roughnessFactor',i-1,1)
        set('clearCoatFactor',i-1,0)
        set('clearCoatRoughnessFactor',i-1,1)
        set('specularFactor',i-1,0)
        set('specularStrength',i-1,0)
      end
      if standalonePaint and paintOriginals and not matteRotor then
        local originals={}
        for _,field in ipairs({'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}) do
          originals[field]=tonumber(mat:getField(field,i-1))
        end
        paintOriginals[name]=paintOriginals[name] or {}
        paintOriginals[name][i]=originals
      end
      if standalonePaint and type(nativePaintFinish)=='table' then
        -- Hybrid only: match the exact pre-baked paint finish of the native
        -- closures AFTER the V069 fallback fields, so the fallback cannot
        -- override the native parameters.
        for _,field in ipairs({'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}) do
          if nativePaintFinish[field]~=nil then set(field,i-1,nativePaintFinish[field]) end
        end
      end
    end
  end
  if protectMotionBlur then
    local translucent=str(def.translucent)
    if translucent~='1' and translucent~='true' then M.tagMotionBlur(mat) end
  end
  mat.canSave=false
  mat:registerObject(name)
  if owned then owned[name]=true end
  mat:flush();mat:reload()
  if runtime then runtime[#runtime+1]=mat end
  return name
end
-- Mutate an instance-owned paint material without re-registering the PM mesh.
-- Source definitions remain unchanged, preventing cumulative tint multiplication.
function M.recolor(name,def,colors,finish,originals)
  local slot=M.paintSlot(def)
  if not slot then return false end
  local mat=scenetree.findObject(name)
  if not mat then return false end
  local rgb=colors and colors[slot]
  if not rgb then return false end
  for i,stage in ipairs(def.Stages or {}) do
    if type(stage.colorPaletteMap)=='string' or def._envtPaintStage==i then
      local factor=stage.baseColorFactor or {1,1,1,1}
      local tinted={}
      for c=1,3 do tinted[c]=(rgb[c]/255)*(tonumber(factor[c]) or 1) end
      tinted[4]=tonumber(factor[4]) or 1
      mat:setField('baseColorFactor',i-1,str(tinted))
      if finish or originals then
        for _,field in ipairs({'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}) do
          local value=finish and finish[field]
          if value==nil and originals and originals[i] then value=originals[i][field] end
          if value~=nil then mat:setField(field,i-1,str(value)) end
        end
      end
    end
  end
  mat:flush();mat:reload()
  return true
end
function M.randomColors(vehicle)
  local choices=vehicle and vehicle.colorChoices
  if type(choices)~='table' or #choices==0 then return nil end
  return choices[math.random(#choices)]
end

function M._installStartupTiming(C)
  C.wrap(M,'load','presentation.materials.load',false)
  C.wrap(M,'register','presentation.materials.register',false)
  C.wrap(M,'randomColors','presentation.materials.randomColors',false)
end
return M
