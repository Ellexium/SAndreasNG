-- Independent boat-only DAE mesh and material renderer.
-- No aircraft wheels, animated landing gear, aerodynamic controls or physics.
local M={}
local dae=require('envTraffic/presentation/daeVisual')
local scene=require('envTraffic/presentation/sceneFolders')
local materials=require('envTraffic/presentation/materials')
local pmMaterialFirst=require('envTraffic/presentation/pmMaterialFirst')
local P=require('envTraffic/physics/boatPhysics')
local sin,cos,pi,exp=math.sin,math.cos,math.pi,math.exp
local serial=0
local function cleanFile(s)
  if type(s)~='string' or s:find('..',1,true) or s:find('\\',1,true) or s:find(':',1,true) then return nil end
  if not s:match('^[%w_%.%-%/ ]+$') then return nil end
  return s
end
local function safeReadJson(path)
  local ok,obj=pcall(function() return jsonReadFile(path) end)
  if ok and type(obj)=='table' then return obj end
end
local assets=require('envTraffic/catalog/boatAssets')
function M.catalog() return assets.catalog() end
function M.resolve(model) return assets.resolve(model,true) end
local function materialFallback(tag,color)
  local name='envTraffic_boat_'..tag
  if scenetree.findObject(name) then return name end
  local m=createObject('Material')
  if not m then error('Unable to allocate boat material') end
  m:setField('mapTo',0,name)
  m:setField('baseColorFactor',0,color or '0.16 0.3 0.42 1')
  m:setField('roughnessFactor',0,'0.35')
  m:setField('metallicFactor',0,'0.32')
  m:setField('doubleSided',0,'1')
  materials.tagMotionBlur(m)
  m.canSave=false;m:registerObject(name);m:flush();m:reload()
  return name
end
local function readMaterials(asset)
  local desc=asset.descriptor or {}
  local f=cleanFile(desc.materials or 'materials.json')
  if not f then return {} end
  local data=safeReadJson(asset.base..f) or {}
  for _,def in pairs(data) do
    if type(def)=='table' then
      for _,stage in ipairs(def.Stages or {}) do
        for _,key in ipairs({'baseColorMap','normalMap','roughnessMap','opacityMap','colorPaletteMap','detailNormalMap','emissiveMap'}) do
          local val=stage[key]
          if type(val)=='string' and val~='' and val:sub(1,1)~='/' then
            local shared=val:match('^%.%./SHARED/(.+)$')
            local root=asset.base:match('^(/[^/]+/)')
            if shared and cleanFile(shared) and root then
              stage[key]=root..'SHARED/'..shared
            elseif cleanFile(val) then
              local localPath=asset.base..val
              -- Exported boat materials may refer to textures stored under SHARED/.
              -- Preserve boat-specific overrides; only use a shared asset when the
              -- local texture is absent and the corresponding shared file exists.
              local sharedPath=root and (root..'SHARED/'..val) or nil
              if sharedPath and FS and FS.fileExists
                  and not FS:fileExists(localPath) and FS:fileExists(sharedPath) then
                stage[key]=sharedPath
              else
                stage[key]=localPath
              end
            else
              stage[key]=nil
            end
          end
        end
      end
    end
  end
  return data
end
local function centerOf(parts)
  local minx,miny,minz,maxx,maxy,maxz=1e9,1e9,1e9,-1e9,-1e9,-1e9
  for _,p in ipairs(parts) do for _,sm in ipairs(p.submeshes or {}) do for _,vert in ipairs(sm.verts or {}) do
    minx=math.min(minx,vert.x);miny=math.min(miny,vert.y);minz=math.min(minz,vert.z)
    maxx=math.max(maxx,vert.x);maxy=math.max(maxy,vert.y);maxz=math.max(maxz,vert.z)
  end end end
  if minx==1e9 then return P.v() end
  return P.v((minx+maxx)*.5,(miny+maxy)*.5,(minz+maxz)*.5)
