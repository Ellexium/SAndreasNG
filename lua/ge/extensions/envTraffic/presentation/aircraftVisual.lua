-- Catalog-backed aircraft ProceduralMesh renderer for converter-authored DAE geometry.
local M={}
local dae=require('envTraffic/presentation/daeVisual')
local vtol=require("envTraffic/physics/vtolSolver")
local wheelComponents=require('envTraffic/presentation/wheelMeshComponents')
local scene=require('envTraffic/presentation/sceneFolders')
local materials=require('envTraffic/presentation/materials')
local pmMaterialFirst=require('envTraffic/presentation/pmMaterialFirst')
local P=require('envTraffic/physics/airplanePhysics')
local landingGear=require('envTraffic/physics/aircraftLandingGear')
local gearPlacementSettings=require('envTraffic/config/gearPlacementSettings')
local powerSettings=require('envTraffic/config/vehicleRuntimeSettings')
local sin,cos,pi,exp,sqrt=math.sin,math.cos,math.pi,math.exp,math.sqrt
local panelBounce=require('envTraffic/physics/bumperBounce')
local skirtMotion=require("envTraffic/presentation/hovercraftSkirtMotion")
local serial=0
local function isStructuralMesh(name)
  name=tostring(name or ''):lower()
  if name:match('^misc[_%-]') or name:match('^door') or name:find('door_',1,true)
      or name:match('^gear') or name:find('_gear',1,true)
      or name:find('wheel',1,true) or name:find('rotor',1,true)
      or name:find('propell',1,true) or name:find('prop_',1,true) then return false end
  return not name:find('_vlo',1,true)
end
local function cleanFile(s)
  if type(s)~='string' or s:find('..',1,true) or s:find('\\',1,true) or s:find(':',1,true) then return nil end
  if not s:match('^[%w_%.%-%/ ]+$') then return nil end
  return s
end
local function safeReadJson(path)
  local ok,obj=pcall(function() return jsonReadFile(path) end)
  if ok and type(obj)=='table' then return obj end
end
local assets=require('envTraffic/catalog/aircraftAssets')
function M.catalog(kind) return assets.catalog(kind) end
function M.resolve(kind,model) return assets.resolve(kind,model,true) end
local function materialFallback(tag,color)
  local name='envTraffic_aircraft_'..tag
  if scenetree.findObject(name) then return name end
  local m=createObject('Material')
  if not m then error('Unable to allocate aircraft material') end
  m:setField('mapTo',0,name)
  m:setField('baseColorFactor',0,color or '0.16 0.3 0.42 1')
  m:setField('roughnessFactor',0,'0.35')
  m:setField('metallicFactor',0,'0.32')
  m:setField('doubleSided',0,'1')
  materials.tagMotionBlur(m,7)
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
              -- Exported aircraft materials may refer to textures stored under SHARED/.
              -- Preserve aircraft-specific overrides; only use a shared asset when the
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
local function bounds(part)
  local minx,miny,minz,maxx,maxy,maxz=1e9,1e9,1e9,-1e9,-1e9,-1e9
  for _,sm in ipairs(part.submeshes or {}) do
    for _,v in ipairs(sm.verts or {}) do
      minx=math.min(minx,v.x);miny=math.min(miny,v.y);minz=math.min(minz,v.z)
      maxx=math.max(maxx,v.x);maxy=math.max(maxy,v.y);maxz=math.max(maxz,v.z)
    end
  end
  if minx==1e9 then return nil end
  return {x=(minx+maxx)*.5,y=(miny+maxy)*.5,z=(minz+maxz)*.5,
    dx=maxx-minx,dy=maxy-miny,dz=maxz-minz}
end
local function mirrorFlapScale(parts)
  local left
  for _,p in ipairs(parts) do
    if tostring(p.name or ''):lower()=='misc_b' then left=bounds(p);break end
  end
  if not left then return nil end
  local match,best
  for _,p in ipairs(parts) do
    local name=tostring(p.name or ''):lower()
    if name~='misc_b' and (name:find('flap',1,true) or name=='misc_c') then
      local b=bounds(p)
      if b and left.x*b.x<0 then
        local distance=math.abs(left.x+b.x)+math.abs(left.y-b.y)+math.abs(left.z-b.z)
        if not best or distance<best then match,best=b,distance end
      end
    end
  end
  if not match then return nil end
  local function ratio(a,b)
    if a<=.0001 or b<=.0001 then return 1 end
    return math.max(.25,math.min(4,b/a))
  end
  return vec3(ratio(left.dx,match.dx),ratio(left.dy,match.dy),ratio(left.dz,match.dz))
end
-- The classifier examines every independently exported mesh. Geometry and
-- wing/aileron references, not a misc_a/misc_b naming convention, decide.
local aileronInference=require('envTraffic/presentation/aircraftAileronInference')
local componentRegistry=require('envTraffic/presentation/aircraftComponentRegistry')
local function inferGeometricAilerons(parts,kind)
  return aileronInference.infer(parts,kind,bounds)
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
  local objectName='envTraffic_aircraft_pm_'..serial..'_'..name
  obj:registerObject(objectName)
  obj.canSave=false
  scene.add(owner,kind,obj)
  pmMaterialFirst.create(obj,objectName,sections,owner)
  obj:setScale(vec3(1,1,1))
  obj:setHidden(false)
  return obj
