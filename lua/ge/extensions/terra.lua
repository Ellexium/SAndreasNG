-- Terra V022: standalone GE-only environment HAL. No consumer imports.
-- API major 1. Read-only environment evidence; not a vehicle or prop solver.
local M={}
local terrain=require('terra/terrain/index')
local water=require('terra/water/index')
local worldQueries=require('terra/world/queries')
local contactGeometry=require('terra/world/contactGeometry')
local regions=require('terra/world/regions')
local regionCache=require('terra/world/regionCache')
local diagnostics
local debugActive=false
local function clearDiagnostics()
  debugActive=false
  if diagnostics then diagnostics.clear() end
end
local generation=0
local sceneLoaded=false
local waterRevision=0
local function copy(v,depth)
  -- Copy snapshots at the PUBLIC boundary; never expose internal SimObject refs.
  if type(v)~='table' then return v end
  if depth>20 then error('Terra public snapshot depth exceeded') end
  local out={}
  for k,item in pairs(v) do out[k]=copy(item,depth+1) end
  return out
end
local function freeze(v) return copy(v,0) end
local function statusNow()
  if not sceneLoaded then return 'unavailable' end
  local ts,ws=terrain.getStatus(),water.getStatus()
  if ts=='ready' and ws=='ready' then return 'ready' end
  if ts=='not_scanned' and ws=='not_scanned' then return 'unavailable' end
  if (ts=='unavailable' or ts=='scene_api_unavailable') and
     (ws=='scene_api_unavailable' or ws=='not_scanned') then return 'unavailable' end
  return 'partial'
end
local capabilities={terrainLayers=true,terrainHoles=true,waterInventory=true,
  waterPointQuery=true,riverFlowEstimate=true,waterScalarQuery=true,waterWaveQuery=true,terrainScalarHoleQuery=true,staticRays=true,contactGeometry=true,regionalBounds=true,regionalIndex=true,nativeTerrainHeight=true,regionDiagnostics=true,regionalCache=true,regionalSurfaceSampling=true,staticTopHeight=true,orientedStaticBounds=true}
function M.getApiInfo()
  return {name='Terra',version='V022',apiMajor=1,apiMinor=14,
    worldGeneration=generation,status=statusNow(),capabilities=freeze(capabilities)}
end
function M.checkCapabilities(major,required)
  if major~=1 then return false,'incompatible_api_major' end
  if required~=nil and type(required)~='table' then return false,'invalid_capability_list' end
  for _,name in ipairs(required or {}) do
    if capabilities[name]~=true then return false,'capability_unavailable:'..tostring(name) end
  end
  if not sceneLoaded then return false,'scene_unloaded' end
  return true,nil
end
function M.getWorldStatus()
  local t,w=terrain.snapshot(generation),water.snapshot()
  return {status=statusNow(),worldGeneration=generation,
    terrainRevision=terrain.getRevision(),waterRevision=waterRevision,
    terrainStatus=t.status,waterStatus=w.status,terrainBlocks=t.blocks,terrainIndexed=t.loaded,
    terrainHoles=t.holes,waterCounts=freeze(w.counts),waterErrors=w.errors or 0}
end
local function rebuild(which)
  clearDiagnostics();regionCache.clear()
  if which=='terrain' then terrain.reload()
  elseif which=='water' then water.reload();waterRevision=waterRevision+1
  else
    terrain.reload();water.reload();waterRevision=waterRevision+1
  end
  generation=generation+1
  sceneLoaded=true
  return statusNow()~='unavailable',statusNow()
end
function M.requestRescan(which)
  if which~=nil and which~='terrain' and which~='water' and which~='all' then
    return false,'invalid_rescan_target'
  end
  return rebuild(which)
end
-- Boolean terrain-hole evidence for physics. Ambiguous/unknown is not hole.
function M.isTerrainHoleAt(x,y)
  return sceneLoaded and terrain.isHoleAt(x,y) or false
end
function M.getTerrainCell(x,y)
  if not sceneLoaded then return {status='unknown',reason='scene_unloaded',worldGeneration=generation} end
  return terrain.cell(x,y,generation)
