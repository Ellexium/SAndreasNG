local M={preview=false}
local storage=require('envTraffic/config/storage')
local night=require('envTraffic/presentation/timeOfDay')
local scene=require('envTraffic/presentation/sceneFolders')
local conePose=require('envTraffic/presentation/lightConePose')
local mesh=require('envTraffic/presentation/polmavAttachmentMesh')
local materials=require('envTraffic/presentation/materials')
local FILE='polmav_searchlight.json'
local sqrt,min,max,exp=math.sqrt,math.min,math.max,math.exp
local defaultY,defaultZ=-0.3420201433,-0.9396926208
local activationDistanceSq=75*75
local maxTiltCos=0.08715574275 -- 85 degrees from the local downward axis.
M.fields={
  {'x',0,-5,5,'X (left + / right -)','%.3f m'},
  {'y',-1.6,-8,8,'Y (rear + / forward -)','%.3f m'},
  {'z',-0.784,-5,5,'Z (up + / down -)','%.3f m'},
  {'range',180,5,500,'Cone length / range','%.1f m'},
  {'outerAngle',28,5,120,'Outer cone angle','%.1f deg'},
  {'innerPercent',51,0,100,'Inner cone / core width','%.0f%%'},
  {'intensity',932400,0,1000000,'Intensity','%.0f cd'},
  {'brightness',3.44,0,5,'Brightness multiplier','%.2fx'},
  {'flareScale',25,0,100,'Flare size','%.2fx'},
  {'housingDiameter',0.419,0.05,1.0,'Housing diameter','%.3f m'},
  {'housingDepth',0.322,0.025,1.0,'Housing depth','%.3f m'},
  {'supportDiameter',0.10,0.025,0.5,'Support diameter','%.3f m'},
  {'supportLength',0.55,0.05,2.0,'Support length','%.3f m'},
  {'trackingResponse',5,0.5,20,'Tracking response','%.1f /s'},
}
local fieldsByKey={}
for _,f in ipairs(M.fields) do fieldsByKey[f[1]]=f end
local cfg
local position={0,0,0}
local revision=0
local shapeRevision=0
local function apply(data)
  cfg={enabled=data.enabled~=false,castShadows=data.castShadows~=false,flareEnabled=data.flareEnabled==true}
  for _,f in ipairs(M.fields) do
    local n=data[f[1]]
    if f[1]=='flareScale' and data.flareEnabled==nil and n==1.5 then n=nil end
    if type(n)~='number' or n~=n or n==math.huge or n==-math.huge then n=f[2] end
    cfg[f[1]]=max(f[3],min(f[4],n))
  end
  position[1],position[2],position[3]=cfg.x,cfg.y,cfg.z
  revision=revision+1
  shapeRevision=shapeRevision+1
end
function M.get()
  if not cfg then apply(storage.readSetting(FILE) or {}) end
  return cfg
end
function M.set(key,value)
  local c=M.get()
  local f=fieldsByKey[key]
  if f then
    if type(value)~='number' or value~=value then return end
    value=max(f[3],min(f[4],value))
  elseif key=='enabled' or key=='castShadows' or key=='flareEnabled' then
    value=value==true
  else return end
  if c[key]==value then return end
  c[key]=value
  if key=='x' or key=='y' or key=='z' then
    position[1],position[2],position[3]=c.x,c.y,c.z
  elseif key=='housingDiameter' or key=='housingDepth' or key=='supportDiameter' or key=='supportLength' then
    shapeRevision=shapeRevision+1
  elseif key~='enabled' and key~='trackingResponse' then
    revision=revision+1
  end
end
function M.reset() apply({}) end
function M.reload() apply(storage.readSetting(FILE) or {}) end
function M.save() return storage.writeSetting(FILE,M.get()) end
local function field(obj,k,v) obj:setField(k,0,tostring(v)) end
local function configure(slot)
  local obj=slot.obj
  field(obj,'range',cfg.range)
  field(obj,'innerAngle',cfg.outerAngle*cfg.innerPercent*.01)
  field(obj,'outerAngle',cfg.outerAngle)
  field(obj,'castShadows',cfg.castShadows and 1 or 0)
  field(obj,'flareType',cfg.flareEnabled and 'BNG_SpokeFlare_1' or '')
  field(obj,'flareScale',cfg.flareScale)
  -- Physical candela intensity is authoritative; legacy brightness can overwrite it.
  field(obj,'intensity',cfg.intensity*cfg.brightness)
  slot.revision=revision
