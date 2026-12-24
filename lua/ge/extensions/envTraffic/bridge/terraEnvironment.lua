-- V297 / G3: EnvTraffic-facing access to the independent Terra V001 HAL.
-- Terra owns ALL terrain/water indexing and interpretation of scene objects.
-- EnvTraffic owns only the persisted vehicle height-exclusion policy, UI and
-- consumer physics responses. No .ter parser, water scanner or parallel index.
local M={}
local storage=require('envTraffic/config/storage')
local terra=nil
local nativeTerrainHeight
local reason='terra_not_connected'
local enabled=true
local DEFAULT_WAVE_AMPLITUDE=0.58
local waves={enabled=true,amplitude=DEFAULT_WAVE_AMPLITUDE,speed=1}
local phase=0
local waveAvailable=false
local effectiveAmplitude=DEFAULT_WAVE_AMPLITUDE
local function applyWaveSettings()
  effectiveAmplitude=waves.enabled and waves.amplitude or 0
end
local holesExcluded=0
local warnedGroundState=nil
local required={'terrainHoles','terrainLayers','waterInventory','waterPointQuery','riverFlowEstimate','waterScalarQuery','terrainScalarHoleQuery','staticRays','contactGeometry'}
function M.connect()
  nativeTerrainHeight=nil
  local ext=extensions
  if not ext then terra=nil;reason='extensions_unavailable';return false,reason end
  -- Explicit acquisition only at the connection boundary; never auto-resolve a missing extension.
  if not ext.isExtensionLoaded('terra') and FS:fileExists('/lua/ge/extensions/terra.lua') then
    local ok=pcall(ext.load,'terra')
    if not ok then terra=nil;reason='terra_extension_load_failed';return false,reason end
  end
  local candidate=ext.isExtensionLoaded('terra') and ext.terra
  if not candidate or type(candidate.getApiInfo)~='function' or type(candidate.checkCapabilities)~='function' then
    terra=nil;reason='terra_not_installed_or_loaded';return false,reason
  end
  local ok,info=pcall(candidate.getApiInfo)
  if not ok or type(info)~='table' or info.apiMajor~=1 then
    terra=nil;reason='incompatible_terra_api';return false,reason
  end
  local supported,why=candidate.checkCapabilities(1,required)
  if not supported then
    -- Scene can be unavailable when this consumer loads before a mission.
    -- Capability declarations are still checked by the public handshake.
    if why~='scene_unloaded' then terra=nil;reason=why or 'missing_terra_capabilities';return false,reason end
  end
  if type(candidate.getSurfaceHeightBelow)~='function' or type(candidate.castStaticRay)~='function' or
    type(candidate.reconstructContactNormal)~='function' or type(candidate.getStaticGroundHeight)~='function' then
    terra=nil;reason='terra_world_queries_missing';return false,reason
  end
  terra=candidate;reason=nil
  nativeTerrainHeight=info.capabilities.nativeTerrainHeight and candidate.getNativeTerrainHeight or nil
  waveAvailable=info.capabilities.waterWaveQuery==true
  return true,info.status
end
function M.resetConnection()
  nativeTerrainHeight=nil;terra=nil;reason='mission_ended';holesExcluded=0;warnedGroundState=nil;phase=0;waveAvailable=false
end
function M.loadSettings()
  local value=storage.readSetting('terrain_settings.json')
  enabled=not (type(value)=='table' and value.holeExclusion==false)
  local saved=type(value)=='table' and value.waves
  if type(saved)~='table' then saved=nil end
  waves.enabled=not (saved and saved.enabled==false)
  local a= saved and tonumber(saved.amplitude)
  local b= saved and tonumber(saved.speed)
  waves.amplitude=a and a>=0 and a<=3 and a or DEFAULT_WAVE_AMPLITUDE
  waves.speed=b and b>=.25 and b<=2 and b or 1
  applyWaveSettings()
end
local function saveSettings()
  return storage.writeSetting('terrain_settings.json',{version=2,holeExclusion=enabled,waves=waves})
