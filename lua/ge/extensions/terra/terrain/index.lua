-- Terra V001: factual TerrainBlock material / hole index, no physics policy.
local parser=require('terra/terrain/terV9')
local regions=require('terra/world/regions')
local M={}
local floor=math.floor
local blocks={}
local status='not_scanned'
local stats={blocks=0,loaded=0,failures=0,holes=0,materialCells=0}
local revision=0
local function field(obj,key)
  if obj and type(obj.getField)=='function' then
    local ok,res=pcall(obj.getField,obj,key,0)
    if ok and res~=nil and res~='' then return res end
  end
  if obj then
    local ok,res=pcall(function() return obj[key] end)
    if ok then return res end
  end
end
local function vector(v)
  if type(v)=='table' or type(v)=='userdata' or type(v)=='cdata' then
    local ok,x,y,z=pcall(function() return tonumber(v.x or v[1]),tonumber(v.y or v[2]),tonumber(v.z or v[3]) end)
    if ok and x and y and z then return x,y,z end
  elseif type(v)=='string' then
    local nums={}
    for word in v:gmatch('[^%s,]+') do nums[#nums+1]=tonumber(word) end
    if nums[1] and nums[2] and nums[3] then return nums[1],nums[2],nums[3] end
  end
end
local function position(obj)
  if type(obj.getPosition)=='function' then
    local ok,res=pcall(obj.getPosition,obj)
    if ok then
      local x,y,z=vector(res)
      if x then return x,y,z end
    end
  end
  return vector(field(obj,'position'))
end
local function rotationSupported(obj)
  local rm=field(obj,'rotationMatrix')
  if rm==nil or rm=='' then return true end -- V296 parity: absent rotation means axis aligned.
  if type(rm)~='string' then return false end
  local numbers={}
  for part in rm:gmatch('[^%s,]+') do numbers[#numbers+1]=tonumber(part) end
  if #numbers~=9 then return false end
  for i=1,9 do
    local wanted=(i==1 or i==5 or i==9) and 1 or 0
    if not numbers[i] or math.abs(numbers[i]-wanted)>0.0001 then return false end
  end
  return true
end
local function sceneNames()
  if not scenetree or type(scenetree.findClassObjects)~='function' then return nil end
  local ok,names=pcall(scenetree.findClassObjects,'TerrainBlock')
  return ok and type(names)=='table' and names or nil
end
local function objectFor(name)
  if type(name)=='table' or type(name)=='userdata' then return name end
  if not scenetree then return nil end
  if type(scenetree.findObject)=='function' then
    local ok,o=pcall(scenetree.findObject,name)
    if ok and o then return o end
  end
  if type(scenetree.findObjectById)=='function' then
    local ok,o=pcall(scenetree.findObjectById,tonumber(name))
    if ok then return o end
  end
end
local function filePath(v)
  if type(v)~='string' or v=='' then return nil end
  v=v:gsub('\\','/')
  if v:sub(1,1)~='/' then v='/'..v end
  return v
end
local function materialNames(path)
  if type(jsonReadFile)~='function' then return {} end
  local meta=path:gsub('%.ter$','.terrain.json')
  local ok,res=pcall(jsonReadFile,meta)
  if ok and type(res)=='table' and type(res.materials)=='table' then return res.materials end
  return {}
end
function M.reset()
  blocks={};status='not_scanned'
  stats={blocks=0,loaded=0,failures=0,holes=0,materialCells=0}
  revision=revision+1
end
function M.reload()
  M.reset()
  local names=sceneNames()
  if not names then
    status='scene_api_unavailable';return false,status
  end
  for _,name in ipairs(names) do
    local b={name=tostring(name),status='object_unavailable'}
    blocks[#blocks+1]=b
    local obj=objectFor(name)
    if obj then
      b.object=obj -- mission-owned; reset/rescan releases it
      local raw=field(obj,'terrainFile')
      local path=filePath(raw)
      local x,y,z=position(obj)
      local square=tonumber(field(obj,'squareSize') or 1)
      b.name=tostring(field(obj,'name') or name)
      b.path=path;b.origin=x and {x,y,z} or nil;b.squareSize=square
      if not path then b.status='no_terrain_file'
      elseif not x or not square or square<=0 or not rotationSupported(obj) then
        b.status='unknown_or_rotated_transform'
      elseif type(readFile)~='function' then b.status='readFile_unavailable'
      else
        local ok,data=pcall(readFile,path)
        local parsed,err
        if ok then parsed,err=parser.decode(data) else err='read_failed' end
        if parsed then
          b.status='indexed';b.size=parsed.size;b.version=parsed.version;b.holes=parsed.holes;b.counts=parsed.counts
          b.layer=parsed.layers;b.x=x;b.y=y;b.materials=materialNames(path)
          b.materialCellCount=parsed.size*parsed.size-parsed.holes
          stats.loaded=stats.loaded+1
          stats.holes=stats.holes+b.holes
          stats.materialCells=stats.materialCells+b.materialCellCount
        else b.status='parse_failed';b.error=err or 'parse_failed' end
      end
    end
    if b.status~='indexed' then stats.failures=stats.failures+1 end
  end
  stats.blocks=#blocks
  if stats.loaded>0 then status=stats.failures==0 and 'ready' or 'partial'
  elseif #blocks==0 then status='ready' -- valid empty scene: no terrain; query => outside
  else status='unavailable' end
  return stats.loaded>0,status
end
-- Numeric terrain membership for hot physics callers. The rich cell API
-- constructs its observation only after performing the same shared lookup.
local function lookupRaw(x,y)
  local block,layer,cx,cy,unknown
  for i=1,#blocks do
    local b=blocks[i]
    if b.layer then
      local tx=floor((x-b.x)/b.squareSize)
      local ty=floor((y-b.y)/b.squareSize)
      if tx>=0 and ty>=0 and tx<b.size and ty<b.size then
        local value=b.layer:byte(ty*b.size+tx+1)
        if block and (value~=layer or b.name~=block.name) then
          return nil,nil,nil,nil,false,true
        end
        block=b;layer=value;cx=tx;cy=ty
      end
    elseif b.status~='object_unavailable' then
      unknown=true
    end
  end
  return layer,block,cx,cy,unknown,false
end
local function validPoint(x,y)
  return type(x)=='number' and type(y)=='number' and x==x and y==y
end
function M.isHoleAt(x,y)
  if not validPoint(x,y) or status=='not_scanned' or
    status=='scene_api_unavailable' or status=='unavailable' then return false end
  local layer,block,_,_,_,ambiguous=lookupRaw(x,y)
  return block~=nil and not ambiguous and layer==255
end
function M.cell(x,y,generation)
  local prefix={worldGeneration=generation,terrainRevision=revision}
  if not validPoint(x,y) then
    prefix.status='unknown';prefix.reason='invalid_coordinates';return prefix
  end
  if status=='not_scanned' or status=='scene_api_unavailable' or status=='unavailable' then
    prefix.status='unknown';prefix.reason=status;return prefix
  end
  local layer,b,cx,cy,unknown,ambiguous=lookupRaw(x,y)
  if ambiguous then
    prefix.status='ambiguous';prefix.reason='overlapping_terrain_blocks';return prefix
  end
  if not b then
    prefix.status=unknown and 'unknown' or 'outside'
    prefix.reason=unknown and 'some_terrain_blocks_unindexed' or nil
    return prefix
  end
  prefix.status=layer==255 and 'hole' or 'material'
  prefix.source='ter_v'..b.version;prefix.confidence='indexed';prefix.terrainId=b.name
  prefix.layerIndex=layer;prefix.cellX=cx;prefix.cellY=cy
  prefix.squareSizeM=b.squareSize
  if layer~=255 then
    prefix.materialName=b.materials[layer+1] or ('layer '..layer)
    prefix.materialNameSource=b.materials[layer+1] and 'terrain_json' or 'index_fallback'
  end
  return prefix
end
function M.snapshot(generation)
  local output={status=status,worldGeneration=generation,terrainRevision=revision,
    blocks=stats.blocks,loaded=stats.loaded,failures=stats.failures,holes=stats.holes,
    materialCells=stats.materialCells,terrains={}}
  for _,b in ipairs(blocks) do
    local item={name=b.name,path=b.path,status=b.status,
      size=b.size,terrainVersion=b.version,squareSize=b.squareSize,origin=b.origin and {b.origin[1],b.origin[2],b.origin[3]} or nil,
      holes=b.holes,materials={}}
    if b.status~='indexed' then item.error=b.error or b.status end
    if b.counts then
      for idx,count in pairs(b.counts) do
        item.materials[#item.materials+1]={index=idx,name=b.materials[idx+1] or ('layer '..idx),cells=count}
      end
      table.sort(item.materials,function(a,c)return a.index<c.index end)
    end
    output.terrains[#output.terrains+1]=item
  end
  return output
end
-- Resolve height coverage lazily; material parsing is not a prerequisite.
local heightPoint
function M.heightAt(x,y)
  if status=='not_scanned' or status=='scene_api_unavailable' then return nil,'unknown' end
  local selected,unknown
  for _,b in ipairs(blocks) do
    if b.heightBounds==nil then
      b.heightBounds=false
      if b.object and b.object.getHeight and b.object.getWorldBox then
        local ok,box=pcall(b.object.getWorldBox,b.object)
        if ok and box then b.heightBounds=regions.fromBox(box) or false end
      end
    end
    local box=b.heightBounds
    if box then
      if x>=box.minx and x<box.maxx and y>=box.miny and y<box.maxy then
        if selected then return nil,'ambiguous' end
        selected=b
      end
    else unknown=true end
  end
  if not selected then return nil,unknown and 'unknown' or 'outside' end
  -- An unknown block can overlap the selected block; do not silently select one.
  if unknown then return nil,'unknown' end
  if selected.layer then
    local tx,ty=floor((x-selected.x)/selected.squareSize),floor((y-selected.y)/selected.squareSize)
    if tx>=0 and ty>=0 and tx<selected.size and ty<selected.size and selected.layer:byte(ty*selected.size+tx+1)==255 then
      return nil,'hole'
    end
  end
  heightPoint=heightPoint or vec3(0,0,0)
  heightPoint.x,heightPoint.y,heightPoint.z=x,y,0
  local h=selected.object:getHeight(heightPoint)
  if type(h)=='number' and h==h and h>-math.huge and h<math.huge then return h,'observed' end
  return nil,'unknown'
end
function M.getRevision()return revision end
function M.getStatus()return status end
return M