end
function M.getTerrainInventory()
  if not sceneLoaded then return {status='unavailable',reason='scene_unloaded',worldGeneration=generation,terrains={}} end
  return terrain.snapshot(generation)
end
function M.getWaterInventory()
  if not sceneLoaded then return {status='unavailable',reason='scene_unloaded',worldGeneration=generation,objects={}} end
  local s=freeze(water.snapshot())
  s.worldGeneration=generation;s.waterRevision=waterRevision
  return s
end
-- Scalar real-time boundary: detailed observation tables belong to diagnostics.
-- Return nil while unavailable instead of inventing a water surface.
function M.queryWaterSurfaceAt(x,y,z)
  if not sceneLoaded then return nil end
  return water.samplePhysics(x,y,z,false)
end
function M.queryWaterPhysicsAt(x,y,z,needCurrent)
  if not sceneLoaded then return nil,0,0,0,'unavailable' end
  return water.samplePhysics(x,y,z,needCurrent==true)
end
-- phase is an explicitly supplied shared simulation clock in seconds.
-- Return the animated surface, current, gradient, mean and revision-scoped
-- water patch token. Existing flat queries are unchanged.
function M.queryWaterWaveAt(x,y,z,phase,amplitude,needCurrent,needSlope)
  if not sceneLoaded then return nil,0,0,0,'unavailable',0,0,nil,nil,0,waterRevision end
  local h,vx,vy,vz,status,gx,gy,base,index,bound=water.samplePhysics(x,y,z,needCurrent==true,phase,amplitude,needSlope==true)
  return h,vx,vy,vz,status,gx,gy,base,index,bound,waterRevision
end
function M.evaluateWaterWave(index,revision,x,y,phase,amplitude)
  if not sceneLoaded or revision~=waterRevision then return nil end
  return water.evaluateWave(index,x,y,phase,amplitude)
end
function M.queryWaterAt(x,y,z)
  if not sceneLoaded then return {status='unavailable',reason='scene_unloaded',worldGeneration=generation,matches={},unknown={}} end
  local s=water.sample(x,y,z)
  s.worldGeneration=generation;s.waterRevision=waterRevision
  return s
