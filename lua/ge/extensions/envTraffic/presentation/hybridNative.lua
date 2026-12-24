-- Hybrid chassis renderer: one event-driven native shape for lamps, closures,
-- damage variants, optional GTA extras, and six independently posed closures.
-- One actor per converted car; original PM chassis owns the sun-shadow path.
local M={}
local startup_writeFile=writeFile
local startup_readFile=readFile
local startup_loadJsonMaterialsFile=loadJsonMaterialsFile
local function startup_TorqueScriptLua_exec(path) return TorqueScriptLua.exec(path) end
local customSkins=require("envTraffic/presentation/customCarSkin")
local sceneFolders=require("envTraffic/presentation/sceneFolders")
local skinMaterialsLoaded={} -- cold-spawn registration, never a frame update
local articulatedByActor=setmetatable({},{__mode="k"})
local meshStateByActor=setmetatable({},{__mode="k"})
local vloByActor=setmetatable({},{__mode="k"})
local vloActiveByActor=setmetatable({},{__mode="k"})
-- Datablock registration and diagnostic TorqueScript sources are transient. Keep
-- deletion confined to our top-level /temp prefix: .cdae and .dds are engine
-- caches, and standalone native-material experiments belong to other mods.
local actorScriptPrefix='/temp/envtraffic_hybrid_actor_'
local function isOwnedScript(path)
  return type(path)=='string' and path:match('^/temp/envtraffic_hybrid_actor_[%w_]+%.cs$')~=nil
end
local function deleteActorScript(path)
  if not isOwnedScript(path) or not FS or not FS.removeFile then return false end
  -- Cold spawn/level teardown only; never called from the render tick.
  local ok,result=pcall(FS.removeFile,FS,path)
  if not ok or result==false then return false end
  return not (FS.fileExists and FS:fileExists(path))
end
function M.cleanupActorScripts()
  if not FS or not FS.findFiles or not FS.removeFile then return 0,0 end
  local ok,paths=pcall(FS.findFiles,FS,'/temp','envtraffic_hybrid_actor_*.cs',0,false,false)
  if not ok or type(paths)~='table' then return 0,0 end
  local deleted,failed=0,0
  for i=1,#paths do
    local path=paths[i]
    if isOwnedScript(path) then
      if deleteActorScript(path) then deleted=deleted+1 else failed=failed+1 end
    end
  end
  return deleted,failed
end
function M.resetLevelMaterialCache()
  -- Scene/datablocks/materials may be recreated during a map change while
  -- this Lua module persists. Re-register palette materials on next spawn.
  skinMaterialsLoaded={}
  customSkins.reset()
  return customSkins.cleanupStaleFiles()
end
-- Datablock/materials live per model; each vehicle owns exactly one actor.
-- Actor construction is a cold spawn operation, never a presentation update.
local function nativeVariant(car,h)
  local plate=car.licensePlate and customSkins.hasPlate(h) and car.licensePlate or nil
  -- An empty target map is a converter-authored unpaintable model. Its
  -- exported palettes have identical materials and an empty skin.
  if h.paintMode=='shared-staticshape-skin-v1' and not car.protectMotionBlur and not plate and not car.paintJob and not car.glassTint and h.nativePaintTargets and not next(h.nativePaintTargets) then
    local key,variant=next(h.nativePaletteVariants)
    return variant,key,nil
  end
  local colors=car.paintColors or {h.fixedPaintRGB,h.fixedPaintRGB}
  local count=2
  for _,slot in ipairs(h.nativePaintSlots or {}) do count=math.max(count,slot) end
  local key=require('envTraffic/catalog/nativePaintPalette').key(colors,count)
  if not key then return nil,'invalid carcols RGB' end
  local variant=h.nativePaletteVariants and h.nativePaletteVariants[key]
  if h.paintMode=='shared-staticshape-skin-v1' and (car.protectMotionBlur or h.nativePaintTargets or car.paintFinish or not variant or plate or car.paintJob or car.glassTint) then
    -- Target-aware paint uses the same skin on spawn and customization.
    local dynamic,err,cacheKey=customSkins.ensure(car.vehicleDef.model,h,colors,
      car.paintFinish or h.nativePaintFinish,plate,car.paintJob,car.vehicleDef.paintJobs,car.glassTint,car.protectMotionBlur)
    if not dynamic then return nil,err end
    return dynamic,key,cacheKey
  end
  if not variant then return nil,'Missing native palette '..key end
  return variant,key,nil
end
local function stateFor(role,night,brake,reverse,left,right,blink,fog)
  if role=='headlight_left' or role=='headlight_right' then return night and 'on' or 'off' end
  if role=='foglight_left' or role=='foglight_right' then return fog and 'on' or 'off' end
  if role=='reverse' then return reverse and 'on' or 'off' end
  if role=='nightlights' then return night and 'tail' or 'off' end
  if role=='brake_indicator_left' or role=='brake_indicator_right' then
    local indicating=role=='brake_indicator_left' and left or (role=='brake_indicator_right' and right)
    -- The indicator overrides braking; its dim phase retains parking lights.
    if indicating then return blink and 'on' or (night and 'tail' or 'off') end
    if brake then return 'brake' end
    return night and 'tail' or 'off'
  end
  if role=='brake_left' or role=='brake_right' then
    if brake then return 'brake' end
    return night and 'tail' or 'off'
  end
  if role=='brake_spec_left' or role=='brake_spec_right' then
    return brake and 'brake' or 'off'
  end
  if role:find('indicator_',1,true)==1 then
    local indicating=role:find('_left',1,true) and left or (role:find('_right',1,true) and right)
    return indicating and blink and 'on' or 'off'
  end
  return 'off'
end
local function panelHidden(car,id)
  return (car._hybridExternalPanels and car._hybridExternalPanels[id]) or
    (car._hybridUpgradeReplacements and car._hybridUpgradeReplacements[id])
end
local function setHidden(actor,name,hide)
  local exclusions=articulatedByActor[actor]
  if exclusions and exclusions[name] then hide=true end
  local states=meshStateByActor[actor]
  if not states then states={};meshStateByActor[actor]=states end
  states[name]=hide
  local vlo=vloByActor[actor]
  if vlo and vlo[name] then
    actor:setMeshHidden(name,not vloActiveByActor[actor])
  else
    actor:setMeshHidden(name,hide or vloActiveByActor[actor]==true)
  end
end

-- Applied only at the VLO transition. All ordinary component mesh state is
-- retained while the distant VLO masks it, including lamp and damage changes.
function M.setVloOnly(car,active)
  local actor=car.nativeComponents
  local h=car.vehicleDef.hybrid
  if not actor or car._hybridParked or #h.vloMeshes==0 then return false end
  active=active==true
  if car._hybridVloOnly==active then return false end
  car._hybridVloOnly=active
  vloActiveByActor[actor]=active
  local desired=meshStateByActor[actor] or {}
  for _,name in ipairs(h.nativeMeshNames) do
    if h.vloSet[name] then
      actor:setMeshHidden(name,not active)
    else
      actor:setMeshHidden(name,active or desired[name]==true)
    end
  end
  return true
end
local function setLampGroup(car,rec,wanted,force)
  local last=car._hybridLampState
  local states=rec.states
  if not states[wanted] then wanted='off' end
  if last[rec]==wanted and not force then return end
  -- A PM panel owns all its lamp states, including non-hinged damaged
  -- bumper lamps (rec.damagePart with ordinary rec.states).
  local owner=rec.damagePart or rec.closure
  if owner and ((car._hybridExternalClosures and car._hybridExternalClosures[owner])
      or panelHidden(car,owner)) then
    last[rec]=wanted
    return
  end
  local variant=rec.damageVariant or rec.closureVariant
  local damaged=owner and (car._hybridDamage or {})[owner]==true
  local variantVisible=not owner or damaged==(variant=='dam')
  if rec.poseStates then
    local index=(car._hybridClosurePoseIndex or {})[rec.closure] or 1
    for i,pose in ipairs(rec.poseStates) do
      for state,name in pairs(pose) do
        setHidden(car.nativeComponents,name,not (variantVisible and i==index and state==wanted))
      end
    end
  else
    for state,name in pairs(states) do
      setHidden(car.nativeComponents,name,not variantVisible or state~=wanted)
    end
  end
  last[rec]=wanted
end
local function refreshAttachedLamps(car,id)
  local external=(car._hybridExternalClosures and car._hybridExternalClosures[id]) or panelHidden(car,id)
  for _,rec in ipairs((car._hybridAttachedLamps or {})[id] or {}) do
    if external then
      for _,states in ipairs(rec.poseStates or {rec.states}) do
        for _,name in pairs(states) do setHidden(car.nativeComponents,name,true) end
      end
    else
      setLampGroup(car,rec,(car._hybridLampState or {})[rec] or 'off',true)
    end
  end