end
local function merge(parts,center,matFor)
  local buckets,order={},{}
  for _,part in ipairs(parts) do for _,section in ipairs(part.submeshes or {}) do
    local name=matFor(section.material)
    local dst=buckets[name]
    if not dst then dst={material=name,verts={},normals={},uvs={},faces={}};buckets[name]=dst;order[#order+1]=dst end
    local base=#dst.verts
    for _,a in ipairs(section.verts or {}) do
      dst.verts[#dst.verts+1]={x=a.x-center.x,y=a.y-center.y,z=a.z-center.z}
    end
    for _,a in ipairs(section.normals or {}) do dst.normals[#dst.normals+1]=a end
    for _,a in ipairs(section.uvs or {}) do dst.uvs[#dst.uvs+1]=a end
    for _,a in ipairs(section.faces or {}) do dst.faces[#dst.faces+1]={v=a.v+base,n=a.n+base,u=a.u+base} end
  end end
  return order
end
local function quaternion(x,y,z)
  local m00,m01,m02=x.x,y.x,z.x
  local m10,m11,m12=x.y,y.y,z.y
  local m20,m21,m22=x.z,y.z,z.z
  local qx,qy,qz,qw
  local t=m00+m11+m22
  if t>0 then local a=math.sqrt(1+t)*2;qw=.25*a;qx=(m21-m12)/a;qy=(m02-m20)/a;qz=(m10-m01)/a
  elseif m00>m11 and m00>m22 then local a=math.sqrt(1+m00-m11-m22)*2;qw=(m21-m12)/a;qx=.25*a;qy=(m01+m10)/a;qz=(m02+m20)/a
  elseif m11>m22 then local a=math.sqrt(1+m11-m00-m22)*2;qw=(m02-m20)/a;qx=(m01+m10)/a;qy=.25*a;qz=(m12+m21)/a
  else local a=math.sqrt(1+m22-m00-m11)*2;qw=(m10-m01)/a;qx=(m02+m20)/a;qy=(m12+m21)/a;qz=.25*a end
  local n=math.sqrt(qx*qx+qy*qy+qz*qz+qw*qw)
  return -qx/n,-qy/n,-qz/n,qw/n -- BeamNG setPosRot sign convention shared with manualVehicle
end
local function place(obj,position,x,y,z)
  if not obj then return end
  local a,b,c,d=quaternion(x,y,z)
  obj:setPosRot(position.x,position.y,position.z,a,b,c,d)
end
local function createObj(owner,name,sections,kind)
  serial=serial+1
  local obj=createObject('ProceduralMesh')
  assert(obj,'createObject(ProceduralMesh) failed')
  local objectName='envTraffic_boat_pm_'..serial..'_'..name
  obj:registerObject(objectName)
  obj.canSave=false
  scene.add(owner,kind,obj)
  pmMaterialFirst.create(obj,objectName,sections,owner)
  obj:setScale(vec3(1,1,1))
  obj:setHidden(false)
  return obj
end

local function role(name)
  if name:find('moving_prop',1,true) or name:find('prop_blur',1,true) then return 'hidden' end
  if name:find('static_prop',1,true) or name:find('propeller',1,true) or
    name:find('propellor',1,true) then return 'propeller' end
  if name:find('rudder',1,true) then return 'rudder' end
end
function M.create(asset)
  local owner=scene.createVehicle('boat_'..asset.model..'_'..tostring(asset.instanceId or 0))
  local o={asset=asset,owner=owner,mode='boat DAE',attachments={},body=nil,r=P.v(),f=P.v()}
  local palette=((asset.descriptor or {}).carcols or {}).colorChoices or {}
  local selected=#palette>0 and palette[math.random(#palette)]
  o.paintColors=asset.customColors or (selected and selected.rgb) or {{180,190,205},{180,190,205}}
  o.paintBindings={}
  local function matFor(src)
    src=tostring(src or '')
    if o.defs and o.defs[src] then
      local name=('envTraffic_boat_%s_%s_%s_%s'):format(asset.model,
        tostring(asset.instanceId or 0),src:gsub('[^%w_]','_'),'material')
      local registered=materials.register(name,o.defs[src],o.materialNames,o.runtimeMaterials,o.paintColors,asset.customFinish,true,nil,true)
      if registered and materials.paintSlot(o.defs[src]) then o.paintBindings[registered]=o.defs[src] end
      return registered or materialFallback('body','0.28 0.4 0.5 1')
    end
    return materialFallback('body','0.28 0.4 0.5 1')
  end
  local ok,why=pcall(function()
    o.defs=readMaterials(asset);o.materialNames={};o.runtimeMaterials={}
    local parsed,err=dae.getParts(asset.dae)
    if not parsed then error('Boat DAE parse failed: '..tostring(err)) end
    local still={}
    local frames={}
    for _,fr in ipairs((asset.descriptor or {}).boatFrames or {}) do
      frames[tostring(fr.sourceFrame or ''):lower()]=fr
    end
    for _,part in ipairs(parsed.parts or {}) do
      local name=tostring(part.name or ''):lower()
      local kind=role(name)
      if kind=='hidden' then
        -- The authored solid propeller replaces a transparent blurred disc.
      elseif kind then
        local frame=frames[name]
        local pivot=frame and frame.pivotBeam
        pivot=type(pivot)=='table' and P.v(tonumber(pivot[1]) or 0,
          tonumber(pivot[2]) or 0,tonumber(pivot[3]) or 0) or centerOf({part})
        local obj=createObj(o.owner,name,merge({part},pivot,matFor),'Moving')
        o.attachments[#o.attachments+1]={mesh=obj,kind=kind,pivot=pivot,
          spin=0,angle=0,spinRate=15,pos=P.v(),r=P.v(),f=P.v(),u=P.v()}
      else
        still[#still+1]=part
      end
    end
    if #still==0 and #o.attachments==0 then error('Boat DAE contains no visual parts') end
    if #still>0 then o.body=createObj(owner,'hull',merge(still,P.v(),matFor),'Body') end
  end)
  if not ok then M.destroy(o);return nil,tostring(why) end
  return o
end
function M.update(o,s,dt)
  if not o or not s then return end
  local r,f,u=o.r,o.f,s.up
  r.x,r.y,r.z=-s.right.x,-s.right.y,-s.right.z
  f.x,f.y,f.z=-s.forward.x,-s.forward.y,-s.forward.z
  place(o.body,s.pos,r,f,u)
  dt=math.max(0,math.min(.10,tonumber(dt) or 0))
  local input=s.inputs or {}
  for _,a in ipairs(o.attachments) do
    local x,y,z=a.r,a.f,a.u
    x.x,x.y,x.z=r.x,r.y,r.z
    y.x,y.y,y.z=f.x,f.y,f.z
    z.x,z.y,z.z=u.x,u.y,u.z
    if a.kind=='propeller' then
      local throttle=math.abs(s.throttle or 0)
      local off=s.disabled or s.waterDisabled
      local target=off and 0 or 15+20*throttle
      a.spinRate=a.spinRate+(target-a.spinRate)*(1-exp(-(off and 2.1 or 7)*dt))
      if off and target==0 and a.spinRate<.012 then a.spinRate=0 end
      a.spin=(a.spin+a.spinRate*dt)%(2*pi)
      local c,si=cos(a.spin),sin(a.spin)
      x.x,x.y,x.z=r.x*c+u.x*si,r.y*c+u.y*si,r.z*c+u.z*si
      z.x,z.y,z.z=u.x*c-r.x*si,u.y*c-r.y*si,u.z*c-r.z*si
    elseif a.kind=='rudder' then
      local target=(s.disabled or s.waterDisabled) and 0 or math.max(-.4,math.min(.4,(input.yaw or 0)*.35))
      a.angle=a.angle+(target-a.angle)*(1-exp(-9*dt))
      local c,si=cos(a.angle),sin(a.angle)
      x.x,x.y,x.z=r.x*c+f.x*si,r.y*c+f.y*si,r.z*c+f.z*si
      y.x,y.y,y.z=f.x*c-r.x*si,f.y*c-r.y*si,f.z*c-r.z*si
    end
    local pivot=a.pivot
    local pos=a.pos
    pos.x=s.pos.x+r.x*pivot.x+f.x*pivot.y+u.x*pivot.z
    pos.y=s.pos.y+r.y*pivot.x+f.y*pivot.y+u.y*pivot.z
    pos.z=s.pos.z+r.z*pivot.x+f.z*pivot.y+u.z*pivot.z
    place(a.mesh,pos,x,y,z)
  end
end
function M.applyPaint(o,colors,finish)
  if not o then return false,'Vehicle visuals are not initialized' end
  for name,def in pairs(o.paintBindings) do materials.recolor(name,def,colors,finish) end
  o.paintColors=colors
  o.asset.customColors=colors
  o.asset.customFinish=finish
  return true
end
function M.rebindCollisionMeshes(o,replacements)
  if not o then return end
  local rebind=pmMaterialFirst.rebindFields
  rebind(o,replacements)
  rebind(o.objects,replacements)
  for _,row in ipairs(o.attachments) do rebind(row,replacements) end
end

function M.destroy(o)
  if not o then return end
  if o.owner then scene.destroyVehicle(o.owner) end
  for i=#(o.runtimeMaterials or {}),1,-1 do
    o.runtimeMaterials[i]:delete();o.runtimeMaterials[i]=nil
  end
  o.owner=nil;o.body=nil;o.attachments={}
end
return M
