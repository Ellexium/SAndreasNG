-- Converter-authored boats. Original COL physical shapes, no synthetic wheel dummies.
local M={}
local discovery=require('envTraffic/catalog/discovery')
local collisionDonor=require('envTraffic/catalog/collisionDonor')
local abs,max,min=math.abs,math.max,math.min
local function triple(t)
  if type(t)~='table' then return end
  local x,y,z=tonumber(t[1]),tonumber(t[2]),tonumber(t[3])
  if x and y and z and x==x and y==y and z==z and abs(x)<1000 and abs(y)<1000 and abs(z)<1000 then return x,y,z end
end
local function read(path)
  local ok,value=pcall(function() return jsonReadFile(path) end)
  return ok and type(value)=='table' and value
end
function M.catalog()
  local rows={}
  for _,row in ipairs(discovery.boats()) do rows[#rows+1]=row.model end
  return rows
end
function M.resolve(id,full)
  id=tostring(id or ''):lower()
  if not id:match('^[%w_%-]+$') then return nil,'Unsafe boat model ID' end
  local row=discovery.boat(id)
  if not row then return nil,'No EnvTrafficBoat descriptor for '..id..' in /EnvTraffic_Boats/' end
  local d=row.descriptor
  if full then
    local reason
    d,reason=discovery.loadDescriptor(row)
    if not d then return nil,reason end
  end
  local dae=((d or {}).geometry or {}).dae
  if d.format~='EnvTrafficBoat' or type(dae)~='string' or not dae:match('^[%w_%-]+%.dae$')
      or (d.collision~='collision.json' and d.collision~=nil) or type((d.handling or {}).rawLine)~='string'
      or type((d.boatHandling or {}).rawLine)~='string' then
    return nil,'Incomplete converted boat descriptor for '..id
  end
  local path=row.base..dae
  if FS and FS.fileExists and not FS:fileExists(path) then return nil,'Boat DAE missing: '..path end
  return {model=id,kind='boat',name=d.displayName or id,descriptor=d,base=row.base,dae=path}
end
function M.geometry(asset)
  local d=asset.descriptor
  local bounds=((d.geometry or {}).chassisBounds or (d.geometry or {}).bounds or {})
  local x0,y0,z0=triple(bounds.minimum)
  local x1,y1,z1=triple(bounds.maximum)
  if not x0 or not x1 or x1<=x0 or y1<=y0 or z1<=z0 then return nil,'Invalid boat chassis bounds' end
  local col=collisionDonor.load(asset,'boat')
  local tr=col and col.beamngTransform
  if not col or col.coordinateSpace~='GTA_SA_vehicle_local' or not tr
      or tr.appliedToData~=false or type(tr.axisSigns)~='table'
      or tr.axisSigns[1]~=-1 or tr.axisSigns[2]~=-1 or tr.axisSigns[3]~=1 then
    return nil,'Missing or incompatible original boat COL'
  end
  local scale=tonumber(tr.scale)
  if not scale or scale<=0 or scale>2 then return nil,'Invalid boat COL scale' end
  -- COL spheres and triangles use the pre-V498 local orientation.
  -- The DAE/render path already handles axis reversal elsewhere.
  local shape={spheres={},groundSphereIndices={},faces={},source='rockstar_boat_col'}
  for _,sp in ipairs(((col.physical or {}).spheres or {})) do
    local x,y,z=triple(sp.center)
    local r=tonumber(sp.radius)
    if x and r and r>.025 and r<20 and #shape.spheres<512 then
      shape.spheres[#shape.spheres+1]={x*scale,y*scale,z*scale,r*scale}
      shape.groundSphereIndices[#shape.groundSphereIndices+1]=#shape.spheres
    end
  end
  local mesh=((col.physical or {}).mesh or {})
  for _,face in ipairs(mesh.faces or {}) do
    if #shape.faces>=128 then break end
    local indices=face.indices
    if type(indices)=='table' and #indices==3 then
      local tri={}
      for _,index in ipairs(indices) do
        local x,y,z=triple((mesh.vertices or {})[(tonumber(index) or -2)+1])
        if not x then break end
        tri[#tri+1]=x*scale;tri[#tri+1]=y*scale;tri[#tri+1]=z*scale
      end
      if #tri==9 then shape.faces[#shape.faces+1]=tri end
    end
  end
  if #shape.spheres==0 then return nil,'Boat COL contains no collision spheres' end
  -- Rockstar COL spheres surround the hull as a sparse contact shell.
  -- A boat displaces the WATER INSIDE that shell as well, so a literal sum
  -- or union of sphere volumes is not a watertight displacement model.
  -- Reconstruct the OUTER hull envelope at horizontal slices from the
  -- original sphere cross-sections, fill its interior once, and cache it as
  -- disjoint vertical displacement columns. No new collision is created.
  local minX,maxX,minY,maxY,minZ,maxZ=math.huge,-math.huge,math.huge,-math.huge,math.huge,-math.huge
  for _,sp in ipairs(shape.spheres) do
    minX=min(minX,sp[1]-sp[4]);maxX=max(maxX,sp[1]+sp[4])
    minY=min(minY,sp[2]-sp[4]);maxY=max(maxY,sp[2]+sp[4])
    minZ=min(minZ,sp[3]-sp[4]);maxZ=max(maxZ,sp[3]+sp[4])
  end
  local function hull(points)
    if #points<3 then return nil end
    table.sort(points,function(a,b) if a[1]==b[1] then return a[2]<b[2] end return a[1]<b[1] end)
    local function winding(o,a,b) return (a[1]-o[1])*(b[2]-o[2])-(a[2]-o[2])*(b[1]-o[1]) end
    local lower={}
    for _,pt in ipairs(points) do
      while #lower>=2 and winding(lower[#lower-1],lower[#lower],pt)<=0 do table.remove(lower) end
      lower[#lower+1]=pt
    end
    local upper={}
    for i=#points,1,-1 do
      local pt=points[i]
      while #upper>=2 and winding(upper[#upper-1],upper[#upper],pt)<=0 do table.remove(upper) end
      upper[#upper+1]=pt
    end
    table.remove(lower);table.remove(upper)
    for _,pt in ipairs(upper) do lower[#lower+1]=pt end
    return #lower>=3 and lower
  end
  local function inside(poly,x,y)
    if not poly then return false end
    local yes=false
    local j=#poly
    for i=1,#poly do
      local a,b=poly[i],poly[j]
      if (a[2]>y)~=(b[2]>y) and
         x < (b[1]-a[1])*(y-a[2])/(b[2]-a[2])+a[1] then yes=not yes end
      j=i
    end
    return yes
  end
  local stepX,stepY,stepZ=.20,.28,.12
  local nx=max(1,math.ceil((maxX-minX)/stepX))
  local ny=max(1,math.ceil((maxY-minY)/stepY))
  local nz=max(1,math.ceil((maxZ-minZ)/stepZ))
  local dx,dy,dz=(maxX-minX)/nx,(maxY-minY)/ny,(maxZ-minZ)/nz
  local slices={}
  for iz=0,nz-1 do
    local z=minZ+(iz+.5)*dz
    local points={}
    for _,sp in ipairs(shape.spheres) do
      local sq=sp[4]*sp[4]-(z-sp[3])*(z-sp[3])
      if sq>0 then
        local r=math.sqrt(sq)
        for k=0,7 do
          local t=k*math.pi/4
          points[#points+1]={sp[1]+r*math.cos(t),sp[2]+r*math.sin(t)}
        end
      end
    end
    slices[#slices+1]=hull(points)
  end
  local columns,capacity={},0
  for ix=0,nx-1 do
    local x=minX+(ix+.5)*dx
    for iy=0,ny-1 do
      local y=minY+(iy+.5)*dy
      local intervals={}
      local lo=nil
      for iz=1,nz do
        local occupied=inside(slices[iz],x,y)
        if occupied and not lo then lo=minZ+(iz-1)*dz end
        if not occupied and lo then
          intervals[#intervals+1]={lo,minZ+(iz-1)*dz};lo=nil
        end
      end
      if lo then intervals[#intervals+1]={lo,maxZ} end
      if #intervals>0 then
        for _,interval in ipairs(intervals) do capacity=capacity+(interval[2]-interval[1])*dx*dy end
        columns[#columns+1]={x=x,y=y,intervals=intervals,area=dx*dy}
      end
    end
  end
  shape.buoyancyColumns=columns
  shape.buoyancyCapacity=capacity
  shape.buoyancyModel='rockstar_col_filled_outer_hull'
  shape.donorModel=col.donorModel
  -- Keep the actual COL spheres untouched for world contacts and debug.
  local front=max(.1,-y0);local rear=max(.1,y1)
  -- Boats have no landing gear or fabricated underside contact points.
  -- The authored Rockstar COL spheres supply ground, object and debug geometry.
  return {lower={-x1,-y1,z0},upper={-x0,-y0,z1},
    halfWidth=max(.1,(x1-x0)*.5),frontExtent=front,rearExtent=rear,halfHeight=max(abs(z0),abs(z1)),
    bottomExtent=max(.1,-z0),topExtent=max(.1,z1),
    collision=shape,collisionHull=shape,dummies=d.dummies,contactMode='original_col_only',
    source='catalog_boat_dff_col',model=asset.model}
end
return M
