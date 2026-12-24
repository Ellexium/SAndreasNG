-- EnvTraffic native GTA SA asset catalog. There is exactly one supported
-- VFS roots contain model/vehicle.json only; no manifest, donor, or JBeam discovery.
local M={}
local discovery=require('envTraffic/catalog/discovery')
local collisionFallback=require('envTraffic/catalog/collisionFallback')
local ROOT='/EnvTraffic_Vehicles/'
local storage=require('envTraffic/config/storage')
local emergencyLights=require('envTraffic/presentation/emergencyLights')
local wheelSizing=require('envTraffic/config/wheelSizing')
local wheelDimensions=require('envTraffic/catalog/wheelDimensions')
local handlingParser=require('envTraffic/physics/geRuntime')
local SETTINGS='/settings/envtraffic/envtraffic_vehicle_selection.json'
local SETTINGS_BACKUP='/settings/envtraffic/envtraffic_vehicle_selection.backup.json'
local entries,byPath,byModel,definitions={}, {}, {}, {}
local selectionRevision=0
local collisionPlans={}
-- Active cars own the full definitions; the index does not keep them alive.
local activeDefinitions=setmetatable({},{__mode='v'})
local excludedModels={}
local excludedModelsAutoIgnoreClassOverride={}
local autoExcludedModels={}
local function isExcluded(model)
  return excludedModels[model]==true and excludedModelsAutoIgnoreClassOverride[model]~=true
end
local enabledPacks={}
local packSelectionLoaded=false
local PACK_SETTINGS='envtraffic_vehicle_packs.json'
local function packEnabled(id)
  return enabledPacks[id]~=false
end
local function loadPacks()
  if packSelectionLoaded then return end
  packSelectionLoaded=true
  local data=storage.readSetting(PACK_SETTINGS,PACK_SETTINGS)
  if type(data)=='table' and type(data.disabledPacks)=='table' then
    for _,id in ipairs(data.disabledPacks) do
      if type(id)=='string' and id:match('^[%w_%-]+$') then enabledPacks[id]=false end
    end
  end
