-- Fleet resource manager: assets/materials and catalog selection pool.
-- Material lifetime, parsed model cache, and the non-repeating selection bag
-- belong here; rendering and car ownership do not.
local M={}
local compiled=require('envTraffic/presentation/compiledPM')
local saDaeVisual=require("envTraffic/presentation/daeVisual")
local wheelGeometry=require("envTraffic/presentation/wheels")
local glow=require("envTraffic/presentation/vehicleLighting")
local vehicleMaterials=require("envTraffic/presentation/materials")
local carLicensePlates=require("envTraffic/presentation/carLicensePlates")
local brakeSignal=require("envTraffic/presentation/brakeSignal")
local finalPresentationFilter=require("envTraffic/presentation/finalFilter")
local catalog=require("envTraffic/catalog/catalog")
local TAG="EnvTrafficSAFleet"
local materialDefs={}
local runtimeMaterials={}
local ownedMaterialNames={}
local fallbackMaterialName=nil
local assetCache=setmetatable({},{__mode='v'})
local selectedPool=nil
local poolBag={}
local poolMaxLength=4.38
local loadErrorByModel={}
local loadErrorRevision=0
local function safeDelete(obj)
  if obj then pcall(function() obj:delete() end) end
end

local function fieldString(v)
  if type(v)=="boolean" then return v and "1" or "0" end
  if type(v)=="number" or type(v)=="string" then return tostring(v) end
  if type(v)=="table" then
    local out={}
    for i=1,#v do out[#out+1]=tostring(v[i]) end
    return table.concat(out," ")
  end
  return nil
end

local function setMaterialField(mat,name,stage,value)
  local s=fieldString(value)
  if s then pcall(function() mat:setField(name,stage or 0,s) end) end
end

local function ensureFallbackMaterial()
  if fallbackMaterialName and scenetree.findObject(fallbackMaterialName) then return fallbackMaterialName end
  fallbackMaterialName="envTraffic_saFleet_fallback_mat"
  local old=scenetree.findObject(fallbackMaterialName)
  if old then pcall(function() old:delete() end) end
  local mat=createObject("Material")
  if not mat then return nil end
  mat:setField("mapTo",0,fallbackMaterialName)
  mat:setField("diffuseColor",0,"0.1 0.46 0.95 1")
  mat:setField("roughnessFactor",0,"0.72")
  mat:setField("doubleSided",0,"1")
  mat.canSave=false
  mat:registerObject(fallbackMaterialName)
  ownedMaterialNames[fallbackMaterialName]=true
  mat:flush(); mat:reload()
  return fallbackMaterialName
end


local materialTopFields={
  "dynamicCubemap","doubleSided","translucent","translucentBlendOp",
  "translucentRecvShadows","castShadows","activeLayers","alphaRef","alphaTest",
}
local materialStageFields={
  "baseColorFactor","baseColorMap","normalMap","roughnessMap","roughnessFactor",
  "metallicFactor","opacityFactor","opacityMap","opacityMapUseUV",
  "colorPaletteMap","colorPaletteMapUseUV","clearCoatFactor",
  "clearCoatRoughnessFactor","detailNormalMap","detailNormalMapStrength",
  "detailScale","normalDetailMapUseUV","diffuseMapUseUV","emissiveFactor",
  "emissiveIntensityNits","emissiveMap",
}

local function loadMaterialDefs(model)
  if materialDefs[model]~=nil then return materialDefs[model] end
  materialDefs[model]=vehicleMaterials.load(model) or false
  return materialDefs[model]
end

