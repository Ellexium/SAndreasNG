local M={}
local scene=require('envTraffic/presentation/sceneFolders')
local pm=require('envTraffic/presentation/pmMaterialFirst')
local conePose=require('envTraffic/presentation/lightConePose')
local segments=24
local function submesh(name)
  return {material=name,verts={},normals={},uvs={},faces={}}
end
local function vertex(s,x,y,z,nx,ny,nz,u,v)
  local i=#s.verts
  s.verts[i+1]={x=x,y=y,z=z}
  s.normals[i+1]={x=nx,y=ny,z=nz}
  s.uvs[i+1]={u=u,v=v}
  return i
end
local function triangle(s,a,b,c)
  -- ProceduralMesh expects reversed winding; retain outward vertex normals.
  for _,i in ipairs({a,c,b}) do s.faces[#s.faces+1]={v=i,n=i,u=i} end
end
local function disk(s,y,r,normal)
  local center=vertex(s,0,y,0,0,normal,0,.5,.5)
  local first=#s.verts
  for i=0,segments-1 do
    local a=2*math.pi*i/segments
    local x,z=math.cos(a),math.sin(a)
    vertex(s,r*x,y,r*z,0,normal,0,.5+.5*x,.5+.5*z)
  end
  for i=0,segments-1 do
    local a,b=first+i,first+(i+1)%segments
    if normal>0 then triangle(s,center,b,a) else triangle(s,center,a,b) end
  end
end
local function cylinder(name)
  local s=submesh(name)
  for i=0,segments do
    local a=2*math.pi*i/segments
    local x,z=math.cos(a),math.sin(a)
    vertex(s,x,-1,z,x,0,z,i/segments,0)
    vertex(s,x,0,z,x,0,z,i/segments,1)
  end
  for i=0,segments-1 do
    local a=i*2
    triangle(s,a,a+1,a+2)
    triangle(s,a+2,a+1,a+3)
  end
  disk(s,-1,1,-1)
  disk(s,0,1,1)
  return s
end
local function createMesh(owner,suffix,geometry,gun)
  local name=owner.name..suffix
  local obj=assert(createObject('ProceduralMesh'),'POLMAV attachment mesh creation failed')
  obj.canSave=false
  obj:registerObject(name)
  if gun then scene.add(owner,'Weapons',obj,'PoliceGun')
  else scene.add(owner,'SpotLights',obj,'Searchlight') end
  obj:setHidden(true)
  pm.create(obj,name,{geometry},owner)
  return obj
end
M.cylinder=cylinder
function M.disc(name,y,r)
  local s=submesh(name)
  disk(s,y,r,1)
  return s
end
M.createMesh=createMesh
local down={0,0,-1}
function M.scaleSupport(slot,cfg)
  local radius=cfg.supportDiameter*.5
  slot.support:setScale(vec3(radius,cfg.supportLength,radius))
end
function M.placeSupport(slot,position,direction,depth,pose)
  local center=slot.supportCenter
  local half=depth*.5
  for i=1,3 do center[i]=position[i]-direction[i]*half end
  conePose.place(slot.support,center,down,pose,0)
end
return M
