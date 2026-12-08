-- Resolve missing non-car Rockstar COL data from a same-class authored vehicle.
-- Selection and scaling happen at spawn, not in the contact or render loops.
local M={}
local discovery=require('envTraffic/catalog/discovery')
local abs,ln,min=math.abs,math.log,math.min
local generations={}
local cache={}
local pools={helicopter='helicopters',plane='planes',hovercraft='hovercrafts',boat='boats'}

local function bounds(row)
  local g=row.descriptor.geometry or {}
  local b=g.chassisBounds or g.bounds
  if not b or not b.minimum or not b.maximum then return end
  local lo,hi=b.minimum,b.maximum
  local v={}
  for i=1,3 do
    local a,c=lo[i],hi[i]
    if type(a)~='number' or type(c)~='number' or c<=a then return end
    v[i],v[i+3]=a,c
  end
  return v
end

local function score(a,b)
  local s={}
  for i=1,3 do
    local ratio=(a[i+3]-a[i])/(b[i+3]-b[i])
    if ratio<.65 or ratio>1.55 then return end
    s[i]=ratio
  end
  local merit=.36*abs(ln(s[1]))+.44*abs(ln(s[2]))+.20*abs(ln(s[3]))
  if merit>.23 then return end
  return merit,s
end

local function authored(row)
  if row.descriptor.collision~='collision.json' then return end
  local path=row.base..'collision.json'
  local data=jsonReadFile(path)
  if type(data)~='table' or data.schemaVersion~=1 or data.coordinateSpace~='GTA_SA_vehicle_local'
      or not data.physical or not data.physical.spheres or #data.physical.spheres==0 then return end
  local tr=data.beamngTransform
  if not tr or tr.appliedToData~=false or type(tr.axisSigns)~="table" or tr.axisSigns[1]~=-1
      or tr.axisSigns[2]~=-1 or tr.axisSigns[3]~=1 or tr.scale<=0 then return end
  return data
end

local function pool(kind)
  local generation=discovery.get().generation
  if generations[kind]==generation then return cache[kind] end
  local result={}
  for _,row in ipairs(discovery[pools[kind]]()) do
    local b=bounds(row)
    if b and row.descriptor.collision=='collision.json' then
      local col=authored(row)
      if col then result[#result+1]={row=row,bounds=b} end
    end
  end
  generations[kind],cache[kind]=generation,result
  return result
end

function M.load(asset,kind)
  if asset.descriptor.collision=='collision.json' then
    return jsonReadFile(asset.base..'collision.json')
  end
  if asset.descriptor.collision~=nil then return nil end
  local target=bounds({descriptor=asset.descriptor})
  if not target then return nil end
  local best,bs,scales=nil,math.huge,nil
  for _,candidate in ipairs(pool(kind)) do
    if candidate.row.model~=asset.model then
      local merit,s=score(target,candidate.bounds)
      if merit and (merit<bs or (merit==bs and candidate.row.model<best.row.model)) then
        best,bs,scales=candidate,merit,s
      end
    end
  end
  if not best then return nil end
  local src=authored(best.row)
  if not src then return nil end
  local scale=src.beamngTransform.scale
  local d=best.bounds
  local offsets={}
  for i=1,3 do
    offsets[i]=(target[i]+target[i+3]-scales[i]*(d[i]+d[i+3]))*.5
  end
  local function transform(point)
    return {point[1]*scales[1]-offsets[1]/scale,
            point[2]*scales[2]-offsets[2]/scale,
            point[3]*scales[3]+offsets[3]/scale}
  end
  local spheres={}
  for i,sp in ipairs(src.physical.spheres) do
    spheres[i]={center=transform(sp.center),radius=sp.radius*min(scales[1],scales[2],scales[3])}
  end
  local mesh=src.physical.mesh or {}
  local vertices={}
  for i,p in ipairs(mesh.vertices or {}) do vertices[i]=transform(p) end
  local result={schemaVersion=src.schemaVersion,coordinateSpace=src.coordinateSpace,
    beamngTransform=src.beamngTransform,
    physical={spheres=spheres,mesh={vertices=vertices,faces=mesh.faces or {}}},
    donorModel=best.row.model}
  log('I','EnvTrafficCollisionDonor',kind..' '..asset.model..' <- '..best.row.model)
  return result
end
return M