local function ensureVehicleMaterial(name,model)
  name=tostring(name or "")
  if name==wheelGeometry.TIRE or name==wheelGeometry.RIM then
    return wheelGeometry.ensureMaterial(name,"envTraffic_fleet_"..(name==wheelGeometry.TIRE and "tire" or "rim"),ownedMaterialNames,runtimeMaterials)
      or ensureFallbackMaterial()
  end
  if name=="" or name=="WarningMaterial" then return ensureFallbackMaterial() end
  local runtimeName="envTraffic_"..model.."_"..name:gsub("[^%w_]","_")
  if scenetree.findObject(runtimeName) then return runtimeName end
  local defs=loadMaterialDefs(model)
  local def=type(defs)=="table" and defs[name]
  if type(def)~="table" then
    -- Engine-provided materials are allowed only as a fallback; user-mod
    -- materials are otherwise isolated per model to avoid collisions.
    if scenetree.findObject(name) then return name end
    return ensureFallbackMaterial()
  end
  return vehicleMaterials.register(runtimeName,def,ownedMaterialNames,runtimeMaterials)
    or ensureFallbackMaterial()
end

-- Per-car converter RGB-tagged light material instances; no geometry/name inference.
local function createColorMaterial(car,source)
  local defs=loadMaterialDefs(car.vehicleModel)
  local def=type(defs)=='table' and defs[source]
  if car.licensePlate and type(def)=='table' and carLicensePlates.isPlateMaterial(def) then
    car.ownedPaintMaterials=car.ownedPaintMaterials or {}
    local key='plate:'..source
    if car.ownedPaintMaterials[key] then return car.ownedPaintMaterials[key] end
    local name='envTraffic_car_'..car.id..'_plate_'..source:gsub('[^%w_]','_')
    local plateDef=carLicensePlates.override(def,car.licensePlate)
    local result=vehicleMaterials.register(name,plateDef,ownedMaterialNames)
    if result then car.ownedPaintMaterials[key]=result end
    return result
  end
  local slot=vehicleMaterials.paintSlot(def)
  if not slot then return nil end
  if not car.paintColors then car.paintColors=vehicleMaterials.randomColors(car.vehicleDef) end
  local rgb=car.paintColors and (car.paintColors[slot] or car.paintColors[1])
  if not rgb or not tonumber(rgb[1]) then return nil end
  car.ownedPaintMaterials=car.ownedPaintMaterials or {}
  if car.ownedPaintMaterials[source] then return car.ownedPaintMaterials[source] end
  local name='envTraffic_car_'..car.id..'_'..source:gsub('[^%w_]','_')
  local finish=car._hybridEnabled and car.vehicleDef and car.vehicleDef.hybrid and car.vehicleDef.hybrid.nativePaintFinish
  local result=vehicleMaterials.register(name,def,ownedMaterialNames,nil,rgb,finish)
  car.ownedPaintMaterials[source]=result
  return result
end

local function updateBrakeSignal(car,renderDt)
  if car.disabled then car._brakeLightSignal=false;car._brakeLightPredicted=false;return end
  local signalNear=car.manualControlled or car._presentationSignalNear~=false
  local braking,predicted=false,false
  if signalNear then
    braking,predicted=brakeSignal.evaluate(car,finalPresentationFilter.getMilliseconds(),renderDt)
  else
    car._brakeLampHoldSeconds=0
  end
  car._brakeLightSignal=braking
  car._brakeLightPredicted=predicted
end

