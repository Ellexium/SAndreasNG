-- Read-only native regional discovery. Records are observations, not collision solids.
local M={}
local huge=math.huge
-- Broadphase masks also return renderers, containers and audio volumes.
local nonphysical={Forest=true,TerrainBlock=true,WaterPlane=true,WaterBlock=true,River=true,BeamNGVehicle=true,
  SceneStaticManagerRender=true,CloudLayer=true,ScatterSky=true,GroundCover=true,BeamNGWorldIconsRenderer=true,
  Prefab=true,PrefabInstance=true,SFXSpace=true,DecalRoad=true,Zone=true,Portal=true}
local compoundSpan=100 -- refinement threshold, not a collision eligibility cutoff
local function classify(b)
  b.geometry=(b.maxx-b.minx>compoundSpan or b.maxy-b.miny>compoundSpan) and 'compound' or 'candidate'
  return b
end
local function finite(v) return type(v)=='number' and v==v and v>-huge and v<huge end
function M.bounds(x0,y0,z0,x1,y1,z1)
  if not (finite(x0) and finite(y0) and finite(z0) and finite(x1) and finite(y1) and finite(z1)
    and x0<=x1 and y0<=y1 and z0<=z1) then return nil end
  return {minx=x0,miny=y0,minz=z0,maxx=x1,maxy=y1,maxz=z1}
end
function M.fromBox(box)
  if not box then return nil end
  local a,b=box.minExtents,box.maxExtents
  if not a or not b then return nil end
  return M.bounds(a.x,a.y,a.z,b.x,b.y,b.z)
end
function M.overlaps(a,b)
  return a.minx<=b.maxx and a.maxx>=b.minx and a.miny<=b.maxy and a.maxy>=b.miny and a.minz<=b.maxz and a.maxz>=b.minz
end
function M.contains(a,b)
  return a.minx<=b.minx and a.maxx>=b.maxx and a.miny<=b.miny and a.maxy>=b.maxy and a.minz<=b.minz and a.maxz>=b.maxz
end
local function nativeBox(b)
  local box=Box3F()
  box:setExtents(vec3(b.maxx-b.minx,b.maxy-b.miny,b.maxz-b.minz))
  box:setCenter(vec3((b.minx+b.maxx)*.5,(b.miny+b.maxy)*.5,(b.minz+b.maxz)*.5))
  return box
end
local function flag(v)
  if v==true or v=='true' or v=='1' or v==1 then return 'enabled' end
  if v==false or v=='false' or v=='0' or v==0 then return 'disabled' end
  return 'unknown'
end
-- Scaled half-axis vectors preserve orientation, including signed/nonuniform scale.
local function orientedBox(obj,b)
  local localBox=obj:getObjBox()
  local a,z=localBox.minExtents,localBox.maxExtents
  local scale=obj:getScale()
  local transform=obj:getTransform()
  local u,v,w,t=transform:getColumn(0),transform:getColumn(1),transform:getColumn(2),transform:getColumn(3)
  local cx,cy,cz=(a.x+z.x)*.5*scale.x,(a.y+z.y)*.5*scale.y,(a.z+z.z)*.5*scale.z
  local hx,hy,hz=(z.x-a.x)*.5*scale.x,(z.y-a.y)*.5*scale.y,(z.z-a.z)*.5*scale.z
  local x,y,Z=t.x+u.x*cx+v.x*cy+w.x*cz,t.y+u.y*cx+v.y*cy+w.y*cz,t.z+u.z*cx+v.z*cy+w.z*cz
  local ux,uy,uz=u.x*hx,u.y*hx,u.z*hx
  local vx,vy,vz=v.x*hy,v.y*hy,v.z*hy
  local wx,wy,wz=w.x*hz,w.y*hz,w.z*hz
  local abs,max=math.abs,math.max
  local ex,ey,ez=abs(ux)+abs(vx)+abs(wx),abs(uy)+abs(vy)+abs(wy),abs(uz)+abs(vz)+abs(wz)
  -- Native float32 world bounds round at large world coordinates.
  local tolerance=.001+2e-7*max(abs(b.minx),abs(b.miny),abs(b.minz),abs(b.maxx),abs(b.maxy),abs(b.maxz))
  if not (abs(x-ex-b.minx)<=tolerance and abs(x+ex-b.maxx)<=tolerance
    and abs(y-ey-b.miny)<=tolerance and abs(y+ey-b.maxy)<=tolerance
    and abs(Z-ez-b.minz)<=tolerance and abs(Z+ez-b.maxz)<=tolerance) then return nil end
  return {cx=x,cy=y,cz=Z,ux=ux,uy=uy,uz=uz,vx=vx,vy=vy,vz=vz,wx=wx,wy=wy,wz=wz}