end
local function savePacks()
  local disabled={}
  for id,enabled in pairs(enabledPacks) do if enabled==false then disabled[#disabled+1]=id end end
  table.sort(disabled)
  storage.ensureSettings()
  return storage.writeSetting(PACK_SETTINGS,{version=1,disabledPacks=disabled})
end
local settingsError=nil
local scanned=false
local settingsLoaded=false
local lastError=nil
local failures={}
local cornerNames={'FL','RL','FR','RR'}

-- Vehicle display categories and names belong entirely to converter vehicle.json.
-- Category names and their order are discovered dynamically at catalog load.
local function cleanPath(path)
  path=tostring(path or ''):gsub('\\','/')
  if path=='' or path:sub(1,1)=='/' or path:find('..',1,true) or path:find('//',1,true) or path:find('[:%c]') then return nil end
  if not path:match('^[%w_%-%.%/ %(%)%[%]]+$') then return nil end
  return ROOT..path
end
local function fileExists(path)
  if FS and FS.fileExists then
    local ok,res=pcall(function() return FS:fileExists(path) end)
    if ok and res then return true end
  end
  if type(readFile)=='function' then return readFile(path)~=nil end
  return false
end
local function readJson(path)
  local ok,value=pcall(function() return jsonReadFile(path) end)
  return (ok and type(value)=='table') and value
end
-- The persistent exclusion registry is keyed by GTA model ID, independent of
-- the currently discovered vehicle folders and their VFS paths. A missing car
-- must never disappear from the user's exclusion list during a catalog refresh.
local function validModel(model)
  return type(model)=='string' and #model>0 and #model<=90
    and model:match('^[%w_%-]+$')~=nil
end
local function normalizeModel(model)
  if type(model)~='string' then return nil end
  model=model:lower():match('^%s*(.-)%s*$')
  return validModel(model) and model
end
local function legacyPathModel(path)
  if type(path)~='string' then return nil end
  local folder=path:gsub('\\','/'):match('^/EnvTraffic_Vehicles/([^/]+)/vehicle%.json$')
  local model=folder and (folder:match(' %(([%w_%-]+)%)$') or folder)
  return normalizeModel(model)
end
local function decodeSettings(data)
  if type(data)~='table' then return nil end
  local result={}
  if data.excludedModels~=nil then
    if type(data.excludedModels)~='table' then return nil end
    for _,model in ipairs(data.excludedModels) do
      model=normalizeModel(model)
      if model then result[model]=true end
    end
    -- Also accept keyed records from hand-edited files.
    for model,value in pairs(data.excludedModels) do
      if type(model)=='string' and value==true then
        model=normalizeModel(model)
        if model then result[model]=true end
      end
    end
  elseif type(data.enabled)=='table' then
    -- Migrate ALL exclusions, including those whose assets are absent.
    for path,value in pairs(data.enabled) do
      if value==false then
        local model=legacyPathModel(path)
        if model then result[model]=true end
      end
    end
  else
    return nil
  end
  local overrides={}
  local raw=data.excludedModelsAutoIgnoreClassOverride
  if raw~=nil then
    if type(raw)~='table' then return nil end
    for key,value in pairs(raw) do
      local model=normalizeModel(type(key)=='number' and value or (value==true and key or nil))
      if model then overrides[model]=true end
    end
  end
  return {excluded=result,overrides=overrides}
end
local function loadSettings()
  if settingsLoaded then return end
  settingsLoaded=true
  local data=storage.readSetting('envtraffic_vehicle_selection.json','envtraffic_vehicle_selection.json')
  local decoded=decodeSettings(data)
  if not decoded then
    decoded=decodeSettings(storage.readSetting('envtraffic_vehicle_selection.backup.json','envtraffic_vehicle_selection.backup.json'))
    if not decoded and fileExists(SETTINGS) then
      settingsError='Exclusion settings are unreadable; changes blocked to protect saved exclusions. Restore settings or its backup.'
      return
    end
    if not decoded and fileExists(SETTINGS_BACKUP) then
      settingsError='Exclusion settings backup is unreadable; changes blocked to protect saved exclusions.'
      return
    end
  end
  if decoded then
    excludedModels=decoded.excluded
    excludedModelsAutoIgnoreClassOverride=decoded.overrides
  end
end
local function saveSettings()
  if settingsError then return false,settingsError end
  if type(jsonWriteFile)~='function' then
    settingsError='BeamNG JSON writer unavailable; exclusions were not saved.'
    return false,settingsError
  end
  storage.ensureSettings()
  local names={}
  for model in pairs(excludedModels) do names[#names+1]=model end
  table.sort(names)
  local overrides={}
  for model in pairs(excludedModelsAutoIgnoreClassOverride) do overrides[#overrides+1]=model end
  table.sort(overrides)
  local payload={version=3,excludedModels=names,excludedModelsAutoIgnoreClassOverride=overrides}
  -- Keep a second copy, so a partial/corrupt primary file can be recovered.
  local okBackup,resBackup=pcall(jsonWriteFile,SETTINGS_BACKUP,payload,true)
  if not okBackup or resBackup==false then
    settingsError='Unable to save exclusion backup; exclusions were not saved.'
    return false,settingsError
  end
  local ok,res=pcall(jsonWriteFile,SETTINGS,payload,true)
  if not ok or res==false then
    settingsError='Unable to save vehicle exclusions; backup contains the latest list.'
    return false,settingsError
  end
  return true
end
local function changeExclusion(model,excluded)
  loadSettings()
  if settingsError then return false,settingsError end
  model=normalizeModel(model)
  if not model then return false,'Use the exact GTA model folder ID (letters, numbers, underscore or hyphen).' end
  if isExcluded(model)==excluded then return true end
  local previous=excludedModels[model]
  local previousOverride=excludedModelsAutoIgnoreClassOverride[model]
  if excluded then
    excludedModels[model]=true
    excludedModelsAutoIgnoreClassOverride[model]=nil
  elseif autoExcludedModels[model] then
    excludedModels[model]=true
    excludedModelsAutoIgnoreClassOverride[model]=true
  else
    excludedModels[model]=nil
    excludedModelsAutoIgnoreClassOverride[model]=nil
  end
  local ok,reason=saveSettings()
  if not ok then
    excludedModels[model]=previous
    excludedModelsAutoIgnoreClassOverride[model]=previousOverride
    return false,reason
  end
  local def=byModel[model]
  local entry=def and byPath[def.path]
  if entry then entry.enabled=not isExcluded(model) end
  selectionRevision=selectionRevision+1
  guihooks.trigger('EnvTrafficTrafficChanged')
  return true
end
local roadPolicy=require('envTraffic/traffic/roadPolicy')
local function descriptorCategory(desc)
  local ui=type(desc.ui)=='table' and desc.ui or {}
  local value=desc.category or desc.browseCategory or ui.category
  if type(value)=='string' and #value>0 and #value<=80
     and not value:find('[%c]') then return value end
  local ide=type(desc.ide)=='table' and desc.ide.values
  local originalClass=type(ide)=='table' and ide.vehicle_class
  if type(originalClass)=='string' and originalClass~='' and #originalClass<=60
      and originalClass:match('^[%w_%-]+$') then
    return 'IDE: '..originalClass -- unchanged vehicle-owned GTA class, not a fabricated taxonomy
  end
  return 'Uncategorized' -- Missing metadata is visible, not guessed from model ID.
end
local function center(raw)
  if type(raw)~='table' then return nil end
  local x,y,z=tonumber(raw[1]),tonumber(raw[2]),tonumber(raw[3])
  if not x or not y or not z or math.abs(x)>50 or math.abs(y)>50 or math.abs(z)>50 then return nil end
  return {x=x,y=y,z=z}
end
local nativePaintPalette=require('envTraffic/catalog/nativePaintPalette')
-- Converter metadata is an external boundary. Validate native lamp ownership once,
-- before a vehicle can build multiple records controlling the same mesh.
local function validateHybridLamps(lamps,model)
  local owners={}
  for i,rec in ipairs(lamps) do
    if type(rec)~='table' or type(rec.role)~='string' or type(rec.states)~='table' then
      return false,'Hybrid invalid lamp record '..i..' in '..model
    end
    local role,states=rec.role,rec.states
    local necessary=role=='nightlights' and 'tail'
      or ((role=='brake_left' or role=='brake_right' or role=='brake_spec_left'
        or role=='brake_spec_right') and 'brake')
      or ((role=='headlight_left' or role=='headlight_right'
        or role=='foglight_left' or role=='foglight_right' or role=='reverse'
        or role=='brake_indicator_left' or role=='brake_indicator_right'
        or role:find('indicator_',1,true)==1 or role:match('^siren_%d+$')) and 'on')
    if necessary and type(states[necessary])~='string' then
      return false,'Hybrid '..model..' lamp '..role..' missing '..necessary..' mesh; reconvert vehicle'
    end
    if (role=='brake_indicator_left' or role=='brake_indicator_right')
        and type(states.brake)~='string' then
      return false,'Hybrid '..model..' lamp '..role..' missing brake mesh; reconvert vehicle'
    end
    local groups=rec.poseStates or {states}
    if type(groups)~='table' then
      return false,'Hybrid invalid lamp poses for '..model..'/'..role
    end
    for _,group in ipairs(groups) do
      if type(group)~='table' then
        return false,'Hybrid invalid lamp pose for '..model..'/'..role
      end
      local withinPose={}
      for state,mesh in pairs(group) do
        if type(mesh)~='string' or mesh=='' then
          return false,'Hybrid invalid lamp mesh for '..model..'/'..role
        end
        local key=mesh:lower()
        if withinPose[key] then
          return false,'Hybrid '..model..' lamp '..role..' uses mesh '..mesh
            ..' for both '..withinPose[key]..' and '..state..'; reconvert vehicle'
        end
        withinPose[key]=state
        if owners[key] and owners[key]~=i then
          return false,'Hybrid '..model..' lamp mesh '..mesh..' has multiple owners ('
            ..lamps[owners[key]].role..', '..role..'); reconvert vehicle'
        end
        owners[key]=i
      end
    end
  end
  return true
end
local function loadCollision(folder,originDrop)
  local collisionRaw=nil
  do
    local source=cleanPath(folder..'/collision.json')
    local col=source and fileExists(source) and readJson(source) or nil
    if col and col.schemaVersion==1 and col.coordinateSpace=='GTA_SA_vehicle_local'
        and type(col.physical)=='table' and type(col.beamngTransform)=='table'
        and col.beamngTransform.appliedToData==false then
      collisionRaw=col
    end
  end
  local collision=nil
  if collisionRaw then
    local physical=collisionRaw.physical
    local tr=collisionRaw.beamngTransform
    local scale=tonumber(tr.scale)
    local sign=tr.axisSigns
    if scale and scale>0 and scale<=2 and type(sign)=='table'
        and sign[1]==-1 and sign[2]==-1 and sign[3]==1 then
      local spheres={}
      for _,src in ipairs(physical.spheres or {}) do
        local v=src.center
        local r=tonumber(src.radius)
        if type(v)=='table' and r and r>0.025 and r<15 and #spheres<96 then
          local x,y,z=tonumber(v[1]),tonumber(v[2]),tonumber(v[3])
          if x and y and z and math.abs(x)<40 and math.abs(y)<40 and math.abs(z)<40 then
            spheres[#spheres+1]={x*scale,y*scale,z*scale+originDrop,r*scale}
          end
        end
      end
      -- Small authored physical face mesh is retained for world supports.
      -- Face indices in the exported COL schema are ZERO based.
      local faces={}
      local mesh=physical.mesh
      if type(mesh)=='table' and type(mesh.vertices)=='table' then
        local vertices=mesh.vertices
        for _,face in ipairs(mesh.faces or {}) do
          if #faces>=128 then break end
          local indices=face.indices
          if type(indices)=='table' and #indices==3 then
            local a,b,c=vertices[(indices[1] or -1)+1],vertices[(indices[2] or -1)+1],vertices[(indices[3] or -1)+1]
            if type(a)=='table' and type(b)=='table' and type(c)=='table' then
              local ax,ay,az=tonumber(a[1]),tonumber(a[2]),tonumber(a[3])
              local bx,by,bz=tonumber(b[1]),tonumber(b[2]),tonumber(b[3])
              local cx,cy,cz=tonumber(c[1]),tonumber(c[2]),tonumber(c[3])
              if ax and ay and az and bx and by and bz and cx and cy and cz then
                faces[#faces+1]={ax*scale,ay*scale,az*scale+originDrop,
                                  bx*scale,by*scale,bz*scale+originDrop,
                                  cx*scale,cy*scale,cz*scale+originDrop}
              end
            end
          end
        end
      end
      if #spheres>0 then collision={spheres=spheres,faces=faces,source='rockstar_col'} end
    end
  end
  return collision
end
local function fromDescriptor(entry,desc)
  if not desc or desc.format~='EnvTrafficVehicle' or tostring(desc.id or '')~=entry.model then return nil,'descriptor ID or format mismatch' end
  local geom,w,ide=desc.geometry or {},desc.wheels or {},(desc.ide or {}).values or {}
  local rawBounds=geom.bounds or {}
  local lo,hi=center(rawBounds.minimum),center(rawBounds.maximum)
  if not lo or not hi or not (hi.x>lo.x and hi.y>lo.y and hi.z>lo.z) then return nil,'invalid converter geometry bounds' end
  local wc={}
  for i,name in ipairs(cornerNames) do
    wc[i]=center((w.centers or {})[name])
    if not wc[i] then return nil,'missing GTA wheel center: '..name end
  end
  local sizing,sizingError=wheelDimensions.resolve(w,ide,wheelSizing.get(),4)
  if not sizing then return nil,sizingError end
  local radius=sizing.front
  local width=tonumber(w.visualWidth) or radius*.65
  local handling=(desc.handling or {}).rawLine
  if type(handling)=='string' then handling=handling:match('^[^;#]*'):match('^%s*(.-)%s*$') end
  if type(handling)~='string' or handling=='' then return nil,'missing original GTA handling line' end
  local dae=cleanPath(entry.folder..'/'..tostring(geom.dae or ''))
  local materials=cleanPath(entry.folder..'/'..tostring(desc.materials or ''))
  if not dae or not materials or not fileExists(dae) or not fileExists(materials) then return nil,'DAE or materials.json missing from VFS' end
  -- Compiled hybrid geometry is an explicit asset contract. Invalid metadata is an error,
  -- NEVER a silent return to the legacy PM renderer.
  local hybrid=nil
  local h=geom.hybrid
  if h~=nil then
    if type(h)~='table' or tonumber(h.schemaVersion)~=6
        or type(h.compiledPM)~='table' or h.compiledPM.schemaVersion~=2
        or h.nativeAssetLayout~='vehicle-folder-v1'
        or h.nativeFactoryMode~='one-native-actor-per-car'
        or type(h.lamps)~='table' or type(h.damageParts)~='table'
        or (h.paintMode~='prebaked-native-palette-v1' and h.paintMode~='shared-staticshape-skin-v1')
        or type(h.nativePaletteVariants)~='table'
        or (h.nativeGlassMaterials~=nil and type(h.nativeGlassMaterials)~='table')
        or type(h.fixedPaintRGB)~='table'
        or type(h.rearRigidAxle)~='table' or h.rearRigidAxle.localAxis~='X'
        or type(h.distanceShellMeshes)~='table' or #h.distanceShellMeshes<5
        or h.distanceShellMeters~=50 then
      return nil,'Hybrid schema 6 / compiled PM schema 2 metadata invalid or outdated; reconvert '..entry.model
    end
    local lampsValid,lampsError=validateHybridLamps(h.lamps,entry.model)
    if not lampsValid then return nil,lampsError end
    -- Optional tandem rear axle is converter-owned data. Rhino's separate
    -- twelve-roadwheel contract below overrides the legacy visual-only layout.
    if h.middleAxle~=nil then
      local m=h.middleAxle
      local forward=type(m)=='table' and tonumber(m.forwardOffsetMeters) or nil
      if type(m)~='table' or m.left~='hyb_middle_lm' or m.right~='hyb_middle_rm'
          or not forward or (forward<=0 and ide.animations~='tank') or forward>7 then
        return nil,'Hybrid invalid optional middle axle metadata for '..entry.model
      end
    end
    if h.dualRearWheels~=nil and type(h.dualRearWheels)~='boolean' then
      return nil,'Hybrid invalid dualRearWheels flag for '..entry.model
    end
    if h.dualRearWheels and #h.distanceShellMeshes < (h.middleAxle and 11 or 7) then
      return nil,'Hybrid dually native meshes missing for '..entry.model..'; reconvert vehicle'
    end
    -- Legacy palettes use their own TSShape; new palettes share one DAE and
    -- StaticShapeData, with a per-instance skin applied before registration.
    local variants={}
    for key,rec in pairs(h.nativePaletteVariants) do
      if type(key)~='string' or not key:match('^%x%x%x%x%x%x_%x%x%x%x%x%x')
          or (not ({[13]=true,[20]=true,[27]=true})[#key])
          or key:find('[^%x_]')
          or type(rec)~='table' or type(rec.dataBlock)~='string'
          or not rec.dataBlock:match('^[%w_]+$') then
        return nil,'Hybrid invalid native palette manifest in '..entry.model
      end
      local normalized=key:lower()
      if variants[normalized] then return nil,'Hybrid duplicate palette key ignoring case in '..entry.model end
      variants[normalized]=rec
    end
    if next(variants)==nil then return nil,'Hybrid has no native palette variants: '..entry.model end
    -- Strict V6: all three native references are plain filenames in this
    -- same vehicle folder. Never allow /art/shapes, cross-vehicle paths or
    -- legacy absolute URLs; a bad conversion is an error, not a PM fallback.
    local function nativeRefPath(filename)
      filename=tostring(filename or '')
      if not filename:match('^[%w_%-%.]+$')
          or filename:find('..',1,true) then return nil end
      return cleanPath(entry.folder..'/'..filename)
    end
    local compiledPM=nativeRefPath(h.compiledPM.file)
    local components=nativeRefPath(h.componentsDae)
    local nativeMaterials=nativeRefPath(h.componentsMaterials)
    local plateDae=h.plateDae and nativeRefPath(h.plateDae)
    if h.plateDae then
      if not plateDae or not fileExists(plateDae) or type(h.plateGroups)~='table' or #h.plateGroups==0 then
        return nil,'Hybrid plate-only shape missing/invalid for '..entry.model..'; reconvert vehicle'
      end
      for _,group in ipairs(h.plateGroups) do
        local owner=group.owner or group.id
        if type(group.id)~='string' or type(group.meshes)~='table'
            or type(group.sourceParts)~='table'
            or (owner~='body' and not h.damageParts[owner]) then
          return nil,'Invalid native plate ownership for '..entry.model..'; reconvert vehicle'
        end
      end
    end
    for _,row in ipairs({{'compiled PM geometry',compiledPM},
                          {'components',components},{'component materials',nativeMaterials}}) do
      if not row[2] or not fileExists(row[2]) then
        return nil,'Compiled hybrid missing '..row[1]..' for '..entry.model..'; reconvert vehicle'
      end
    end
    local checkedVariants={}
    local sharedBlock=nil
    for key,rec in pairs(variants) do
      local function palettePath(filename)
        if type(filename)~='string' or not filename:match('^native_palette/[a-z0-9_%-%.]+$')
            or filename:find('..',1,true) then return nil end
        return cleanPath(entry.folder..'/'..filename)
      end
      local mats=palettePath(rec.materials)
      local dae,skin
      if h.paintMode=='shared-staticshape-skin-v1' then
        if rec.dae~=h.componentsDae then
          return nil,'Hybrid skin palette DAE differs from shared components for '..entry.model
        end
        skin=rec.skin
        if type(skin)~='string' or (skin~='' and skin~='base=c_'..key) then
          return nil,'Hybrid invalid skin identifier for '..entry.model..' '..key
        end
        if sharedBlock and sharedBlock~=rec.dataBlock then
          return nil,'Hybrid palette datablocks differ for '..entry.model
        end
        sharedBlock=rec.dataBlock
        dae=components
      else
        if rec.skin~=nil then return nil,'Unexpected legacy skin field: '..entry.model end
        dae=palettePath(rec.dae)
      end
      if not dae or not mats or not fileExists(dae) or not fileExists(mats) then
        return nil,'Hybrid missing native palette '..key..' in '..entry.model
      end
      checkedVariants[key]={dae=dae,materials=mats,dataBlock=rec.dataBlock,skin=skin}
    end
    -- A VLO is a separate opt-in native mesh family, never a normal component.
    local vloMeshes,vloSet={},{}
    for _,mesh in ipairs(h.vloMeshes or {}) do
      if type(mesh)~='string' or not mesh:lower():find('_vlo',1,true) or vloSet[mesh] then
        return nil,'Invalid or duplicate native VLO mesh for '..entry.model
      end
      vloSet[mesh]=true
      vloMeshes[#vloMeshes+1]=mesh
    end
    -- Build one complete native mesh mask per model at catalog load, not per car
    -- or render frame. Lamp variants are separate DAE meshes.
    local nativeMeshNames,knownMesh={},{}
    local function addMesh(name)
      if name and not knownMesh[name] then
        knownMesh[name]=true
        nativeMeshNames[#nativeMeshNames+1]=name
      end
    end
    for _,name in ipairs(h.nativePartNames or {}) do addMesh(name) end
    for _,name in ipairs(h.distanceShellMeshes) do addMesh(name) end
    for _,name in ipairs(h.stockExhaustMeshes or {}) do addMesh(name) end
    for _,lamp in ipairs(h.lamps) do
      for _,name in pairs(lamp.states or {}) do addMesh(name) end
      for _,pose in ipairs(lamp.poseStates or {}) do
        for _,name in pairs(pose) do addMesh(name) end
      end
    end
    for _,pair in pairs(h.damageParts) do
      for _,name in ipairs(pair.okObjects or {}) do addMesh(name) end
      for _,name in ipairs(pair.damObjects or {}) do addMesh(name) end
    end
    for _,hinge in pairs(h.closureHinges or h.doorHinges or {}) do
      for _,pose in ipairs(hinge.poses or {}) do
        for _,name in ipairs(pose.okObjects or {}) do addMesh(name) end
        for _,name in ipairs(pose.damObjects or {}) do addMesh(name) end
      end
    end
    for _,group in pairs(h.extraGroups or {}) do
      for _,name in ipairs(group.objects or {}) do addMesh(name) end
    end
    for _,name in ipairs(vloMeshes) do addMesh(name) end
    hybrid={compiledPM=compiledPM,nativeDae=components,
      plateDae=plateDae,plateGroups=h.plateGroups,
      nativeMaterials=nativeMaterials,sourceMaterials=materials,nativePaletteVariants=checkedVariants,
      nativePaintTargets=h.nativePaintTargets,nativePaintSlots=h.nativePaintSlots,
      nativeGlassMaterials=h.nativeGlassMaterials or {},
      lamps=h.lamps,damageParts=h.damageParts,closureHinges=h.closureHinges or h.doorHinges or {},extraGroups=h.extraGroups or {},
      stockExhaustMeshes=h.stockExhaustMeshes or {},
      distanceShellMeshes=h.distanceShellMeshes,distanceShellMeters=h.distanceShellMeters,
      vloMeshes=vloMeshes,vloSet=vloSet,nativeMeshNames=nativeMeshNames,
      fixedPaintRGB=h.fixedPaintRGB,nativePaintFinish=h.nativePaintFinish,
      paintMode=h.paintMode,middleAxle=h.middleAxle,dualRearWheels=h.dualRearWheels==true,schemaVersion=6,
      nativeAssetLayout=h.nativeAssetLayout,nativeFactoryMode=h.nativeFactoryMode}
  end
  -- Legacy converter versions baked extras into complete DAE alternatives.
  -- New single-DAE descriptors have one entry plus embedded extras metadata.
  -- Both formats remain supported and share the same body-PM presentation.
  local variants={}
  local declared=geom.variants
  if declared~=nil and type(declared)~='table' then return nil,'invalid geometry.variants list' end
  if type(declared)=='table' and #declared>0 then
    if #declared>3 then return nil,'converter geometry.variants exceeds the 3-DAE limit' end
    local seen={}
    local includesPrimary=false
    for index,v in ipairs(declared) do
      if type(v)~='table' then return nil,'invalid DAE variant entry '..index end
      local path=cleanPath(entry.folder..'/'..tostring(v.dae or ''))
      if not path or not fileExists(path) then return nil,'missing or unsafe DAE variant '..index..': '..tostring(v.dae) end
      if seen[path] then return nil,'duplicate DAE variant: '..tostring(v.dae) end
      seen[path]=true
      if path==dae then includesPrimary=true end
      local bare=nil
      if type(v.bareDae)=='string' and v.bareDae~='' then
        bare=cleanPath(entry.folder..'/'..v.bareDae)
        if not bare or not fileExists(bare) then bare=nil end -- optional visual feature, not a catalog blocker
      end
      variants[#variants+1]={dae=path,bareDae=bare,id=tonumber(v.id) or index,extras=v.extras}
    end
    if not includesPrimary then return nil,'geometry.dae is not listed in geometry.variants' end
  else
    variants[1]={dae=dae,id=1}
  end
  -- New single-DAE extras schema: the geometry manifest identifies every
  -- authored part. Combinations were resolved against GTA IDE Comprules by
  -- the converter, so GE does not maintain another interpretation of SA rules.
  local extraGeometry,extraCombinations=nil,nil
  if geom.extrasSchemaVersion~=nil then
    if tonumber(geom.extrasSchemaVersion)~=1 or type(geom.extras)~='table'
        or type(geom.extraCombinations)~='table' or #geom.extraCombinations==0 then
      return nil,'invalid unified extras metadata'
    end
    extraGeometry={}
    local owners={}
    for id,group in pairs(geom.extras) do
      if type(id)~='string' or not id:match('^extra[1-6]$')
          or type(group)~='table' or type(group.objects)~='table' or #group.objects==0 then
        return nil,'invalid extras group '..tostring(id)
      end
      local objects={}
      for _,name in ipairs(group.objects) do
        if type(name)~='string' or not name:match('^[%w_%-]+$') or owners[name:lower()] then
          return nil,'duplicate or invalid extra mesh name'
        end
        owners[name:lower()]=true
        objects[#objects+1]=name
      end
      extraGeometry[id]=objects
    end
    extraCombinations={}
    for _,combo in ipairs(geom.extraCombinations) do
      if type(combo)~='table' or #combo>2 then return nil,'invalid GTA extra combination' end
      local selected,seen={},{}
      for _,id in ipairs(combo) do
        if type(id)~='string' or not extraGeometry[id] or seen[id] then
          return nil,'GTA extra combination references nonexistent or duplicate group'
        end
        seen[id]=true
        selected[#selected+1]=id
      end
      extraCombinations[#extraCombinations+1]=selected
    end
  end
  -- Damage geometry is optional. An incomplete export must never prevent a
  -- fully converted older vehicle from loading, or affect traffic physics.
  local damage,damageError=nil,nil
  local manifest=geom.damage
  if type(manifest)=='table' and type(manifest.parts)=='table' and next(manifest.parts) then
    local embedded=manifest.embeddedInDae==true and tonumber(manifest.schemaVersion)==2
    local partPath=not embedded and type(manifest.partsDae)=='string' and cleanPath(entry.folder..'/'..manifest.partsDae) or nil
    if not embedded and (not partPath or not fileExists(partPath)) then
      damageError='missing geometry.damage.partsDae; update converter export'
    else
      damage={partsDae=partPath,embeddedInDae=embedded,parts={}}
      for id,record in pairs(manifest.parts) do
        if type(id)=='string' and id:match('^[%w_]+$') and type(record)=='table'
            and type(record.okObjects)=='table' and type(record.damObjects)=='table'
            and #record.okObjects>0 and #record.damObjects>0 then
          damage.parts[id]={okObjects=record.okObjects,damObjects=record.damObjects}
        end
      end
      if not next(damage.parts) then damage=nil;damageError='damage manifest has no usable parts' end
    end
  end
  local meanZ=0
  for i=1,4 do meanZ=meanZ+wc[i].z*.25 end
  -- Converter DAE vertices are baked (-X,-Y,+Z), but the live body actor
  -- publishes (-right,-forward,up). These inversions cancel: native GTA-local
  -- COL coordinates must be (+right,+forward,+up) in the physics state.
  -- Wheel metadata has its own existing contract; do not alter it here.
  -- Spawn state is at road +0.83m. Center wheel tread on the ground at rest.
  local originDrop=radius-meanZ-0.83
  if math.abs(sizing.front-sizing.rear)>1e-7 then
    -- Avoid spawning the taller axle below ground. Preserve original origin
    -- exactly for equal-radius vehicles, including all legacy descriptors.
    local highest=-math.huge
    for i=1,4 do highest=math.max(highest,sizing.radii[i]-wc[i].z) end
    originDrop=highest-0.83
  end
  local wheels={}
  for i,p in ipairs(wc) do wheels[i]={x=-p.x,y=-p.y,z=p.z+originDrop} end
  -- GTA SA Rhino model 432 uses six roadwheel contacts per side. The DFF
  -- supplies endpoint anchors, not all twelve contacts. Keep the first four
  -- conventional wheel indices intact for existing presentation/packet APIs;
  -- additional wheel indices are explicit, ordered middle roadwheels.
  local tankRoadwheels=nil
  if ide.animations=='tank' then
    tankRoadwheels={count=12,columns=6,source='GTA_SA_Rhino_DFF_endpoint_interpolation'}
    local fl,rl,fr,rr=wheels[1],wheels[2],wheels[3],wheels[4]
    -- first/last exist at 1-4; fill the four interior positions on each side
    -- at equal intervals, retaining side and ordering for skid-steer upgrades.
    for k=1,4 do
      local t=k/5
      wheels[#wheels+1]={x=fl.x+(rl.x-fl.x)*t,y=fl.y+(rl.y-fl.y)*t,z=fl.z+(rl.z-fl.z)*t}
      wheels[#wheels+1]={x=fr.x+(rr.x-fr.x)*t,y=fr.y+(rr.y-fr.y)*t,z=fr.z+(rr.z-fr.z)*t}
    end
  end
  local length=math.max(2.0,math.min(18,(hi.y-lo.y)+.18))
  local bodyWidth=math.max(1.2,math.min(4.8,(hi.x-lo.x)+.12))
  local ymin,ymax=-hi.y,-lo.y
  local rear=math.max(1,ymin<0 and -ymin or .5)
  local front=math.max(1,ymax>0 and ymax or .5)
  local tread=-math.huge
  for i,p in ipairs(wheels) do tread=math.max(tread,-p.z+(sizing.radii[i] or sizing.rear)) end
  local bottom=math.max(.25,math.min(.76,tread-.12))
  local top=math.max(.55,hi.z+originDrop+.06)
  local dims={halfWidth=bodyWidth*.5,frontExtent=math.max(1,math.min(12,front)),rearExtent=math.max(1,math.min(12,rear)),
    chassisBottomExtent=bottom,chassisTopExtent=top}
  local slots=desc.paintSlots or {1,2}
  local count=2
  for _,slot in ipairs(slots) do count=math.max(count,slot) end
  local colors=(desc.carcols or {}).colorChoices or {}
  local validColors={}
  for _,choice in ipairs(colors) do
    local rgb=choice.rgb
    if type(rgb)=='table' and type(rgb[1])=='table' then validColors[#validColors+1]=rgb end
  end
  if hybrid then
    local colorsError
    validColors,colorsError=nativePaintPalette.reconcile(validColors,hybrid.nativePaletteVariants,entry.model,count)
    if not validColors then return nil,colorsError end
    if colorsError then log('W','EnvTrafficCatalog',colorsError) end
  end
  local collision=desc.collision=='collision.json' and loadCollision(entry.folder,originDrop) or nil
  local siren,sirenError=nil,nil
  local sirenName=desc.siren
  if sirenName==nil and fileExists(ROOT..entry.folder..'/siren.json') then sirenName='siren.json' end
  if sirenName~=nil then
    if sirenName~='siren.json' then
      sirenError='Unsupported siren filename in vehicle.json'
    else
      local source=ROOT..entry.folder..'/siren.json'
      local data=fileExists(source) and readJson(source) or nil
      if not data then sirenError='Missing or unreadable siren.json'
      else siren,sirenError=emergencyLights.validate(data,hybrid) end
    end
  end
  local paintJobs=nil
  if type(desc.paintJobs)=='table' then
    local meta=desc.paintJobs
    local targets={}
    for _,source in ipairs(meta.targets or {}) do
      local path=cleanPath(entry.folder..'/'..source)
      if not path then return nil,'Invalid paintjob remap target' end
      targets[#targets+1]=path
    end
    local options={}
    for _,option in ipairs(meta.options or {}) do
      local path=cleanPath(entry.folder..'/'..tostring(option.texture or ''))
      if not path or not fileExists(path) then
        return nil,'Missing paintjob texture: '..tostring(option.texture)
      end
      local id=tonumber(option.id)
      if not id or id<1 or id>4 then return nil,'Invalid paintjob index' end
      options[#options+1]={id=id,label='Paintjob '..id,texture=path}
    end
    if #targets>0 and #options>0 then paintJobs={targets=targets,options=options} end
  end
  return {
    paintJobs=paintJobs,
    path=entry.path,model=entry.model,name=entry.name,collision=collision,dummies=desc.dummies,sourceEffects=desc.sourceEffects,siren=siren,sirenError=sirenError,
    dae=dae,daeVariants=variants,hybrid=hybrid,damage=damage,damageError=damageError,extraGeometry=extraGeometry,extraCombinations=extraCombinations,materials=materials,handlingLine=handling,handlingValues=(desc.handling or {}).values,
    ide=ide,paintSlots=slots,category=entry.category,roadClass=roadPolicy.classify(entry.model,desc,entry.category,dims.halfWidth),colorChoices=validColors,lighting=desc.lighting,headlights=desc.headlights,audio=desc.audio,audioSFX=desc.audioSFX,saEngineProfile=desc.saEngineProfile,
    wheels=wheels,radii=(function()
      local rr={};for i=1,#wheels do rr[i]=sizing.radii[i] or sizing.rear end;return rr
    end)(),wheelWidths={width,width,width,width},
    wheelSizing={mode=sizing.mode,front=sizing.front,rear=sizing.rear,
      ideFront=sizing.ideFront,ideRear=sizing.ideRear,visualRatio=sizing.visualRatio,
      hasIde=sizing.hasIde,original=sizing.original},
    tankRoadwheels=tankRoadwheels,
    radius=radius,originDrop=originDrop,halfWidth=dims.halfWidth,frontExtent=dims.frontExtent,rearExtent=dims.rearExtent,
    lineupHalfDepth=math.max(math.abs(lo.y),math.abs(hi.y)),
    chassisBottomExtent=bottom,chassisTopExtent=top,halfHeight=math.max(.7,math.abs(lo.z+originDrop),math.abs(hi.z+originDrop))+.2,
    wheelbase=tonumber(w.wheelbase) or math.abs(wheels[1].y-wheels[2].y),
    frontTrack=tonumber(w.frontTrack) or math.abs(wheels[1].x-wheels[3].x),
    rearTrack=tonumber(w.rearTrack) or math.abs(wheels[2].x-wheels[4].x),
  }
end
function M.refresh()
  loadSettings()
  loadPacks()
  entries,byPath,byModel,definitions,failures={},{},{},{},{}
  lastError=nil
  scanned=true
  collisionPlans={}
  activeDefinitions=setmetatable({},{__mode='v'})
  local collisionRows={}
  autoExcludedModels={}
  local autoAdded=0
  local found=discovery.refresh(function(row,desc)
    local id,path=row.model,row.path
    local ide=(desc.ide or {}).values or {}
    local model=normalizeModel(id)
    local ignore=type(ide.vehicle_class)=='string' and ide.vehicle_class:lower():match('^%s*(.-)%s*$')=='ignore'
    local handling=not ignore and handlingParser.parseHandlingLine((desc.handling or {}).rawLine)
    if model and (ignore or (handling and handlingParser.hasRearWheelSteering(handling.handlingFlags))) then
      autoExcludedModels[model]=true
      if excludedModels[model]~=true then
        excludedModels[model]=true
        autoAdded=autoAdded+1
      end
    end
    local entry={path=path,model=id,folder=row.folder,name=(type(desc.displayName)=='string' and desc.displayName~='' and desc.displayName) or id,
      category=descriptorCategory(desc),ideClass=ide.vehicle_class or ide.vehicle_type or '-',
      type=ide.vehicle_type or '-',handlingId=ide.handling_id or id,
      frequency=tonumber(ide.frequency) or 0,
      preview=desc.preview,packId=desc.packId or 'vanilla',packName=desc.packName or 'Vanilla Pack',sourceModel=desc.sourceModel or id,
      enabled=not isExcluded(model)}
    -- A malformed descriptor must reject only its own model, never abort the
    -- complete catalog refresh. Per-model errors are UI-visible.
    local success,def,err=pcall(fromDescriptor,entry,desc)
    if not success then err='Descriptor validation crashed: '..tostring(def);def=nil end
    if def then
      definitions[path]=def;byPath[path]=entry;byModel[id]=def;entries[#entries+1]=entry
      local bounds=desc.geometry.bounds
      local lo,hi=bounds.minimum,bounds.maximum
      def.visualBounds={-tonumber(hi[1]),-tonumber(hi[2]),tonumber(lo[3])+def.originDrop,
        -tonumber(lo[1]),-tonumber(lo[2]),tonumber(hi[3])+def.originDrop}
      collisionRows[#collisionRows+1]={def=def,authored=def.collision~=nil,bounds=def.visualBounds}
      def.collision=nil
    else failures[id]=err end
  end)
  if autoAdded>0 then
    local ok,reason=saveSettings()
    if not ok then log('E','EnvTrafficCatalog','Automatic traffic exclusions active in memory but not saved: '..tostring(reason))
    else log('I','EnvTrafficCatalog','Added '..autoAdded..' ignore-class or rear-steering models to traffic exclusions') end
  end
  collisionPlans=collisionFallback.plan(collisionRows)
  for path,why in pairs(found.errors) do failures[path]=why end
  if #found.cars==0 then
    lastError=found.errors[ROOT] or
      'No car vehicle.json descriptors found under /EnvTraffic_Vehicles/<model>/vehicle.json. Place the EnvTraffic_Vehicles folder inside your assets ZIP or unpacked mod.'
  end
  table.sort(entries,function(a,b)
    if a.category~=b.category then
      if a.category=='Uncategorized' then return false end
      if b.category=='Uncategorized' then return true end
      return a.category:lower()<b.category:lower()
    end
    return a.name:lower()<b.name:lower()
  end)
  if #entries==0 and not lastError then lastError='No valid car vehicle.json descriptors found in /EnvTraffic_Vehicles/' end
  selectionRevision=selectionRevision+1
  guihooks.trigger('EnvTrafficTrafficChanged')
  return #entries
end
function M.ensureScanned() if not scanned then M.refresh() end end
function M.selectionRevision()
  M.ensureScanned()
  return selectionRevision
end
function M.getEntryList()
  M.ensureScanned()
  local out={}
  for _,v in ipairs(entries) do
    local profile=definitions[v.path] and definitions[v.path].roadClass or {}
    out[#out+1]={path=v.path,model=v.model,folder=v.folder,name=v.name,enabled=v.enabled,category=v.category,
      classificationSize=profile.size or '',classificationBig=profile.big==true,
      classificationMissing=profile.metadataMissing==true,
      classificationSizeSource=profile.sizeSource or 'not found',
      ideClass=v.ideClass,type=v.type,handlingId=v.handlingId,frequency=v.frequency,
      preview=v.preview,packId=v.packId,packName=v.packName,sourceModel=v.sourceModel,packEnabled=packEnabled(v.packId)}
  end
  return out
end
function M.getPackList()
  M.ensureScanned()
  loadPacks()
  local packs={}
  for _,e in ipairs(entries) do
    local group=packs[e.packId]
    if not group then
      group={id=e.packId,name=e.packName,enabled=packEnabled(e.packId),count=0}
      packs[e.packId]=group
    end
    group.count=group.count+1
  end
  local rows={}
  for _,group in pairs(packs) do rows[#rows+1]=group end
  table.sort(rows,function(a,b) return a.name:lower()<b.name:lower() end)
  return rows
end
function M.setPackEnabled(id,enabled)
  M.ensureScanned()
  loadPacks()
  local known=false
  for _,e in ipairs(entries) do if e.packId==id then known=true;break end end
  if not known then return false,'Unknown vehicle pack: '..tostring(id) end
  local prior=enabledPacks[id]
  if enabled then enabledPacks[id]=nil else enabledPacks[id]=false end
  local ok,reason=savePacks()
  if not ok then enabledPacks[id]=prior; return false,tostring(reason) end
  selectionRevision=selectionRevision+1
  guihooks.trigger('EnvTrafficTrafficChanged')
  return true
end
function M.selectedEntries(onlyPath)
  M.ensureScanned()
  if onlyPath then
    local entry=byPath[onlyPath]
    return entry and {entry} or {}
  end
  local out={}
  for _,e in ipairs(entries) do if e.enabled and packEnabled(e.packId) then out[#out+1]=e end end
  return out
end
function M.resolve(entry)
  M.ensureScanned()
  if not entry or type(entry.path)~='string' or not byPath[entry.path] then return nil,'not in discovered EnvTraffic_Vehicles descriptors' end
  return definitions[entry.path]
end
function M.resolveForSpawn(entry)
  local base,err=M.resolve(entry)
  if not base then return nil,err end
  return M.forSpawn(base)
end
function M.forSpawn(base)
  local cached=activeDefinitions[base]
  if cached then return cached end
  local def={}
  for k,v in pairs(base) do def[k]=v end
  if base.hybrid then
    local raw=readJson(base.path)
    if not raw or raw.id~=base.model or raw.format~='EnvTrafficVehicle' then
      return nil,'Descriptor changed or unreadable: '..base.path..'; refresh catalog'
    end
    local h=raw.geometry and raw.geometry.hybrid
    if not h then return nil,'Hybrid descriptor changed: '..base.path end
    local hybrid={}
    for k,v in pairs(base.hybrid) do hybrid[k]=v end
    hybrid.damageSensors=h.damageSensors
    def.hybrid=hybrid
  end
  local plan=collisionPlans[base]
  if not plan then return nil,'Vehicle collision plan is stale: '..base.model..'; refresh catalog' end
  local col
  if plan.donor or plan.target.authored then
    local source=plan.donor or plan.target
    local folder=byPath[source.def.path].folder
    col=loadCollision(folder,source.def.originDrop)
    if not col then return nil,'Physical collision changed: '..source.def.model..'; refresh catalog' end
  end
  if plan.target.authored then
    def.collision=col
  else
    local fitted,reason=collisionFallback.adapt(plan,col)
    if not fitted then return nil,reason end
    def.collision=fitted
  end
  activeDefinitions[base]=def
  return def
end
-- The converter resolves IDE Comprules into legal combinations; never allow
-- arbitrary independently checked extras to create invalid GTA combinations.
function M.extraChoices(def)
  local out={}
  if not def or not def.extraCombinations or not def.extraGeometry or not next(def.extraGeometry) then return out end
  for _,combo in ipairs(def.extraCombinations) do
    local ids={}
    for i,id in ipairs(combo) do ids[i]=id end
    local key=table.concat(ids,'+')
    local label=#ids==0 and 'No Extras' or ('Setup: '..table.concat(ids,' + '))
    out[#out+1]={key=key,label=label,extras=ids}
  end
  if #out==0 then error('No valid selectable extras for '..def.model) end
  return out
end
-- Select the legacy DAE variant, if any, plus unified GTA extras at spawn.
-- The choice is immutable for that instance until explicitly changed by its owner.
function M.pickDae(def,requestedVariant,requestedExtras)
  if type(def)~='table' then return nil,nil,0 end
  local variants=def.daeVariants
  local index=1
  local dae,id=def.dae,1
  if type(variants)=='table' and #variants>0 then
    if requestedVariant~=nil then
      index=nil
      for i,variant in ipairs(variants) do
        if variant.id==requestedVariant then index=i;break end
      end
      assert(index,'Saved GTA geometry variant is no longer available')
    else
      index=math.random(#variants)
    end
    dae,id=variants[index].dae,variants[index].id
  elseif requestedVariant~=nil then
    assert(requestedVariant==1,'Saved GTA geometry variant is unavailable')
  end
  local extras
  local choices=M.extraChoices(def)
  if #choices>0 then
    if requestedExtras~=nil then
      for _,choice in ipairs(choices) do
        if choice.key==requestedExtras then extras=choice.extras;break end
      end
      assert(extras,'Saved GTA extras combination is no longer available')
    else
      extras=choices[math.random(#choices)].extras
    end
  elseif requestedExtras~=nil then
    assert(requestedExtras=='','This car does not support the saved GTA extras')
  end
  return dae,id,index,extras
end
function M.getDefinitionByPath(path)
  M.ensureScanned()
  return definitions[path]
end
function M.getDefinition(model)
  M.ensureScanned()
  return byModel[model]
end
-- Native selection is explicit, independent of automatic traffic exclusions.
function M.nativeConfigPath(kind,model,packId)
  M.ensureScanned()
  if kind=='car' then
    local def=byModel[model]
    if not def then return nil,'catalog_model_missing' end
    if byPath[def.path].packId~=packId then return nil,'catalog_pack_mismatch' end
    return def.path
  end
  local row=discovery[kind](model)
  if not row then return nil,'catalog_model_missing' end
  if (row.descriptor.packId or 'vanilla')~=packId then return nil,'catalog_pack_mismatch' end
  return row.path
end
function M.getVehicleMetadata(kind,model)
  if kind=='car' then
    local def=M.getDefinition(model)
    return def,def and def.name or model
  end
  local row=discovery[kind](model)
  local def=row and row.descriptor
  return def,def and def.displayName or model
end
function M.setEnabled(path,enabled)
  M.ensureScanned()
  local entry=byPath[path]
  if not entry then return false,'Vehicle is not in the current catalog.' end
  -- An individual checked box is the explicit way to clear an exclusion.
  return changeExclusion(entry.model,enabled~=true)
end
function M.selectAll(enabled)
  M.ensureScanned()
  loadSettings()
  if settingsError then return false,settingsError end
  if enabled then
    -- Bulk enable never clears explicit exclusions. Only a particular car's
    -- checkbox or the exclusion manager can do that.
    return true
  end
  local prior,priorOverrides={},{}
  for model in pairs(excludedModels) do prior[model]=true end
  for model in pairs(excludedModelsAutoIgnoreClassOverride) do priorOverrides[model]=true end
  for _,entry in ipairs(entries) do
    local model=normalizeModel(entry.model)
    excludedModels[model]=true
    excludedModelsAutoIgnoreClassOverride[model]=nil
  end
  local ok,reason=saveSettings()
  if not ok then
    excludedModels=prior
    excludedModelsAutoIgnoreClassOverride=priorOverrides
    return false,reason
  end
  for _,entry in ipairs(entries) do entry.enabled=false end
  selectionRevision=selectionRevision+1
  guihooks.trigger('EnvTrafficTrafficChanged')
  return true
end
function M.getExcludedModels()
  M.ensureScanned()
  local out={}
  for model in pairs(excludedModels) do
    local present=byModel[model]~=nil
    if isExcluded(model) then out[#out+1]={model=model,installed=present} end
  end
  table.sort(out,function(a,b) return a.model<b.model end)
  return out
end
function M.excludeModel(model)
  M.ensureScanned()
  return changeExclusion(model,true)
end
function M.removeExclusion(model)
  M.ensureScanned()
  return changeExclusion(model,false)
end
function M.getExclusionSettingsError()
  loadSettings()
  return settingsError
end
-- On-demand VFS diagnosis for models absent even from the rejected list.
-- Never run this probe during simulation or per-frame UI rendering.
function M.probeModel(model)
  M.ensureScanned()
  model=tostring(model or ''):lower():gsub('^%s+',''):gsub('%s+$','')
  if not model:match('^[%w_%-]+$') or #model>90 then
    return 'Invalid model ID: use the exact lowercase vehicle folder name.'
  end
  local path=byModel[model] and byModel[model].path or ROOT..model..'/vehicle.json'
  if byModel[model] then
    return model..': accepted by catalog ('..path..').'
  end
  if failures[model] then
    return model..': rejected: '..tostring(failures[model])
  end
  if failures[path] then
    return model..': rejected: '..tostring(failures[path])
  end
  if not fileExists(path) then
    return model..': '..path..' is not visible in BeamNG VFS. Check the installed asset ZIP root and whether the model folder exists.'
  end
  local desc=readJson(path)
  if not desc then
    return model..': '..path..' exists, but vehicle.json could not be parsed.'
  end
  if desc.format~='EnvTrafficVehicle' or desc.id~=model then
    return model..': descriptor format/ID mismatch at '..path..' (format='..tostring(desc.format)..', id='..tostring(desc.id)..').'
  end
  return model..': vehicle.json is readable, but discovery did not index it. Verify the VFS mount, duplicate model folders in active mods and reload the catalog.'
end
function M.getStatus()
  M.ensureScanned()
  local enabled=0
  for _,e in ipairs(entries) do if e.enabled then enabled=enabled+1 end end
  local failed=0;for _ in pairs(failures) do failed=failed+1 end
  local exclusions=0
  for model in pairs(excludedModels) do if isExcluded(model) then exclusions=exclusions+1 end end
  return {found=#entries,enabled=enabled,models=#entries,error=lastError,failed=failed,
    failures=failures,root=ROOT,excluded=exclusions,exclusionSettingsError=settingsError}
end

function M._installStartupTiming(C)
  C.wrap(M,'refresh','catalog.catalog.refresh',false)
  C.wrap(M,'ensureScanned','catalog.catalog.ensureScanned',false)
  C.bind('catalog.catalog.fileExists',fileExists,function(f) fileExists=f end)
  C.wrap(M,'resolve','catalog.catalog.resolve',false)
  C.wrap(M,'resolveForSpawn','catalog.catalog.resolveForSpawn',false)
  C.wrap(M,'forSpawn','catalog.catalog.forSpawn',false)
  C.wrap(M,'pickDae','catalog.catalog.pickDae',false)
  C.wrap(M,'selectedEntries','catalog.catalog.selectedEntries',false)
  C.bind('catalog.catalog.readJson',readJson,function(f) readJson=f end,false)
  C.bind('catalog.catalog.loadCollision',loadCollision,function(f) loadCollision=f end,false)
  C.bind('catalog.catalog.fromDescriptor',fromDescriptor,function(f) fromDescriptor=f end,false)
end
return M
