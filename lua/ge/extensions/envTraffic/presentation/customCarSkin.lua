-- On-demand StaticShape skins for both spawned and customized GELua cars.
-- One cache entry per model, RGB slots and finish, owned by live native actors.
local M={}
local startup_jsonReadFile=jsonReadFile
local startup_jsonWriteFile=jsonWriteFile
local startup_loadJsonMaterialsFile=loadJsonMaterialsFile
local palette=require('envTraffic/catalog/nativePaintPalette')
local plates=require('envTraffic/presentation/carLicensePlates')
local glass=require('envTraffic/presentation/glassTint')
local identity=require('envTraffic/presentation/materialIdentity')
local skins={}
local retired={}
local protectedTemplates={}
local root='/temp/envtraffic_custom_skin_'
local finishFields={'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}
function M.validateFinish(finish)
  if type(finish)~='table' then return nil end
  local out={}
  for _,field in ipairs(finishFields) do
    local value=finish[field]
    if type(value)~='number' or value~=value or value<0 or value>1 then return nil end
    out[field]=math.floor(value*10000+0.5)/10000
  end
  return out
end
local function finishKey(finish)
  return string.format('f%05d%05d%05d%05d',
    math.floor(finish.metallicFactor*10000+0.5),math.floor(finish.roughnessFactor*10000+0.5),
    math.floor(finish.clearCoatFactor*10000+0.5),math.floor(finish.clearCoatRoughnessFactor*10000+0.5))
end

-- Native palette JSON contains only the converter's paint overrides. Each
-- Material name/mapTo is prefixed c_<primary RGB>_<secondary RGB>_. The
-- converter already stripped colorPaletteMap, so use this authored identity.
local function replaceKey(value,old,new)
  if type(value)=='string' then return (value:gsub(old,new,1)) end
  return value
end
local function tintMaterial(def,sourceKey,colors,finish,target)
  local stages=def.Stages or {}
  if target then
    local stage=stages[target.stage]
    local rgb=colors[target.slot]
    local multiplier=target.baseMultiplier
    local factor=stage.baseColorFactor or {1,1,1,1}
    stage.baseColorFactor={rgb[1]/255*multiplier[1],rgb[2]/255*multiplier[2],
      rgb[3]/255*multiplier[3],factor[4] or 1}
    if finish then
      for _,field in ipairs(finishFields) do stage[field]=finish[field] end
    end
    return 1
  end
  -- Older two-slot converter exports did not carry nativePaintTargets.
  local old={}
  for hex in sourceKey:gmatch('[^_]+') do
    old[#old+1]={tonumber(hex:sub(1,2),16),tonumber(hex:sub(3,4),16),tonumber(hex:sub(5,6),16)}
  end
  local changed=0
  for _,stage in ipairs(stages) do
    local factor=stage.baseColorFactor
    if type(factor)=='table' and #factor>=3 then
      local nearest,distance=nil,math.huge
      for slot,base in ipairs(old) do
        local error=0
        for i=1,3 do error=error+math.abs(factor[i]-base[i]/255) end
        if error<distance then nearest,distance=slot,error end
      end
      if distance<0.015 then
        local rgb=colors[nearest]
        stage.baseColorFactor={rgb[1]/255,rgb[2]/255,rgb[3]/255,factor[4] or 1}
        if finish then for _,field in ipairs(finishFields) do stage[field]=finish[field] end end
        changed=changed+1
      end
    end
  end
  return changed
end
local hasPlates={}
function M.hasPlate(hybrid)
  local path=hybrid.nativeMaterials
  if hasPlates[path]~=nil then return hasPlates[path] end
  local _,variant=next(hybrid.nativePaletteVariants)
  local defs=startup_jsonReadFile(variant.materials)
  local found=false
  for _,def in pairs(defs) do
    if plates.isPlateMaterial(def) then found=true;break end
  end
  hasPlates[path]=found
  return found
end
local function tagDefinition(def,sentinel)
  local translucent=def.translucent
  if translucent~=true and translucent~=1 and translucent~='1' and translucent~='true' then
    def.subSurface=true
    def.subSurfaceIntensity=sentinel/255
  end
end
-- Non-paint native targets are shared by GELua skins of the same model.
local function protectedTemplate(model,hybrid)
  local entry=protectedTemplates[model]
  if entry then return entry end
  local defs=startup_jsonReadFile(hybrid.nativeMaterials)
  if type(defs)~='table' then return nil,'Cannot load native material template for '..model end
  local fixed,base,names={},{},{}
  local evidence=identity.forModel(hybrid,nil,defs)
  for name,def in pairs(defs) do
    if name:sub(1,5)=='base_' then
      base[name:sub(6)]=def
    elseif name:sub(1,5)=='envt_' then
      local clone=deepcopy(def)
      local dest='gelua_'..name
      clone.name,clone.mapTo=dest,dest
      tagDefinition(clone,identity.motionBlurSentinel(def,hybrid.nativePaintTargets and hybrid.nativePaintTargets[name]~=nil or nil,evidence))
      fixed[dest]=clone
      names[#names+1]=dest
    end
  end
  if next(fixed) then
    local path=root..model..'_mb_fixed.json'
    startup_jsonWriteFile(path,fixed,true)
    if not FS:fileExists(path) then return nil,'Cannot write protected native materials '..path end
    startup_loadJsonMaterialsFile(path)
    FS:removeFile(path)
  end
  entry={base=base,names=names,evidence=evidence}
  protectedTemplates[model]=entry
  return entry
end
local function buildSkinDefinitions(original,originalKey,skinKey,hybrid,colors,finish,plate,paintJob,paintJobs,glassColor,protected,preservePaint)
  local changed,renamed,plateCount,names=0,0,0,{}
  local out={}
  local sourceKey=originalKey
  local oldPrefix='c_'..sourceKey..'_'
  local newPrefix='c_'..skinKey..'_'
  for name,def in pairs(original) do
    if type(def)=='table' and name:sub(1,#oldPrefix)==oldPrefix then
      local clone=deepcopy(def)
      local newName=newPrefix..name:sub(#oldPrefix+1)
      clone.name=replaceKey(clone.name,oldPrefix,newPrefix)
      clone.mapTo=replaceKey(clone.mapTo,oldPrefix,newPrefix)
      local baseName=name:sub(#oldPrefix+1)
      local target=hybrid.nativePaintTargets and hybrid.nativePaintTargets[baseName]
      if not preservePaint and (target or not hybrid.nativePaintTargets) then
        changed=changed+tintMaterial(clone,sourceKey,colors,finish,target)
      end
      if glassColor then changed=changed+glass.tintDefinition(clone,glassColor) end
      if paintJob then
        for _,stage in ipairs(clone.Stages or {}) do
          for _,source in ipairs(paintJobs.targets) do
            if stage.baseColorMap==source then
              stage.baseColorMap=paintJob.texture
              stage.colorPaletteMap=nil
              changed=changed+1
              break
            end
          end
        end
      end
      if plate then
        local matched
        clone,matched=plates.override(clone,plate)
        if matched then plateCount=plateCount+1 end
      end
      if protected then tagDefinition(clone,identity.motionBlurSentinel(def,target and true or nil,protected.evidence)) end
      out[newName]=clone
      names[#names+1]=clone.name or newName
      renamed=renamed+1
    end
  end
  if protected then
    for baseName,def in pairs(protected.base) do
      local newName=newPrefix..baseName
      if not out[newName] then
        local clone=deepcopy(def)
        clone.name,clone.mapTo=newName,newName
        if plate then clone=plates.override(clone,plate) end
        tagDefinition(clone,identity.motionBlurSentinel(def,hybrid.nativePaintTargets and hybrid.nativePaintTargets[baseName]~=nil or nil,protected.evidence))
        out[newName]=clone
        names[#names+1]=newName
        renamed=renamed+1
      end
    end
  end
  return out,names,changed,renamed,plateCount
end
function M.ensure(model,hybrid,colors,finish,plate,paintJob,paintJobs,glassColor,protectMotionBlur)
  if hybrid.paintMode~='shared-staticshape-skin-v1' then
    return nil,'Custom colors require the shared StaticShape skin conversion for '..model
  end
  local count=2
  for _,slot in ipairs(hybrid.nativePaintSlots or {}) do count=math.max(count,slot) end
  local key=palette.key(colors,count)
  if not key then return nil,'Invalid custom paint RGB' end
  if finish then
    finish=M.validateFinish(finish)
    if not finish then return nil,'Invalid custom paint finish' end
  end
  -- Older two-slot exports have no target multipliers. Reuse their authored
  -- palette when the chosen finish matches the converter's baseline.
  local authored
  if not hybrid.nativePaintTargets then
    local existing=hybrid.nativePaletteVariants[key]
    local original=hybrid.nativePaintFinish
    local baseline=not finish
    if finish and original then
      baseline=true
      for _,field in ipairs(finishFields) do
        if finish[field]~=original[field] then baseline=false;break end
      end
    end
    if existing and baseline and not plate and not paintJob then
      if not protectMotionBlur then return existing,nil,nil end
      authored=existing
    end
  end
  -- Target-aware exports use identical per-color skins for spawn and edits.
  local skinKey=finish and (key..'_'..finishKey(finish)) or key
  if plate then skinKey=skinKey..'_p'..plate.tag end
  if paintJob then skinKey=skinKey..'_j'..paintJob.id end
  if glassColor then
    local rgb=glassColor.color
    skinKey=skinKey..string.format('_g%02x%02x%02x_d%03d',
      rgb[1],rgb[2],rgb[3],math.floor(glassColor.darkness*100+0.5))
  end
  if protectMotionBlur then skinKey=skinKey..'_mb' end
  local cacheKey=model..'_'..skinKey
  local entry=skins[cacheKey]
  if entry then return entry.variant,key,cacheKey end
  local originalKey,originalVariant=next(hybrid.nativePaletteVariants)
  if authored then originalKey,originalVariant=key,authored end
  local protected,err
  if protectMotionBlur then
    protected,err=protectedTemplate(model,hybrid)
    if not protected then return nil,err end
  end
  local original=startup_jsonReadFile(originalVariant.materials)
  if type(original)~='table' then return nil,'Cannot load native palette material template for '..model end
  local out,names,changed,renamed,plateCount=buildSkinDefinitions(original,originalKey,skinKey,hybrid,colors,finish,plate,paintJob,paintJobs,glassColor,protected,authored~=nil)
  local unchangedAllowed=protected and (authored or (hybrid.nativePaintTargets and not next(hybrid.nativePaintTargets)))
  if not unchangedAllowed and (renamed==0 or (changed==0 and plateCount==0 and #(hybrid.nativeGlassMaterials or {})==0)) then
    return nil,'Native palette has no matching baked paint colors for '..model
  end
  local path=root..cacheKey..'.json'
  if renamed>0 then
    startup_jsonWriteFile(path,out,true)
    if not FS:fileExists(path) then return nil,'Cannot write custom skin palette '..path end
    startup_loadJsonMaterialsFile(path)
  else
    path=nil
  end
  local skin='base=c_'..skinKey
  if protected then skin=(renamed>0 and skin..';' or '')..'envt=gelua_envt' end
  local variant={dae=originalVariant.dae,materials=path,dataBlock=originalVariant.dataBlock,skin=skin}
  skins[cacheKey]={variant=variant,names=names,path=path,users=0}
  return variant,key,cacheKey
end
function M.acquire(key)
  if key then skins[key].users=skins[key].users+1 end
end
function M.retire(key)
  if key then retired[#retired+1]=key end
end
-- Call after scene.release() deleted the StaticShape actors.
function M.sweep()
  for i=1,#retired do
    local key=retired[i]
    local entry=skins[key]
    if entry then entry.users=entry.users-1 end
  end
  for i=#retired,1,-1 do retired[i]=nil end
  for key,entry in pairs(skins) do
    if entry.users==0 then
      for _,name in ipairs(entry.names) do
        local obj=scenetree.findObject(name)
        if obj then obj:delete() end
      end
      if entry.path and FS.removeFile then FS:removeFile(entry.path) end
      skins[key]=nil
    end
  end
end
-- Reconcile material JSON left by a previous session or interrupted teardown.
-- Only our generated /temp files are eligible; converter palettes are untouched.
function M.cleanupStaleFiles()
  local ok,paths=pcall(FS.findFiles,FS,'/temp','envtraffic_custom_skin_*.json',0,false,false)
  if not ok or type(paths)~='table' then return 0,0 end
  local deleted,failed=0,0
  for _,path in ipairs(paths) do
    local stem=path:match('^/temp/envtraffic_custom_skin_([%w_%-]+)%.json$')
    if stem and (stem:match('_%x%x%x%x%x%x_%x%x%x%x%x%x') or stem:match('_%x%x%x%x%x%x_f%d+') or stem:match('_mb_fixed$')) then
      local removed,result=pcall(FS.removeFile,FS,path)
      if removed and result~=false and not FS:fileExists(path) then
        deleted=deleted+1
      else
        failed=failed+1
      end
    end
  end
  return deleted,failed
end
function M.reset()
  for _,entry in pairs(protectedTemplates) do
    for _,name in ipairs(entry.names) do
      local obj=scenetree.findObject(name)
      if obj then obj:delete() end
    end
  end
  protectedTemplates={}
  skins={}
  retired={}
  hasPlates={}
end

function M._installStartupTiming(C)
  C.wrap(M,'ensure','presentation.customCarSkin.ensure',false)
  C.wrap(M,'hasPlate','presentation.customCarSkin.hasPlate',false)
  C.bind('presentation.customCarSkin.buildSkinDefinitions',buildSkinDefinitions,function(f) buildSkinDefinitions=f end,false)
  C.wrap(M,'sweep','presentation.customCarSkin.sweep',false)
  C.bind('presentation.customCarSkin.startup_jsonReadFile',startup_jsonReadFile,function(f) startup_jsonReadFile=f end,false)
  C.bind('presentation.customCarSkin.startup_jsonWriteFile',startup_jsonWriteFile,function(f) startup_jsonWriteFile=f end,false)
  C.bind('presentation.customCarSkin.startup_loadJsonMaterialsFile',startup_loadJsonMaterialsFile,function(f) startup_loadJsonMaterialsFile=f end,false)
end
return M