end
function M.getWaveSettings()
  return {enabled=waves.enabled,amplitude=waves.amplitude,speed=waves.speed,available=terra~=nil and waveAvailable}
end
function M.setWaveSetting(key,value)
  if key=='enabled' then value=value==true
  elseif key=='amplitude' then
    value=tonumber(value);if not value or not (value>=0 and value<=3) then return false,'Invalid amplitude' end
  elseif key=='speed' then
    value=tonumber(value);if not value or not (value>=.25 and value<=2) then return false,'Invalid speed' end
  else return false,'Unknown wave setting' end
  local old=waves[key];waves[key]=value
  local ok,err=saveSettings()
  if not ok then waves[key]=old end
  applyWaveSettings()
  return ok,err
end
function M.advanceWaves(dt)
  if dt>0 then phase=phase+dt*waves.speed end
end
function M.setEnabled(value)
  enabled=value==true
  saveSettings()
  return enabled
end
function M.getEnabled() return enabled end
function M.getStatus()
  if not terra then return {status='unavailable',reason=reason or 'terra_unavailable',provider='Terra'} end
  local world=terra.getWorldStatus()
  return {status=world.status,reason=nil,provider='Terra',apiMajor=1,
    worldGeneration=world.worldGeneration,terrainRevision=world.terrainRevision,
    waterRevision=world.waterRevision,terrainStatus=world.terrainStatus,waterStatus=world.waterStatus}
end
-- Spawn readiness depends on a loaded scene and actual native query APIs,
-- not on successful optional .ter or water inventory parsing.
function M.checkGroundReadiness()
  if not terra then return false,reason or 'terra_not_connected' end
  local supported,why=terra.checkCapabilities(1,required)
  if not supported then return false,why or 'terra_capabilities_unavailable' end
  if type(terra.hasStaticRays)~='function' or not terra.hasStaticRays() then
    return false,'static_rays_unavailable'
  end
  if type(terra.hasHeightQuery)~='function' or not terra.hasHeightQuery() then
    return false,'surface_height_query_unavailable'
  end
  local state=terra.getWorldStatus()
  local ts,ws=state.terrainStatus,state.waterStatus
  if ts~='ready' or ws~='ready' then
    local key=tostring(state.worldGeneration)..':'..tostring(ts)..':'..tostring(ws)
    if key~=warnedGroundState then
      warnedGroundState=key
      log('W','EnvTraffic.Terra','Native ground queries available; allowing vehicle spawning with terrain='..
        tostring(ts)..', water='..tostring(ws)..'. Unindexed terrain holes/materials or water may be unavailable.')
    end
  else
    warnedGroundState=nil
  end
  return true
end
local function emptyCell()
  return {status='unknown',reason=reason or 'terra_unavailable'}
end
function M.getNativeTerrainHeight(x,y)
  if nativeTerrainHeight then return nativeTerrainHeight(x,y) end
  return nil,'native_terrain_height_unavailable'
end
function M.getTerrainCell(x,y)
  return terra and terra.getTerrainCell(x,y) or emptyCell()
end
-- Called by the vehicle ground samplers. Unknown/ambiguous observations are
-- NOT invented as hole cells. The dependency fault is separately visible in UI.
function M.isHole(x,y)
  if not enabled or not terra then return false end
  local hole=terra.isTerrainHoleAt(x,y)
  if hole then holesExcluded=holesExcluded+1 end
  return hole
end
function M.lookup(x,y)
  local c=M.getTerrainCell(x,y)
  if c.status=='material' or c.status=='hole' then return c.layerIndex,c end
  return nil,c
end
function M.getTerrainAt(x,y)
  local c=M.getTerrainCell(x,y)
  if c.status~='hole' and c.status~='material' then
    return {status=c.status,reason=c.reason,provider='Terra'}
  end
  return {status=c.status,layer=c.layerIndex,terrain=c.terrainId,
    material=c.materialName,provider='Terra',worldGeneration=c.worldGeneration}