local function mergeSections(parts,model,localCenter)
  local buckets,order={},{}
  local triangles=0
  for _,part in ipairs(parts or {}) do
    for _,src in ipairs(part.submeshes or {}) do
      local mat=ensureVehicleMaterial(src.material,model)
      local bucketKey=mat
      local dst=buckets[bucketKey]
      if not dst then
        dst={verts={},normals={},uvs={},faces={},material=mat,source=src.material}
        buckets[bucketKey]=dst; order[#order+1]=dst
      end
      local base=#dst.verts
      for _,v in ipairs(src.verts or {}) do
        if localCenter then
          dst.verts[#dst.verts+1]={x=v.x-localCenter.x,y=v.y-localCenter.y,z=v.z-localCenter.z}
        else
          dst.verts[#dst.verts+1]=v
        end
      end
      for _,n in ipairs(src.normals or {}) do dst.normals[#dst.normals+1]=n end
      for _,uv in ipairs(src.uvs or {}) do dst.uvs[#dst.uvs+1]=uv end
      for _,f in ipairs(src.faces or {}) do
        dst.faces[#dst.faces+1]={v=(f.v or 0)+base,n=(f.n or f.v or 0)+base,u=(f.u or f.v or 0)+base}
      end
      triangles=triangles+math.floor(#(src.faces or {})/3)
    end
  end
  return order,triangles
end

-- Closure PM materials are instance-owned.
-- Native lamp emissives and GTA paint slots remain distinct.
local function closureDefs(car)
  local assets=car.assets
  if not assets.closureDefs then
    assets.closureDefs=assert(jsonReadFile(car.vehicleDef.hybrid.nativeMaterials),'Missing compiled closure materials')
  end
  return assets.closureDefs
end
local function closureMaterial(car,source)
  car.ownedPaintMaterials=car.ownedPaintMaterials or {}
  local key='closure:'..source
  if car.ownedPaintMaterials[key] then return car.ownedPaintMaterials[key] end
  local def=assert(closureDefs(car)[source],'Missing compiled closure material '..source)
  -- The fleet's native closure DAE uses base_ skin targets whose source
  -- materials have no colorPaletteMap. Resolve the converter's explicit paint
  -- target for this traffic car, without borrowing GELua panel customization.
  local h=car.vehicleDef.hybrid
  local target=h.nativePaintTargets and h.nativePaintTargets[source:match('^base_(.+)$') or source]
  if target then
    local stage=def.Stages[target.stage]
    local color=car.paintColors[target.slot]
    local multiplier=target.baseMultiplier
    local original=stage.baseColorFactor
    local updatedStage={}
    for key,value in pairs(stage) do updatedStage[key]=value end
    updatedStage.baseColorFactor={
      color[1]/255*multiplier[1],color[2]/255*multiplier[2],
      color[3]/255*multiplier[3],original and original[4] or 1}
    local copy={}
    for key,value in pairs(def) do copy[key]=value end
    local updatedStages={}
    for i,item in ipairs(def.Stages) do updatedStages[i]=item end
    updatedStages[target.stage]=updatedStage
    copy.Stages=updatedStages
    def=copy
  end
  local name='envTraffic_car_'..car.id..'_closure_'..source:gsub('[^%w_]','_')
  local finish=car.vehicleDef and car.vehicleDef.hybrid and car.vehicleDef.hybrid.nativePaintFinish
  if car.licensePlate and carLicensePlates.isPlateMaterial(def) then
    def=carLicensePlates.override(def,car.licensePlate)
  end
  local mat=vehicleMaterials.register(name,def,ownedMaterialNames,nil,car.paintColors,finish)
  car.ownedPaintMaterials[key]=mat
  return mat or ensureFallbackMaterial()
end
function M.closureSections(car,mesh)
  return compiled.sections(mesh,false,function(source)
    return closureMaterial(car,source)
  end)
end
local function prepareAssets(def,dae,selectedExtras)
  -- Active fleet cars own the model resource; immutable compiled buffers are shared.
  local path=dae or def.dae
  local key=def.hybrid and def.hybrid.compiledPM or path
  if not def.hybrid and def.extraGeometry then key=path..'|extras:'..table.concat(selectedExtras or {},',') end
  if assetCache[key] then return assetCache[key] end
  if def.hybrid then
    local h=def.hybrid
    local data=compiled.load(h)
    local plan=compiled.plan(data,def.wheelSizing)
    local function resolve(source) return ensureVehicleMaterial(source,def.model) end
    local body,bodyTris=compiled.sections(data.body,false,resolve)
    local wheels,wheelTris={},0
    for id,key in pairs({[1]='frontLeft',[2]='rearAxle',[3]='frontRight',[5]='middleAxle'}) do
      if data.wheels[key] then
        local mesh=compiled.wheel(data,key,plan)
        local sections,tris=compiled.sections(mesh,false,resolve)
        wheels[id]=sections;wheelTris=wheelTris+tris
      end
    end
    local articulated
    if data.tankArticulated then
      local tank=data.tankArticulated
      local a,at=compiled.sections(tank.a,false,resolve)
      local b,bt=compiled.sections(tank.b,false,resolve)
      articulated={pivots=compiled.pivots(tank),a=a,b=b,triangles=at+bt}
    end
    local result={body=body,hybridBody=body,wheels=wheels,rearAxle=wheels[2],middleAxle=wheels[5],
      hybrid=h,compiled=data,tankArticulated=articulated,triangles=bodyTris+wheelTris+(articulated and articulated.triangles or 0),
      bodyTriangles=bodyTris,wheelTriangles=wheelTris,parts=#body,model=def.model,dae=h.compiledPM,
      generatedWheels=0,visualMounts=def.wheels,mountEvidence={hybrid=true}}
    assetCache[key]=result
    return result
  end
  local parsed,err=saDaeVisual.getParts(path)
  if not parsed then return nil,def.model.." DAE parse failed: "..tostring(err) end
  local bodyParts,wheelParts,generatedWheels=wheelGeometry.select(parsed,def,selectedExtras)
  local visualMounts,_,mountEvidence=wheelGeometry.mounts(wheelParts,def)
  local bodySections,bodyTriangles=mergeSections(bodyParts,def.model)
  if #bodySections==0 then return nil,def.model..' body produced no sections' end
  local wheels={}
  local totalTriangles=bodyTriangles
  for wheelId=1,4 do
    local parts=wheelParts[wheelId]
    local sections,tris=mergeSections(parts,def.model,wheelGeometry.center(parts))
    if #sections==0 then return nil,def.model.." empty wheel mesh "..wheelId end
    wheels[wheelId]=sections
    totalTriangles=totalTriangles+tris
  end
  if generatedWheels>0 then
    log('W',TAG,def.model..' uses generated wheels for '..generatedWheels..' missing DAE meshes')
  end
  local assets={body=bodySections,wheels=wheels,triangles=totalTriangles,
    bodyTriangles=bodyTriangles,wheelTriangles=totalTriangles-bodyTriangles,
    parts=#(parsed.parts or {}),model=def.model,dae=path,generatedWheels=generatedWheels,
    visualMounts=visualMounts,mountEvidence=mountEvidence}
  assetCache[key]=assets
  return assets
end

-- Make one random permutation of eligible catalog models per rotation.
-- This prevents list order from biasing traffic spawns.
local function refillPoolBag()
  local models={}
  for model in pairs(selectedPool or {}) do models[#models+1]=model end
  table.sort(models)
  for i=#models,2,-1 do
    local j=math.random(i)
    models[i],models[j]=models[j],models[i]
  end
  poolBag=models
end
local function pickVehicle()
  if not selectedPool or not next(selectedPool) then return nil end
  if #poolBag==0 then refillPoolBag() end
  local model=table.remove(poolBag)
  local entries=selectedPool[model]
  if not entries or #entries==0 then return nil end
  -- Legacy multi-DAE variants still work. New extras are chosen once per
  -- vehicle pool assignment, and only that combination is merged at spawn.
  local template=entries[math.random(#entries)]
  local selected={def=template.def,dae=template.dae,variantId=template.variantId,
                  variantIndex=template.variantIndex}
  if selected.def.extraCombinations then
    selected.extraSelection=selected.def.extraCombinations[math.random(#selected.def.extraCombinations)]
  end
  do
    local assets,err=prepareAssets(selected.def,selected.dae,selected.extraSelection)
    if not assets then
      if selected.def.hybrid then
        error('STRICT HYBRID variant '..tostring(selected.def.model)..' failed: '..tostring(err))
      end
      local message='DAE variant failed: '..tostring(err)
      if loadErrorByModel[selected.def.model]~=message then
        loadErrorByModel[selected.def.model]=message
        loadErrorRevision=loadErrorRevision+1
      end
      log('W',TAG,loadErrorByModel[selected.def.model])
      -- A corrupt optional variant must not destroy the entire traffic pool.
      -- The primary variant was validated during pool preparation.
      local primary=entries[1]
      local fallback,why=prepareAssets(primary.def,primary.dae,primary.extraSelection)
      if not fallback then error(why) end
      selected.assets=fallback
      selected.extraSelection=entries[1].extraSelection
      selected.dae=entries[1].dae
      selected.variantId=entries[1].variantId
      selected.variantIndex=entries[1].variantIndex
    else
      selected.assets=assets
    end
  end
  return selected
end
-- Catalog button selection bypasses the random ambient vehicle bag. It can
-- select an individually disabled model without changing ambient admission.
function M.selectCatalogVehicle(path,strictHybrid)
  catalog.ensureScanned()
  local entry
  for _,row in ipairs(catalog.getEntryList()) do
    if row.path==path then entry=row;break end
  end
  if not entry then return nil,'Vehicle no longer exists in catalog' end
  local def,err=catalog.resolve(entry)
  if not def then return nil,err end
  if strictHybrid and not def.hybrid then return nil,'Selected vehicle has no hybrid renderer' end
  local variants=def.daeVariants or {{dae=def.dae,id=1}}
  local index=math.random(#variants)
  local variant=variants[index]
  local extras=(type(def.extraCombinations)=='table' and #def.extraCombinations>0)
    and def.extraCombinations[math.random(#def.extraCombinations)]
  local assets,why=prepareAssets(def,variant.dae,extras)
  if not assets then return nil,why end
  return {def=def,dae=variant.dae,variantId=variant.id,variantIndex=index,
    assets=assets,extraSelection=extras}
end

local function buildSelectedPool(strictHybrid,onlyPath)
  local incompatibilities={}
  catalog.ensureScanned()
  local pool={}
  local errors={}
  local longest=4.38
  for _,entry in ipairs(catalog.selectedEntries(onlyPath)) do
    local def,err=catalog.resolve(entry)
    if def and strictHybrid and not def.hybrid then
      incompatibilities[#incompatibilities+1]=entry.model..' has no compiled hybrid geometry'
    elseif def then
      -- Compiled descriptors are admitted by reference; decode only selected models.
      -- The nonhybrid simulation-only diagnostic path retains its existing validation.
      local firstExtras=def.extraCombinations and def.extraCombinations[1]
      local assets,aerr=true,nil
      if not def.hybrid then assets,aerr=prepareAssets(def,def.dae,firstExtras) end
      if assets then
        longest=math.max(longest,(def.frontExtent or 0)+(def.rearExtent or 0))
        pool[def.model]=pool[def.model] or {}
        local variants=def.daeVariants or {{dae=def.dae,id=1}}
        for index,variant in ipairs(variants) do
          pool[def.model][#pool[def.model]+1]={def=def,dae=variant.dae,
            variantId=variant.id,variantIndex=index,
            extraSelection=firstExtras}
        end
        -- Preserve the primary as the reliable first fallback for corrupt
        -- optional variants, regardless of metadata ordering.
        table.sort(pool[def.model],function(a,b)
          if a.dae==def.dae then return true end
          if b.dae==def.dae then return false end
          return a.variantIndex<b.variantIndex
        end)
      else
        errors[entry.path]=aerr
        if strictHybrid then incompatibilities[#incompatibilities+1]=entry.model..': '..tostring(aerr) end
      end
    else
      errors[entry.path]=err
      if strictHybrid then incompatibilities[#incompatibilities+1]=entry.model..': '..tostring(err) end
    end
  end
  if strictHybrid and #incompatibilities>0 then
    table.sort(incompatibilities)
    return nil,'STRICT HYBRID: '..table.concat(incompatibilities,'; ')..'. Disable unconverted vehicles or convert them.'
  end
  selectedPool=pool
  poolMaxLength=longest
  poolBag={}
  loadErrorByModel=errors
  loadErrorRevision=loadErrorRevision+1
  if not next(pool) then
    local example=next(errors)
    return nil,example and ('No usable EnvTraffic_Vehicles entry: '..example..' - '..tostring(errors[example]))
      or 'No enabled car vehicle.json descriptors in /EnvTraffic_Vehicles/.' 
  end
  return true
end

-- Release per-car overrides after its ProceduralMeshes have been destroyed.
function M.releaseCarMaterials(car)
  for _,name in pairs(car.ownedPaintMaterials or {}) do
    local obj=scenetree.findObject(name)
    if obj then safeDelete(obj) end
    ownedMaterialNames[name]=nil
  end
  car.ownedPaintMaterials=nil
end
local function clearRuntimeMaterials()
  for name in pairs(ownedMaterialNames) do
    local ok,obj=pcall(function() return scenetree.findObject(name) end)
    if ok and obj then safeDelete(obj) end
    ownedMaterialNames[name]=nil
  end
  for i=#runtimeMaterials,1,-1 do runtimeMaterials[i]=nil end
  fallbackMaterialName=nil
  materialDefs={}
  assetCache=setmetatable({},{__mode='v'})
  selectedPool=nil
  poolBag={}
  glow.reset()
  vehicleMaterials.clear()
end

M.createColorMaterial=createColorMaterial
M.updateBrakeSignal=updateBrakeSignal
M.buildSelectedPool=buildSelectedPool
M.pickVehicle=pickVehicle
M.clearRuntimeMaterials=clearRuntimeMaterials
function M.poolMaxLength() return poolMaxLength end
function M.loadErrors() return loadErrorByModel,loadErrorRevision end
function M.invalidateSelection()
  selectedPool=nil
  poolBag={}
end
function M.refreshCatalog()
  catalog.refresh()
  M.invalidateSelection()
  assetCache=setmetatable({},{__mode='v'});materialDefs={};compiled.clear()
  vehicleMaterials.clear()
  glow.reset()
  return catalog.getStatus()
end

function M._installStartupTiming(C)
  C.wrap(M,'buildSelectedPool','fleet.vehicleResources.buildSelectedPool',false)
  C.wrap(M,'pickVehicle','fleet.vehicleResources.pickVehicle',false)
  C.wrap(M,'selectCatalogVehicle','fleet.vehicleResources.selectCatalogVehicle',false)
  C.wrap(M,'createColorMaterial','fleet.vehicleResources.createColorMaterial',false)
  C.wrap(M,'closureSections','fleet.vehicleResources.closureSections',false)
  C.wrap(M,'clearRuntimeMaterials','fleet.vehicleResources.clearRuntimeMaterials',false)
  C.wrap(M,'releaseCarMaterials','fleet.vehicleResources.releaseCarMaterials',false)
  C.bind('fleet.vehicleResources.prepareAssets',prepareAssets,function(f) prepareAssets=f end,false,function(def) return def.model end)
  C.bind('fleet.vehicleResources.mergeSections',mergeSections,function(f) mergeSections=f end,false)
  C.bind('fleet.vehicleResources.loadMaterialDefs',loadMaterialDefs,function(f) loadMaterialDefs=f end,false)
  C.bind('fleet.vehicleResources.ensureVehicleMaterial',ensureVehicleMaterial,function(f) ensureVehicleMaterial=f end,false)
  C.bind('fleet.vehicleResources.closureDefs',closureDefs,function(f) closureDefs=f end,false)
  C.bind('fleet.vehicleResources.closureMaterial',closureMaterial,function(f) closureMaterial=f end,false)
end
return M