end
local function createHousing(owner,runtimeMaterials)
  local bodyName=assert(materials.register(owner.name..'_SearchlightBodyMaterial',{
    version=1.5,Stages={{baseColorFactor={.055,.055,.055,1},metallicFactor=.15,roughnessFactor=.75}}
  },nil,runtimeMaterials,nil,nil,nil,nil,true))
  local lensName=assert(materials.register(owner.name..'_SearchlightLensMaterial',{
    version=1.5,Stages={{baseColorFactor={1,1,1,1},metallicFactor=0,roughnessFactor=.35,
      emissiveFactor={1,1,1},emissiveIntensityNits=20000}}
  },nil,runtimeMaterials,nil,nil,nil,nil,true))
  -- Small lens offset avoids z-fighting with the housing cap.
  return mesh.createMesh(owner,'_SearchlightHousing',mesh.cylinder(bodyName)),
    mesh.createMesh(owner,'_SearchlightLens',mesh.disc(lensName,.005,.94)),
    mesh.createMesh(owner,'_SearchlightSupport',mesh.cylinder(bodyName))
end
local function scaleHousing(slot)
  local radius=cfg.housingDiameter*.5
  local scale=vec3(radius,cfg.housingDepth,radius)
  slot.housing:setScale(scale)
  slot.lens:setScale(scale)
  mesh.scaleSupport(slot,cfg)
  slot.shapeRevision=shapeRevision
end
function M.create(owner,runtimeMaterials)
  M.get()
  local obj=createObject('SpotLight')
  if not obj then log('W','EnvTrafficSearchlight','Could not create POLMAV SpotLight');return nil end
  local slot={obj=obj,active=false,direction={0,defaultY,defaultZ},revision=-1,supportCenter={0,0,0}}
  field(obj,'intensityUnit','cd')
  field(obj,'color','1 1 1 1')
  field(obj,'brightness',1)
  field(obj,'isEnabled',0)
  configure(slot)
  obj.canSave=false
  obj:registerObject(owner.name..'_Searchlight')
  scene.add(owner,'SpotLights',obj,'Searchlight')
  field(obj,'intensity',cfg.intensity*cfg.brightness)
  obj:setLightEnabled(false)
  slot.housing,slot.lens,slot.support=createHousing(owner,runtimeMaterials)
  scaleHousing(slot)
  return slot
end
-- The helicopter scene owner destroys the SpotLight with its other children.
function M.present(slot,pose,target,operational,simDt)
  local active=false
  local dx,dy,dz
  if cfg.enabled and operational and (M.preview or night.night) then
    if target then
      local p=pose.pos
      dx,dy,dz=target.x-p.x,target.y-p.y,target.z-p.z
      active=dx*dx+dy*dy+dz*dz<=activationDistanceSq
    else
      active=M.preview
    end
  end
  local obj=slot.obj
  if not active then
    if slot.active then
      slot.housing:setHidden(true)
      slot.lens:setHidden(true)
      slot.support:setHidden(true)
      obj:setLightEnabled(false)
      slot.active=false
    end
    return
  end
  if slot.revision~=revision then configure(slot) end
  if slot.shapeRevision~=shapeRevision then scaleHousing(slot) end
  local x,y,z=0,defaultY,defaultZ
  if target then
    local r,f,u=pose.right,pose.forward,pose.up
    x=-(dx*r.x+dy*r.y+dz*r.z)-position[1]
    y=-(dx*f.x+dy*f.y+dz*f.z)-position[2]
    z=dx*u.x+dy*u.y+dz*u.z-position[3]
    local len=sqrt(x*x+y*y+z*z)
    if len>1e-5 then
      x,y,z=x/len,y/len,z/len
      if z> -maxTiltCos then
        local h=sqrt(x*x+y*y)
        if h>1e-5 then
          local scale=sqrt(1-maxTiltCos*maxTiltCos)/h
          x,y,z=x*scale,y*scale,-maxTiltCos
        else x,y,z=0,defaultY,defaultZ end
      end
    else x,y,z=0,defaultY,defaultZ end
  end
  local dir=slot.direction
  if simDt<=0 then
    x,y,z=dir[1],dir[2],dir[3]
  elseif slot.active then
    local a=1-exp(-cfg.trackingResponse*min(simDt,.2))
    x,y,z=dir[1]+(x-dir[1])*a,dir[2]+(y-dir[2])*a,dir[3]+(z-dir[3])*a
    local len=sqrt(x*x+y*y+z*z)
    x,y,z=x/len,y/len,z/len
  end
  dir[1],dir[2],dir[3]=x,y,z
  local px,py,pz,qx,qy,qz,qw,fx,fy,fz=conePose.place(slot.housing,position,dir,pose,0)
  slot.lens:setPosRot(px,py,pz,qx,qy,qz,qw)
  mesh.placeSupport(slot,position,dir,cfg.housingDepth,pose)
  -- Keep the light origin just ahead of the lens surface.
  local offset=cfg.housingDepth*.005+.005
  obj:setPosRot(px+fx*offset,py+fy*offset,pz+fz*offset,qx,qy,qz,qw)
  if not slot.active then
    slot.housing:setHidden(false)
    slot.lens:setHidden(false)
    slot.support:setHidden(false)
    obj:setLightEnabled(true)
    slot.active=true
  end
end
return M
