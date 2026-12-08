-- Compiled road-vehicle geometry is immutable; instance material headers share its buffers.
local M={}
local cache=setmetatable({},{__mode='v'})
function M.clear() cache=setmetatable({},{__mode='v'}) end
local function decode(path) return jsonReadFile(path) end
function M.load(h)
  local path=h.compiledPM
  local data=cache[path]
  if data then return data end
  data=decode(path)
  assert(type(data)=='table' and data.schemaVersion==2 and data.coordinateSystem=='beamng-baked-z-up-metres'
    and data.wheelSizingMode=='ide_ratio' and data.faceIndices=='zero-based-independent-v-n-u' and data.flipWinding==true and data.flipV==true,
    'Invalid compiled PM resource: '..path..'; reconvert vehicle')
  assert(data.body and data.wheels and data.manualWheels and data.manualWheelSlots and data.damagePanels,
    'Incomplete compiled PM resource: '..path)
  cache[path]=data
  return data
end
function M.sections(mesh,manual,resolve,panelId)
  local sections,triangles={},0
  for _,src in ipairs(mesh.sections) do
    if not (manual and src.manualOmit) then
      sections[#sections+1]={verts=src.verts,normals=src.normals,uvs=src.uvs,faces=src.faces,
        source=src.material,material=resolve(src.material,panelId)}
      triangles=triangles+#src.faces/3
    end
  end
  return sections,triangles
end
function M.plan(data,sizing)
  local r=data.wheelGeometryRadii
  local plan={front=1,rear=1,middle=1}
  if not sizing or not sizing.hasIde or sizing.mode=='geometry' then return plan end
  if sizing.mode=='ide_ratio' and math.abs(sizing.visualRatio-1)<1e-6 then return plan end
  local front=sizing.mode=='ide_absolute' and sizing.front or r.front
  local rear=sizing.mode=='ide_absolute' and sizing.rear or r.front*sizing.visualRatio
  plan.front=front/r.front;plan.rear=rear/r.rear
  if type(r.middle)=='number' then plan.middle=rear/r.middle end
  for _,scale in pairs(plan) do assert(scale>=0.2 and scale<=5,'Invalid compiled wheel radial scale') end
  return plan
end
local function familyFor(key)
  return key:sub(1,5)=='front' and 'front' or (key:sub(1,6)=='middle' and 'middle' or 'rear')
end
function M.wheel(data,key,plan)
  local mesh=data.wheels[key] or data.manualWheels[key]
  local family=familyFor(key)
  local scale=plan[family]/data.wheelDefaultScale[family]
  if math.abs(scale-1)<1e-6 then return mesh,1 end
  local sections,byMaterial={},{}
  for i,src in ipairs(mesh.sections) do
    local dst={material=src.material,verts={},normals={},uvs=src.uvs,faces=src.faces}
    for j,v in ipairs(src.verts) do dst.verts[j]=v end
    for j,n in ipairs(src.normals) do dst.normals[j]=n end
    sections[i]=dst;byMaterial[src.material]=dst
  end
  for _,range in ipairs(mesh.radialRanges) do
    local dst=byMaterial[range.material]
    local c=range.center
    local factor=plan[family]/range.defaultScale
    for i=range.vertexStart+1,range.vertexStart+range.vertexCount do
      local v=dst.verts[i]
      dst.verts[i]={x=v.x,y=c.y+(v.y-c.y)*factor,z=c.z+(v.z-c.z)*factor}
    end
    for i=range.normalStart+1,range.normalStart+range.normalCount do
      local n=dst.normals[i];local x,y,z=n.x,n.y/factor,n.z/factor
      local len=math.sqrt(x*x+y*y+z*z)
      dst.normals[i]=len>1e-9 and {x=x/len,y=y/len,z=z/len} or n
    end
  end
  return {sections=sections,triangles=mesh.triangles},scale
end
function M.pivots(tank)
  local p={}
  for name,v in pairs(tank.pivots) do p[name]={x=v[1],y=v[2],z=v[3]} end
  return p
end
function M._installStartupTiming(C)
  C.bind('presentation.compiledPM.decode',decode,function(f) decode=f end,false)
  C.wrap(M,'load','presentation.compiledPM.load',false,function(h) return h.compiledPM end)
  C.wrap(M,'sections','presentation.compiledPM.sections',false)
  C.wrap(M,'wheel','presentation.compiledPM.wheel',false)
end
return M