end
function M.queryWaterCurrentAt(x,y,z)
  if not sceneLoaded then return {status='unavailable',reason='scene_unloaded',worldGeneration=generation} end
  if type(x)~='number' or type(y)~='number' or type(z)~='number' then
    return {status='unavailable',reason='invalid_coordinates',worldGeneration=generation}
  end
  local observations=water.sample(x,y,z)
  local candidates={}
  local uncertain=0
  local function inspect(r)
    if r.class=='River' then
      if r.flow then candidates[#candidates+1]=r
      else uncertain=uncertain+1 end
    end
  end
  for _,r in ipairs(observations.matches) do inspect(r) end
  for _,r in ipairs(observations.unknown) do inspect(r) end
  if #candidates>1 or (#candidates>0 and uncertain>0) then
    return {status='ambiguous',reason='multiple_or_unverified_river_candidates',candidateCount=#candidates,
      worldGeneration=generation,waterRevision=waterRevision}
  end
  if #candidates==0 then
    return {status=uncertain>0 and 'unavailable' or 'outside',
      reason=uncertain>0 and 'river_containment_unverified' or nil,
      worldGeneration=generation,waterRevision=waterRevision}
  end
  local r=candidates[1]
  local f=r.flow
  local status=(f.status=='estimated' and 'estimated') or (f.status=='calm' and 'calm') or 'unavailable'
  return {status=status,reason=f.reason,sourceObjectId=r.name,waterClass='River',
    containment=r.status,containmentQuality=r.evidence,
    magnitudeMps=f.speedMps,signedMagnitudeMps=f.signedMagnitudeMps,
    directionUnitXYZ=f.unitDirection and freeze(f.unitDirection) or nil,
    velocityEstimateXYZMps=f.vectorMps and freeze(f.vectorMps) or nil,
    bearingDeg=f.bearingDeg,compass=f.compass,
    geometry=f.directionSource,confidence=f.status=='estimated' and 'estimated' or f.status,
    worldGeneration=generation,waterRevision=waterRevision}
end
-- V002/V003 direct GE query APIs. World observation is independent of
-- EnvTraffic's optional terrain-hole exclusion and contact acceptance rules.
function M.hasStaticRays() return worldQueries.hasStaticRays() end
function M.hasHeightQuery() return worldQueries.hasHeightQuery() end
function M.getSurfaceHeightBelow(x,y,z)
  if not sceneLoaded then return nil end
  return worldQueries.surfaceHeightBelow(x,y,z)
end
function M.castStaticRay(ox,oy,oz,dx,dy,dz,reach)
  if not sceneLoaded then return nil end
  return worldQueries.castStaticRay(ox,oy,oz,dx,dy,dz,reach)
end
function M.getStaticGroundHeight(x,y,z,reach)
  if not sceneLoaded then return nil end
  return worldQueries.staticGroundHeight(x,y,z,reach)
end
-- First observed static surface in a finite column above the supplied reference.
function M.getStaticTopHeight(x,y,referenceZ)
  if not sceneLoaded then return nil end
  local h=terrain.heightAt(x,y)
  local origin=math.max(referenceZ,h or referenceZ)+512
  return worldQueries.staticGroundHeight(x,y,origin,2048)
end
function M.reconstructContactNormal(ox,oy,oz,dx,dy,dz,distance,reach)
  if not sceneLoaded then return nil,'scene_unloaded' end
  return contactGeometry.reconstructContactNormal(ox,oy,oz,dx,dy,dz,distance,reach)
end
function M.getWorldQueryRayCount() return worldQueries.getRayCount() end
function M.getWorldQueryStats() return worldQueries.getStats() end
-- Region records are caller-owned observations. Keep them unchanged while an index uses them.
-- A successful discovery is not a certification of complete collision coverage.
function M.queryStaticRegion(x0,y0,z0,x1,y1,z1)
  if not sceneLoaded then return nil,'scene_unloaded' end
  local bounds=regions.bounds(x0,y0,z0,x1,y1,z1)
  if not bounds then return nil,'invalid_bounds' end
  return regions.acquire(bounds,generation)
end
function M.buildRegionIndex(region)
  if type(region)~='table' then return nil,'invalid_snapshot' end
  if not sceneLoaded or region.worldGeneration~=generation then return nil,'stale_snapshot' end
  local ok,index=pcall(regions.build,region)
  if not ok then return nil,tostring(index) end
  return index
end
function M.queryRegionIndex(index,x0,y0,z0,x1,y1,z1,out)
  if type(index)~='table' or not index.region then return nil,'invalid_index' end
  if not sceneLoaded or index.region.worldGeneration~=generation then return nil,'stale_snapshot' end
  local bounds=regions.bounds(x0,y0,z0,x1,y1,z1)
  if not bounds then return nil,'invalid_bounds' end
  return regions.queryIndex(index,bounds,out or {})
end
function M.getNativeTerrainHeight(x,y)
  if not sceneLoaded then return nil,'scene_unloaded' end
  if type(x)~='number' or type(y)~='number' or not (math.abs(x)<math.huge and math.abs(y)<math.huge) then return nil,'invalid_coordinates' end
  return terrain.heightAt(x,y)
end
-- Explicit diagnostic snapshots only.
function M.getCachedRegionIndex(x0,y0,z0,x1,y1,z1,refresh)
  if not sceneLoaded then return nil,'scene_unloaded' end
  local b=regions.bounds(x0,y0,z0,x1,y1,z1)
  if not b or x1-x0>1000 or y1-y0>1000 or z1-z0>1000 or x1==x0 or y1==y0 or z1==z0 then return nil,'invalid_cache_volume' end
  return regionCache.get(b,generation,refresh==true)
end
function M.startRegionSampling(index,spacing)
  if not sceneLoaded or type(index)~='table' or not index.region or index.region.worldGeneration~=generation then return nil,'stale_snapshot' end
  if type(spacing)~='number' or not (spacing>=1 and spacing<=100) then return nil,'invalid_spacing' end
  return regionCache.start(index,spacing)
end
function M.getRegionSampling(index)
  if not sceneLoaded or type(index)~='table' or not index.region or index.region.worldGeneration~=generation then return nil,'stale_snapshot' end
  return regionCache.surface(index)
end
M.getRegionCacheStats=regionCache.stats
M.clearRegionCache=regionCache.clear
-- Explicit diagnostic actions. Only requested surface sampling runs in onUpdate.
local function integerOption(v,default,limit)
  if v==nil then return default end
  if type(v)~='number' or v~=v or v<0 or v>limit or v%1~=0 then return nil end
  return v
end
function M.captureRegionDiagnostics(x0,y0,z0,x1,y1,z1,grid,queries,audit)
  if not sceneLoaded then return nil,'scene_unloaded' end
  local bounds=regions.bounds(x0,y0,z0,x1,y1,z1)
  if not bounds or x0==x1 or y0==y1 or z0==z1 then return nil,'invalid_volume' end
  grid=integerOption(grid,10,32);queries=integerOption(queries,10,100)
  if not grid or not queries then return nil,'invalid_diagnostic_budget' end
  clearDiagnostics()
  diagnostics=diagnostics or require('terra/world/regionDiagnostics')
  local ok,report=pcall(diagnostics.capture,bounds,generation,grid,queries,audit==true)
  if not ok then clearDiagnostics();return nil,tostring(report) end
  regionCache.remember(diagnostics.getIndex(),true)
  return freeze(report)
end
function M.captureDiagnosticsAroundCamera(halfWidth,below,above,grid,queries,audit)
  halfWidth=halfWidth or 150;below=below or 100;above=above or 150
  local p=core_camera.getPosition()
  return M.captureRegionDiagnostics(p.x-halfWidth,p.y-halfWidth,p.z-below,p.x+halfWidth,p.y+halfWidth,p.z+above,grid,queries,audit)
end
function M.showRegionDiagnostics(enabled,limit,showRays,showCompound,showSurface,mode)
  if not diagnostics then return false,'no_capture' end
  limit=integerOption(limit,500,2000)
  if not limit then return false,'invalid_draw_limit' end
  mode=mode or 'obb'
  if mode~='obb' and mode~='aabb' and mode~='both' then return false,'invalid_bounds_mode' end
  local ok,info=diagnostics.show(enabled==true,limit,showRays==true,showCompound==true,showSurface and regionCache.surface(diagnostics.getIndex()),mode)
  debugActive=ok and enabled==true
  return ok,info and freeze(info) or nil
end
function M.startDiagnosticsSampling(spacing)
  if not diagnostics or not diagnostics.getIndex() then return nil,'no_capture' end
  local index=diagnostics.getIndex()
  local s,err=M.startRegionSampling(index,spacing or 5)
  if not s then return nil,err end
  return {status=s.status,total=s.total,spacing=s.spacing}
end
function M.getDiagnosticsSamplingStatus()
  local s=diagnostics and regionCache.surface(diagnostics.getIndex())
  if not s then return nil,'no_sampling' end
  return {status=s.status,done=s.done,total=s.total,hits=s.hits,cpuMs=s.cpuMs,spacing=s.spacing}
end
function M.getRegionDiagnosticsReport()
  local report=diagnostics and diagnostics.getReport()
  return report and freeze(report) or nil
end
function M.exportRegionDiagnostics(path)
  if not diagnostics or not diagnostics.getReport() then return false,'no_capture' end
  path=path or '/settings/terra_v011_diagnostics.json'
  local ok,result=pcall(jsonWriteFile,path,{report=diagnostics.getReport(),region=diagnostics.getCapture(),surface=regionCache.surface(diagnostics.getIndex())},true)
  if not ok or result==false then return false,tostring(result) end
  return true,path
end
M.clearRegionDiagnostics=clearDiagnostics
function M.onUpdate(dtReal)
  regionCache.update()
  if debugActive then diagnostics.draw() end
end
function M.onExtensionLoaded() rebuild('all') end
function M.onClientPostStartMission()
  -- The engine may load the extension while starting a mission. A second scan
  -- here is a real lifecycle refresh and is safe, with no per-tick polling.
  rebuild('all')
end
function M.onClientEndMission()
  clearDiagnostics();regionCache.clear()
  sceneLoaded=false
  terrain.reset();water.reset();waterRevision=waterRevision+1
  generation=generation+1
end
function M.onExtensionUnloaded()M.onClientEndMission()end
return M