end
local function shiftAttachedLamps(car,id,oldIndex,newIndex)
  if car._hybridExternalClosures and car._hybridExternalClosures[id] then return end
  for _,rec in ipairs((car._hybridAttachedLamps or {})[id] or {}) do
    if rec.poseStates and (car._hybridDamage or {})[id]==(rec.closureVariant=='dam') then
      local wanted=(car._hybridLampState or {})[rec] or 'off'
      local old=(rec.poseStates[oldIndex] or {})[wanted]
      local new=(rec.poseStates[newIndex] or {})[wanted]
      if old then setHidden(car.nativeComponents,old,true,'lamp') end
      if new then setHidden(car.nativeComponents,new,false,'lamp') end
    end
  end
end
-- Build channel -> array of mesh records. A material's EML RGB marks its
-- channel; the converter may split that material into many mesh objects.
-- Computed once at spawn, never inside the flash animation hot path.
function M.groupEmergencyLamps(lamps)
  local grouped,ordinary={},{}
  for _,lamp in ipairs(lamps or {}) do
    local id=type(lamp.role)=='string' and lamp.role:match('^siren_(%d+)$')
    if id then
      id=tonumber(id)
      local list=grouped[id]
      if not list then list={};grouped[id]=list end
      list[#list+1]=lamp
    else
      ordinary[#ordinary+1]=lamp
    end
  end
  return grouped,ordinary
end
local closureOrder={'door_lf','door_rf','door_lr','door_rr','bonnet','boot'}
local function hinges(car)
  local h=car.vehicleDef.hybrid
  return h.closureHinges or h.doorHinges or {}
end
local function applyClosurePose(car,id)
  local actor=car.nativeComponents
  local rec=(hinges(car))[id]
  if not actor or not rec or (rec.mode~='baked-poses-v1' and rec.mode~='shared-geometry-poses-v1' and rec.mode~='procedural-closures-v1') then return false end
  local index=(car._hybridClosurePoseIndex or {})[id] or 1
  local damaged=car._hybridDamage and car._hybridDamage[id]==true
  local external=(car._hybridExternalClosures and car._hybridExternalClosures[id]==true)
    or (car._hybridUpgradeReplacements and car._hybridUpgradeReplacements[id]==true)
  for i,pose in ipairs(rec.poses or {}) do
    for _,name in ipairs(pose.okObjects or {}) do
      setHidden(actor,name,external or damaged or i~=index,'body')
    end
    for _,name in ipairs(pose.damObjects or {}) do
      setHidden(actor,name,external or not damaged or i~=index,'body')
    end
  end
  return true
end
local function initClosureHinges(car)
  car._hybridClosureAngles={}
  car._hybridClosurePoseIndex={}
  car._hybridClosureErrors={}
  for _,id in ipairs(closureOrder) do
    local rec=(hinges(car))[id]
    if rec then
      if (rec.mode=='baked-poses-v1' or rec.mode=='shared-geometry-poses-v1' or rec.mode=='procedural-closures-v1')
          and type(rec.poses)=='table' and #rec.poses>=(rec.mode=='procedural-closures-v1' and 1 or 2) then
        car._hybridClosurePoseIndex[id]=1
        car._hybridClosureAngles[id]=0
      else
        car._hybridClosureErrors[id]='Unsupported closure export; reconvert with V367'
      end
    end
  end
end
-- Allows one released panel to be rendered by a temporary ProceduralMesh.
-- All other StaticShape components, lamp meshes and LOD stay native.
function M.setClosureExternal(car,id,enabled)
  if not car or not car.nativeComponents or not (hinges(car))[id] then return false end
  car._hybridExternalClosures=car._hybridExternalClosures or {}
  local was=car._hybridExternalClosures[id]==true
  enabled=enabled==true
  if was==enabled then return true end
  car._hybridExternalClosures[id]=enabled
  if not enabled and car._hybridContinuousClosureAngles then
    car._hybridContinuousClosureAngles[id]=nil
  end
  applyClosurePose(car,id)
  refreshAttachedLamps(car,id)
  return true
end
function M.setClosureAngle(car,id,angle)
  if not car or not car.nativeComponents then return false,'Spawn a manual hybrid car first' end
  local rec=(hinges(car))[id]
  if not rec then return false,'No exported closure hinge for '..tostring(id)..'; reconvert the model' end
  if rec.mode~='baked-poses-v1' and rec.mode~='shared-geometry-poses-v1' and rec.mode~='procedural-closures-v1' then
    return false,'Unsupported closure export; reconvert with V367'
  end
  local n=tonumber(angle)
  if not n or n~=n then return false,'Invalid closure angle' end
  local max=tonumber(rec.maxAngle) or 75
  local step=tonumber(rec.stepDegrees) or 5
  n=math.max(0,math.min(max,n))
  if rec.mode=='procedural-closures-v1' then
    car._hybridClosureAngles[id]=n
    return true
  end
  local index=math.floor(n/step+0.5)+1
  if not rec.poses or not rec.poses[index] then return false,'Closure pose unavailable: '..tostring(index) end
  local old=(car._hybridClosurePoseIndex or {})[id] or 1
  if old~=index then
    local actor=car.nativeComponents
    local damaged=car._hybridDamage and car._hybridDamage[id]==true
    local key=damaged and 'damObjects' or 'okObjects'
    -- Only two mesh transitions per door and UI change. No per-frame work.
    if not ((car._hybridExternalClosures and car._hybridExternalClosures[id]) or
      (car._hybridUpgradeReplacements and car._hybridUpgradeReplacements[id])) then
      for _,name in ipairs((rec.poses[old] or {})[key] or {}) do setHidden(actor,name,true,'body') end
      for _,name in ipairs(rec.poses[index][key] or {}) do setHidden(actor,name,false,'body') end
    end
    car._hybridClosurePoseIndex[id]=index
    shiftAttachedLamps(car,id,old,index)
  end
  car._hybridClosureAngles[id]=rec.poses[index].angle
  return true
end
-- PM-only hinges retain their precise angle without touching sampled native poses.
function M.setClosureContinuousAngle(car,id,angle)
  if not car or not car.nativeComponents then return false,'Spawn a manual hybrid car first' end
  local rec=(hinges(car))[id]
  if not rec then return false,'No closure hinge for '..tostring(id) end
  local n=tonumber(angle)
  if not n or n~=n then return false,'Invalid closure angle' end
  car._hybridClosureAngles[id]=math.max(0,math.min(rec.maxAngle or 75,n))
  return true
end
M.setDoorAngle=M.setClosureAngle
function M.closureStatus(car)
  local result={}
  if not car or not car.nativeComponents then return result end
  for _,id in ipairs(closureOrder) do
    local rec=(hinges(car))[id]
    if rec then
      result[#result+1]={id=id,angle=(car._hybridClosureAngles or {})[id] or 0,
        maxAngle=rec.maxAngle or 75,stepDegrees=rec.stepDegrees or 5,
        motionType=rec.motionType or 'standard',
        error=(car._hybridClosureErrors or {})[id]}
    end
  end
  return result
end
M.doorStatus=M.closureStatus

local function ensureNativeMaterials(hybrid,variant,model,db)
  if hybrid.paintMode=='shared-staticshape-skin-v1' then
    -- Register unskinned materials once; modern paint skins are registered
    -- on demand. Older exports still use their authored palette materials.
    if not skinMaterialsLoaded[model] then
      startup_loadJsonMaterialsFile(hybrid.nativeMaterials)
      if not hybrid.nativePaintTargets then
        for _,rec in pairs(hybrid.nativePaletteVariants) do
          startup_loadJsonMaterialsFile(rec.materials)
        end
      end
      skinMaterialsLoaded[model]=true
    end
  elseif not db then
    startup_loadJsonMaterialsFile(hybrid.nativeMaterials)
    if variant.materials and variant.materials~=hybrid.nativeMaterials then
      startup_loadJsonMaterialsFile(variant.materials)
    end
  end
end
local function datablockDeclaration(variant)
  return 'datablock StaticShapeData('..variant.dataBlock..') { '
    ..'shapeFile = "'..variant.dae..'"; };\n'
end
local function executeActorSource(script,body)
  if startup_writeFile(script,body)==false or startup_readFile(script)~=body then
    return false,'failed writing native actor declaration: '..script
  end
  startup_TorqueScriptLua_exec(script)
  return true
end
local function validateNativeActor(car,name)
  local obj=scenetree.findObject(name)
  if not obj then return nil,'native actor registration failed: '..name end
  if not obj.setMeshHidden then
    obj:delete()
    return nil,'native actor missing ShapeBase mesh hiding: '..name
  end
  local actual=obj.getDataBlock and obj:getDataBlock() or nil
  if not actual then
    obj:delete()
    return nil,'native actor has no runtime datablock: '..name
  end
  if not sceneFolders or not car.sceneFolder or not car.sceneFolder.group then
    obj:delete()
    return nil,'vehicle scene folder missing for native actor'
  end
  return obj
end
local function attachNativeActor(car,obj)
  obj.canSave=false
  sceneFolders.addToVehicle(car.sceneFolder,obj)
  obj:setPosition(vec3(0,0,-10000))
  obj:setHidden(false)
end
local function benchmarkTorqueActor(car,hybrid,variant,name,materialOwner)
  local model=materialOwner or car.vehicleDef.model
  local db=scenetree.findObject(variant.dataBlock)
  local old=scenetree.findObject(name)
  if old then old:delete() end
  local script=actorScriptPrefix..name..'.cs'
  local skinDeclaration=hybrid.paintMode=='shared-staticshape-skin-v1' and variant.skin~=''
    and ('skin = "'..variant.skin..'"; ') or ''
  local declaration='new StaticShape('..name..') { '
    ..'dataBlock = '..variant.dataBlock..'; '
    ..skinDeclaration
    ..'position = "0 0 -10000"; scale = "1 1 1"; };'
  ensureNativeMaterials(hybrid,variant,model,db)
  local body=(db and '' or datablockDeclaration(variant))..declaration
  local ok,err=executeActorSource(script,body)
  if not ok then return nil,err end
  if not db and not scenetree.findObject(variant.dataBlock) then
    return nil,'native datablock registration failed for '..model
  end
  local obj,actorErr=validateNativeActor(car,name)
  if not obj then return nil,actorErr end
  attachNativeActor(car,obj)
  deleteActorScript(script)
  return obj
end

-- Explicit diagnostic entry points. No experimental factory is used by gameplay.
M._benchmarkVariant=function(...) return nativeVariant(...) end
M._benchmarkActor=function(...) return benchmarkTorqueActor(...) end
local function registerDatablock(variant,name)
  local script=actorScriptPrefix..name..'.cs'
  local called,ok,err=pcall(executeActorSource,script,datablockDeclaration(variant))
  deleteActorScript(script)
  if not called then return nil,tostring(ok) end
  if not ok then return nil,err end
  local db=scenetree.findObject(variant.dataBlock)
  if not db then return nil,'Datablock registration failed: '..variant.dataBlock end
  return db
end
function M._benchmarkRegisterDatablock(car,h,variant,name)
  local db=scenetree.findObject(variant.dataBlock)
  if db then return false,'Datablock already registered; cannot measure first registration' end
  ensureNativeMaterials(h,variant,car.vehicleDef.model,db)
  return registerDatablock(variant,name)
end
-- Only the isolated fixture owns these datablocks and its pre-registered materials.
function M._benchmarkRegisterBareDatablock(...) return registerDatablock(...) end
-- V1229 verified this constructor and the numeric datablock-ID readback in
-- BeamNG. The same implementation owns production and diagnostic actors.
local function createStaticShape()
  return createObject('StaticShape')
end
local function setConstructorFields(obj,variant,skin,fields)
  obj:setField('dataBlock',0,variant.dataBlock)
  if skin~='' then obj:setField('skin',0,skin) end
  obj:setField('position',0,'0 0 -10000')
  obj:setField('scale',0,'1 1 1')
  if fields then for key,value in pairs(fields) do obj:setField(key,0,value) end end
end
local function registerStaticShape(obj,name)
  obj:registerObject(name)
end
local function validateDirectActor(name,skin,db)
  local actual=scenetree.findObject(name)
  assert(actual and actual.setMeshHidden,'Direct actor missing ShapeBase mesh hiding: '..name)
  local actualDB=actual:getDataBlock()
  local id=type(actualDB)=='number' and actualDB or (actualDB and actualDB:getId())
  assert(id==db:getId(),'Direct actor datablock mismatch: '..name)
  local actualSkin=actual:getField('skin',0)
  assert(actualSkin==skin or (skin=='' and actualSkin=='base'),'Direct actor skin mismatch: '..name)
  return actual
end
local function directActor(car,variant,name,db,fields)
  local obj
  local skin=variant.skin or '' -- Prebaked palette descriptors omit skin.
  -- Construction is an engine boundary. A failed registration or attachment
  -- must release the partially created object, not leave an unowned actor.
  local ok,result=pcall(function()
    obj=createStaticShape()
    assert(obj,'createObject returned nil: '..name)
    setConstructorFields(obj,variant,skin,fields)
    registerStaticShape(obj,name)
    local actual=validateDirectActor(name,skin,db)
    attachNativeActor(car,actual)
    return actual
  end)
  if not ok then
    if obj then pcall(function() obj:delete() end) end
    return nil,tostring(result)
  end
  return result
end
-- Shared unskinned/skinned object construction after material preparation.
local function constructPreparedActor(car,variant,name,db)
  local old=scenetree.findObject(name)
  if old then old:delete() end
  if not db then
    local err
    db,err=registerDatablock(variant,name)
    if not db then return nil,err end
  end
  return directActor(car,variant,name,db)
end
local function constructNativeActor(car,hybrid,variant,name,materialOwner)
  local db=scenetree.findObject(variant.dataBlock)
  ensureNativeMaterials(hybrid,variant,materialOwner or car.vehicleDef.model,db)
  return constructPreparedActor(car,variant,name,db)
end
-- Encode the complete path injectively, rather than collapsing punctuation.
local function componentKey(path)
  return (path:gsub('[^%w]',function(c) return string.format('_%02x',c:byte()) end))
end
function M.createAircraftActor(owner,path,name,definitions,inventory,retained)
  assert(type(path)=='string' and not path:find('["\r\n]'),'Unsafe aircraft shape path')
  local key=componentKey(path)
  local variant={dataBlock='envtAircraftNative_'..key,dae=path,skin=''}
  local materialOwner='aircraft:'..path
  local staged
  local ok,actor,err=pcall(function()
    if not skinMaterialsLoaded[materialOwner] then
      if not next(definitions) then return nil,'Native aircraft materials missing' end
      staged='/temp/envtraffic_aircraft_native_'..key..'.json'
      jsonWriteFile(staged,definitions,true)
      if not FS:fileExists(staged) then return nil,'Native aircraft material staging failed' end
      startup_loadJsonMaterialsFile(staged)
      skinMaterialsLoaded[materialOwner]=true
    end
    return constructPreparedActor({sceneFolder=owner},variant,name,scenetree.findObject(variant.dataBlock))
  end)
  if staged then FS:removeFile(staged) end
  if not ok then return nil,tostring(actor) end
  if not actor then return nil,err end
  local ok,why=pcall(function()
    for _,mesh in ipairs(inventory) do actor:setMeshHidden(mesh,mesh~=retained) end
  end)
  if not ok then actor:delete();return nil,tostring(why) end
  return actor
end
function M._benchmarkCurrentActor(...) return constructNativeActor(...) end
function M._benchmarkDirectActor(car,variant,name,fields)
  local db=scenetree.findObject(variant.dataBlock)
  if not db then return nil,'Direct actor requires registered datablock' end
  return directActor(car,variant,name,db,fields)
end
function M._benchmarkCleanupScript(name) deleteActorScript(actorScriptPrefix..name..'.cs') end
function M.create(car,asset,sceneFolders)
  local def=car.vehicleDef
  local hybrid=def and def.hybrid
  if not hybrid or not hybrid.nativeDae or hybrid.schemaVersion~=6 or hybrid.nativeAssetLayout~='vehicle-folder-v1' or hybrid.nativeFactoryMode~='one-native-actor-per-car' then
    return nil,'STRICT HYBRID native metadata missing'
  end
  local model=def.model
  local variant,paletteKey,dynamicKey=nativeVariant(car,hybrid)
  if not variant then return nil,paletteKey end
  local name='envtNativeParts_'..tostring(model):gsub('[^%w_]','_')..'_'..tostring(car.id):gsub('[^%w_]','_')
  local obj,actorErr=constructNativeActor(car,hybrid,variant,name)
  if not obj then
    customSkins.sweep() -- Discard a newly prepared skin with no actor owner.
    return nil,actorErr
  end
  car._nativePaletteKey=paletteKey
  car._customSkinKey=dynamicKey
  customSkins.acquire(dynamicKey)
  car._nativePaletteVariant=variant
  car._nativeSkin=variant.skin
  car.nativeComponents=obj
  vloByActor[obj]=hybrid.vloSet
  car._hybridVloOnly=false
  for _,mesh in ipairs(hybrid.vloMeshes) do setHidden(obj,mesh,true) end
  if car._hybridArticulatedMeshes then
    articulatedByActor[obj]=car._hybridArticulatedMeshes
  end
  car._nativeVisible=true
  car._hybridParked=false
  car._hybridLampState={}
  car._emergencyStates={}
  -- Several DFF objects may share one ImVehFt EML material/channel ID.
  -- Preserve *every* switchable native lamp group, not just the last one.
  car._hybridEmergencyLamps,car._hybridStandardLamps=M.groupEmergencyLamps(hybrid.lamps)
  car._hybridSentNight=nil;car._hybridSentBrake=nil;car._hybridSentReverse=nil
  car._hybridSentLeft=nil;car._hybridSentRight=nil;car._hybridSentBlink=nil
  car._hybridDamage={}
  car._hybridUpgradeReplacements={}
  car._hybridStockExhaustReplaced=false
  car._hybridStockExhaustPM=false
  car._hybridExternalClosures={}
  car._hybridContinuousClosureAngles={}
  car._hybridAttachedLamps={}
  for _,rec in ipairs(hybrid.lamps or {}) do
    local owner=rec.damagePart or rec.closure
    if owner then
      local group=car._hybridAttachedLamps[owner]
      if not group then group={};car._hybridAttachedLamps[owner]=group end
      group[#group+1]=rec
    end
  end
  car._hybridExtras={}
  car._hybridDistanceShell=false
  car._hybridRenderWarmup=false
  car._hybridWarmupForceShell=nil
  initClosureHinges(car)
  for _,mesh in ipairs(hybrid.distanceShellMeshes) do setHidden(obj,mesh,true) end
  for _,mesh in ipairs(hybrid.stockExhaustMeshes or {}) do setHidden(obj,mesh,false) end
  for id,pair in pairs(hybrid.damageParts or {}) do
    car._hybridDamage[id]=false
    if not applyClosurePose(car,id) then
      for _,part in ipairs(pair.okObjects or {}) do setHidden(obj,part,false) end
      for _,part in ipairs(pair.damObjects or {}) do setHidden(obj,part,true) end
    end
  end
  local selected={}
  for _,id in ipairs(car.selectedExtras or {}) do selected[id]=true end
  for id,group in pairs(hybrid.extraGroups or {}) do
    local visible=selected[id]==true
    car._hybridExtras[id]=visible
    for _,part in ipairs(group.objects or {}) do setHidden(obj,part,not visible) end
  end
  for _,rec in ipairs(hybrid.lamps or {}) do setLampGroup(car,rec,'off',true) end
  -- V5 native DAE actually contains only the intended component geometry.
  -- No hidden chassis/wheels/exhaust inside the fifth scene object.
  return obj
end
-- Classify the two plate ends from converter DAE geometry, not mesh names.
local function plateExtents(parsed,group)
  local lo={math.huge,math.huge,math.huge}
  local hi={-math.huge,-math.huge,-math.huge}
  for _,meshes in pairs(group.meshes) do
    for _,name in ipairs(meshes) do
      local part=parsed.byName[name]
      if part then
        for _,mesh in ipairs(part.submeshes) do
          for _,v in ipairs(mesh.verts) do
            local xyz={v.x,v.y,v.z}
            for i=1,3 do
              if xyz[i]<lo[i] then lo[i]=xyz[i] end
              if xyz[i]>hi[i] then hi[i]=xyz[i] end
            end
          end
        end
      end
    end
  end
  if lo[1]==math.huge then return nil end
  return {(lo[1]+hi[1])*.5,(lo[2]+hi[2])*.5,(lo[3]+hi[3])*.5},
    {((lo[1]+hi[1])*.5),((lo[2]+hi[2])*.5),hi[3]},
    hi[1]-lo[1],hi[3]-lo[3]
end
local fallbackPlateDAE='/art/envtraffic/generic_license_plate.dae'
local fallbackPlateMaterials='/art/envtraffic/generic_license_plate.materials.json'
local fallbackPlateHybrid={paintMode='shared-staticshape-skin-v1',nativeMaterials=fallbackPlateMaterials,
  nativePaintTargets={}}
local fallbackPlateVariant={dae=fallbackPlateDAE,skin='',dataBlock='envtGenericLicensePlate_v2'}
local fallbackPlateFace='base_envtGenericPlateFace_carplate'
local fallbackPlateFaceDefinition
local plateMaterials=require('envTraffic/presentation/carLicensePlates')
local function plateFaceDefinition()
  if not fallbackPlateFaceDefinition then
    fallbackPlateFaceDefinition=jsonReadFile(fallbackPlateMaterials)[fallbackPlateFace]
  end
  return fallbackPlateFaceDefinition
end
-- The plate face is skinned per car so a virtual front plate uses the same
-- Skia-generated text as the original rear plate, not another car's text.
local function virtualFaceDefinition(plate)
  return plateMaterials.override(plateFaceDefinition(),plate)
end
local function virtualPlateVariant(car)
  local plate=car.licensePlate
  if not plate then return fallbackPlateVariant end
  if not car._virtualPlateFaceMaterial then
    local prefix='p'..plate.tag
    local name=prefix..'_envtGenericPlateFace_carplate'
    local def=virtualFaceDefinition(plate)
    def.name=name
    def.mapTo=name
    local path='/temp/envtraffic_virtual_plate_'..plate.tag..'.json'
    jsonWriteFile(path,{[name]=def},true)
    startup_loadJsonMaterialsFile(path)
    FS:removeFile(path)
    car._virtualPlateFaceMaterial=name
    car._virtualPlateSkin='base='..prefix
  end
  return {dae=fallbackPlateDAE,skin=car._virtualPlateSkin,
    dataBlock=fallbackPlateVariant.dataBlock}
end
local function updateVirtualPlateMaterial(car)
  if car._virtualPlateFaceMaterial and car.licensePlate then
    local mat=scenetree.findObject(car._virtualPlateFaceMaterial)
    if mat then
      local stage=virtualFaceDefinition(car.licensePlate).Stages[1]
      for _,field in ipairs({'baseColorMap','normalMap','roughnessMap','metallicMap'}) do
        mat:setField(field,0,stage[field] or '')
      end
      mat:flush()
      mat:reload()
    end
  end
end
-- GELua only: an independent native plate actor for each rigid/closure owner.
-- Plate surfaces were removed from the matching PMs at asset preparation.
function M.createPlateShapes(car,folders)
  local h=car.vehicleDef.hybrid
  local actors,records={},{}
  local bySide={}
  local daeVisual=require('envTraffic/presentation/daeVisual')
  local parsed=h.plateDae and daeVisual.getParts(h.plateDae)
  local nativeVariant=h.plateDae and {dae=h.plateDae,skin=car._nativeSkin,
    dataBlock='envtPlateOnly_'..tostring(car.vehicleDef.model):gsub('[^%w_]','_')..'_v1'}
  local genericParsed
  local genericVariant
  local function add(group,recordId,variant,config,extra)
    local name='envtPlate_'..recordId..'_'..tostring(car.id):gsub('[^%w_]','_')
    local actor,err=constructNativeActor(car,config,variant,name,extra and extra.materialOwner)
    if not actor then return nil,err end
    if h.plateDae and not (extra and extra.generic) then
      for _,other in ipairs(h.plateGroups) do
        for _,names in pairs(other.meshes) do
          for _,mesh in ipairs(names) do setHidden(actor,mesh,true) end
        end
      end
    end
    actor:setHidden(true)
    local center,top,width,height
    if extra and extra.generic then
      genericParsed=genericParsed or daeVisual.getParts(fallbackPlateDAE)
      center,top,width,height=plateExtents(genericParsed,group)
    elseif parsed then
      center,top,width,height=plateExtents(parsed,group)
    end
    local record={group=group,actor=actor,visible=false,state=nil,
      localPlateCenter=center or {0,0,0},
      localPlateTop=top or {0,0,0.065},plateWidth=width or 0.5,plateHeight=height or 0.13,
      virtual=extra and extra.virtual or false,generic=extra and extra.generic or false,
      adjustment=extra and extra.virtual and {hidden=true,scale={1,1,1}} or nil,
      virtualState=extra and extra.virtualState}
    records[#records+1]=record
    actors[#actors+1]=actor
    return record
  end
  if h.plateDae then
    for _,group in ipairs(h.plateGroups) do
      local record,err=add(group,group.id,nativeVariant,h)
      if not record then
        for _,prior in ipairs(records) do prior.actor:delete();meshStateByActor[prior.actor]=nil end
        return nil,err
      end
      local center=record.localPlateCenter
      local side=group.side or (center[2]<0 and 'front' or 'rear')
      if not bySide[side] then
        bySide[side]=record
        record.side=side
      end
    end
  end
  for _,side in ipairs({'front','rear'}) do
    if not bySide[side] then
      genericVariant=genericVariant or virtualPlateVariant(car)
      local group={id='virtual_'..side,meshes={base={'Plate'}}}
      local record,err=add(group,group.id,genericVariant,fallbackPlateHybrid,
        {virtual=true,generic=true,virtualState='base',materialOwner='generic_plate'})
      if not record then
        for _,prior in ipairs(records) do prior.actor:delete();meshStateByActor[prior.actor]=nil end
        return nil,err
      end
      record.side=side
      bySide[side]=record
    end
  end
  car._nativePlateShapes=records
  car._nativePlateBySide=bySide
  return actors
end

-- Upgrade plates use this same native StaticShape factory and constructor-time
-- skin remapping as stock GELua plates. The PM upgrade owner registers the
-- instance's matching skin materials before requesting the actor.
function M.createUpgradePlateShape(car,part,path,skinTag,serial,state,materials)
  local id=tostring(part.name):gsub('[^%w_]','_')
  local owner='upgrade:'..part.name
  local materialPath=part.materials
  local staged
  if not skinMaterialsLoaded[owner] then
    local plateMaterials={}
    for name,def in pairs(materials) do
      if name:match('_carplate_base$') or name:match('_carpback_base$') then
        local nativeName='base_'..name:sub(1,-6)
        local nativeDef=deepcopy(def)
        nativeDef.name=nativeName
        nativeDef.mapTo=nativeName
        plateMaterials[nativeName]=nativeDef
      end
    end
    if not next(plateMaterials) then return nil,'upgrade plate materials missing for '..part.name end
    staged='/temp/envtraffic_upgrade_native_plate_'..id..'.json'
    jsonWriteFile(staged,plateMaterials,true)
    materialPath=staged
  end
  local variant={dae=path,skin='base='..skinTag,
    dataBlock='envtUpgradePlate_'..id..'_'..state..'_v1'}
  local materialConfig={paintMode='shared-staticshape-skin-v1',
    nativeMaterials=materialPath,nativePaintTargets={}}
  local name='envtUpgradePlate_'..id..'_'..state..'_'..
    tostring(car.id):gsub('[^%w_]','_')..'_'..serial
  local actor,err=constructNativeActor(car,materialConfig,variant,name,owner)
  if staged then FS:removeFile(staged) end
  if actor then actor:setHidden(true) end
  return actor,err
end
function M.releaseUpgradePlateShape(actor)
  if not actor then return end
  meshStateByActor[actor]=nil
  actor:delete()
end

-- A detached closure keeps its existing native plate actor. The fragment
-- follows this record, not its actor, because repainting replaces the actor.
function M.fragmentPlateRecord(car,id)
  for _,record in ipairs(car._nativePlateShapes or {}) do
    if not record.detached and (record.attachmentOverride or record.group.owner or record.group.id)==id then
      return record
    end
  end
end

function M.handoffFragmentPlate(record)
  local wanted=record.virtualState or
    (record.group.meshes.dam and #record.group.meshes.dam>0 and 'dam' or
      record.group.meshes.ok and 'ok' or 'base')
  for state,names in pairs(record.group.meshes) do
    for _,name in ipairs(names) do setHidden(record.actor,name,state~=wanted) end
  end
  record.state=wanted
  record.detached=true
  record.visible=not (record.adjustment and record.adjustment.hidden)
  record.actor:setHidden(not record.visible)
end

function M.resetFragmentPlates(car)
  for _,record in ipairs(car._nativePlateShapes or {}) do
    if record.detached then
      record.detached=nil
      record.actor:setHidden(true)
      record.visible=false
      record.state=nil
    end
  end
end

function M.presentPlateShapes(car,closureRenderer,bodyPos,x,y,z,bodyVisible,writer)
  local records=car and car._nativePlateShapes
  if not records then return end
  local shell=car._hybridDistanceShell or car._hybridParked
  for _,record in ipairs(records) do
    local bodyFrame=record.bodyFrame
    if not bodyFrame then bodyFrame={};record.bodyFrame=bodyFrame end
    bodyFrame.origin,bodyFrame.x,bodyFrame.y,bodyFrame.z=bodyPos,x,y,z
    if not record.detached then
    local group=record.group
    local wanted,pose,visible
    if record.virtual then
      wanted=record.virtualState
      visible=bodyVisible and not shell
    elseif (group.owner or group.id)=='body' then
      wanted='base'
      visible=bodyVisible and not shell
    else
      local part=closureRenderer.parts[group.owner or group.id]
      pose=part and part.attachmentFrame
      wanted=part and part.visible==part.objs.dam and 'dam' or 'ok'
      visible=not shell and pose~=nil and part.visible~=nil
        and not car._hybridUpgradeReplacements[group.owner or group.id]
    end
    local original=record.originalFrame
    if not original then original={};record.originalFrame=original end
    if pose then
      original.origin,original.x,original.y,original.z=pose.origin,pose.x,pose.y,pose.z
    else
      original.origin,original.x,original.y,original.z=bodyPos,x,y,z
    end
    local attached=record.attachmentOverride
    if attached then
      if attached=='Body' then
        pose=nil
        visible=bodyVisible and not shell
      else
        local parent=closureRenderer.parts[attached]
        pose=parent and parent.attachmentFrame
        visible=bodyVisible and not shell and pose~=nil and parent.visible~=nil
      end
      if not record.virtual and attached~=(group.owner or group.id) then
        wanted=group.meshes.ok and #group.meshes.ok>0 and 'ok' or 'base'
      end
    end
    visible=visible and group.meshes[wanted] and #group.meshes[wanted]>0
      and not (record.adjustment and record.adjustment.hidden) or false
    if visible then
      if record.state~=wanted then
        for state,names in pairs(group.meshes) do
          for _,mesh in ipairs(names) do setHidden(record.actor,mesh,state~=wanted) end
        end
        record.state=wanted
      end
      local origin,rx,ry,rz
      if pose then origin,rx,ry,rz=pose.origin,pose.x,pose.y,pose.z
      else origin,rx,ry,rz=bodyPos,x,y,z end
      local frame=record.attachmentFrame
      if not frame then frame={};record.attachmentFrame=frame end
      frame.origin,frame.x,frame.y,frame.z=origin,rx,ry,rz
      local correction=record.cosmeticRigidTransform
      local writeOrigin,wx,wy,wz=origin,rx,ry,rz
      if correction then
        local b,ax,ay,az=correction.bias,correction.x,correction.y,correction.z
        local scratch=record.cosmeticScratch
        if not scratch then
          scratch={pos={},x={},y={},z={}}
          record.cosmeticScratch=scratch
        end
        local shifted,xx,yy,zz=scratch.pos,scratch.x,scratch.y,scratch.z
        shifted.x=origin.x+rx.x*b[1]+ry.x*b[2]+rz.x*b[3]
        shifted.y=origin.y+rx.y*b[1]+ry.y*b[2]+rz.y*b[3]
        shifted.z=origin.z+rx.z*b[1]+ry.z*b[2]+rz.z*b[3]
        xx.x=rx.x*ax[1]+ry.x*ax[2]+rz.x*ax[3]
        xx.y=rx.y*ax[1]+ry.y*ax[2]+rz.y*ax[3]
        xx.z=rx.z*ax[1]+ry.z*ax[2]+rz.z*ax[3]
        yy.x=rx.x*ay[1]+ry.x*ay[2]+rz.x*ay[3]
        yy.y=rx.y*ay[1]+ry.y*ay[2]+rz.y*ay[3]
        yy.z=rx.z*ay[1]+ry.z*ay[2]+rz.z*ay[3]
        zz.x=rx.x*az[1]+ry.x*az[2]+rz.x*az[3]
        zz.y=rx.y*az[1]+ry.y*az[2]+rz.y*az[3]
        zz.z=rx.z*az[1]+ry.z*az[2]+rz.z*az[3]
        writeOrigin,wx,wy,wz=shifted,xx,yy,zz
      end
      local pendulum=record.pendulum
      local angle=pendulum and record.adjustment and record.adjustment.swing and pendulum.angle or 0
      if angle~=0 then
        local scratch=record.pendulumScratch
        if not scratch then
          scratch={pos={},y={},z={}}
          record.pendulumScratch=scratch
        end
        local sn,cs=math.sin(angle),math.cos(angle)
        local yy,zz=scratch.y,scratch.z
        yy.x=wy.x*cs+wz.x*sn
        yy.y=wy.y*cs+wz.y*sn
        yy.z=wy.z*cs+wz.z*sn
        zz.x=wz.x*cs-wy.x*sn
        zz.y=wz.y*cs-wy.y*sn
        zz.z=wz.z*cs-wy.z*sn
        -- Keep the plate's top edge at its unswung world position.
        local top=record.localPlateTop
        local scale=record.adjustment.scale
        local hy,hz=top[2]*scale[2],top[3]*scale[3]
        local shifted=scratch.pos
        shifted.x=writeOrigin.x+(wy.x-yy.x)*hy+(wz.x-zz.x)*hz
        shifted.y=writeOrigin.y+(wy.y-yy.y)*hy+(wz.y-zz.y)*hz
        shifted.z=writeOrigin.z+(wy.z-yy.z)*hy+(wz.z-zz.z)*hz
        writeOrigin,wy,wz=shifted,yy,zz
      end
      writer(record.actor,writeOrigin,wx,wy,wz)
    end
    if record.visible~=visible then
      record.actor:setHidden(not visible)
      record.visible=visible
    end
    end
  end
end

-- A visual-only siren transition uses the exact same native mesh state
-- cache as all other lamps. No material reload, actor recreation or physics.
function M.setEmergencyChannel(car,id,enabled)
  if not car or not car.nativeComponents then return false end
  local group=car._hybridEmergencyLamps and car._hybridEmergencyLamps[id]
  if not group then return false end
  car._emergencyStates=car._emergencyStates or {}
  car._emergencyStates[id]=enabled==true
  local wanted=enabled and 'on' or 'off'
  for _,rec in ipairs(group) do setLampGroup(car,rec,wanted) end
  return true
end
-- Existing StaticShape, event-driven visibility. Beyond 50m the same
-- actor supplies a static chassis and four baked, non-animating wheels.
function M.setDistanceShell(car,active)
  if not car.nativeComponents or car._hybridParked then return false end
  active=active==true
  if car._hybridDistanceShell==active then return false end
  car._hybridDistanceShell=active
  -- The one-frame spawn warmup deliberately exposes BOTH distance shell
  -- and damaged geometry, regardless of the active LOD. Restore afterwards.
  -- Fleet warmup must exercise the REAL distance-shell visibility path.
  -- Only the legacy manual one-frame material warmup intentionally pins
  -- both LOD/damage variants visible until the next render callback.
  if not (car._hybridRenderWarmup and car._hybridWarmupForceShell) then
    for _,mesh in ipairs(car.vehicleDef.hybrid.distanceShellMeshes) do
      setHidden(car.nativeComponents,mesh,not active)
    end
  end
  return true
end

-- Temporarily show intact + damaged parts for their material first draw.
-- By default the original manual warmup also displays the native shell.
-- The fleet switch warmup passes false to let setDistanceShell() turn the
-- shell on/off through precisely the normal runtime mesh-toggle routine.
function M.beginRenderWarmup(car,includeShell)
  if not car.nativeComponents or car._hybridRenderWarmup then return end
  car._hybridRenderWarmup=true
  car._hybridWarmupForceShell=includeShell~=false
  local actor=car.nativeComponents
  for _,pair in pairs(car.vehicleDef.hybrid.damageParts or {}) do
    for _,name in ipairs(pair.okObjects or {}) do setHidden(actor,name,false) end
    for _,name in ipairs(pair.damObjects or {}) do setHidden(actor,name,false) end
  end
  if car._hybridWarmupForceShell then
    for _,name in ipairs(car.vehicleDef.hybrid.distanceShellMeshes) do
      setHidden(actor,name,false)
    end
  end
end
function M.endRenderWarmup(car)
  if not car.nativeComponents or not car._hybridRenderWarmup then return end
  car._hybridRenderWarmup=false
  car._hybridWarmupForceShell=nil
  local actor=car.nativeComponents
  for id,pair in pairs(car.vehicleDef.hybrid.damageParts) do
    if not applyClosurePose(car,id) then
      local damaged=car._hybridDamage[id]==true
      local removed=panelHidden(car,id)
      for _,name in ipairs(pair.okObjects or {}) do setHidden(actor,name,removed or damaged) end
      for _,name in ipairs(pair.damObjects or {}) do setHidden(actor,name,removed or not damaged) end
    end
  end
  for _,name in ipairs(car.vehicleDef.hybrid.distanceShellMeshes) do
    setHidden(actor,name,not car._hybridDistanceShell)
  end
end

function M.update(car,night)
  if not car.nativeComponents or car._hybridParked then return end
  local braking,reverse,left,right,blink,fog=false,false,false,false,false,false
  if car.parkedStatus and not car.manualControlled then
    night=false
  else
    local signalsNear=car.manualControlled or car._presentationSignalNear~=false
    braking=signalsNear and car._brakeLightSignal==true
    reverse=car.ai and car.ai.reversing==true or false
    left,right,blink=signalsNear and car._indicatorLeft==true,
      signalsNear and car._indicatorRight==true,signalsNear and car._indicatorOn==true
    fog=car._fogLights==true
  end
  if car._hybridSentNight==night and car._hybridSentBrake==braking
      and car._hybridSentReverse==reverse and car._hybridSentLeft==left
      and car._hybridSentRight==right and car._hybridSentBlink==blink
      and car._hybridSentFogLights==fog then return end
  car._hybridSentNight,car._hybridSentBrake,car._hybridSentReverse=night,braking,reverse
  car._hybridSentLeft,car._hybridSentRight,car._hybridSentBlink=left,right,blink
  car._hybridSentFogLights=fog
  -- Grouped once at spawn; normal lighting never scans or evaluates sirens.
  for _,rec in ipairs(car._hybridStandardLamps) do
    setLampGroup(car,rec,stateFor(rec.role,night,braking,reverse,left,right,blink,fog))
  end
end
function M.clearExternalClosures(car)
  if not car or not car._hybridExternalClosures then return end
  local ids={}
  for id in pairs(car._hybridExternalClosures) do ids[#ids+1]=id end
  for _,id in ipairs(ids) do M.setClosureExternal(car,id,false) end
end
function M.show(car,visible)
  if not car.nativeComponents then return end
  -- Don't rely on the cached intent: an external extension can change the
  -- engine object's visibility. This only runs on visibility transitions.
  if car._hybridParked then visible=true end
  car.nativeComponents:setHidden(not visible)
  car._nativeVisible=visible
end
-- Non-hinged removable panels remain hidden while owned by debris.
function M.setPanelExternal(car,id,enabled)
  if not car or not car.nativeComponents then return false end
  local pair=car.vehicleDef.hybrid.damageParts[id]
  if not pair then return false end
  car._hybridExternalPanels=car._hybridExternalPanels or {}
  car._hybridExternalPanels[id]=enabled==true
  local hidden=panelHidden(car,id)
  local damaged=(car._hybridDamage or {})[id]==true
  for _,name in ipairs(pair.okObjects or {}) do setHidden(car.nativeComponents,name,hidden or damaged) end
  for _,name in ipairs(pair.damObjects or {}) do setHidden(car.nativeComponents,name,hidden or not damaged) end
  refreshAttachedLamps(car,id)
  return true
end
-- Authored exhaust_ok geometry lives in the native actor, not the PM chassis.
function M.setStockExhaustReplacement(car,enabled)
  if not car or not car.nativeComponents then return false end
  car._hybridStockExhaustReplaced=enabled==true
  for _,mesh in ipairs(car.vehicleDef.hybrid.stockExhaustMeshes or {}) do
    setHidden(car.nativeComponents,mesh,car._hybridStockExhaustReplaced or car._hybridStockExhaustPM)
  end
  return true
end
function M.setStockExhaustPM(car,enabled)
  if not car or not car.nativeComponents then return end
  car._hybridStockExhaustPM=enabled==true
  for _,mesh in ipairs(car.vehicleDef.hybrid.stockExhaustMeshes or {}) do
    setHidden(car.nativeComponents,mesh,car._hybridStockExhaustReplaced or car._hybridStockExhaustPM)
  end
end
-- Upgrade state and detached-panel state independently suppress the stock panel.
function M.setUpgradeReplacement(car,id,enabled)
  if not car or not car.nativeComponents then return false end
  local pair=car.vehicleDef.hybrid.damageParts[id]
  if not pair then return false end
  car._hybridUpgradeReplacements[id]=enabled==true
  if not applyClosurePose(car,id) then
    local hidden=panelHidden(car,id)
    local damaged=car._hybridDamage[id]==true
    for _,name in ipairs(pair.okObjects or {}) do setHidden(car.nativeComponents,name,hidden or damaged) end
    for _,name in ipairs(pair.damObjects or {}) do setHidden(car.nativeComponents,name,hidden or not damaged) end
  end
  refreshAttachedLamps(car,id)
  return true
end
function M.setDamage(car,id,damaged)
  if not car.nativeComponents then return false end
  local pair=car.vehicleDef.hybrid.damageParts[id]
  if not pair then return false end
  damaged=damaged==true
  if car._hybridDamage[id]==damaged then return true end
  car._hybridDamage[id]=damaged
  for _,rec in ipairs((car._hybridAttachedLamps or {})[id] or {}) do
    setLampGroup(car,rec,(car._hybridLampState or {})[rec] or 'off',true)
  end
  if not applyClosurePose(car,id) then
    local external=panelHidden(car,id)
    for _,part in ipairs(pair.okObjects or {}) do setHidden(car.nativeComponents,part,external or damaged) end
    for _,part in ipairs(pair.damObjects or {}) do setHidden(car.nativeComponents,part,external or not damaged) end
  end
  return true
end
-- Move the *existing* fifth object in front of the player and bypass every
-- mesh-visibility decision. This isolates shape/material loading from the
-- fleet/manual pose system without creating any additional scene object.
-- Intended only for a manual-car diagnostic; never called from hot paths.
local function revealEveryMesh(car)
  local actor=car.nativeComponents
  local h=car.vehicleDef.hybrid
  for _,name in ipairs(h.nativePartNames or {}) do setHidden(actor,name,false) end
  for _,name in ipairs(h.distanceShellMeshes or {}) do setHidden(actor,name,false) end
  for _,rec in ipairs(h.lamps or {}) do
    if rec.poseStates then
      for _,pose in ipairs(rec.poseStates) do
        for _,name in pairs(pose) do setHidden(actor,name,false) end
      end
    else
      for _,name in pairs(rec.states or {}) do setHidden(actor,name,false) end
    end
  end
  for _,pair in pairs(h.damageParts or {}) do
    for _,name in ipairs(pair.okObjects or {}) do setHidden(actor,name,false) end
    for _,name in ipairs(pair.damObjects or {}) do setHidden(actor,name,false) end
  end
  for _,group in pairs(h.extraGroups or {}) do
    for _,name in ipairs(group.objects or {}) do setHidden(actor,name,false) end
  end
end
local function restoreSelectedMeshes(car)
  local actor=car.nativeComponents
  local h=car.vehicleDef.hybrid
  for _,name in ipairs(h.stockExhaustMeshes or {}) do setHidden(actor,name,car._hybridStockExhaustReplaced or car._hybridStockExhaustPM) end
  for _,name in ipairs(h.distanceShellMeshes or {}) do
    setHidden(actor,name,not car._hybridDistanceShell)
  end
  for id,pair in pairs(h.damageParts or {}) do
    if not applyClosurePose(car,id) then
      local damaged=car._hybridDamage[id]==true
      local removed=panelHidden(car,id)
      for _,name in ipairs(pair.okObjects or {}) do setHidden(actor,name,removed or damaged) end
      for _,name in ipairs(pair.damObjects or {}) do setHidden(actor,name,removed or not damaged) end
    end
  end
  for id,group in pairs(h.extraGroups or {}) do
    local selected=car._hybridExtras[id]==true
    for _,name in ipairs(group.objects or {}) do setHidden(actor,name,not selected) end
  end
  local night=car._hybridSentNight==true
  local brake=car._hybridSentBrake==true
  local reverse=car._hybridSentReverse==true
  local left,right,blink=car._hybridSentLeft==true,car._hybridSentRight==true,car._hybridSentBlink==true
  local fog=car._hybridSentFogLights==true
  for _,rec in ipairs(h.lamps or {}) do
    setLampGroup(car,rec,stateFor(rec.role,night,brake,reverse,left,right,blink,fog),true)
  end
end
function M.parkForInspection(car,enabled)
  if not car or not car.nativeComponents then return false,'No manual native component actor' end
  if not enabled then
    car._hybridParked=false
    restoreSelectedMeshes(car)
    M.show(car,true)
    return true,'Normal mesh states restored; car pose updates resume'
  end
  local veh=be and be.getPlayerVehicle and be:getPlayerVehicle(0)
  if not veh then return false,'A BeamNG player vehicle is needed for the inspection position' end
  local pos=veh:getPosition()
  local dir=veh:getDirectionVector()
  local dx,dy=(dir and dir.x or 0),(dir and dir.y or 1)
  local length=math.sqrt(dx*dx+dy*dy)
  if length<0.00001 then dx,dy,length=0,1,1 end
  dx,dy=dx/length,dy/length
  car._hybridParked=true
  local x,y,z=pos.x+dx*12,pos.y+dy*12,pos.z+0.5
  -- Diagnostic: reset the complete transform, not only translation. The
  -- earlier park test preserved any bad quaternion written by setObjectBasis.
  -- The fixed mesh/actor remains one fifth object; this does not spawn a proxy.
  car.nativeComponents:setPosRot(x,y,z,0,0,0,1)
  car.nativeComponents:setPosition(vec3(x,y,z))
  if car.nativeComponents.setScale then
    car.nativeComponents:setScale(vec3(1,1,1))
  end
  car.nativeComponents:setHidden(false)
  car._nativeVisible=true
  revealEveryMesh(car)
  return true,'Native actor parked 12m ahead, identity rotation/scale, all component meshes revealed'
end

-- Diagnostic readback. Visible scene-tree registration alone is not proof
-- that an engine-side shape has imported successfully.
-- Read real engine object fields rather than reporting only the expected
-- metadata. Diagnostic only, never part of a presentation update.
local function tryRead(obj,method,...)
  if not obj or (type(obj)~='table' and type(obj)~='userdata') then return nil end
  if type(obj[method])~='function' then return nil end
  local ok,value=pcall(obj[method],obj,...)
  if not ok or value==nil then return nil end
  return tostring(value)
end
function M.debugStatus(car)
  local actor=car and car.nativeComponents
  if not actor then return {ok=false,reason='no native component actor'} end
  local db=actor.getDataBlock and actor:getDataBlock() or nil
  -- BeamNG bindings may return a numeric/string SimObject ID instead of a
  -- reflected datablock proxy. Resolve that ID before reading shapeFile.
  local dbObject=db
  if db and (type(db)=='number' or type(db)=='string') then
    dbObject=scenetree.findObject(tostring(db))
  end
  local dbName=tryRead(dbObject,'getName')
  local dbShapeFile=tryRead(dbObject,'getField','shapeFile',0)
    or tryRead(dbObject,'getFieldValue','shapeFile')
  local enginePos=tryRead(actor,'getPosition')
  local engineScale=tryRead(actor,'getScale')
  local engineTransform=tryRead(actor,'getTransform')
  local hidden=nil
  if actor.isHidden then hidden=actor:isHidden() end
  return {
    ok=true,
    actor=tryRead(actor,'getName') or ('envtNativeParts_'..tostring(car.vehicleDef.model):gsub('[^%w_]','_')..'_'..tostring(car.id):gsub('[^%w_]','_')),
    factoryMode='one-native-actor-per-car',
    nativePaletteKey=car._nativePaletteKey,
    nativePaletteVariant=car._nativePaletteVariant and car._nativePaletteVariant.dae,
    skinExpected=car._nativeSkin,
    skinRuntime=tryRead(actor,'getSkinName') or tryRead(actor,'getField','skin',0),
    colorChoice=car.paintColors,
    actorClass=tryRead(actor,'getClassName'),
    datablockExpected=car._nativePaletteVariant and car._nativePaletteVariant.dataBlock,
    datablockRuntime=db and tostring(db) or nil,
    datablockName=dbName,
    datablockShapeFile=dbShapeFile,
    revealRequested=car._nativeVisible==true,
    engineHidden=hidden,
    enginePosition=enginePos,
    engineScale=engineScale,
    engineTransform=engineTransform,
    parkedForInspection=car._hybridParked==true,
    distanceShellActive=car._hybridDistanceShell==true,
    distanceShellMeshCount=#(car.vehicleDef.hybrid.distanceShellMeshes or {}),
    renderWarmup=car._hybridRenderWarmup==true,
    parent=car.sceneFolder and car.sceneFolder.name,
    parentPath=car.sceneFolder and ('EnvTrafficPMVehicle/'..car.sceneFolder.name) or nil,
    sourceDae=car._nativePaletteVariant and car._nativePaletteVariant.dae,
    materials=car._nativePaletteVariant and car._nativePaletteVariant.materials,
  }
end

-- The owning manual/fleet visual list deletes the actual scene object.
-- This helper only discards per-car native references; the reusable datablock
-- is deliberately kept registered for future spawns and active fleet peers.
-- Runtime skins are reliable when bound during StaticShape construction.
-- Replace only the native actor, retaining the car's physics and all per-car
-- damage/closure/lamp state. Both actors coexist until the new one is ready.
function M.applyPaint(car,colors,finish,replaceOwnedActor)
  if not car or not car.nativeComponents then return false,'Native car visual is not initialized' end
  local h=car.vehicleDef.hybrid
  if h.nativePaintTargets and not next(h.nativePaintTargets) and not car.vehicleDef.paintJobs and
      #(h.nativeGlassMaterials or {})==0 then
    return false,'This model has no paintable material slots'
  end
  local plate=car.licensePlate and customSkins.hasPlate(h) and car.licensePlate or nil
  local variant,err,key=customSkins.ensure(car.vehicleDef.model,h,colors,finish,plate,
    car.paintJob,car.vehicleDef.paintJobs,car.glassTint,car.protectMotionBlur)
  if not variant then return false,err end
  if variant.skin==car._nativeSkin then
    car.paintColors=colors
    car.paintFinish=finish
    updateVirtualPlateMaterial(car)
    return true
  end
  local old=car.nativeComponents
  local nextSerial=(car._nativePaintRevision or 0)+1
  local name='envtNativeParts_'..tostring(car.vehicleDef.model):gsub('[^%w_]','_')..'_'..tostring(car.id):gsub('[^%w_]','_')..'_paint'..nextSerial
  local fresh,why=constructNativeActor(car,h,variant,name)
  if not fresh then customSkins.sweep();return false,why end
  local plateReplacements={}
  for _,record in ipairs(car._nativePlateShapes or {}) do
    if not record.generic then
    local name='envtPlate_'..tostring(record.group.id):gsub('[^%w_]','_')..'_'..
      tostring(car.id):gsub('[^%w_]','_')..'_paint'..nextSerial
    local plateVariant={dae=h.plateDae,skin=variant.skin,
      dataBlock='envtPlateOnly_'..tostring(car.vehicleDef.model):gsub('[^%w_]','_')..'_v1'}
    local actor,plateError=constructNativeActor(car,h,plateVariant,name)
    if not actor then
      for _,pair in ipairs(plateReplacements) do pair.new:delete();meshStateByActor[pair.new]=nil end
      fresh:delete();meshStateByActor[fresh]=nil;vloByActor[fresh]=nil;vloActiveByActor[fresh]=nil
      customSkins.sweep()
      return false,plateError
    end
    local platePos=record.actor:getPosition()
    local plateRot=record.actor:getRotation()
    actor:setPosRot(platePos.x,platePos.y,platePos.z,plateRot.x,plateRot.y,plateRot.z,plateRot.w)
    if record.adjustment then
      local scale=record.adjustment.scale
      actor:setScale(vec3(scale[1],scale[2],scale[3]))
    end
    for mesh,hidden in pairs(meshStateByActor[record.actor] or {}) do setHidden(actor,mesh,hidden) end
    actor:setHidden(true)
    plateReplacements[#plateReplacements+1]={old=record.actor,new=actor,record=record}
    end
  end
  -- Keep the old actor visible until the new one has the same pose and meshes.
  fresh:setHidden(true)
  vloByActor[fresh]=h.vloSet
  vloActiveByActor[fresh]=car._hybridVloOnly==true
  local pos=old:getPosition()
  local rot=old:getRotation()
  fresh:setPosRot(pos.x,pos.y,pos.z,rot.x,rot.y,rot.z,rot.w)
  for mesh,hidden in pairs(meshStateByActor[old] or {}) do
    setHidden(fresh,mesh,hidden)
  end
  if car._hybridVloOnly then
    for _,mesh in ipairs(h.nativeMeshNames) do
      if not h.vloSet[mesh] then fresh:setMeshHidden(mesh,true) end
    end
  end
  local done={}
  for _,pair in ipairs(plateReplacements) do
    if not replaceOwnedActor(pair.old,pair.new) then
      for _,swapped in ipairs(done) do replaceOwnedActor(swapped.new,swapped.old) end
      for _,pending in ipairs(plateReplacements) do
        pending.new:delete();meshStateByActor[pending.new]=nil
      end
      fresh:delete();meshStateByActor[fresh]=nil;vloByActor[fresh]=nil;vloActiveByActor[fresh]=nil
      customSkins.sweep()
      return false,'Native plate actor is absent from the car scene owner'
    end
    done[#done+1]=pair
  end
  if not replaceOwnedActor(old,fresh) then
    for _,pair in ipairs(done) do replaceOwnedActor(pair.new,pair.old) end
    for _,pair in ipairs(plateReplacements) do pair.new:delete();meshStateByActor[pair.new]=nil end
    fresh:delete();meshStateByActor[fresh]=nil;vloByActor[fresh]=nil;vloActiveByActor[fresh]=nil
    customSkins.sweep()
    return false,'Native actor is absent from the car scene owner'
  end
  for _,pair in ipairs(plateReplacements) do
    pair.new:setHidden(not pair.record.visible)
    pair.record.actor=pair.new
    pair.old:setHidden(true)
    pair.old:delete()
    meshStateByActor[pair.old]=nil
  end
  customSkins.acquire(key)
  car.nativeComponents=fresh
  articulatedByActor[fresh]=articulatedByActor[old]
  articulatedByActor[old]=nil
  fresh:setHidden(car._nativeVisible==false)
  old:setHidden(true)
  old:delete()
  meshStateByActor[old]=nil;vloByActor[old]=nil;vloActiveByActor[old]=nil
  customSkins.retire(car._customSkinKey)
  car._customSkinKey=key
  car._nativePaintRevision=nextSerial
  car._nativePaletteKey=require('envTraffic/catalog/nativePaintPalette').key(colors)
  car._nativePaletteVariant=variant
  car._nativeSkin=variant.skin
  car.paintColors=colors
  car.paintFinish=finish
  updateVirtualPlateMaterial(car)
  customSkins.sweep()
  return true
end
function M.setExtras(car,extras)
  if not car or not car.nativeComponents then return false,'No native car actor' end
  local groups=car.vehicleDef.hybrid.extraGroups or {}
  local selected={}
  for _,id in ipairs(extras) do
    if not groups[id] or selected[id] then return false,'Invalid extra group '..tostring(id) end
    selected[id]=true
  end
  -- Apply to both the current authoritative list and the native actor's mesh mask.
  local saved={}
  for i,id in ipairs(extras) do saved[i]=id end
  car.selectedExtras=saved
  for id,group in pairs(groups) do
    local visible=selected[id]==true
    car._hybridExtras[id]=visible
    for _,mesh in ipairs(group.objects) do setHidden(car.nativeComponents,mesh,not visible) end
  end
  return true
end
function M.release(car)
  if not car then return end
  customSkins.retire(car._customSkinKey)
  car._customSkinKey=nil
  if car.nativeComponents then
    articulatedByActor[car.nativeComponents]=nil
    meshStateByActor[car.nativeComponents]=nil
    vloByActor[car.nativeComponents]=nil
    vloActiveByActor[car.nativeComponents]=nil
  end
  car._hybridArticulatedMeshes=nil
  car._hybridParked=false
  car._hybridRenderWarmup=nil
  car._hybridWarmupForceShell=nil
  car._hybridDistanceShell=nil
  car._hybridVloOnly=nil
  car._emergencyStates=nil
  car._hybridEmergencyLamps=nil
  car._hybridStandardLamps=nil
  car._nativeVisible=nil
  car._nativePaletteKey=nil
  for _,record in ipairs(car._nativePlateShapes or {}) do meshStateByActor[record.actor]=nil end
  if car._virtualPlateFaceMaterial then
    local face=scenetree.findObject(car._virtualPlateFaceMaterial)
    if face then face:delete() end
    car._virtualPlateFaceMaterial=nil
    car._virtualPlateSkin=nil
  end
  car._nativePlateShapes=nil
  car._nativePlateBySide=nil
  car._nativePaletteVariant=nil
  car._nativeSkin=nil
  car._hybridClosureAngles=nil
  car._hybridClosurePoseIndex=nil
  car._hybridClosureErrors=nil
  car._hybridContinuousClosureAngles=nil
  car._hybridExternalClosures=nil
end
function M.sweepCustomSkins() customSkins.sweep() end

function M._installStartupTiming(C)
  C.wrap(M,'create','presentation.hybridNative.create',false)
  C.wrap(M,'release','presentation.hybridNative.release',false)
  C.wrap(M,'sweepCustomSkins','presentation.hybridNative.sweepCustomSkins',false)
  C.bind('presentation.hybridNative.constructNativeActor',constructNativeActor,function(f) constructNativeActor=f end,false,
    function(car,h,variant,name)
      return name..' db='..(scenetree.findObject(variant.dataBlock) and 'existing' or 'new')..' skin='..(variant.skin or '')
    end)
  C.bind('presentation.hybridNative.registerDatablock',registerDatablock,function(f) registerDatablock=f end,false)
  C.bind('presentation.hybridNative.directActor',directActor,function(f) directActor=f end,false)
  C.bind('direct.createObject',createStaticShape,function(f) createStaticShape=f end,false)
  C.bind('direct.setConstructorFields',setConstructorFields,function(f) setConstructorFields=f end,false)
  C.bind('direct.registerObject',registerStaticShape,function(f) registerStaticShape=f end,false)
  C.bind('presentation.hybridNative.validateDirectActor',validateDirectActor,function(f) validateDirectActor=f end,false)
  C.bind('presentation.hybridNative.benchmarkTorqueActor',benchmarkTorqueActor,function(f) benchmarkTorqueActor=f end,false)
  C.bind('presentation.hybridNative.ensureNativeMaterials',ensureNativeMaterials,function(f) ensureNativeMaterials=f end,false)
  C.bind('presentation.hybridNative.executeActorSource',executeActorSource,function(f) executeActorSource=f end,false)
  C.bind('presentation.hybridNative.validateNativeActor',validateNativeActor,function(f) validateNativeActor=f end,false)
  C.bind('presentation.hybridNative.attachNativeActor',attachNativeActor,function(f) attachNativeActor=f end,false)
  C.bind('presentation.hybridNative.nativeVariant',nativeVariant,function(f) nativeVariant=f end,false)
  C.bind('presentation.hybridNative.initClosureHinges',initClosureHinges,function(f) initClosureHinges=f end,false)
  C.bind('presentation.hybridNative.deleteActorScript',deleteActorScript,function(f) deleteActorScript=f end,false)
  C.bind('presentation.hybridNative.startup_writeFile',startup_writeFile,function(f) startup_writeFile=f end,false)
  C.bind('presentation.hybridNative.startup_readFile',startup_readFile,function(f) startup_readFile=f end,false)
  C.bind('presentation.hybridNative.startup_loadJsonMaterialsFile',startup_loadJsonMaterialsFile,function(f) startup_loadJsonMaterialsFile=f end,false)
  C.bind('presentation.hybridNative.startup_TorqueScriptLua_exec',startup_TorqueScriptLua_exec,function(f) startup_TorqueScriptLua_exec=f end,false)
end
return M
