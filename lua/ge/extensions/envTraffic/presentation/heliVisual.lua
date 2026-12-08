-- V178 helicopter ProceduralMesh renderer. Separate articulated main/tail rotors;
-- no per-frame material flush/reload, wheel renderer, or donor vehicle.
local M={}
local dae=require('envTraffic/presentation/daeVisual')
local scene=require('envTraffic/presentation/sceneFolders')
local materials=require('envTraffic/presentation/materials')
local pmMaterialFirst=require('envTraffic/presentation/pmMaterialFirst')
local P=require('envTraffic/physics/heliPhysics')
local sin,cos,pi=math.sin,math.cos,math.pi
local sqrt,abs,max=math.sqrt,math.abs,math.max
local wheelGeometry=require('envTraffic/physics/heliWheelGeometry')
local componentRegistry=require('envTraffic/presentation/aircraftComponentRegistry')
local rotorVisualSettings=require('envTraffic/config/heliRotorVisualSettings')
local serial=0
local function isStructuralMesh(name)
  name=tostring(name or ''):lower()
  -- The separately exported doors/boot are real detachable meshes.
  -- Do not merge them into the permanent fuselage mesh.
  if name:match('^door_.*_ok$') or name=='boot_ok' then return true end
  if name:match('^misc[_%-]') or name:match('^door') or name:find('door_',1,true)
      or name:match('^gear') or name:find('_gear',1,true)
      or name:find('wheel',1,true) or name:find('rotor',1,true)
      or name:find('propell',1,true) or name:find('prop_',1,true) then return false end
  return not name:find('_vlo',1,true)
end
local function add(a,b) return P.add(a,b) end
local function mul(a,n) return P.mul(a,n) end
local function validName(s) return type(s)=='string' and s:match('^[%w_%-]+$')~=nil end
local function cleanFile(s)
  if type(s)~='string' or s:find('..',1,true) or s:find('\\',1,true) or s:find(':',1,true) then return nil end
  if not s:match('^[%w_%.%-%/ ]+$') then return nil end
  return s
end
local function safeReadJson(path)
  local ok,obj=pcall(function() return jsonReadFile(path) end)
  if ok and type(obj)=='table' then return obj end