end
local function sceneRecord(obj)
  local class=obj:getClassName()
  if nonphysical[class] then return nil,'excluded',class end
  if not obj.getWorldBox then return nil,'invalidBounds' end
  local b=M.fromBox(obj:getWorldBox())
  if not b then return nil,'invalidBounds' end
  b.id='scene:'..obj:getID();b.class=class;b.source='scene'
  local mode=obj.getField and obj:getField('collisionType',0)
  b.collisionType=mode
  local state=flag(obj.getField and obj:getField('collisionEnabled',0))
  if obj.isCollisionEnabled then
    local enabled=flag(obj:isCollisionEnabled())
    if enabled~='unknown' then state=enabled end
  end
  if type(mode)=='string' and mode:lower()=='none' then state='disabled' end
  -- A configured mesh does not prove that it contains collision triangles.
  if state=='unknown' and (mode=='Collision Mesh' or mode=='Visible Mesh' or mode=='Visible Mesh Final') then state='configured' end
  b.collision=state
  if state=='disabled' then return b end
  local model=obj.getField and obj:getField('shapeName',0)
  if type(model)=='string' and model~='' then b.model=model end
  if class=='TSStatic' then b.obb=orientedBox(obj,b) end
  return classify(b)
end
local function forestRecord(item,forestId,forestState)
  local b=M.fromBox(item:getWorldBox())
  if not b then return nil,'invalidBounds' end
  b.id='forest:'..forestId..':'..item:getKey();b.class='ForestItem';b.source='forest'
  local data=item:getData()
  local collidable
  if data then
    if data.getField then collidable=data:getField('collidable',0) else collidable=data.collidable end
  end
  b.collision=flag(collidable)
  if forestState=='disabled' then b.collision='disabled' end
  if b.collision~='disabled' and data then
    local model=data.getField and data:getField('shapeFile',0) or data.shapeFile
    if type(model)=='string' and model~='' then b.model=model end
  end
  return classify(b)
