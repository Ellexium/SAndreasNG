-- Resolves painted terrain against the supporting wheel height.
-- The source is the existing surfaceContinuity result; no second contact solver.
local M={}
local terra=require('envTraffic/bridge/terraEnvironment')
local types=require('envTraffic/physics/surfaceTypes')
local abs=math.abs
local terrainHeightFailed=false
local materialIds={}
local function classify(name)
  if not name then return 0 end
  local id=materialIds[name]
  if id==nil then id=types.classify(name);materialIds[name]=id end
  return id
end
local function nativeTerrainHeight(x,y,z)
  local t=core_terrain
  if not (t and t.getTerrainHeight) then return nil,'native_terrain_height_unavailable' end
  if terrainHeightFailed then return nil,'native_terrain_height_failed' end
  -- This is an optional BeamNG extension boundary, not a hot-path pcall.
  local ok,h=pcall(t.getTerrainHeight,vec3(x,y,z):toPoint3F())
  if not ok then terrainHeightFailed=true;return nil,'native_terrain_height_failed' end
  if type(h)~='number' or h~=h or h<-1e9 then return nil,'no_terrain_height' end
  return h,nil
end
-- The ray result is an external engine boundary, and its object descriptor
-- differs from the already-normalized Terra paint record. Record evidence
-- rather than assuming every returned hit is a separate drivable mesh.
local function inspectRayHit(cache,hit,contactZ)
  cache.rayZ=hit.pt and hit.pt.z
  cache.rayDelta=cache.rayZ and cache.rayZ-contactZ or nil
  local obj=hit.obj or hit.object or hit.sceneObject
  local objectId=hit.objId or hit.objectId or hit.objID
  if type(obj)=='number' then objectId=obj;obj=nil end
  if not obj and objectId and scenetree and scenetree.findObjectById then
    obj=scenetree.findObjectById(objectId)
  end
  cache.rayObjectId=objectId
  cache.rayObjectClass=nil
  if obj and type(obj)~='string' then
    local ok,class=pcall(function() return obj:getClassName() end)
    if ok then cache.rayObjectClass=class end
  end
end
function M.resolve(cache,x,y,contactZ,source,tick)
  -- A known static support cannot consume painted terrain. Avoid even the paint lookup.
  if source=='static' then
    if cache.source~='static' then
      for key in pairs(cache) do cache[key]=nil end
      cache.source=source;cache.id=0;cache.reason='static_support_not_terrain'
    end
    return 0
  end
  if cache.tick and tick>=cache.tick and tick-cache.tick<3 and cache.source==source and
      x==cache.x and y==cache.y and contactZ==cache.z then return cache.id end
  -- Read paint at the new point. Reuse only positive geometry verification
  -- on the same painted layer and nearby elevation; unknown/mesh results are not reused.
  local cell=terra.getTerrainCell(x,y)
  if cache.id and cache.id>0 and cache.tick and tick>=cache.tick and tick-cache.tick<3 and cache.source==source and
      cell.status=='material' and cell.materialName==cache.paintName and cell.layerIndex==cache.layer and
      cell.terrainId==cache.terrain and cell.worldGeneration==cache.worldGeneration and
      abs(x-cache.x)<.35 and abs(y-cache.y)<.35 and abs(contactZ-cache.z)<.07 then
    return cache.id
  end
  cache.tick,cache.x,cache.y,cache.z,cache.source=tick,x,y,contactZ,source
  cache.paintStatus=cell.status
  cache.paintName=cell.materialName
  cache.layer=cell.layerIndex
  cache.terrain=cell.terrainId
  cache.worldGeneration=cell.worldGeneration
  cache.terrainHeight=nil;cache.heightDifference=nil
  cache.id=0;cache.reason=nil
  cache.rayZ=nil;cache.rayDelta=nil;cache.rayObjectClass=nil;cache.rayObjectId=nil
  if cell.status~='material' then cache.reason=cell.status=='hole' and 'terrain_hole' or 'terrain_not_indexed';return 0 end
  local id=classify(cell.materialName)
  if id==0 then cache.reason='unrecognized_terrain_material';return 0 end
  local h,reason=nativeTerrainHeight(x,y,contactZ)
  cache.terrainHeight=h
  if not h then cache.reason=reason;return 0 end
  cache.heightDifference=contactZ-h
  if abs(h-contactZ)>0.07 then cache.reason='terrain_height_differs_from_contact';return 0 end
  -- A mesh road can be flush with painted dirt. Exclude terrain from this
  -- *optional* geometry ray; geometry at the contact elevation takes priority.
  -- No speculative object-name lookup, and no additional ray when terrain
  -- height already differs from the wheel contact.
  local ray=Engine and Engine.castRay
  if not ray then cache.reason='nonterrain_ray_unavailable';return 0 end
  local ok,hit=pcall(ray,
    vec3(x,y,contactZ+0.22):toPoint3F(),
    vec3(x,y,contactZ-0.22):toPoint3F(),false,false)
  if not ok then cache.reason='nonterrain_ray_failed';return 0 end
  if hit then
    inspectRayHit(cache,hit,contactZ)
    if type(cache.rayZ)~='number' then
      cache.reason='nonterrain_ray_hit_without_position';return 0
    end
    if abs(cache.rayDelta)<=0.10 then
      -- Accept a real TerrainBlock identity, not a mere coincident height.
      if cache.rayObjectClass~='TerrainBlock' then
        cache.reason='non_terrain_geometry_overlaps_contact'
        return 0
      end
      cache.reason='ray_identified_terrain_block'
    end
  end
  cache.id=id
  cache.reason=cache.reason or 'terrain_height_match_mesh_identity_unproven'
  return id
end
function M.assign(contact,cache)
  contact.surfaceId=cache.id or 0
  contact.surfaceReason=cache.reason
  contact.surfaceSource=cache.source
  contact.surfacePaint=cache.paintName
  contact.surfaceLayer=cache.layer
  contact.surfaceTerrain=cache.terrain
  contact.surfaceTerrainHeight=cache.terrainHeight
  contact.surfaceHeightDifference=cache.heightDifference
  contact.surfacePaintStatus=cache.paintStatus
  contact.surfaceRayZ=cache.rayZ
  contact.surfaceRayDelta=cache.rayDelta
  contact.surfaceRayObjectClass=cache.rayObjectClass
  contact.surfaceRayObjectId=cache.rayObjectId
end
return M