end
function M.snapshot()
  local s=terra and terra.getTerrainInventory() or {status='unavailable',reason=reason,
    blocks=0,loaded=0,holes=0,materialCells=0,failures=0,terrains={}}
  s.enabled=enabled;s.holesExcluded=holesExcluded
  s.provider='Terra';s.message=s.reason or (terra and 'Index owned by standalone Terra HAL' or 'Terra HAL required: '..tostring(reason))
  return s
end
function M.waterSnapshot()
  if terra then return terra.getWaterInventory() end
  return {status='unavailable',reason=reason,counts={WaterPlane=0,WaterBlock=0,River=0},objects={}}
end
-- Dedicated scalar physics boundary, required by the Terra V005 capability
-- handshake above. No per-sample table copy or fallback diagnostic query.
function M.waterSurfaceAt(x,y,z)
  return terra and terra.queryWaterSurfaceAt(x,y,z) or nil
end
function M.waterPhysicsAt(x,y,z,needCurrent)
  if not terra then return nil,0,0,0,'unavailable' end
  return terra.queryWaterPhysicsAt(x,y,z,needCurrent)
end
function M.waterWaveAt(x,y,z,needCurrent,needSlope)
  if not terra then return nil,0,0,0,'unavailable',0,0 end
  if waveAvailable and effectiveAmplitude>0 then
    return terra.queryWaterWaveAt(x,y,z,phase,effectiveAmplitude,needCurrent,needSlope)
  end
  local h,vx,vy,vz,status=terra.queryWaterPhysicsAt(x,y,z,needCurrent)
  return h,vx or 0,vy or 0,vz or 0,status,0,0,h,nil,0
end
function M.evaluateWaterWave(index,revision,x,y)
  if terra and waveAvailable then
    return terra.evaluateWaterWave(index,revision,x,y,phase,effectiveAmplitude)
  end
end
function M.waterWaveSurfaceAt(x,y,z)
  if terra and waveAvailable and effectiveAmplitude>0 then
    local h=terra.queryWaterWaveAt(x,y,z,phase,effectiveAmplitude,false,false)
    return h
  end
  return M.waterSurfaceAt(x,y,z)
end
function M.waterAt(x,y,z)
  if terra then return terra.queryWaterAt(x,y,z) end
  return {status='unavailable',reason=reason,matches={},unknown={}}
end
function M.waterCurrentAt(x,y,z)
  if terra then return terra.queryWaterCurrentAt(x,y,z) end
  return {status='unavailable',reason=reason}
end
-- No shadow world index or query implementation in EnvTraffic. These scalar
-- calls are intentionally thin: the connected HAL has already passed ABI checks.
function M.hasStaticRays() return terra and terra.hasStaticRays() or false end
function M.getSurfaceHeightBelow(x,y,z)
  return terra and terra.getSurfaceHeightBelow(x,y,z) or nil
end
function M.castStaticRay(ox,oy,oz,dx,dy,dz,reach)
  return terra and terra.castStaticRay(ox,oy,oz,dx,dy,dz,reach) or nil
end
function M.getStaticGroundHeight(x,y,z,reach)
  return terra and terra.getStaticGroundHeight(x,y,z,reach) or nil
end
function M.reconstructContactNormal(ox,oy,oz,dx,dy,dz,distance,reach)
  if terra then return terra.reconstructContactNormal(ox,oy,oz,dx,dy,dz,distance,reach) end
  return nil,'terra_not_connected'
end
function M.hasStaticTopHeight()
  return terra and terra.getStaticTopHeight~=nil
end
function M.getStaticTopHeight(x,y,z)
  return terra and terra.getStaticTopHeight(x,y,z) or nil
end
function M.getRayCount() return terra and terra.getWorldQueryRayCount() or 0 end
function M.getQueryStats() return terra and terra.getWorldQueryStats() or nil end
function M.reload(which)
  -- Explicit UI rescan also permits reconnecting a replaced Terra extension.
  if not terra or not extensions.isExtensionLoaded('terra') or extensions.terra~=terra then
    local ok,why=M.connect()
    if not ok then return false,why end
  end
  return terra.requestRescan(which)
end
return M
