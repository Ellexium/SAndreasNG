-- Prepared solid missile PMs. Never create a ProceduralMesh during firing.
local M={}
local scene=require('envTraffic/presentation/sceneFolders')
local pm=require('envTraffic/presentation/pmMaterialFirst')
local appearance=require('envTraffic/config/aircraftMissileAppearance')
local missileTrail=require('envTraffic/presentation/missileTrail')
local pi,sin,cos,sqrt=math.pi,math.sin,math.cos,math.sqrt
local POOL=20
local PARK_Z=-12000
local nextId=0
local owners={}
local previews={}
local function quaternion(r,f,u)
  local m00,m01,m02=r.x,f.x,u.x
  local m10,m11,m12=r.y,f.y,u.y
  local m20,m21,m22=r.z,f.z,u.z
  local x,y,z,w
  local tr=m00+m11+m22
  if tr>0 then local a=sqrt(tr+1)*2;w=.25*a;x=(m21-m12)/a;y=(m02-m20)/a;z=(m10-m01)/a
  elseif m00>m11 and m00>m22 then local a=sqrt(1+m00-m11-m22)*2;w=(m21-m12)/a;x=.25*a;y=(m01+m10)/a;z=(m02+m20)/a
  elseif m11>m22 then local a=sqrt(1+m11-m00-m22)*2;w=(m02-m20)/a;x=(m01+m10)/a;y=.25*a;z=(m12+m21)/a
  else local a=sqrt(1+m22-m00-m11)*2;w=(m10-m01)/a;x=(m02+m20)/a;y=(m12+m21)/a;z=.25*a end
  local n=sqrt(x*x+y*y+z*z+w*w)
  return -x/n,-y/n,-z/n,w/n
end
local function put(obj,state)
  local x,y,z,w=quaternion(state.right,state.forward,state.up)
  local p=state.pos
  obj:setPosRot(p.x,p.y,p.z,x,y,z,w)
end
local function material(color,tag)
  nextId=nextId+1
  local name='EnvTrafficMissileMaterial_'..nextId..'_'..tag
  local obj=assert(createObject('Material'),'Missile material creation failed')
  obj:setField('mapTo',0,name)
  obj:setField('baseColorFactor',0,('%g %g %g 1'):format(color[1],color[2],color[3]))
  obj:setField('metallicFactor',0,'0.12')
  obj:setField('roughnessFactor',0,'0.76')
  obj:setField('doubleSided',0,'1')
  obj.canSave=false
  obj:registerObject(name);obj:flush();obj:reload()
  return name,obj