end
local function visualRole(n)
  if n:find('moving_prop',1,true) or (n:find('blur',1,true) and
      (n:find('prop',1,true) or n:find('fan',1,true))) then return 'hiddenProp' end
  if n:find('static_prop',1,true) or n:find('propeller',1,true) or
      n:find('propellor',1,true) or n:match('^fan%d*$') or n:match('^static_fan%d*$') then
    return 'propeller'
  end
  if n:find('aileron',1,true) then return 'aileron' end
  if n:find('elevator',1,true) then return 'elevator' end
  if n:find('rudder',1,true) then return 'rudder' end
  if n:find('flap',1,true) then return 'flap' end
end
local function vecFrom(t)
  if type(t)~='table' then return nil end
  local x,y,z=tonumber(t[1]),tonumber(t[2]),tonumber(t[3])
  if not x or not y or not z then return nil end
  return P.v(x,y,z)
end
-- Source DAE wheel meshes are in GTA vehicle-local coordinates. An authored
-- landing-gear component is the wheel's nearest strut assembly in that same
-- coordinate space. Reject distant tail wheels, which remain fixed.
local function gearWheelOwner(partPivot,components,maxDistance)
  local best,bestDist=nil,math.huge
  for name,part in pairs(components or {}) do
    local dx,dy,dz=partPivot.x-part.center.x,partPivot.y-part.center.y,partPivot.z-part.center.z
    local distance=dx*dx+dy*dy+0.12*dz*dz
    if distance<bestDist then best,bestDist=name,distance end
  end
  local limit=maxDistance or 2.7
  return bestDist<=limit*limit and best
end
local function gearPivot(part,frame,spec)
  -- Verified mesh-fitter hinge coordinates take precedence over the old
  -- heuristic. Converted DFF frame pivots remain authoritative otherwise.
  local fitted=spec and vecFrom(spec.pivot)
  if fitted then return fitted end
  local authored=frame and vecFrom(frame.pivotBeam)
  if authored then return authored end
  local b=bounds(part)
  if b then return P.v(b.x,b.y,b.z+b.dz*.5) end
  return centerOf({part})
end

local function turnLocal(x,y,z,center,axis,c,si)
  local dx,dy,dz=x-center.x,y-center.y,z-center.z
  if axis==0 then
    return x,center.y+dy*c-dz*si,center.z+dy*si+dz*c
  elseif axis==1 then
    return center.x+dx*c+dz*si,y,center.z-dx*si+dz*c
  end
  return center.x+dx*c-dy*si,center.y+dx*si+dy*c,z
end
-- Rotate a rendered basis vector around a chosen aircraft-local axis.
-- The GTA-to-Beam conversion uses two axis sign flips, retaining handedness.
local function turnBasis(v,axis,c,si)
  local dot=v.x*axis.x+v.y*axis.y+v.z*axis.z
  local cx=axis.y*v.z-axis.z*v.y
  local cy=axis.z*v.x-axis.x*v.z
  local cz=axis.x*v.y-axis.y*v.x
  local k=dot*(1-c)
  local vx,vy,vz=v.x,v.y,v.z
  v.x=vx*c+cx*si+axis.x*k
  v.y=vy*c+cy*si+axis.y*k
  v.z=vz*c+cz*si+axis.z*k
end
local function wheelSlot(name,geometry)
  local target=name:lower():match('^(wheel_%a%a)$')
  if not target or not geometry then return nil end
  if target=='wheel_lr' then target='wheel_lb'
  elseif target=='wheel_rr' then target='wheel_rb' end
  local dummy=target..'_dummy'
  for i=1,4 do
    local wheel=geometry.wheels[i]
    if wheel then
      for _,source in ipairs(wheel.sourceDummies or {}) do
        if source==dummy then return i end
      end
    end
  end
end
-- The native actor owns misc_a; the PM owns all other visible geometry.
local function createHovercraftSkirt(o,parsed)
  local skirt=parsed.byName.misc_a
  if not skirt then return end
  for _,section in ipairs(skirt.submeshes) do
    local def=o.defs[section.material]
    if type(def)=='table' then def.doubleSided=true end
  end
  local actor,err=require('envTraffic/presentation/hybridNative').createAircraftActor(
    o.owner,o.asset.dae,'envtHovercraftSkirt_'..o.owner.name,o.defs,parsed.nativeMeshNames,'misc_a')
  if not actor then
    log('E','envTraffic','Hovercraft native skirt failed; retaining PM: '..tostring(err))
    return
  end
  o.skirtActor=actor
