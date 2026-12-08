local M={preview=false}
local storage=require('envTraffic/config/storage')
local mesh=require('envTraffic/presentation/polmavAttachmentMesh')
local materials=require('envTraffic/presentation/materials')
local conePose=require('envTraffic/presentation/lightConePose')
local FILE='polmav_gun.json'
local min,max=math.min,math.max
M.fields={
  {'x',.48,-5,5,'X (left + / right -)','%.3f m'},
  {'y',-1.85,-8,8,'Y (rear + / forward -)','%.3f m'},
  {'z',-.82,-5,5,'Z (up + / down -)','%.3f m'},
  {'diameter',.10,.025,1,'Housing diameter','%.3f m'},
  {'depth',.42,.05,2,'Housing length','%.3f m'},
  {'opening',.55,.1,.95,'Black muzzle opening / diameter','%.2f'},
  {'supportDiameter',.05,.025,.5,'Support diameter','%.3f m'},
  {'supportLength',.55,.05,2,'Support length','%.3f m'},
}
local cfg,revision=nil,0
local fields={}
for _,f in ipairs(M.fields) do fields[f[1]]=f end
local position={0,0,0}
local activationDistanceSq=75*75
local firingDistanceSq=30*30
local function apply(data)
  cfg={enabled=data.enabled~=false}
  for _,f in ipairs(M.fields) do
    local v=data[f[1]]
    if type(v)~='number' or v~=v then v=f[2] end
    cfg[f[1]]=max(f[3],min(f[4],v))
  end
  position[1],position[2],position[3]=cfg.x,cfg.y,cfg.z
  revision=revision+1
end
function M.get()
  if not cfg then apply(storage.readSetting(FILE) or {}) end
  return cfg
end
function M.set(key,value)
  local c=M.get()
  local f=fields[key]
  if f then
    if type(value)~='number' or value~=value then return end
    value=max(f[3],min(f[4],value))
  elseif key=='enabled' then value=value==true
  else return end
  if c[key]==value then return end
  c[key]=value
  if key=='x' or key=='y' or key=='z' then
    position[1],position[2],position[3]=c.x,c.y,c.z
  elseif key~='enabled' then revision=revision+1 end
end
function M.reset() apply({}) end
function M.reload() apply(storage.readSetting(FILE) or {}) end
function M.save() return storage.writeSetting(FILE,M.get()) end
function M.create(owner,runtimeMaterials)
  M.get()
  local body=assert(materials.register(owner.name..'_PoliceGunBodyMaterial',{
    version=1.5,Stages={{baseColorFactor={.055,.055,.055,1},metallicFactor=.15,roughnessFactor=.75}}
  },nil,runtimeMaterials,nil,nil,nil,nil,true))
  local opening=assert(materials.register(owner.name..'_PoliceGunOpeningMaterial',{
    version=1.5,Stages={{baseColorFactor={.005,.005,.005,1},metallicFactor=0,roughnessFactor=1}}
  },nil,runtimeMaterials,nil,nil,nil,nil,true))
  return {housing=mesh.createMesh(owner,'_PoliceGunHousing',mesh.cylinder(body),true),
    opening=mesh.createMesh(owner,'_PoliceGunOpening',mesh.disc(opening,.005,1),true),
    support=mesh.createMesh(owner,'_PoliceGunSupport',mesh.cylinder(body),true),
    supportCenter={0,0,0},muzzle={0,0,0},direction={0,-1,0},active=false,revision=-1}
end
-- XYZ retains the forward-facing muzzle location; the housing centre is the swivel pivot.
local function aim(slot,pose,target,rangeSq)
  local half=cfg.depth*.5
  local x,y,z=position[1],position[2]+half,position[3]
  local dx,dy,dz=0,-1,0
  if target then
    local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
    local tx,ty,tz=target.x-p.x,target.y-p.y,target.z-p.z
    if tx*tx+ty*ty+tz*tz>rangeSq then return false end
    dx=-(tx*r.x+ty*r.y+tz*r.z)-x
    dy=-(tx*f.x+ty*f.y+tz*f.z)-y
    dz=tx*u.x+ty*u.y+tz*u.z-z
    local len=math.sqrt(dx*dx+dy*dy+dz*dz)
    if len<=half+cfg.depth*.005+.005 then return false end
    dx,dy,dz=dx/len,dy/len,dz/len
  end
  local muzzle,dir=slot.muzzle,slot.direction
  muzzle[1],muzzle[2],muzzle[3]=x+dx*half,y+dy*half,z+dz*half
  dir[1],dir[2],dir[3]=dx,dy,dz
  return true
end
function M.present(slot,pose,target,operational)
  local active=operational and ((cfg.enabled and target and aim(slot,pose,target,activationDistanceSq)) or (M.preview and aim(slot,pose,nil)))
  if not active then
    if slot.active then
      slot.housing:setHidden(true);slot.opening:setHidden(true);slot.support:setHidden(true)
      slot.active=false
    end
    return
  end
  if slot.revision~=revision then
    local radius=cfg.diameter*.5
    slot.housing:setScale(vec3(radius,cfg.depth,radius))
    slot.opening:setScale(vec3(radius*cfg.opening,cfg.depth,radius*cfg.opening))
    mesh.scaleSupport(slot,cfg)
    slot.revision=revision
  end
  local px,py,pz,qx,qy,qz,qw=conePose.place(slot.housing,slot.muzzle,slot.direction,pose,0)
  slot.opening:setPosRot(px,py,pz,qx,qy,qz,qw)
  mesh.placeSupport(slot,slot.muzzle,slot.direction,cfg.depth,pose)
  if not slot.active then
    slot.housing:setHidden(false);slot.opening:setHidden(false);slot.support:setHidden(false)
    slot.active=true
  end
end
function M.firingTransform(slot,pose,target)
  if not aim(slot,pose,target,firingDistanceSq) then return nil end
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local m,d=slot.muzzle,slot.direction
  local offset=cfg.depth*.005+.005
  local x,y,z=m[1]+d[1]*offset,m[2]+d[2]*offset,m[3]+d[3]*offset
  local dx,dy,dz=d[1],d[2],d[3]
  return {x=p.x-r.x*x-f.x*y+u.x*z,y=p.y-r.y*x-f.y*y+u.y*z,z=p.z-r.z*x-f.z*y+u.z*z},
    {x=-r.x*dx-f.x*dy+u.x*dz,y=-r.y*dx-f.y*dy+u.y*dz,z=-r.z*dx-f.z*dy+u.z*dz}
end
function M.spreadDirection(dir)
  if math.random()>=.65 then return dir end
  local angle=math.rad(3+5*math.random())
  local azimuth=2*math.pi*math.random()
  local x,y,z=dir.x,dir.y,dir.z
  local rx,ry,rz
  if math.abs(z)<.94 then rx,ry,rz=-y,x,0 else rx,ry,rz=z,0,-x end
  local inv=1/math.sqrt(rx*rx+ry*ry+rz*rz)
  rx,ry,rz=rx*inv,ry*inv,rz*inv
  local a=math.sin(angle)*math.cos(azimuth)
  local b=math.sin(angle)*math.sin(azimuth)
  local c=math.cos(angle)
  return {x=x*c+rx*a+(y*rz-z*ry)*b,
    y=y*c+ry*a+(z*rx-x*rz)*b,z=z*c+rz*a+(x*ry-y*rx)*b}
end
return M