end
local function section(name,back,front,backRadius,frontRadius,ox,oy,oz)
  local segments=16
  local s={material=name,verts={},normals={},uvs={},faces={}}
  -- Two triangles per side. Positions are missile-local, facing +Y.
  for i=0,segments-1 do
    local a,b=2*pi*i/segments,2*pi*(i+1)/segments
    local ax,az=cos(a),sin(a)
    local bx,bz=cos(b),sin(b)
    local nx,nz=cos((a+b)*.5),sin((a+b)*.5)
    local function vertex(x,y,z,u,v)
      local j=#s.verts
      s.verts[j+1]={x=x+ox,y=y+oy,z=z+oz}
      s.normals[j+1]={x=nx,y=(backRadius-frontRadius)/(front-back),z=nz}
      s.uvs[j+1]={u=u,v=v}
      return j
    end
    local a0=vertex(ax*backRadius,back,az*backRadius,i/segments,0)
    local b0=vertex(bx*backRadius,back,bz*backRadius,(i+1)/segments,0)
    local a1=vertex(ax*frontRadius,front,az*frontRadius,i/segments,1)
    local b1=vertex(bx*frontRadius,front,bz*frontRadius,(i+1)/segments,1)
    local triangles=frontRadius==0 and {a0,a1,b0} or {a0,a1,b0,b0,a1,b1}
    for _,j in ipairs(triangles) do s.faces[#s.faces+1]={v=j,n=j,u=j} end
  end
  return s
end
local function cap(sectionData,y,radius,up,ox,oy,oz)
  if radius<=0 then return end
  local segments=16
  local center=#sectionData.verts
  sectionData.verts[center+1]={x=ox,y=y+oy,z=oz}
  sectionData.normals[center+1]={x=0,y=up,z=0}
  sectionData.uvs[center+1]={u=.5,v=.5}
  for i=0,segments-1 do
    local a,b=2*pi*i/segments,2*pi*(i+1)/segments
    local function vertex(angle)
      local x,z=cos(angle),sin(angle)
      local idx=#sectionData.verts
      sectionData.verts[idx+1]={x=ox+x*radius,y=y+oy,z=oz+z*radius}
      sectionData.normals[idx+1]={x=0,y=up,z=0}
      sectionData.uvs[idx+1]={u=.5+x*.5,v=.5+z*.5}
      return idx
    end
    local v1,v2=vertex(a),vertex(b)
    local order=up<0 and {center,v1,v2} or {center,v2,v1}
    for _,id in ipairs(order) do sectionData.faces[#sectionData.faces+1]={v=id,n=id,u=id} end
  end
end
local function build(profile,names)
  local a,b,c=profile.rearLength,profile.bodyLength,profile.noseLength
  local back=-(a+b+c)*.5
  local rear=section(names[1],back,back+a,profile.rearRadius,profile.rearFrontRadius,
    profile.rearX,profile.rearY,profile.rearZ)
  local body=section(names[2],back+a,back+a+b,profile.bodyRadius,profile.bodyRadius,
    profile.bodyX,profile.bodyY,profile.bodyZ)
  local nose=section(names[3],back+a+b,back+a+b+c,profile.noseBaseRadius,profile.tipRadius,
    profile.noseX,profile.noseY,profile.noseZ)
  cap(rear,back,profile.rearRadius,-1,profile.rearX,profile.rearY,profile.rearZ)
  cap(nose,back+a+b+c,profile.tipRadius,1,profile.noseX,profile.noseY,profile.noseZ)
  return {rear,body,nose}
end
local function createPool(model,count,profile)
  local owner=scene.createVehicle('missile_'..model)
  local names,mats={},{}
  for i,part in ipairs({'rear','body','nose'}) do
    local mat,obj=material({profile[part..'R'],profile[part..'G'],profile[part..'B']},part)
    names[i],mats[i]=mat,obj
  end
  local geometry=build(profile,names)
  local snapshot={}
  for k,v in pairs(profile) do snapshot[k]=v end
  local pool={owner=owner,model=model,slots={},mats=mats,names=names,profile=snapshot,active=0}
  for i=1,count do
    nextId=nextId+1
    local name='EnvTrafficMissileSolid_'..nextId
    local obj=assert(createObject('ProceduralMesh'),'Missile PM creation failed')
    obj.canSave=false;obj:registerObject(name)
    scene.add(owner,'Missile',obj)
    obj:setScale(vec3(1,1,1))
    obj:setPosRot(0,0,PARK_Z,0,0,0,1)
    obj:setHidden(true)
    local slot={obj=obj,pool=pool,busy=false}
    pool.slots[i]=slot
    pm.create(obj,name,geometry,nil,slot)
  end
  return pool
end
local function destroy(pool)
  scene.destroyVehicle(pool.owner)
  for _,mat in ipairs(pool.mats) do mat:delete() end
end
local function retire(pool)
  pool.retired=true
  if pool.active==0 then destroy(pool) end
end
function M.prepare(owner,model)
  if owners[owner] then return true end
  missileTrail.prepare()
  owners[owner]=createPool(model,POOL,appearance.getLive(model))
  return true
end
function M.acquire(owner,visible)
  local pool=owners[owner]
  if not pool then return nil end
  for _,slot in ipairs(pool.slots) do
    if not slot.busy then
      slot.busy=true;pool.active=pool.active+1
      slot.visible=visible~=false
      slot.obj:setHidden(not slot.visible)
      return slot
    end
  end
end
function M.setVisible(slot,visible)
  if slot and slot.visible~=visible then
    slot.visible=visible
    slot.obj:setHidden(not visible)
  end
end
function M.release(slot)
  if not slot or not slot.busy then return end
  slot.busy=false
  slot.visible=false
  local pool=slot.pool
  pool.active=pool.active-1
  slot.obj:setHidden(true)
  slot.obj:setPosRot(0,0,PARK_Z,0,0,0,1)
  if pool.retired and pool.active==0 then destroy(pool) end
end
function M.place(slot,state)
  if slot then put(slot.obj,state) end
end
function M.retireOwner(owner)
  local pool=owners[owner]
  if pool then owners[owner]=nil;retire(pool) end
end
function M.updatePreview(model,profile)
  local pool=previews[model]
  if not pool then return false end
  local old=pool.profile
  local shapeChanged=false
  for _,key in ipairs({'rearLength','rearRadius','rearFrontRadius','rearX','rearY','rearZ',
    'bodyLength','bodyRadius','bodyX','bodyY','bodyZ',
    'noseLength','noseBaseRadius','tipRadius','noseX','noseY','noseZ'}) do
    if old[key]~=profile[key] then shapeChanged=true;break end
  end
  for i,part in ipairs({'rear','body','nose'}) do
    if old[part..'R']~=profile[part..'R'] or old[part..'G']~=profile[part..'G'] or old[part..'B']~=profile[part..'B'] then
      local mat=pool.mats[i]
      mat:setField('baseColorFactor',0,('%g %g %g 1'):format(profile[part..'R'],profile[part..'G'],profile[part..'B']))
      mat:flush();mat:reload()
    end
  end
  if shapeChanged then
    local slot=pool.slots[1]
    pm.replace(slot.obj,build(profile,pool.names))
  end
  pool.profile={}
  for k,v in pairs(profile) do pool.profile[k]=v end
  return true
end
function M.showPreview(model,profile)
  local camera=core_camera.getPosition()
  local forward=core_camera.getForward()
  if not camera or not forward then return false,'Camera unavailable' end
  local pool=previews[model]
  if pool then
    M.updatePreview(model,profile)
  else
    pool=createPool(model,1,profile)
    previews[model]=pool
    pool.slots[1].busy=true
    pool.active=1
  end
  local slot=pool.slots[1]
  local fx,fy,fz=forward.x,forward.y,forward.z
  local len=sqrt(fx*fx+fy*fy+fz*fz)
  if len<.001 then pool.active=0;previews[model]=nil;retire(pool);return false,'Camera heading unavailable' end
  fx,fy,fz=fx/len,fy/len,fz/len
  local guide=math.abs(fz)<.94 and {x=0,y=0,z=1} or {x=0,y=1,z=0}
  local rx,ry,rz=fy*guide.z-fz*guide.y,fz*guide.x-fx*guide.z,fx*guide.y-fy*guide.x
  local rn=sqrt(rx*rx+ry*ry+rz*rz)
  rx,ry,rz=rx/rn,ry/rn,rz/rn
  local ux,uy,uz=ry*fz-rz*fy,rz*fx-rx*fz,rx*fy-ry*fx
  local state={pos={x=camera.x+fx*6,y=camera.y+fy*6,z=camera.z+fz*6},
    right={x=rx,y=ry,z=rz},forward={x=fx,y=fy,z=fz},up={x=ux,y=uy,z=uz}}
  slot.obj:setHidden(false)
  put(slot.obj,state)
  return true
end
function M.hidePreview(model)
  local pool=previews[model]
  if pool then previews[model]=nil;pool.active=0;retire(pool) end
end
function M.applyModel(model)
  -- Rebuild in editor/apply path, never when the trigger is held.
  for owner,pool in pairs(owners) do
    if pool.model==model then
      owners[owner]=createPool(model,POOL,appearance.getLive(model))
      retire(pool)
    end
  end
end
function M.clear()
  for owner,pool in pairs(owners) do owners[owner]=nil;retire(pool) end
  for model,pool in pairs(previews) do previews[model]=nil;pool.active=0;retire(pool) end
end
return M
