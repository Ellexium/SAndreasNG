-- Per-GELua-car ProceduralMesh material ownership.
-- Cache the converter definitions by model, but own all runtime materials by instance.
local vehicleMaterials=require('envTraffic/presentation/materials')
local identity=require('envTraffic/presentation/materialIdentity')
local wheelGeometry=require('envTraffic/presentation/wheels')
local glow=require('envTraffic/presentation/vehicleLighting')
local glass=require('envTraffic/presentation/glassTint')
local M={}

function M.pickColors(vehicle) return vehicleMaterials.randomColors(vehicle) end

function M.new(instanceId,plate)
  local suffix=instanceId==0 and '' or '_'..instanceId
  local owned={}
  local runtime={}
  local glowEntries={}
  local glowCount=0
  local definition,model,paintColors,customFinish=nil,nil,nil,nil
  local sourceDefs,nativeDefs=nil,nil
  local fallbackName=nil
  local paintBindings={}
  local remapBindings={}
  local remapTargets={}
  local selectedPaintJob=nil
  local panelBindings={}
  local glassBindings={}
  local plateBindings={}
  local glassColor={color={255,255,255},darkness=0}
  local glassAvailable

  local function ensureFallback()
    if fallbackName and scenetree.findObject(fallbackName) then return fallbackName end
    fallbackName='envTraffic_saBrick_mat'..suffix
    assert(not scenetree.findObject(fallbackName),'GELua fallback material ownership collision: '..fallbackName)
    local mat=assert(createObject('Material'),'GELua fallback material creation failed')
    mat:setField('mapTo',0,fallbackName)
    mat:setField('diffuseColor',0,'0.06 0.42 0.92 1')
    mat:setField('roughnessFactor',0,'0.72')
    mat:setField('metallicFactor',0,'0.0')
    mat:setField('doubleSided',0,'1')
    vehicleMaterials.tagMotionBlur(mat,7)
    mat.canSave=false
    mat:registerObject(fallbackName)
    owned[fallbackName]=true
    mat:flush();mat:reload()
    return fallbackName
  end

  local function loadSource()
    if sourceDefs==nil then sourceDefs=vehicleMaterials.load(model) or false end
    return sourceDefs
  end
  local function loadNative()
    if nativeDefs==nil then
      local path=definition and definition.hybrid and definition.hybrid.nativeMaterials
      if path then
        local value=jsonReadFile(path)
        nativeDefs=type(value)=='table' and value or false
      else nativeDefs=false end
    end
    return nativeDefs
  end

  local function resolveMaterial(name,wheel,sentinelOverride)
    name=tostring(name or '')
    if name==wheelGeometry.TIRE or name==wheelGeometry.RIM then
      return wheelGeometry.ensureMaterial(name,
        'envTraffic_manual_'..(name==wheelGeometry.TIRE and 'tire' or 'rim')..suffix,owned,runtime,true)
        or ensureFallback()
    end
    if name=='' or name=='WarningMaterial' then return ensureFallback() end
    local defs=loadSource()
    local def=type(defs)=='table' and defs[name]
    if type(def)~='table' then
      defs=loadNative()
      def=type(defs)=='table' and defs[name]
    end
    if type(def)~='table' then
      log('W','EnvTrafficSACar','Manual vehicle material missing ('..model..'): '..name)
      return ensureFallback()
    end
    local slot=vehicleMaterials.paintSlot(def)
    local rgb=slot and paintColors and (paintColors[slot] or paintColors[1])
    local runtimeName='envTraffic_manual_'..model..'_'..name:gsub('[^%w_]','_')..suffix
    local finish=customFinish or (definition and definition.hybrid and definition.hybrid.nativePaintFinish)
    local targets=definition.hybrid and definition.hybrid.nativePaintTargets
    local target=targets and targets[name:match('^base_(.+)$') or name]
    local bodyPaint=sentinelOverride
    if wheel or bodyPaint==nil then
      local evidence=identity.forModel(definition.hybrid,loadSource(),nativeDefs)
      bodyPaint=target~=nil or identity.motionBlurSentinel(def,nil,evidence)==3
    end
    if wheel then
      if bodyPaint then runtimeName=runtimeName..'_wheel' end
      bodyPaint=false
    elseif sentinelOverride~=nil then
      runtimeName=runtimeName..(sentinelOverride and '_atlasTrim' or '_geometryGreen')
    end
    local result=vehicleMaterials.register(runtimeName,plate.override(def),owned,runtime,rgb,finish,nil,nil,true,nil,bodyPaint) or ensureFallback()
    if plate.isPlateMaterial(def) then plateBindings[result]=def end
    if slot then paintBindings[result]=def end
    if glass.hasGlass(def) then
      glassBindings[result]=def
      glass.tintRuntime(result,def,glassColor)
    end
    for i,stage in ipairs(def.Stages or {}) do
      if remapTargets[stage.baseColorMap] then
        remapBindings[result]={source=stage.baseColorMap,stage=i-1,def=def}
        if selectedPaintJob then
          local mat=scenetree.findObject(result)
          mat:setField('baseColorMap',i-1,selectedPaintJob.texture)
          mat:flush();mat:reload()
        end
        break
      end
    end
    return result
  end

  -- Closure and exhaust PMs have their own paintable material instance. Do not
  -- recolour a shared body material when a single panel changes colour.
  local function panelRecord(id)
    local record=panelBindings[id]
    if not record then record={materials={},slots={},remaps={}};panelBindings[id]=record end
    return record
  end
  local function panelMaterial(id,source,sentinelOverride)
    local originals=loadSource()
    local native=loadNative()
    local def=type(native)=='table' and native[source]
    if not def then def=type(originals)=='table' and originals[source] end
    local function remapStage(material)
      for i,stage in ipairs((material and material.Stages) or {}) do
        if remapTargets[stage.baseColorMap] then return i,stage.baseColorMap end
      end
    end
    local authored=type(originals)=='table' and originals[source]
    local target=definition.hybrid.nativePaintTargets and definition.hybrid.nativePaintTargets[source:match('^base_(.+)$') or source]
    local slot=target and target.slot or (authored and vehicleMaterials.paintSlot(authored))
    local remapIndex,remapPath=remapStage(def)
    if not remapIndex then remapIndex,remapPath=remapStage(authored) end
    if not def or (not slot and not remapIndex) then return resolveMaterial(source,nil,sentinelOverride) end
    -- The native palette bakes the vehicle colour into its factors. Restore
    -- the GTA source's untinted factor only on the selected paint-bearing stage.
    if target or def~=authored then
      local copy={}
      for k,v in pairs(def) do copy[k]=v end
      copy.Stages={}
      for i,stage in ipairs(def.Stages or {}) do
        local localStage={}
        for k,v in pairs(stage) do localStage[k]=v end
        local authoredStage=authored and authored.Stages and authored.Stages[i]
        if authoredStage and authoredStage.colorPaletteMap then
          localStage.colorPaletteMap=authoredStage.colorPaletteMap
          localStage.baseColorFactor=authoredStage.baseColorFactor or {1,1,1,1}
        end
        if target and i==target.stage then
          local original=localStage.baseColorFactor
          local m=target.baseMultiplier
          localStage.baseColorFactor={m[1],m[2],m[3],original and original[4] or 1}
          copy._envtPaintSlot=target.slot;copy._envtPaintStage=target.stage
        end
        copy.Stages[i]=localStage
      end
      def=copy
    end
    local record=panelRecord(id)
    local variant=sentinelOverride==nil and '' or (sentinelOverride and '_geometryRed' or '_geometryGreen')
    local key=source..variant
    if record.materials[key] then return record.materials[key].name end
    local name='envTraffic_panel_'..model..'_'..id..'_'..source:gsub('[^%w_]','_')..suffix..variant
    local bodyPaint=sentinelOverride
    if bodyPaint==nil then
      bodyPaint=identity.motionBlurSentinel(def,nil,identity.forModel(definition.hybrid,loadSource(),nativeDefs))==3
    end
    local result=assert(vehicleMaterials.register(name,plate.override(def),owned,runtime,paintColors,
      customFinish or (definition.hybrid and definition.hybrid.nativePaintFinish),nil,nil,true,nil,bodyPaint),
      'Cannot create GELua panel material '..name)
    record.materials[key]={name=result,def=def}
    if plate.isPlateMaterial(def) then plateBindings[result]=def end
    if glass.hasGlass(def) then
      glassBindings[result]=def
      glass.tintRuntime(result,def,glassColor)
    end
    if slot then record.slots[slot]=true end
    if remapIndex then
      record.remaps[#record.remaps+1]={name=result,stage=remapIndex-1,source=remapPath}
      if selectedPaintJob then
        local mat=scenetree.findObject(result)
        mat:setField('baseColorMap',remapIndex-1,selectedPaintJob.texture)
        mat:flush();mat:reload()
      end
    end
    return result
  end
  local function opaqueEligible(source,panelId)
    local originals=loadSource()
    local authored=originals and originals[source]
    local native
    if not authored or panelId then native=loadNative() end
    local def=authored or (native and native[source])
    if not def then return false end
    local translucent=def.translucent
    return translucent~=true and translucent~=1 and translucent~='1' and translucent~='true'
  end

  local function glowEntry(source)
    local existing=glowEntries[source]
    if existing then return existing end
    if not glow.getRules(model)[source] then return nil end
    local name='envTraffic_manual_glow_'..source:gsub('[^%w_]','_')..suffix
    local entry=glow.create(model,source,loadSource(),name,owned,definition)
    if entry then glowEntries[source]=entry;glowCount=glowCount+1 end
    return entry
  end

  local owner={}
  function owner.bind(vehicle,chosenModel,colors,finish)
    assert(vehicle and chosenModel,'GELua material descriptor required')
    definition,model,paintColors,customFinish=vehicle,chosenModel,colors,finish
    sourceDefs,nativeDefs=nil,nil
    remapTargets={}
    for _,path in ipairs((vehicle.paintJobs and vehicle.paintJobs.targets) or {}) do
      remapTargets[path]=true
    end
    selectedPaintJob=nil
    panelBindings={}
    glassBindings={}
    plateBindings={}
    glassColor={color={255,255,255},darkness=0}
    glassAvailable=nil
  end
  function owner.hasGlass()
    if glassAvailable==nil then
      glassAvailable=glass.hasAny(loadSource()) or glass.hasAny(loadNative())
    end
    return glassAvailable
  end
  function owner.applyLicensePlate()
    for name,def in pairs(plateBindings) do plate.updateRuntime(name,def) end
  end
  function owner.applyGlassTint(tint)
    glassColor=tint
    for name,def in pairs(glassBindings) do glass.tintRuntime(name,def,tint) end
  end
  function owner.applyPaint(colors,finish)
    for name,def in pairs(paintBindings) do
      vehicleMaterials.recolor(name,def,colors,finish)
    end
    paintColors,customFinish=colors,finish
    for _,record in pairs(panelBindings) do
      for _,binding in pairs(record.materials) do
        vehicleMaterials.recolor(binding.name,binding.def,
          record.override and record.override.colors or colors,
          record.override and record.override.finish or finish)
      end
    end
    for name,def in pairs(glassBindings) do glass.tintRuntime(name,def,glassColor) end
  end
  function owner.applyPaintJob(job)
    selectedPaintJob=job
    for name,record in pairs(remapBindings) do
      local mat=scenetree.findObject(name)
      local index=record.stage
      mat:setField('baseColorMap',index,job and job.texture or record.source)
      mat:flush();mat:reload()
    end
    for _,panel in pairs(panelBindings) do
      for _,binding in ipairs(panel.remaps) do
        local mat=scenetree.findObject(binding.name)
        mat:setField('baseColorMap',binding.stage,
          job and panel.paintJobEnabled~=false and job.texture or binding.source or '')
        mat:flush();mat:reload()
      end
    end
  end
  function owner.panelMaterial(id,source,sentinelOverride) return panelMaterial(id,source,sentinelOverride) end
  function owner.panelInfo(id)
    local r=panelBindings[id]
    local slots={}
    if r then for slot in pairs(r.slots) do slots[#slots+1]=slot end end
    table.sort(slots)
    return slots,r and #r.remaps>0 or false
  end
  function owner.panelPaint(id,enabled,colors,finish)
    local record=panelBindings[id]
    if not record then return end
    record.override=enabled and {colors=colors,finish=finish} or nil
    for _,binding in pairs(record.materials) do
      vehicleMaterials.recolor(binding.name,binding.def,
        enabled and colors or paintColors,enabled and finish or customFinish)
    end
  end
  function owner.panelPaintJob(id,enabled)
    local record=panelBindings[id]
    if not record then return end
    record.paintJobEnabled=enabled
    for _,binding in ipairs(record.remaps) do
      local mat=scenetree.findObject(binding.name)
      mat:setField('baseColorMap',binding.stage,
        selectedPaintJob and enabled and selectedPaintJob.texture or binding.source or '')
      mat:flush();mat:reload()
    end
  end
  function owner.resolve(name,wheel,sentinelOverride) return resolveMaterial(name,wheel,sentinelOverride) end
  owner.opaqueEligible=opaqueEligible
  function owner.glowEntry(name) return glowEntry(name) end
  function owner.glowCount() return glowCount end
  function owner.updateGlow(braking,reversing,headlights,left,right,foglights)
    for _,entry in pairs(glowEntries) do
      glow.update(entry,braking,reversing,headlights,left,right,foglights)
    end
  end
  function owner.clear()
    for name in pairs(owned) do
      local obj=scenetree.findObject(name)
      if obj then obj:delete() end
      owned[name]=nil
    end
    for i=#runtime,1,-1 do runtime[i]=nil end
    fallbackName=nil
    sourceDefs,nativeDefs=nil,nil
    definition,model,paintColors,customFinish=nil,nil,nil,nil
    paintBindings={}
    remapBindings={}
    remapTargets={}
    selectedPaintJob=nil
    panelBindings={}
    glassBindings={}
    plateBindings={}
    glassColor={color={255,255,255},darkness=0}
    glassAvailable=nil
    glowEntries={}
    glowCount=0
  end
  return owner
end
return M