end
function M.create(asset,geometry)
  local kind=asset.kind or 'plane'
  local owner=scene.createVehicle(kind..'_'..asset.model..'_'..tostring(asset.instanceId or 0))
  local o={asset=asset,owner=owner,mode='catalog DAE',objects={},attachments={},warn=nil,
    renderRight=P.v(),renderForward=P.v()}
  local cc=(asset.descriptor or {}).carcols or {}
  local colors=cc.colorChoices or {}
  local valid={}
  for i,entry in ipairs(colors) do
    local rgb=entry and entry.rgb
    if type(rgb)=='table' and type(rgb[1])=='table' then valid[#valid+1]={index=i,rgb=rgb} end
  end
  local selected=#valid>0 and valid[math.random(#valid)]
  o.paintColors=asset.customColors or (selected and selected.rgb) or {{180,190,205},{180,190,205}}
  o.paintBindings={}
  o.paintOriginals={}
  local paletteKey=selected and ('c'..selected.index) or 'default'
  local function matFor(src)
    src=tostring(src or '')
    if o.defs and o.defs[src] then
      local name='envTraffic_aircraft_'..kind..'_'..asset.model..'_'..paletteKey..'_'..
        src:gsub('[^%w_]','_')..'_'..tostring(asset.instanceId or 0)
      local registered=materials.register(name,o.defs[src],o.materialNames,o.runtimeMaterials,o.paintColors,asset.customFinish,true,nil,true,o.paintOriginals)
      if registered and materials.paintSlot(o.defs[src]) then o.paintBindings[registered]=o.defs[src] end
      return registered or materialFallback('body','0.28 0.4 0.5 1')
    end
    return materialFallback('body','0.28 0.4 0.5 1')
  end
  o.fragmentMaterial=matFor
  local ok,err=pcall(function()
    o.defs=readMaterials(asset);o.materialNames={};o.runtimeMaterials={}
    local parsed,why=dae.getParts(asset.dae)
    if not parsed then error('Aircraft DAE parse failed: '..tostring(why)) end
    if kind=='hovercraft' then createHovercraftSkirt(o,parsed) end
    local stationary={}
    o.structuralMeshes={}
    local flapScale=kind=='hovercraft' and mirrorFlapScale(parsed.parts or {})
    local frames={}
    for _,frame in ipairs(((asset.descriptor or {}).aircraftFrames or (asset.descriptor or {}).boatFrames or {})) do
      frames[tostring(frame.sourceFrame or ''):lower()]=frame
    end
    local profile=kind=='plane' and landingGear.profile(asset.model) or nil
    -- Converter-specified semantics override misleading Rockstar DFF labels.
    local componentRoles=type(asset.descriptor.componentRoles)=='table' and asset.descriptor.componentRoles or {}
    local function resolvedRole(name,geometric) return componentRegistry.resolve(asset.descriptor,name,geometric).role end
    local gearParts={}
    if profile then
      for _,part in ipairs(parsed.parts or {}) do
        local name=tostring(part.name or ''):lower()
        local spec=profile.parts[name]
        if spec and resolvedRole(name)~='auxiliaryPitch' then
          gearParts[name]={spec=spec,pivot=gearPivot(part,frames[name],spec),center=centerOf({part})}
        end
      end
    end
    -- Fixed gear is still a separate DFF mesh even when the Rockstar
    -- retractable-gear animation profile is absent (notably Beagle).
    -- It must never be merged into the immutable fuselage render mesh.
    for _,part in ipairs(parsed.parts or {}) do
      local name=tostring(part.name or ''):lower()
      if name:match('^gear[_%-]') and not gearParts[name] and resolvedRole(name)~='auxiliaryPitch' then
        local center=centerOf({part})
        local pivot=kind=='hovercraft' and name=='gear_l' and frames[name] and vecFrom(frames[name].pivotBeam) or center
        gearParts[name]={pivot=pivot,center=center}
      end
    end
    o.gearParts=gearParts
    o.geometry=geometry
    -- Four stock DFF dummy names can describe THREE physical wheels. The
    -- converter emits both LF/RF at a shared nosewheel (or LR/RR at a shared
    -- tailwheel); rendering both makes coincident meshes z-fight. Pick one
    -- source part per actual tire-solver slot, preferring the unmirrored
    -- right-hand source when there is an exact dummy alias.
    local visualWheelSource={}
    for _,candidate in ipairs(parsed.parts or {}) do
      local candidateName=tostring(candidate.name or ''):lower()
      local candidateSlot=wheelSlot(candidateName,geometry)
      if candidateSlot then
        local prior=visualWheelSource[candidateSlot]
        if not prior or candidateName=='wheel_rf' or candidateName=='wheel_rr' then
          visualWheelSource[candidateSlot]=candidateName
        end
      end
    end
    local inferredAilerons=inferGeometricAilerons(parsed.parts,kind)
    for _,part in ipairs(parsed.parts or {}) do
      local partName=tostring(part.name or ''):lower()
      -- Legacy converted DAEs can still contain extra Rockstar LOD variants.
      -- Do not let them become stationary chassis geometry.
      local isLod=partName:find('_vlo',1,true)~=nil
      local nozzle=kind=="plane" and asset.model:lower()=="hydra" and (partName=="wheel_lm" or partName=="wheel_rm")
      local slot=not nozzle and wheelSlot(partName,geometry) or nil
      if slot and visualWheelSource[slot]~=partName then slot=nil end
      local duplicatedWheelPart=partName:match('^wheel_%a%a$') and
        wheelSlot(partName,geometry)~=nil and not slot
      local isAuxWheel=kind=='plane' and partName:match('^wheel_%a%a$') and not slot
      local registered=resolvedRole(partName,inferredAilerons[partName] and 'aileron' or nil)
      local role=registered=='auxiliaryPitch' and 'auxiliaryPitch' or (gearParts[partName] and 'landingGear' or (slot and 'wheel' or
        (isAuxWheel and 'auxWheel' or (kind=='hovercraft' and
        (partName=='misc_b' and 'flap' or partName=='misc_a' and 'groundLevel') or visualRole(partName) or
        ((registered=='aileron' or registered=='elevator' or registered=='rudder' or registered=='flap' or registered=='propeller' or registered=='landingGear') and registered) or
        (kind=='plane' and (partName:match('^misc[_%-]') or partName:match('^door')) and 'miscFixed')))))
      if nozzle then role="vtolNozzle";duplicatedWheelPart=false end
      if o.skirtActor and partName=='misc_a' then
        -- Native skirt owns this geometry exclusively.
      elseif isLod then
        -- LOD is not a default visible aircraft mesh, including _vlo2.
      elseif duplicatedWheelPart then
        -- One physical nose/tail wheel, never two coincident render meshes.
      elseif role=='hiddenProp' then
        -- The authored static prop replaces the transparent speed-disc geometry.
      elseif role then
        local frame=frames[partName]
        local pivot=gearParts[partName] and gearParts[partName].pivot or
          ((frame and vecFrom(frame.pivotBeam)) or centerOf({part}))
        local hingeAxis
        if kind=='plane' and (role=='aileron' or role=='elevator' or role=='rudder' or role=='flap' or role=='auxiliaryPitch') then
          local data=componentRegistry.resolve(asset.descriptor,partName).data
          local hinge=data and data.controlHinge
          local hp=type(hinge)=='table' and vecFrom(hinge.pivotBeam)
          local ha=type(hinge)=='table' and vecFrom(hinge.axisBeam)
          if hp and ha then
            local len=sqrt(ha.x*ha.x+ha.y*ha.y+ha.z*ha.z)
            if len>.99 and len<1.01 and hp.x==hp.x and hp.y==hp.y and hp.z==hp.z then
              pivot=hp
              hingeAxis=P.v(ha.x/len,ha.y/len,ha.z/len)
            end
          end
        end
        local wheel=slot and geometry.wheels[slot]
        -- Additional DFF wheel meshes have no four-slot tire-solver ownership.
        -- A broad nearest-gear search wrongly parented Hydra's internal middle
        -- wheels (wheel_lm/rm) to misc_b, flinging them outside on retraction.
        -- Require a close gear-mesh match for auxiliary wheels; preserve the
        -- existing matching tolerance for tire-solved landing wheels.
        local parentGear=(role=='wheel' or role=='auxWheel') and
          gearWheelOwner(pivot,gearParts,role=='auxWheel' and 0.60 or 2.7) or
          (role=='landingGear' and partName)
        local classified=wheel and wheelComponents.classify(part)
        local pieces=classified and classified.groups or {{part=part,spinning=false}}
        for index,piece in ipairs(pieces) do
          local split=#pieces>1
          local piecePivot=split and piece.pivot and P.v(piece.pivot.x,piece.pivot.y,piece.pivot.z) or pivot
          local mesh=createObj(o.owner,(part.name or role)..'_'..index,
            merge({piece.part},piecePivot,matFor),'Moving')
          local matchedScale=kind=='hovercraft' and partName=='misc_b' and flapScale
          if matchedScale then mesh:setScale(matchedScale) end
          o.attachments[#o.attachments+1]={mesh=mesh,role=role,name=partName,
            bounds=bounds(piece.part),
            controlSign=role=='aileron' and ((partName:find('_l',1,true) or (not partName:find('_r',1,true) and ((hingeAxis and piecePivot.x>0) or (not hingeAxis and inferredAilerons[partName] and piecePivot.x<0)))) and -1 or 1) or nil,
            pivot=piecePivot,hingeAxis=hingeAxis,hingeWorld=hingeAxis and P.v(),steerPivot=split and pivot,spinning=piece.spinning,
            gearPart=parentGear,gearDef=parentGear and gearParts[parentGear],
            wheelSlot=slot,wheelRadius=wheel and wheel.radius,spin=0,
            spinRate=0,angle=0,
            worldPos=P.v(),axisX=P.v(),axisY=P.v(),axisZ=P.v()}
          if kind=='hovercraft' and partName=='gear_l' then
            local attachment=o.attachments[#o.attachments]
            attachment.panelBounce=panelBounce.newPanel(piecePivot,.3)
            o.gearBounce=attachment.panelBounce
          end
        end
      else
        if isStructuralMesh(part.name) then
          local pivot=centerOf({part})
          local mesh=createObj(o.owner,'structural_'..tostring(part.name),merge({part},pivot,matFor),'Moving')
          o.structuralMeshes[part.name]={mesh=mesh,pivot=pivot,bounds=bounds(part)}
        else
          stationary[#stationary+1]=part
        end
      end
    end
    if #stationary==0 and #o.attachments==0 and not next(o.structuralMeshes) then error('Aircraft has no DAE visual parts') end
    if #stationary>0 then o.body=createObj(o.owner,'body',merge(stationary,P.v(),matFor),'Body') end
  end)
  if not ok then M.destroy(o);return nil,tostring(err) end
  -- A landing strut/cover is transferred with a broken wheel only if that
  -- exact authored gear assembly serves one wheel slot. Shared covers stay
  -- with the GELua chassis, never stolen by whichever wheel breaks first.
  local gearSlotOwner={}
  for _,a in ipairs(o.attachments) do
    if a.gearPart and a.wheelSlot then
      local previous=gearSlotOwner[a.gearPart]
      if previous==nil then gearSlotOwner[a.gearPart]=a.wheelSlot
      elseif previous~=a.wheelSlot then gearSlotOwner[a.gearPart]=false end
    end
  end
  for _,a in ipairs(o.attachments) do
    if a.role=='landingGear' and a.gearPart and gearSlotOwner[a.gearPart] then
      a.fragmentGearSlot=gearSlotOwner[a.gearPart]
    end
  end
  -- Ownership of separately rendered control surfaces and misc components is
  -- based on the actual DAE mesh bounds, never just one center point.
  -- Geometrically unrelated objects do not become wing children merely because
  -- the wing slicing planes happen to pass through their center.
  local function boundsGap2(a,b)
    local dx=math.max(0,math.abs(a.x-b.x)-.5*(a.dx+b.dx))
    local dy=math.max(0,math.abs(a.y-b.y)-.5*(a.dy+b.dy))
    local dz=math.max(0,math.abs(a.z-b.z)-.5*(a.dz+b.dz))
    return dx*dx+dy*dy+dz*dz
  end
  for _,a in ipairs(o.attachments) do
    -- Physical wheels, their gear struts and covers must follow the wing or
    -- tail assembly that carries them. They were excluded before V625,
    -- leaving both visible and contact-physics wheels behind after a break.
    do
      local ab=a.bounds or {x=a.pivot.x,y=a.pivot.y,z=a.pivot.z,dx=0,dy=0,dz=0}
      local bestName,bestD=nil,math.huge
      for name,row in pairs(o.structuralMeshes) do
        local lowerName=name:lower()
        local wing=lowerName:find('wing',1,true)~=nil
        local float=lowerName:find('pontoon',1,true)~=nil or lowerName:find('float_',1,true)~=nil
        local structural=wing or float or lowerName:find('tail',1,true) or
          lowerName:find('stabil',1,true) or lowerName:find('fin',1,true)
        local compatible=not (a.role=='propeller' and wing and math.abs(ab.x)<.40)
        -- A part on the left cannot belong to a right-hand float/wing, nor
        -- can a low pontoon detail be stolen by an overhead sliced wing.
        if row.bounds and (wing or float) and ab.x*row.bounds.x<0 and
           math.abs(ab.x)>.25 and math.abs(row.bounds.x)>.25 then compatible=false end
        if row.bounds and wing and ab.z<-.85 and row.bounds.z>0 then compatible=false end
        if compatible and structural and row.bounds then
          local d=boundsGap2(ab,row.bounds)
          -- On co-located surfaces, prefer the closer center rather than
          -- non-deterministic table iteration. Keep existing source hierarchy
          -- for gears and wheels, which can animate separately.
          local cx=ab.x-row.bounds.x;local cy=ab.y-row.bounds.y;local cz=ab.z-row.bounds.z
          d=d+.0001*(cx*cx+cy*cy+cz*cz)
          if d<bestD then bestD=d;bestName=name end
        end
      end
      -- Gear is mounted below a wing, so allow greater vertical clearance
      -- than for a co-planar control surface, but never cross to the other wing.
      local gearRole=a.role=='landingGear' or a.role=='wheel' or a.role=='auxWheel'
      local maxD=gearRole and 4.5 or (a.role=='miscFixed' and .64 or 1.0)
      if bestName and bestD<maxD then a.fragmentParent=bestName end
    end
  end
  -- The same authored gear assembly can own wheels well below the wing skin.
  -- Transfer its supporting wing association to the wheel, rather than
  -- treating its tire as an independently flying piece of the airframe.
  local byName={}
  for _,a in ipairs(o.attachments) do
    if a.role=='landingGear' and a.fragmentParent then byName[a.name]=a.fragmentParent end
  end
  for _,a in ipairs(o.attachments) do
    if (a.role=='wheel' or a.role=='auxWheel') and a.gearPart and byName[a.gearPart] then
      a.fragmentParent=byName[a.gearPart]
    end
  end
  return o
end
local function setAxis(dst,a,b,ca,cb)
  dst.x=a.x*ca+b.x*cb
  dst.y=a.y*ca+b.y*cb
  dst.z=a.z*ca+b.z*cb
end
local OFF_CONTROLS={pitch=0,roll=0,yaw=0,flaps=0,throttleUp=0,throttleDown=0}
function M.configureSkirt(o,geometry)
  if o.skirtActor then o.skirtMotion=skirtMotion.new(geometry) end
end
function M.resetHovercraftMotion(o)
  if o.gearBounce then panelBounce.resetPanel(o.gearBounce) end
  if o.skirtMotion then skirtMotion.reset(o.skirtMotion) end
end
function M.stepHovercraftMotion(o,s,heights,dt)
  if o.gearBounce then panelBounce.stepPanel(o.gearBounce,s,dt) end
  if o.skirtMotion then skirtMotion.step(o.skirtMotion,s,heights,dt) end
end
function M.update(o,s,wheelVisual,dt)
  if not o or not s then return end
  local r,f,u=o.renderRight,o.renderForward,s.up
  r.x,r.y,r.z=-s.right.x,-s.right.y,-s.right.z
  f.x,f.y,f.z=-s.forward.x,-s.forward.y,-s.forward.z
  local a,b,c,d=quaternion(r,f,u)
  local x,y,z=s.pos.x,s.pos.y,s.pos.z
  if o.body then o.body:setPosRot(x,y,z,a,b,c,d) end
  if o.skirtActor then
    if o.skirtMotion and not skirtMotion.submit(o.skirtMotion,o.skirtActor,s,r,f,u) then
      o.skirtMotion=nil -- retire unsupported animation for this actor
    end
    if not o.skirtMotion then o.skirtActor:setPosRot(x,y,z,a,b,c,d) end
  end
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
  local off=s.disabled or s.waterDisabled
  local inp=off and OFF_CONTROLS or s.inputs or OFF_CONTROLS
  local surfaceInput=off and inp or (s.grounded and inp or s.filtered or inp)
  local frameDt=math.max(0,math.min(.10,dt or 0))
  local response=1-exp(-frameDt*9)
  local spinCfg=powerSettings.getPower()
  local spinKind=o.asset.kind=='hovercraft' and 'hovercraft' or 'plane'
  local spinUp=spinCfg[spinKind..'SpinUpSeconds']
  local spinDown=spinCfg[spinKind..'SpinDownSeconds']
  local engineRpmFactor=1
  if spinKind=='plane' then engineRpmFactor=s.damageEngineRpmFactor end
  local chassis=wheelVisual and wheelVisual.state
  local contacts=wheelVisual and wheelVisual.contacts
  -- Read once per render frame. The original flat fields affect misc_a;
  -- the optional misc_b subtable independently affects Hydra's second gear.
  local coverOffset=o.asset.kind=='plane' and gearPlacementSettings.getLive(o.asset.model) or nil
  local signs=chassis and chassis._envAircraftGearSteering and chassis._envAircraftGearSteering.signs
  local speeds=chassis and chassis.wheelTreadSpeeds
  for _,a in ipairs(o.attachments) do
    if not (a.wheelSlot and s.brokenLandingWheels and s.brokenLandingWheels[a.wheelSlot])
        and not (a.fragmentGearSlot and s.brokenLandingWheels and s.brokenLandingWheels[a.fragmentGearSlot])
        and not (o.detachedStructuralParts and o.detachedStructuralParts[a.name])
        and not (a.fragmentParent and o.detachedStructuralParts and o.detachedStructuralParts[a.fragmentParent]) then
    local x,y,z=a.axisX,a.axisY,a.axisZ
    x.x,x.y,x.z=r.x,r.y,r.z
    y.x,y.y,y.z=f.x,f.y,f.z
    z.x,z.y,z.z=u.x,u.y,u.z
    local offset=0
    local steerCos,steerSin=1,0
    if a.panelBounce then
      local panel=a.panelBounce
      local c,si=cos(panel.angle),sin(panel.angle)
      setAxis(x,r,f,c,si);setAxis(y,r,f,-si,c)
      local ct,st=cos(panel.tilt),sin(panel.tilt)
      local xx,xy,xz=x.x,x.y,x.z
      x.x,x.y,x.z=xx*ct+u.x*st,xy*ct+u.y*st,xz*ct+u.z*st
      z.x,z.y,z.z=u.x*ct-xx*st,u.y*ct-xy*st,u.z*ct-xz*st
    elseif a.role=='vtolNozzle' then
      local angle=-vtol.angle(s.vtolPosition)
      local c,si=cos(angle),sin(angle)
      setAxis(y,f,u,c,si);setAxis(z,f,u,-si,c)
    elseif a.role=='propeller' then
      local throttle=math.max(0,s.throttle or inp.throttleUp or 0)
      local speed=s.vel
      local v2=speed and (speed.x*speed.x+speed.y*speed.y+speed.z*speed.z) or 0
      local windmill=off and v2>(20/3.6)^2 and math.min(22,(math.sqrt(v2)-20/3.6)*1.2) or 0
      local target=off and windmill or (15+20*throttle)*engineRpmFactor
      if v2>(40/3.6)^2 and not off then target=math.max(30*engineRpmFactor,target) end
      local duration=off and spinDown or spinUp
      local delta=target-a.spinRate
      local step=duration==0 and math.abs(delta) or 35*frameDt/duration
      a.spinRate=a.spinRate+math.max(-step,math.min(step,delta))
      if not off and v2>(40/3.6)^2 then a.spinRate=math.max(30*engineRpmFactor,a.spinRate) end
      if off and windmill==0 and a.spinRate<.012 then a.spinRate=0 end
      a.spin=(a.spin+a.spinRate*frameDt)%(2*pi)
      local c,si=cos(a.spin),sin(a.spin)
      setAxis(x,r,u,c,si)
      setAxis(z,r,u,-si,c)
    elseif a.hingeAxis then
      local input=a.role=='aileron' and (surfaceInput.roll or 0)*a.controlSign
        or a.role=='rudder' and (surfaceInput.yaw or 0)
        or a.role=='flap' and -(inp.flaps or 0)
        or (surfaceInput.pitch or 0)
      local wide=a.role=='rudder' or a.role=='flap'
      local limit=wide and .4 or .3
      local target=math.max(-limit,math.min(limit,input*(wide and .35 or .25)))
      a.angle=a.angle+(target-a.angle)*response
      local h,w=a.hingeAxis,a.hingeWorld
      w.x=r.x*h.x+f.x*h.y+u.x*h.z
      w.y=r.y*h.x+f.y*h.y+u.y*h.z
      w.z=r.z*h.x+f.z*h.y+u.z*h.z
      local c,si=cos(a.angle),sin(a.angle)
      turnBasis(x,w,c,si);turnBasis(y,w,c,si);turnBasis(z,w,c,si)
    elseif a.role=='rudder' or (a.role=='flap' and o.asset.kind=='hovercraft') then
      if o.asset.kind=='hovercraft' then
        a.angle=.6981317400932312*s.filtered.yaw
      else
        local target=math.max(-.4,math.min(.4,(surfaceInput.yaw or 0)*.35))
        a.angle=a.angle+(target-a.angle)*response
      end
      local c,si=cos(a.angle),sin(a.angle)
      setAxis(x,r,f,c,si)
      setAxis(y,r,f,-si,c)
    elseif a.role=='aileron' or a.role=='elevator' or a.role=='auxiliaryPitch' or a.role=='flap' then
      local axis=a.role=='aileron' and (surfaceInput.roll or 0)*a.controlSign or
        (a.role=='flap' and -(inp.flaps or 0) or (surfaceInput.pitch or 0))
      local limit=a.role=='flap' and .4 or .3
      local target=math.max(-limit,math.min(limit,axis*(a.role=='flap' and .35 or .25)))
      a.angle=a.angle+(target-a.angle)*response
      local c,si=cos(a.angle),sin(a.angle)
      setAxis(y,f,u,c,si)
      setAxis(z,f,u,-si,c)
    elseif a.role=='wheel' and chassis then
      local slot=a.wheelSlot
      local contact=contacts and contacts[slot]
      -- Suspended tire position is authoritative only when the tire solver
      -- owns contact. During retraction use the unloaded gear pose.
      local gearUp=s.gear and not s.gear.contactsEnabled and a.gearDef
      offset=gearUp and 0 or (contact and contact.hit and contact.suspensionOffset or chassis.handling.suspensionLowerLimit)
      local sign=signs and signs[slot]
      if sign then
        -- V572 visual-only aircraft steering scale: tire physics still receives
        -- the original effectiveSteerAngle without any change.
        local visualSteer=chassis.effectiveSteerAngle*sign*0.5
        steerCos,steerSin=cos(visualSteer),sin(visualSteer)
        setAxis(x,r,f,steerCos,steerSin)
        setAxis(y,r,f,-steerSin,steerCos)
      end
      if a.spinning then
        if dt and dt>0 then
          a.spin=(a.spin+speeds[slot]*dt/a.wheelRadius)%(2*pi)
        end
        local c,si=cos(a.spin),sin(a.spin)
        local yx,yy,yz=y.x,y.y,y.z
        y.x,y.y,y.z=yx*c+u.x*si,yy*c+u.y*si,yz*c+u.z*si
        z.x,z.y,z.z=-yx*si+u.x*c,-yy*si+u.y*c,-yz*si+u.z*c
      end
    end
    local pivot=a.pivot
    local pos=a.worldPos
    local px,py,pz=pivot.x,pivot.y,pivot.z+offset
    if a.steerPivot then
      local anchor=a.steerPivot
      local dx,dy=pivot.x-anchor.x,pivot.y-anchor.y
      px=anchor.x+steerCos*dx-steerSin*dy
      py=anchor.y+steerSin*dx+steerCos*dy
    end
    if a.gearDef and a.gearDef.spec and s.gear and s.gear.position>0 then
      local spec=a.gearDef.spec
      -- GTA-to-Beam converted frame basis reverses this rotation direction.
      -- Keep the source GTA profile angles unchanged, invert at application.
      local angle=-spec.angle*s.gear.position
      -- Apply the editor rotation to the native gear hinge, before the
      -- per-model position offsets. The misc_a cover and wheels owned by
      -- misc_a share this same rotation, keeping their relative pose.
      local partOffset=coverOffset and ((a.gearPart=='misc_a' and coverOffset) or (a.gearPart=='misc_b' and coverOffset.misc_b))
      if partOffset then
        angle=angle+(partOffset.rotation or 0)*(pi/180)*s.gear.position
      end
      local c,si=cos(angle),sin(angle)
      px,py,pz=turnLocal(px,py,pz,a.gearDef.pivot,spec.axis,c,si)
      -- The parent rotation also moves wheels' steering/spin basis.
      local axis=spec.axis==0 and r or (spec.axis==1 and f or u)
      turnBasis(x,axis,c,si);turnBasis(y,axis,c,si);turnBasis(z,axis,c,si)
    end
    -- User placement is an offset of the completed retraction pose, not a
    -- change to the hinge. Fade it in with the gear's existing progress so
    -- fully deployed wheel geometry remains exactly at its physical contacts.
    local partOffset=coverOffset and ((a.gearPart=='misc_a' and coverOffset) or (a.gearPart=='misc_b' and coverOffset.misc_b))
    if partOffset and s.gear then
      local t=s.gear.position or 0
      py=py+partOffset.forward*t
      pz=pz+partOffset.up*t
    end
    pos.x=s.pos.x+r.x*px+f.x*py+u.x*pz
    pos.y=s.pos.y+r.y*px+f.y*py+u.y*pz
    pos.z=s.pos.z+r.z*px+f.z*py+u.z*pz
    place(a.mesh,pos,x,y,z)
    end -- attached to original airframe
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
    for _,a in ipairs(o and o.attachments or {}) do
      if a.name==tostring(support.owner):lower() and a.mesh and a.pivot then
        return {{mesh=a.mesh,pivot=a.pivot,name=a.name}}
      end
    end
    return {}
  end
  local parts={}
  for _,a in ipairs(o and o.attachments or {}) do
    if a.wheelSlot==slot or a.fragmentGearSlot==slot then
      parts[#parts+1]={mesh=a.mesh,pivot=a.pivot,name=a.name}
    end
  end
  -- For wheel-less aircraft, a rigid underside point may be supported by a
  -- separate rail, strut, or skid mesh, not a conventional tire. Choose only
  -- authored geometry close to that support, never a fuselage/wing substitute.
  if support then
    local seen={}
    for _,row in ipairs(parts) do seen[row.mesh]=true end
    local function consider(row,name,role)
      local lower=tostring(name or ''):lower()
      local named=(role=='attachment' and row.role=='landingGear') or
        ((not (role=='attachment' and row.role=='auxiliaryPitch')) and (lower:find('gear',1,true) or lower:find('skid',1,true)
          or lower:find('rail',1,true) or lower:find('strut',1,true)
          or lower:find('pontoon',1,true) or lower:find('float_',1,true)
          or lower:find('wheel',1,true)))
      local other=(lower:match('^misc') or lower:find('support',1,true))
      if not named and not other then return end
      local pivot=row.pivot
      if not pivot or seen[row.mesh] then return end
      local dx=pivot.x-support.x;local dy=pivot.y-support.y;local dz=pivot.z-support.z
      local near=dx*dx+dy*dy+dz*dz<(named and 6.25 or .64)
      -- Unnamed miscellaneous parts must be very close and fairly low,
      -- rather than swallowing the whole plane as a landing gear member.
      if near and (named or dz<.7) then
        seen[row.mesh]=true
        parts[#parts+1]={mesh=row.mesh,pivot=pivot,name=name,structural=role=='structural'}
      end
    end
    for name,row in pairs(o and o.structuralMeshes or {}) do consider(row,name,'structural') end
    for _,row in ipairs(o and o.attachments or {}) do consider(row,row.name,'attachment') end
  end
  -- Always use the actual physical wheel as the primary debris root.
  table.sort(parts,function(a,b)
    local aw=a.name and a.name:find('wheel',1,true) and 0 or 1
    local bw=b.name and b.name:find('wheel',1,true) and 0 or 1
    return aw<bw
  end)
  return parts
end
-- Return the actual tire-solver slots whose wheel or strut belongs to
-- detached structure. This also makes coincident wheel dummy slots explicit.
function M.getDetachedGearSlots(o,parts)
  local affected={}
  for _,a in ipairs(o and o.attachments or {}) do
    if a.wheelSlot and parts and (parts[a.name] or
        (a.fragmentParent and parts[a.fragmentParent]) or
        (a.gearPart and parts[a.gearPart])) then
      affected[a.wheelSlot]=true
    end
  end
  -- Use all authored solver slots; render de-duplication is not allowed to
  -- leave a duplicate physics support intact.
  local geo=o and o.geometry
  if geo and geo.wheels then
    for i,w in ipairs(geo.wheels) do
      if w and w.x and w.y then
        for _,a in ipairs(o.attachments or {}) do
          if a.wheelSlot and affected[a.wheelSlot] then
            local donor=geo.wheels[a.wheelSlot]
            if donor and (w.x-donor.x)^2+(w.y-donor.y)^2<.035^2 then affected[i]=true end
          end
        end
      end
    end
  end
  return affected
end
function M.getFragmentDependentMeshes(o,name)
  local children={}
  local primaryFound=false
  for _,a in ipairs(o and o.attachments or {}) do
    if a.name==name then
      -- One mesh becomes the physical debris root; other same-source pieces
      -- remain rigidly grouped to it.
      if primaryFound then
        children[#children+1]={mesh=a.mesh,pivot=a.pivot,name=a.name}
      else primaryFound=true end
    elseif (a.fragmentParent==name or (a.gearPart==name and
        (a.role=='wheel' or a.role=='auxWheel'))) and
        not (o.detachedStructuralParts and o.detachedStructuralParts[a.name]) then
      children[#children+1]={mesh=a.mesh,pivot=a.pivot,name=a.name}
    end
  end
  return children
end
function M.isAileronPart(o,name)
  for _,a in ipairs(o and o.attachments or {}) do
    if a.name==tostring(name or ''):lower() and a.role=='aileron' then return true end
  end
  return false
end
function M.canDetachStructuralPart(o,name)
  if o and o.structuralMeshes and o.structuralMeshes[name] then return true end
  for _,a in ipairs(o and o.attachments or {}) do
    if a.name==tostring(name):lower() and
        not (a.fragmentParent and o.detachedStructuralParts and o.detachedStructuralParts[a.fragmentParent]) and
        (a.role=='aileron' or a.role=='elevator' or a.role=='flap'
          or a.role=='rudder' or a.role=='propeller' or a.role=='landingGear' or a.role=='auxiliaryPitch') then return true end
  end
  return false
end
function M.setDetachedStructuralParts(o,parts)
  if not o then return end
  local previous=o.detachedStructuralParts or {}
  o.detachedStructuralParts=parts or {}
  for name,row in pairs(o.structuralMeshes or {}) do
    if previous[name] and not o.detachedStructuralParts[name] and row.mesh then
      pcall(function() row.mesh:setHidden(false) end)
    end
  end
  for _,a in ipairs(o.attachments or {}) do
    if previous[a.name] and not o.detachedStructuralParts[a.name] then
      pcall(function() a.mesh:setHidden(false) end)
    end
  end
end
function M.applyPaint(o,colors,finish)
  if not o then return false,'Vehicle visuals are not initialized' end
  for name,def in pairs(o.paintBindings) do materials.recolor(name,def,colors,finish,o.paintOriginals and o.paintOriginals[name]) end
  o.paintColors=colors
  o.asset.customColors=colors
  o.asset.customFinish=finish
  return true
end

function M.destroy(o)
  if not o then return end
  if o.owner then scene.destroyVehicle(o.owner) end
  o.skirtActor=nil
  for i=#(o.runtimeMaterials or {}),1,-1 do
    o.runtimeMaterials[i]:delete();o.runtimeMaterials[i]=nil
  end
  o.owner=nil;o.body=nil;o.attachments={}
end
return M