end
local discovery=require('envTraffic/catalog/discovery')
local cachedCatalog, cachedGeneration=nil,nil
function M.catalog()
  local snap=discovery.get()
  if cachedCatalog and cachedGeneration==snap.generation then return cachedCatalog end
  local ids={}
  for _,row in ipairs(snap.helicopters) do ids[#ids+1]=row.model end
  cachedCatalog,cachedGeneration=ids,snap.generation
  return ids
end
function M.resolve(model,full)
  model=tostring(model or ''):lower()
  if not validName(model) then return nil,'unsafe aircraft model ID' end
  local row=discovery.helicopter(model)
  if not row then return nil,'helicopter '..model..' has no discovered vehicle.json; refresh the catalog after adding assets' end
  local base,desc=row.base,row.descriptor
  if full then
    local reason
    desc,reason=discovery.loadDescriptor(row)
    if not desc then return nil,reason end
  end
  local geo=desc.geometry or {}
  local daeFile=cleanFile(geo.dae or '')
  if not daeFile then return nil,'aircraft descriptor missing safe geometry.dae' end
  local path=base..daeFile
  if not (FS and FS.fileExists and FS:fileExists(path)) and not readFile(path) then
    return nil,'helicopter DAE missing: '..path
  end
  return {model=model,name=desc.displayName or model,dae=path,descriptor=desc,base=base,placeholder=false}
end
local function materialFallback(tag,color,matte)
  local name='envTraffic_heli_'..tag..(matte and '_matte' or '')
  if scenetree.findObject(name) then return name end
  local m=createObject('Material')
  if not m then error('Unable to allocate helicopter material') end
  m:setField('mapTo',0,name)
  m:setField('baseColorFactor',0,color or '0.16 0.3 0.42 1')
  m:setField('roughnessFactor',0,matte and '1' or '0.35')
  m:setField('metallicFactor',0,matte and '0' or '0.32')
  if matte then
    m:setField('clearCoatFactor',0,'0')
    m:setField('specularFactor',0,'0')
    m:setField('specularStrength',0,'0')
  end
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
              local sharedPath=root and (root..'SHARED/'..val) or nil
              if sharedPath and FS and FS.fileExists
                  and not FS:fileExists(localPath) and FS:fileExists(sharedPath) then
                stage[key]=sharedPath
              else
                stage[key]=localPath
              end
            else stage[key]=nil end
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
  local objectName='envTraffic_heli_pm_'..serial..'_'..name
  obj:registerObject(objectName)
  obj.canSave=false
  scene.add(owner,kind,obj)
  pmMaterialFirst.create(obj,objectName,sections,owner)
  obj:setScale(vec3(1,1,1))
  obj:setHidden(false)
  return obj
end
local function normalizeRotorName(partName)
  local n=(partName or ''):lower()
  if n:find('rotor',1,true) or n:find('propell',1,true) then
    if n:find('tail',1,true) or n:find('back',1,true) or n:find('rear',1,true) or n:find('small',1,true) or n:find('moving_rotor2',1,true) then return 'tail' end
    return 'main'
  end
end
-- Converter V541 exports each DFF static_rotor and moving_rotor atomic
-- separately. Select whole authored geometries, never material sections.
local function isBlurRotor(part)
  local n=tostring(part.name or ''):lower()
  return n:find('blur',1,true)~=nil or n:find('moving_rotor',1,true)~=nil
    or n:find('moving_prop',1,true)~=nil or n:find('rotor_moving',1,true)~=nil
end
local function rotorCollisionSpec(parts,pivot,kind)
  if not parts or not pivot then return nil end
  -- Exactly the same axis-aligned vertex bounds used by Aircraft Components.
  -- A diagonal furthest-vertex measurement overestimates a rotor's radius,
  -- particularly when blurred and static atomic geometry are combined.
  local loX,hiX,loY,hiY=math.huge,-math.huge,math.huge,-math.huge
  local loZ,hiZ=math.huge,-math.huge
  for _,part in ipairs(parts) do
    for _,sm in ipairs(part.submeshes or {}) do
      for _,v in ipairs(sm.verts or {}) do
        loX=math.min(loX,v.x);hiX=math.max(hiX,v.x)
        loY=math.min(loY,v.y);hiY=math.max(hiY,v.y)
        loZ=math.min(loZ,v.z);hiZ=math.max(hiZ,v.z)
      end
    end
  end
  if loX==math.huge then return nil end
  local a,b,thickness=hiX-loX,hiY-loY,hiZ-loZ
  if kind=='tail' then a,b,thickness=hiY-loY,hiZ-loZ,hiX-loX end
  local radius=math.max(a,b)*.5
  if radius<=.05 then return nil end
  return {pivot=P.v(pivot.x,pivot.y,pivot.z),radius=radius,
    bladeAxis=a>=b and 1 or 2,bladeAspect=math.min(a,b)/math.max(a,b),
    thickness=math.max(.03,thickness*.5)}
end

local function rotorMeshGroups(parts)
  local blurred,solid={},{}
  for _,part in ipairs(parts) do
    if isBlurRotor(part) then blurred[#blurred+1]=part
    else solid[#solid+1]=part end
  end
  -- Old converted assets contain only heli_*_rotor (the blurred DFF atomic).
  -- Treat them as the original geometry, without inventing a solid variant.
  if #blurred==0 then return parts,nil end
  return blurred,(#solid>0 and solid)
end
local function setRotorVisibility(o,mode)
  if o.rotorDisplayMode==mode then return end
  local static=mode=='static'
  if o.main then o.main:setHidden(o.staticMain~=nil and (o.mainRotorDetached or static)) end
  if o.staticMain then o.staticMain:setHidden(not o.mainRotorDetached and not static) end
  local parts=o.detachedStructuralParts
  local tailDetached=parts and parts.tailRotor
  local tailUnprepared=parts and not o.tailRotorCollision and parts[o.tailFragmentParent]
  if o.tail then o.tail:setHidden(tailUnprepared or (o.staticTail~=nil and (tailDetached or static)) or false) end
  if o.staticTail then o.staticTail:setHidden(tailUnprepared or (not tailDetached and not static) or false) end
  o.rotorDisplayMode=mode
end
function M.create(asset)
  local o={asset=asset,mode='test mesh',owner=scene.createVehicle(asset.model..'Heli'),objects={},warn=nil,componentDefinitions=componentRegistry.components(asset.descriptor)}
  -- Preserve both GTA carcols paint slots. Choose a combination on each
  -- manual spawn chooses an available authored color, never a named model preset.
  local cc=(asset.descriptor or {}).carcols or {}
  local choices=cc.colorChoices or {}
  local valid={}
  for i,entry in ipairs(choices) do
    local rgb=entry and entry.rgb
    if type(rgb)=='table' and type(rgb[1])=='table' and #rgb[1]>=3 then
      valid[#valid+1]={index=i,colors=rgb}
    end
  end
  local selected=(#valid>0) and valid[math.random(#valid)]
  o.paintColors=asset.customColors or (selected and selected.colors) or {{182,198,214},{182,198,214}}
  o.paintBindings={}
  -- One persistent material family per authored color combination prevents
  -- stale shared tint across respawns without unbounded material creation.
  local paletteKey=selected and ('c'..selected.index) or 'default'
  local function makeMat(src,rotor)
    src=tostring(src or '')
    if o.defs and o.defs[src] then
      local mat='envTraffic_heli_'..asset.model..'_'..paletteKey..'_'..src:gsub('[^%w_]','_')..'_'..tostring(asset.instanceId or 0)..(rotor and '_rotor_matte' or '')
      local registered=materials.register(mat,o.defs[src],o.materialNames,o.runtimeMaterials,o.paintColors,asset.customFinish,true,rotor,true)
      if registered and not rotor and materials.paintSlot(o.defs[src]) then o.paintBindings[registered]=o.defs[src] end
      return registered or materialFallback(rotor and 'test_rotor' or 'test_body','0.25 0.42 0.58 1',rotor)
    end
    return materialFallback(rotor and 'test_rotor' or 'test_body','0.25 0.42 0.58 1',rotor)
  end
  o.fragmentMaterial=makeMat
  local function rotorMat(src) return makeMat(src,true) end
  local ok,err=pcall(function()
    o.defs=readMaterials(asset);o.materialNames={};o.runtimeMaterials={}
    local body,main,tail,wheelParts={},{},{},{}
    o.structuralMeshes={}
    if asset.dae then
      local parsed,why=dae.getParts(asset.dae)
      if not parsed then error('Aircraft COLLADA parse failed: '..tostring(why)) end
      for _,part in ipairs(parsed.parts or {}) do
        local typ=normalizeRotorName(part.name)
        if typ=='main' then main[#main+1]=part
        elseif typ=='tail' then tail[#tail+1]=part
        elseif wheelGeometry.isWheelPart(part.name) then wheelParts[#wheelParts+1]=part
        elseif isStructuralMesh(part.name) then
          local pivot=centerOf({part})
          local mesh=createObj(o.owner,'structural_'..tostring(part.name),merge({part},pivot,makeMat),'Moving')
          o.structuralMeshes[part.name]={mesh=mesh,pivot=pivot}
        else body[#body+1]=part end
      end
      if #body==0 and not next(o.structuralMeshes) then error('No helicopter body geometry') end
      if #body>0 then o.body=createObj(o.owner,'body',merge(body,P.v(),makeMat),'Body') end
      -- GTA DFF usually exports ONE wheel mesh. The four wheel dummies are
      -- placement anchors, not four independently exported mesh parts.
      local wheelMeta=(asset.descriptor or {}).wheels or {}
      local positions=wheelMeta.centers or {}
      o.wheels={}
      if #wheelParts>0 then
        local template=wheelParts[1]
        local center=wheelGeometry.center(template)
        local renderMesh=merge({template},center,makeMat)
        local radius=wheelGeometry.radius(template)
        local seen={}
        for _,label in ipairs({'FL','FR','RL','RR'}) do
          local xyz=positions[label]
          if type(xyz)=='table' and #xyz>=3 then
            local px,py,pz=tonumber(xyz[1]),tonumber(xyz[2]),tonumber(xyz[3])
            if px and py and pz then
              local key=string.format('%.3f:%.3f:%.3f',px,py,pz)
              if not seen[key] then
                seen[key]=true
                local mesh=createObj(o.owner,'wheel_'..label,renderMesh,'Moving')
                o.wheels[#o.wheels+1]={mesh=mesh,localPos=P.v(px,py,pz),slot=({FL=1,FR=2,RL=3,RR=4})[label],radius=radius,angle=0}
              end
            end
          end
        end
        if #o.wheels==0 then
          -- Old descriptors without wheel dummies still show the source mesh.
          o.wheels[1]={mesh=createObj(o.owner,'wheel_source',renderMesh,'Moving'),localPos=center,radius=radius,angle=0}
        end
      end
      o.mode='catalog DAE'
    end
    if #main>0 then
      local authored=(((asset.descriptor or {}).geometry or {}).rotors or {}).main
      local p=authored and authored.pivot
      o.mainPivot=type(p)=='table' and #p>=3 and P.v(tonumber(p[1]) or 0,tonumber(p[2]) or 0,tonumber(p[3]) or 0) or centerOf(main)
      local original,solid=rotorMeshGroups(main)
      o.mainRotorCollision=rotorCollisionSpec(solid or original,o.mainPivot,'main')
      o.main=createObj(o.owner,'mainRotor',merge(original,o.mainPivot,rotorMat),'Rotors')
      if solid then
        o.staticMain=createObj(o.owner,'mainRotorSolid',merge(solid,o.mainPivot,rotorMat),'Rotors')
        o.staticMain:setHidden(true)
      end
    else
      o.warn='Main rotor not identified in the converter DAE; no fabricated model-specific rotor'
    end
    if #tail>0 then
      local authored=(((asset.descriptor or {}).geometry or {}).rotors or {}).tail
      local p=authored and authored.pivot
      o.tailPivot=type(p)=='table' and #p>=3 and P.v(tonumber(p[1]) or 0,tonumber(p[2]) or 0,tonumber(p[3]) or 0) or centerOf(tail)
      local original,solid=rotorMeshGroups(tail)
      o.tailRotorCollision=rotorCollisionSpec(solid or original,o.tailPivot,'tail')
      o.tail=createObj(o.owner,'tailRotor',merge(original,o.tailPivot,rotorMat),'Rotors')
      if solid then
        o.staticTail=createObj(o.owner,'tailRotorSolid',merge(solid,o.tailPivot,rotorMat),'Rotors')
        o.staticTail:setHidden(true)
      end
    end
  end)
  if not ok then M.destroy(o);return nil,tostring(err) end
  if o.tail then
    local best,bestDist=nil,math.huge
    for name,row in pairs(o.structuralMeshes) do
      local lower=name:lower()
      if lower:find('tail',1,true) or lower:find('fin',1,true) or lower:find('stabil',1,true) then
        local dx=o.tailPivot.x-row.pivot.x
        local dy=o.tailPivot.y-row.pivot.y
        local dz=o.tailPivot.z-row.pivot.z
        local d=dx*dx+dy*dy+dz*dz
        if d<bestDist then best,bestDist=name,d end
      end
    end
    if best then o.tailFragmentParent=best end
  end
  return o
end
function M.update(o,s,dt,offsets)
  if not o or not s then return end
  -- Original converter source DAE faces -Y and left +X, just like manual cars.
  local r,f,u=mul(s.right,-1),mul(s.forward,-1),s.up
  place(o.body,s.pos,r,f,u)
  for name,row in pairs(o.structuralMeshes or {}) do
    if not (o.detachedStructuralParts and o.detachedStructuralParts[name]) then
      local p=row.pivot
      local pos=row.position or {x=0,y=0,z=0};row.position=pos
      pos.x=s.pos.x+r.x*p.x+f.x*p.y+u.x*p.z
      pos.y=s.pos.y+r.y*p.x+f.y*p.y+u.y*p.z
      pos.z=s.pos.z+r.z*p.x+f.z*p.y+u.z*p.z
      place(row.mesh,pos,r,f,u)
    end
  end
  -- Wheel rotation is about the DFF local X axle. Travel distance, rather
  -- than helicopter rotor RPM or collective, determines rolling animation.
  local wheelPose=offsets
  local shifts=wheelPose and (wheelPose.offsets or wheelPose) or nil
  local minWheelY,maxWheelY=math.huge,-math.huge
  for _,wheel in ipairs(o.wheels or {}) do
    minWheelY=math.min(minWheelY,wheel.localPos.y)
    maxWheelY=math.max(maxWheelY,wheel.localPos.y)
  end
  local rearThreshold=minWheelY+(maxWheelY-minWheelY)*.60
  for _,w in ipairs(o.wheels or {}) do
    local tailWheelDetached=o.tailFragmentParent and o.detachedStructuralParts
      and o.detachedStructuralParts[o.tailFragmentParent]
      and maxWheelY-minWheelY>.6 and w.localPos.y>=rearThreshold
    if not tailWheelDetached and not (w.slot and s.brokenLandingWheels and s.brokenLandingWheels[w.slot]) then
    local localPos=w.localPos
    local suspension=shifts and w.slot and shifts[w.slot] or 0
    local pivot=add(s.pos,add(add(mul(r,localPos.x),mul(f,localPos.y)),mul(u,localPos.z+suspension)))
    -- Helicopter wheels stay fixed in heading and preserve their last spin
    -- angle in the air. Do not infer rolling from airborne vehicle velocity.
    if wheelPose and wheelPose.rolling and w.slot and wheelPose.rolling[w.slot]
        and dt and dt>0 and dt<0.25 and w.radius and w.radius>0.025 then
      local speed=wheelPose.speeds and wheelPose.speeds[w.slot] or 0
      if type(speed)=='number' then
        w.angle=(w.angle+speed*dt/w.radius)%(2*pi)
      end
    end
    local x,y,z=r,f,u
    local c,si=cos(w.angle),sin(w.angle)
    local wy=add(mul(y,c),mul(z,si))
    local wz=add(mul(y,-si),mul(z,c))
    place(w.mesh,pivot,x,wy,wz)
    end -- intact landing wheel
  end
  setRotorVisibility(o,(s.disabled or s.waterDisabled or (s.rotorRPM or 0)<.72) and 'static' or rotorVisualSettings.get().mode)
  if o.main and not o.mainRotorDetached then
    local pivot,x,y,z=P.rotorFrame(s,o.mainPivot,'main')
    place(o.main,pivot,x,y,z)
    place(o.staticMain,pivot,x,y,z)
  end
  if o.tail and not (o.detachedStructuralParts and (o.detachedStructuralParts.tailRotor or (not o.tailRotorCollision and o.detachedStructuralParts[o.tailFragmentParent]))) then
    local pivot,x,y,z=P.rotorFrame(s,o.tailPivot,'tail')
    place(o.tail,pivot,x,y,z)
    place(o.staticTail,pivot,x,y,z)
  end
end

-- V607 experimental debris meshes use the same DAE/material/scene owner as
-- the intact renderer. The triangulation is created once, not on every frame.
function M.createDebrisMesh(o,part,pivot)
  -- Structural meshes are born as separate ProceduralMesh objects at spawn.
  -- Returning the same object avoids a one-frame geometry rebuild/flash.
  if o and o.structuralMeshes and o.structuralMeshes[part.name] then
    local row=o.structuralMeshes[part.name]
    return row.mesh,true,row.pivot
  end
  for _,row in ipairs(o and o.attachments or {}) do
    if row.name==tostring(part.name or ''):lower() then
      return row.mesh,true,row.pivot
    end
  end
  return nil,false -- never fabricate geometry during physics handoff
end
function M.placeDebrisMesh(mesh,pos,right,forward,up)
  if mesh then place(mesh,pos,right,forward,up) end
end
-- Structural ownership is per mesh: never hide or move the GELua chassis.
function M.getGearFragmentMeshes(o,slot,support)
  if support and support.owner then
    local row=o and o.structuralMeshes and o.structuralMeshes[support.owner]
    if row and row.mesh and row.pivot then
      return {{mesh=row.mesh,pivot=row.pivot,name=support.owner,structural=true}}
    end
    return {}
  end
  local parts={}
  for _,w in ipairs(o and o.wheels or {}) do
    if w.slot==slot then parts[#parts+1]={mesh=w.mesh,pivot=w.localPos,name='wheel_'..slot} end
  end
  -- The non-wheel helicopter's true rigid points sit beneath skids/rails.
  -- Select authored pieces at each support rather than fabricating wheels.
  if support then
    local seen={}
    for _,entry in ipairs(parts) do seen[entry.mesh]=true end
    for name,row in pairs(o and o.structuralMeshes or {}) do
      local lower=tostring(name):lower()
      local named=lower:find('skid',1,true) or lower:find('rail',1,true)
          or lower:find('gear',1,true) or lower:find('strut',1,true)
      local misc=lower:match('^misc') or lower:find('support',1,true)
      if (named or misc) and row.pivot and not seen[row.mesh] then
        local dx=row.pivot.x-support.x;local dy=row.pivot.y-support.y;local dz=row.pivot.z-support.z
        if dx*dx+dy*dy+dz*dz<(named and 6.25 or .64) and (named or dz<.7) then
          parts[#parts+1]={mesh=row.mesh,pivot=row.pivot,name=name,structural=true}
          seen[row.mesh]=true
        end
      end
    end
  end
  return parts
end
function M.getFragmentDependentMeshes(o,name)
  local children={}
  -- The Hunter rear gear is a replicated wheel mesh at an original DFF dummy.
  -- Its nearest parent can be the tail boom, not the central chassis.
  if o and o.tailFragmentParent==name and o.tailPivot then
    local minY,maxY=math.huge,-math.huge
    for _,w in ipairs(o.wheels or {}) do
      minY=math.min(minY,w.localPos.y);maxY=math.max(maxY,w.localPos.y)
    end
    local rearThreshold=minY+(maxY-minY)*.60
    for _,w in ipairs(o.wheels or {}) do
      if maxY-minY>.6 and w.localPos.y>=rearThreshold then
        children[#children+1]={mesh=w.mesh,pivot=w.localPos,
          name='tail_gear_wheel_'..tostring(w.slot or 0)}
      end
    end
  end
  return children
end
function M.getMainRotorFragment(o)
  if not o or o.mainRotorDetached or not o.mainRotorCollision then return nil end
  return {mesh=o.staticMain or o.main,pivot=o.mainPivot,spec=o.mainRotorCollision}
end
function M.getTailRotorFragment(o)
  if not o or not o.tailRotorCollision then return nil end
  return {mesh=o.staticTail or o.tail,pivot=o.tailPivot,spec=o.tailRotorCollision,parent=o.tailFragmentParent}
end
function M.setMainRotorDetached(o,detached)
  o.mainRotorDetached=detached
  o.rotorDisplayMode=nil
  setRotorVisibility(o,'static')
end
function M.canDetachStructuralPart(o,name)
  return o and o.structuralMeshes and o.structuralMeshes[name]~=nil or false
end
function M.setDetachedStructuralParts(o,parts)
  if not o then return end
  local previous=o.detachedStructuralParts or {}
  o.detachedStructuralParts=parts or {}
  if previous.tailRotor~=o.detachedStructuralParts.tailRotor or previous[o.tailFragmentParent]~=o.detachedStructuralParts[o.tailFragmentParent] then o.rotorDisplayMode=nil end
  for name,row in pairs(o.structuralMeshes or {}) do
    if previous[name] and not o.detachedStructuralParts[name] and row.mesh then
      pcall(function() row.mesh:setHidden(false) end)
    end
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
  for _,row in pairs(o.structuralMeshes) do rebind(row,replacements) end
  for _,row in ipairs(o.wheels or {}) do rebind(row,replacements) end
end

function M.destroy(o)
  if not o then return end
  if o.owner then scene.destroyVehicle(o.owner) end
  -- Each spawned GELua helicopter has a distinct material namespace.
  for i=#(o.runtimeMaterials or {}),1,-1 do
    o.runtimeMaterials[i]:delete()
    o.runtimeMaterials[i]=nil
  end
  o.owner=nil;o.main=nil;o.tail=nil;o.staticMain=nil;o.staticTail=nil;o.body=nil;o.wheels=nil
end
return M