end
local function append(region,seen,b,reason,class)
  if not b then
    region.counts[reason]=region.counts[reason]+1
    if class then region.excludedClasses[class]=(region.excludedClasses[class] or 0)+1 end
    return
  end
  if not M.overlaps(b,region.bounds) then region.counts.outside=region.counts.outside+1;return end
  if seen[b.id] then region.counts.duplicates=region.counts.duplicates+1;return end
  seen[b.id]=true
  if b.collision=='disabled' then region.counts.disabled=region.counts.disabled+1;return end
  region.records[#region.records+1]=b
  region.counts[b.source]=region.counts[b.source]+1
  region.counts[b.collision]=region.counts[b.collision]+1
  region.counts[b.geometry]=region.counts[b.geometry]+1
  if b.obb then region.counts.oriented=region.counts.oriented+1
  elseif b.class=='TSStatic' then region.counts.orientedRejected=region.counts.orientedRejected+1 end
end
local function sceneQuery(box,region,seen)
  local mask=bit.bor(SOTStaticShape,SOTStaticObject)
  for _,obj in ipairs(findObjectList(box,mask,0)) do
    local b,reason,class=sceneRecord(obj);append(region,seen,b,reason,class)
  end
end
local function forestQuery(box,region,seen)
  for _,name in ipairs(scenetree.findClassObjects('Forest')) do
    local forest=scenetree.findObject(name)
    if not forest then error('Forest object disappeared during discovery') end
    local data=forest:getData()
    if not data then error('ForestData unavailable') end
    local id=forest:getID()
    local state=forest.isCollisionEnabled and flag(forest:isCollisionEnabled()) or 'unknown'
    for _,item in ipairs(data:getItemsBox(box)) do
      local b,reason=forestRecord(item,id,state);append(region,seen,b,reason)
    end
  end
end
local function runSource(region,name,fn,box,seen)
  -- The new engine bindings are not yet validated outside the editor.
  -- One protected boundary per discovery source, not per record or physics tick.
  local ok,err=pcall(fn,box,region,seen)
  region.sources[name]={status=ok and 'queried' or 'failed',error=not ok and tostring(err) or nil}
end
function M.acquire(bounds,generation)
  local region={bounds=bounds,worldGeneration=generation,records={},sources={},excludedClasses={},coverage='unverified',
    counts={scene=0,forest=0,enabled=0,disabled=0,configured=0,unknown=0,invalidBounds=0,excluded=0,outside=0,duplicates=0,candidate=0,compound=0,oriented=0,orientedRejected=0}}
  local ok,box=pcall(nativeBox,bounds)
  if not ok then region.status='unavailable';region.error=tostring(box);return region end
  local seen={}
  runSource(region,'scene',sceneQuery,box,seen)
  runSource(region,'forest',forestQuery,box,seen)
  local s,f=region.sources.scene.status,region.sources.forest.status
  region.status=s=='queried' and f=='queried' and region.counts.invalidBounds==0 and 'observed'
    or ((s=='queried' or f=='queried' or #region.records>0) and 'partial' or 'unavailable')
  return region
end
function M.build(region)
  local index={region=region}
  if #region.records==0 then return index end -- native tree cannot build an empty input
  local tree=require('kdtreebox2d').new(#region.records)
  for i,b in ipairs(region.records) do tree:preLoad(i,b.minx,b.miny,b.maxx,b.maxy) end
  tree:build();index.tree=tree
  return index
end
function M.queryIndex(index,bounds,out)
  for i=#out,1,-1 do out[i]=nil end
  local region=index.region
  if not M.contains(region.bounds,bounds) then return nil,'outside_snapshot' end
  if index.tree then
    for i in index.tree:queryNotNested(bounds.minx,bounds.miny,bounds.maxx,bounds.maxy) do
      local b=region.records[i]
      if b.minz<=bounds.maxz and b.maxz>=bounds.minz then out[#out+1]=i end
    end
  end
  return out,region.status
end
-- Explicit diagnostic cross-check, never a production discovery fallback.
function M.auditClasses(region)
  local seen={};for _,b in ipairs(region.records) do seen[b.id]=true end
  local result={}
  for _,class in ipairs({'TSStatic','StaticShape','MeshRoad','ProceduralMesh','GroundPlane'}) do
    local row={class=class,intersecting=0,missing=0,missingEnabled=0,missingConfigured=0,missingUnknown=0,invalidBounds=0,unavailableObjects=0,missingIds={}}
    local ok,err=pcall(function()
      for _,name in ipairs(scenetree.findClassObjects(class)) do
        local obj=scenetree.findObject(name)
        if obj then
          local b,reason=sceneRecord(obj)
          if reason=='invalidBounds' then row.invalidBounds=row.invalidBounds+1 end
          if b and b.collision~="disabled" and M.overlaps(region.bounds,b) then
            row.intersecting=row.intersecting+1
            if not seen[b.id] then
              row.missing=row.missing+1
              if b.collision=='enabled' then row.missingEnabled=row.missingEnabled+1
              elseif b.collision=='configured' then row.missingConfigured=row.missingConfigured+1
              elseif b.collision=='unknown' then row.missingUnknown=row.missingUnknown+1 end
              if #row.missingIds<20 then row.missingIds[#row.missingIds+1]=b.id end
            end
          end
        else row.unavailableObjects=row.unavailableObjects+1 end
      end
    end)
    row.status=ok and 'queried' or 'failed';if not ok then row.error=tostring(err) end
    result[#result+1]=row
  end
  return result
end
return M
