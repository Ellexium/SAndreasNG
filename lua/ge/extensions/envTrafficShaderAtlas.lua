local M={dependencies={'core_camera','core_gamestate'}}
local TAG='EnvTraffic.ShaderAtlas'
local revision=1
local markerPath='/temp/shaders/envtraffic_atlas.json'
local cachePath='/temp/shaders/shaders.d3d12.db'
local state,reason='pending','not_checked'
local persistent=true
local mesh,materials,timer,frames
local baselineBytes=0
local minimumSeconds,minimumFrames,timeoutSeconds=0.5,8,30
local distance=2
local scale=distance/15

local function profiles()
  local atlasRoot = '/art/envTraffic/shaderAtlas/'
  local atlasBase = {
    dynamicCubemap='1', doubleSided='0', activeLayers='1', translucent='0',
    translucentBlendOp='None', translucentRecvShadows='0', castShadows='1',
    alphaTest='0', baseColorFactor='0.7 0.7 0.7 1', metallicFactor='0',
    roughnessFactor='0.8', clearCoatFactor='0', opacityFactor='1', subSurface='0'
  }
  local function atlasProfile(label, fields, subsurface)
    local values = {}
    for field,value in pairs(atlasBase) do values[field] = value end
    for field,value in pairs(fields) do values[field] = value end
    local names = {}
    for field in pairs(values) do names[#names+1] = field end
    table.sort(names)
    local ordered = {}
    for _,field in ipairs(names) do ordered[#ordered+1] = {field, values[field]} end
    return {label=label, fields=ordered, subsurface=subsurface}
  end
  local colorMap = atlasRoot..'albedo.color.png'
  local normalMap = atlasRoot..'normal.normal.png'
  local roughnessMap = atlasRoot..'roughness.data.png'
  local opacityMap = atlasRoot..'opacity.data.png'
  local detailMap = atlasRoot..'detail.normal.png'
  local paletteMap = atlasRoot..'palette.color.png'
  local emissiveMap = atlasRoot..'emissive.color.png'
  local atlasProfiles = {
    atlasProfile('Opaque solid', {}),
    atlasProfile('Textured PBR', {baseColorMap=colorMap, normalMap=normalMap, roughnessMap=roughnessMap}),
    atlasProfile('Standalone body paint', {baseColorFactor='0.42745098039215684 0.47843137254901963 0.5333333333333333 1',
      metallicFactor='0.24', roughnessFactor='0.28', clearCoatFactor='0.93', clearCoatRoughnessFactor='0.085',
      detailNormalMap=detailMap, detailNormalMapStrength='0.18', detailScale='128 64', normalDetailMapUseUV='1', colorPaletteMapUseUV='0'}),
    atlasProfile('Glass', {baseColorMap=colorMap, normalMap=normalMap, roughnessMap=roughnessMap,
      baseColorFactor='1 1 1 1', translucent='1', translucentBlendOp='PreMulAlpha', translucentRecvShadows='1',
      castShadows='0', opacityFactor='0.5019607843137255'}),
    atlasProfile('Alpha cutout', {baseColorMap=colorMap, opacityMap=opacityMap, alphaTest='1', alphaRef='20'}),
    atlasProfile('Illuminated lamp', {baseColorMap=colorMap, emissiveMap=emissiveMap, emissiveFactor='1 1 1',
      emissiveIntensityNits='10000', translucent='1', translucentBlendOp='None', alphaRef='0',
      clearCoatFactor='0.4', clearCoatRoughnessFactor='0.03'}),
    atlasProfile('Subsurface body', {metallicFactor='0.24', roughnessFactor='0.28', clearCoatFactor='0.93',
      clearCoatRoughnessFactor='0.085', detailNormalMap=detailMap, detailNormalMapStrength='0.18',
      detailScale='128 64', normalDetailMapUseUV='1'}, true),
    atlasProfile('Subsurface alpha cutout', {baseColorMap=colorMap, opacityMap=opacityMap, alphaTest='1', alphaRef='20'}, true),
    atlasProfile('Matte rotor', {dynamicCubemap='0', baseColorMap=colorMap, roughnessFactor='1',
      clearCoatRoughnessFactor='1', specularFactor='0', specularStrength='0', doubleSided='1'}),
    atlasProfile('Palette paint', {baseColorMap=colorMap, colorPaletteMap=paletteMap, colorPaletteMapUseUV='0',
      metallicFactor='1', clearCoatFactor='1', detailNormalMap=detailMap, detailNormalMapStrength='0.18',
      detailScale='128 64', normalDetailMapUseUV='1'}),
    atlasProfile('Mirror', {metallicFactor='1', roughnessFactor='0.03', castShadows='0'}),
    atlasProfile('Translucent cutout', {baseColorMap=colorMap, opacityMap=opacityMap, alphaTest='1', alphaRef='20',
      translucent='1', translucentBlendOp='PreMulAlpha', translucentRecvShadows='1', castShadows='0', opacityFactor='0.5'}),
    atlasProfile('Lamp off lens', {baseColorMap=colorMap, normalMap=normalMap, roughnessMap=roughnessMap,
      clearCoatFactor='0.4', clearCoatRoughnessFactor='0.03'}),
    atlasProfile('Plate backing', {baseColorMap=colorMap, roughnessMap=roughnessMap, metallicFactor='0.5', doubleSided='1'})
  }
  return atlasProfiles
end

local function cacheBytes()
  return FS:fileExists(cachePath) and math.max(0,FS:fileSize(cachePath)) or 0
end

local function readMarker()
  if not FS:fileExists(markerPath) then return nil end
  local ok,data=pcall(jsonReadFile,markerPath)
  if ok and type(data)=='table' then return data end
end

local function validateMarker(data,bytes)
  if not persistent then return false,'cache_override' end
  if not data then return false,'marker_missing_or_invalid' end
  if data.completed~=true or data.atlasRevision~=revision or data.engineBuild~=beamng_version
    or data.renderer~='Direct3D12' then return false,'marker_incompatible' end
  if type(data.cacheBytes)~='number' or bytes<=64 or bytes<data.cacheBytes then
    return false,'shader_database_missing_or_smaller'
  end
  return true,'marker_valid'
end

local function removeMarker()
  if persistent and FS:fileExists(markerPath) then
    if FS:removeFile(markerPath)~=0 then log('W',TAG,'Could not remove old marker: '..markerPath) end
  end
end

local function stopRendering()
  if M.onPreRender then
    M.onPreRender=nil
    extensions.hookUpdate('onPreRender')
  end
  if mesh then mesh:delete();mesh=nil end
  if materials then
    for _,mat in ipairs(materials) do mat:delete() end
    materials=nil
  end
  timer,frames=nil,nil
end

local function cancel(why)
  if state=='running' or state=='scheduled' then
    stopRendering()
    state,reason='pending',why
    log('I',TAG,'ATLAS_CANCELLED reason='..why)
  end
end

local function geometry(name,i)
  local x=((i-1)%4-1.5)*1.2*scale
  local z=(1.5-math.floor((i-1)/4))*1.2*scale
  local r=0.48*scale
  return {material=name,verts={{x=x-r,y=0,z=z-r},{x=x,y=0,z=z+r},{x=x+r,y=0,z=z-r}},
    normals={{x=0,y=-1,z=0}},uvs={{u=0,v=1},{u=0.5,v=0},{u=1,v=1}},
    faces={{v=0,n=0,u=0},{v=1,n=0,u=1},{v=2,n=0,u=2}}}
end

local function place()
  local pos=core_camera.getPosition()+core_camera.getForward()*distance
  local q=core_camera.getQuat()
  mesh:setPosRot(pos.x,pos.y,pos.z,q.x,q.y,q.z,q.w)
end

local function construct()
  materials={}
  local sections={}
  local definitions=profiles()
  local tagMotionBlur=require('envTraffic/presentation/materials').tagMotionBlur
  for i,profile in ipairs(definitions) do
    local name='EnvTraffic_ShaderAtlasMaterial_'..i
    assert(not scenetree.findObject(name),'Atlas material name already occupied: '..name)
    local mat=assert(createObject('Material'))
    materials[i]=mat
    mat.canSave=false
    mat:setField('mapTo',0,name)
    mat:setField('version',0,'1.5')
    for _,field in ipairs(profile.fields) do mat:setField(field[1],0,field[2]) end
    if profile.subsurface then tagMotionBlur(mat,3) end
    mat:registerObject(name)
    assert(scenetree.findObject(name),'Atlas material registration failed: '..name)
    mat:flush()
    mat:reload()
    sections[i]=geometry(name,i)
  end
  local name='EnvTraffic_ShaderAtlasMesh'
  assert(not scenetree.findObject(name),'Atlas mesh name already occupied')
  mesh=assert(createObject('ProceduralMesh'))
  mesh.canSave=false
  mesh:registerObject(name)
  assert(scenetree.findObject(name),'Atlas mesh registration failed')
  scenetree.MissionGroup:add(mesh.obj)
  mesh:setField('collisionType',0,'None')
  mesh:createMesh({sections})
  place()
  timer=hptimer()
  frames=0
  state,reason='running','rendering'
  log('I',TAG,'ATLAS_SUBMITTED sections='..#sections..' triangles='..#sections..' id='..mesh:getID())
end

local function complete()
  local elapsed=timer:stop()/1000
  local rendered=frames
  stopRendering()
  state,reason='ready','atlas_completed_this_session'
  if persistent then
    -- Cache writes are native-owned and may occur at shutdown. This is a warmup
    -- receipt, not proof of persisted shader contents. The size floor catches
    -- absent/truncated/recreated smaller databases on the next startup.
    local data={atlasRevision=revision,engineBuild=beamng_version,renderer='Direct3D12',completed=true,
      cacheBytes=math.max(baselineBytes,cacheBytes())}
    if not FS:directoryExists('/temp/shaders/') then FS:directoryCreate('/temp/shaders/',true) end
    local ok,result=pcall(jsonWriteFile,markerPath,data,true)
    if not ok or result==false or not FS:fileExists(markerPath) then
      log('W',TAG,'ATLAS_MARKER_WRITE_FAILED; warmup remains complete for this session')
    else
      reason='atlas_marker_written'
      log('I',TAG,'ATLAS_MARKER_WRITTEN path='..markerPath..' cacheBytes='..data.cacheBytes)
    end
  end
  log('I',TAG,string.format('ATLAS_COMPLETE seconds=%.3f renderCallbacks=%d',elapsed,rendered))
end

local function render()
  if state=='scheduled' then
    if worldReadyState~=2 or core_gamestate.loading() then
      if timer:stop()/1000>=timeoutSeconds then
        stopRendering()
        state,reason='failed','world_ready_timeout'
        log('W',TAG,'ATLAS_TIMEOUT waiting for world readiness; marker not written')
      end
      return
    end
    local ok,err=pcall(construct)
    if not ok then
      stopRendering()
      state,reason='failed','construction_failed'
      log('E',TAG,'ATLAS_FAILED '..tostring(err))
    end
    return
  end
  if worldReadyState~=2 or core_gamestate.loading() then cancel('world_not_ready');return end
  local elapsed=timer:stop()/1000
  frames=frames+1
  if elapsed>=minimumSeconds and frames>=minimumFrames then complete();return end
  if elapsed>=timeoutSeconds then
    stopRendering()
    state,reason='failed','render_timeout'
    log('W',TAG,'ATLAS_TIMEOUT; marker not written')
    return
  end
  place()
end

local function schedule(why)
  baselineBytes=cacheBytes()
  removeMarker()
  state,reason='scheduled',why
  timer=hptimer()
  M.onPreRender=render
  extensions.hookUpdate('onPreRender')
  log('I',TAG,'ATLAS_SCHEDULED reason='..why)
end

function M.onExtensionLoaded()
  if Engine.Render.getAdapterType()~='Direct3D12' then state,reason='disabled','not_d3d12';return end
  for _,arg in ipairs(Engine.getStartingArgs()) do
    if arg=='-noui' or arg=='-headless' then state,reason='disabled','no_ui';return end
    if arg=='-noLoadShaderCache' or arg=='-shaderCacheDir' then persistent=false end
  end
  local valid,why=validateMarker(readMarker(),cacheBytes())
  state,reason=valid and 'ready' or 'pending',why
  log('I',TAG,'ATLAS_CACHE state='..state..' reason='..reason)
  -- An extension installed/reloaded in a running world may have missed the UI hook.
  -- Normal startup waits for the real state-2 event.
  if state=='pending' and worldReadyState==2 and getMissionFilename()~='' and scenetree.MissionGroup and not core_gamestate.loading() then
    schedule('already_loaded_world')
  end
end

function M.onLoadingScreenInactive(value)
  if value~=2 or getMissionFilename()=='' then return end
  if state=='ready' and (reason=='marker_valid' or reason=='atlas_marker_written') and not FS:fileExists(markerPath) then
    state,reason='pending','marker_removed'
  end
  if state=='pending' or state=='failed' then schedule(reason) end
end

function M.onClientPreEndMission()
  cancel('mission_ending')
end
function M.onPreExit() cancel('game_exit') end
function M.onExtensionUnloaded() stopRendering() end

function M.spawnReady()
  return state~='pending' and state~='scheduled' and state~='running'
end

function M.status()
  local data=readMarker()
  local bytes=cacheBytes()
  local valid,why=validateMarker(data,bytes)
  local result={state=state,reason=reason,markerPath=markerPath,marker=data,markerValid=valid,
    markerReason=why,shaderDatabaseBytes=bytes,persistent=persistent,atlasRevision=revision,
    renderCallbacks=frames,elapsedSeconds=timer and timer:stop()/1000 or nil}
  dump(result)
  return result
end

function M.force()
  if state=='disabled' then return false,reason end
  if state=='scheduled' or state=='running' then return false,'atlas_already_active' end
  if worldReadyState==2 and getMissionFilename()~='' and scenetree.MissionGroup and not core_gamestate.loading() then
    schedule('console_force')
    return true,'scheduled'
  end
  removeMarker()
  state,reason='pending','console_force'
  return true,'waiting_for_loading_screen_inactive_2'
end

return M
