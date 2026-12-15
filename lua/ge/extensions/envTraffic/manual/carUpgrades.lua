-- Per-car GTA upgrade visuals, with component-local attachment and damage ownership.
local inventory=require('envTraffic/catalog/upgrades')
local materialRenderer=require('envTraffic/presentation/materials')
local daeVisual=require('envTraffic/presentation/daeVisual')
local hybridNative=require('envTraffic/presentation/hybridNative')
local glassTint=require('envTraffic/presentation/glassTint')
local closureProcedural=require('envTraffic/presentation/closureProcedural')
local donorCatalog=require('envTraffic/catalog/bodyCosmetics')
local M={}

local anchors={
  Bonnets='ug_bonnet',Spoilers='ug_spoiler',FrontBullbars='ug_frontbullbar',
  RearBullbars='ug_backbullbar',Headlights='ug_lights',Roofs='ug_roof',Nitrous='ug_nitro',
  FrontBumpers='bump_front_dummy',RearBumpers='bump_rear_dummy',Exhausts='exhaust_ok',
}
local function anchorFor(part)
  local category,name=part.category,part.name
  if category=='Misc' then return name:match('^(misc_[abc])_') end
  if category=='Vents' then return name:sub(1,4)=='bntl' and 'ug_bonnet_left' or 'ug_bonnet_right' end
  if category=='SideSkirts' then return name:sub(1,4)=='wg_l' and 'ug_wing_left' or 'ug_wing_right' end
  return anchors[category]
end
local function estimatedAnchor(part,dummies,vehicle)
  local category,name=part.category,part.name
  local side=(name:match('^wg_l') or name:match('^bntl')) and 1 or
    (name:match('^wg_r') or name:match('^bntr')) and -1 or 0
  local front=vehicle.frontExtent or 2
  local rear=vehicle.rearExtent or 2
  local half=vehicle.halfWidth or 0.9
  local top=vehicle.chassisTopExtent or 0.8
  local function p(dummy)
    local item=dummies[dummy]
    return item and item.position
  end
  local x,y,z=0,0,0
  if category=='Spoilers' then
    local boot=p('boot_dummy')
    x,y,z=0,boot and boot[2]+0.28 or rear*0.82,
      boot and boot[3]+0.16 or top*0.65
  elseif category=='Roofs' then
    x,y,z=0,0,top
  elseif category=='SideSkirts' then
    local door=p(side==1 and 'door_lf_dummy' or 'door_rf_dummy')
    x,y,z=side*(half*0.94),door and door[2]*0.15 or 0,-0.35
  elseif category=='Bonnets' or category=='Vents' then
    local hood=p('bonnet_dummy')
    x,y,z=side*half*0.35,hood and hood[2]-0.30 or -front*0.65,
      hood and hood[3]+0.10 or top*0.35
  elseif category=='FrontBumpers' or category=='FrontBullbars' or category=='Headlights' then
    local bump=p('bump_front_dummy')
    x,y,z=0,bump and bump[2] or -front*0.93,
      bump and bump[3] or -0.15
    if category=='Headlights' then z=z+0.45 end
  elseif category=='RearBumpers' or category=='RearBullbars' then
    local bump=p('bump_rear_dummy')
    x,y,z=0,bump and bump[2] or rear*0.93,
      bump and bump[3] or -0.15
  elseif category=='Exhausts' then
    x,y,z=-half*0.55,rear*0.92,-0.4
  elseif category=='Misc' then
    x,y,z=0,0,top*0.3
  elseif category=='Nitrous' then
    x,y,z=0,rear*0.7,0
  else
    return nil
  end
  return {name='estimated_'..category,position={x,y,z},
    axes={{1,0,0},{0,1,0},{0,0,1}}}
end
local function mirroredAxes(a)
  return {{a[1][1],-a[1][2],-a[1][3]},
          {-a[2][1],a[2][2],a[2][3]},
          {-a[3][1],a[3][2],a[3][3]}}
end
local function copyVec3(a) return {a[1],a[2],a[3]} end
local function copyAxes(a) return {copyVec3(a[1]),copyVec3(a[2]),copyVec3(a[3])} end
local function copyColors(source)
  local copy={}
  for slot=1,4 do
    local rgb=source[slot] or {255,255,255}
    copy[slot]={rgb[1],rgb[2],rgb[3]}
  end
  return copy
end
local function copyFinish(source)
  local copy={}
  for key,value in pairs(source or {}) do copy[key]=value end
  copy.metallicFactor=copy.metallicFactor or 0.72
  copy.roughnessFactor=copy.roughnessFactor or 0.24
  copy.clearCoatFactor=copy.clearCoatFactor or 1
  copy.clearCoatRoughnessFactor=copy.clearCoatRoughnessFactor or 0.04
  return copy
end
-- XYZ angles rotate around attachment-local axes, in X then Y then Z order.
local function rotationMatrix(r)
  local x,y,z=math.rad(r[1]),math.rad(r[2]),math.rad(r[3])
  local cx,sx,cy,sy,cz,sz=math.cos(x),math.sin(x),math.cos(y),math.sin(y),math.cos(z),math.sin(z)
  return {
    {cz*cy,cz*sy*sx-sz*cx,cz*sy*cx+sz*sx},
    {sz*cy,sz*sy*sx+cz*cx,sz*sy*cx-cz*sx},
    {-sy,cy*sx,cy*cx},
  }
end
local function rotateAxes(axes,oldRotation,newRotation)
  local old,new=rotationMatrix(oldRotation),rotationMatrix(newRotation)
  local delta={}
  for i=1,3 do
    delta[i]={}
    for j=1,3 do
      delta[i][j]=new[i][1]*old[j][1]+new[i][2]*old[j][2]+new[i][3]*old[j][3]
    end
  end
  local result={}
  for i,a in ipairs(axes) do
    result[i]={delta[1][1]*a[1]+delta[1][2]*a[2]+delta[1][3]*a[3],
      delta[2][1]*a[1]+delta[2][2]*a[2]+delta[2][3]*a[3],
      delta[3][1]*a[1]+delta[3][2]*a[2]+delta[3][3]*a[3]}
  end
  return result
end
local function sameValues(a,b)
  if type(a)~='table' or type(b)~='table' then return a==b end
  for k,v in pairs(a) do if not sameValues(v,b[k]) then return false end end
  for k in pairs(b) do if a[k]==nil then return false end end
  return true
end
local function project(v,axis) return v.x*axis.x+v.y*axis.y+v.z*axis.z end
local function worldPose(position,axes,frame,pivot)
  local x,y,z=frame.x,frame.y,frame.z
  local px=position[1]-(pivot and pivot.x or 0)
  local py=position[2]-(pivot and pivot.y or 0)
  local pz=position[3]-(pivot and pivot.z or 0)
  local origin=frame.origin
  local pos={x=origin.x+x.x*px+y.x*py+z.x*pz,
    y=origin.y+x.y*px+y.y*py+z.y*pz,z=origin.z+x.z*px+y.z*py+z.z*pz}
  local rotated={}
  for i=1,3 do
    local a=axes[i]
    rotated[i]={x=x.x*a[1]+y.x*a[2]+z.x*a[3],
      y=x.y*a[1]+y.y*a[2]+z.y*a[3],z=x.z*a[1]+y.z*a[2]+z.z*a[3]}
  end
  return pos,rotated
end
local function localPose(pos,axes,frame,pivot)
  local origin=frame.origin
  local delta={x=pos.x-origin.x,y=pos.y-origin.y,z=pos.z-origin.z}
  local localPos={project(delta,frame.x)+(pivot and pivot.x or 0),
    project(delta,frame.y)+(pivot and pivot.y or 0),
    project(delta,frame.z)+(pivot and pivot.z or 0)}
  local localAxes={}
  for i=1,3 do
    local a=axes[i]
    localAxes[i]={project(a,frame.x),project(a,frame.y),project(a,frame.z)}
  end
  return localPos,localAxes
end
local function expanded(base,reference)
  if reference:sub(1,1)=='/' then return reference end
  local stack={}
  for token in (base..reference):gmatch('[^/]+') do
    if token=='..' then stack[#stack]=nil
    elseif token~='.' then stack[#stack+1]=token end
  end
  return '/'..table.concat(stack,'/')
end
local function materialDefs(part)
  local defs=jsonReadFile(part.materials)
  if type(defs)~='table' then error('Cannot read '..part.materials) end
  for _,def in pairs(defs) do
    for _,stage in ipairs(def.Stages or {}) do
      for _,field in ipairs({'baseColorMap','normalMap','roughnessMap','metallicMap','opacityMap',
          'colorPaletteMap','detailNormalMap','emissiveMap'}) do
        local value=stage[field]
        if type(value)=='string' and value~='' then stage[field]=expanded(part.base,value) end
      end
    end
  end
  return defs
end

function M.new(instanceId,scene,setBasis,plate,applyGlass)
  local owner={}
  local installed={}
  local choiceProjection
  local vehicle,nativeCar,closures,doubleExhaust
  local anchorsByName={}
  local colors,finish=nil,nil
  local selectedPaintJob=nil
  local rendered={}
  local otherCosmetics={}
  local otherChoiceCache
  local otherSerial=0
  local adjustable={}
  local selectedList={}
  local lastBasis
  local serial=0
  local bodyOwner
  local history,historyIndex,activeGesture={},0,nil
  local allowAll=false
  local glassColor={color={255,255,255},darkness=0}
  local plateBindings={}

  local function free(records)
    for _,record in ipairs(records or {}) do
      scene.removeObject(record.obj)
      if record.lightObjects then
        for state,obj in pairs(record.lightObjects) do
          if state~='off' then scene.removeObject(obj) end
        end
      end
      if record.damObj then scene.removeObject(record.damObj) end
      if record.mirrorCompanion then
        free({record.mirrorCompanion})
      elseif record.mirrorObjects then
        for _,obj in pairs(record.mirrorObjects) do scene.removeObject(obj) end
      elseif record.mirrorObj then
        scene.removeObject(record.mirrorObj)
      end
      if record.plateShapes then
        hybridNative.releaseUpgradePlateShape(record.plateShapes.ok)
        hybridNative.releaseUpgradePlateShape(record.plateShapes.dam)
      end
      for name in pairs(record.owned) do
        plateBindings[name]=nil
        local mat=scenetree.findObject(name)
        if mat then mat:delete() end
      end
    end
  end
  local function meshSections(path,names)
    local parsed,err=daeVisual.get(path)
    if not parsed then error('Cannot load upgrade geometry '..path..': '..tostring(err)) end
    local sections={}
    for i,source in ipairs(parsed.submeshes) do
      local name=names[source.material]
      if not name then error('Missing upgrade PM material '..source.material..' in '..path) end
      sections[i]={verts=source.verts,normals=source.normals,uvs=source.uvs,
        faces=source.faces,material=name}
    end
    return sections
  end
  local function mirrorSectionGeometry(sections)
    local mirrored={}
    for i,section in ipairs(sections) do
      local verts,normals,faces={},{},{}
      for j,p in ipairs(section.verts) do verts[j]={x=-p.x,y=p.y,z=p.z} end
      for j,n in ipairs(section.normals) do normals[j]={x=-n.x,y=n.y,z=n.z} end
      for j=1,#section.faces,3 do
        faces[j],faces[j+1],faces[j+2]=section.faces[j],section.faces[j+2],section.faces[j+1]
      end
      mirrored[i]={verts=verts,normals=normals,uvs=section.uvs,faces=faces,material=section.material}
    end
    return mirrored
  end
  local function mirrorSections(path,names)
    return mirrorSectionGeometry(meshSections(path,names))
  end
  -- One instance-owned material per authored lamp, not a new PM mesh for
  -- every light state. The static emissive map stays bound; only intensity
  -- changes when the corresponding signal changes.
  local function lampState(role,car,headlights)
    if role=='nightlights' then return headlights and 'tail' or 'off' end
    if role:sub(1,11)=='brake_spec_' then
      return car and car._brakeLightSignal and 'brake' or 'off'
    end
    if role:sub(1,6)=='brake_' then
      if role:sub(1,16)=='brake_indicator_' then
        local side=role:sub(-4)=='left' and 'left' or 'right'
        if car and car._indicatorOn and car[side=='left' and '_indicatorLeft' or '_indicatorRight'] then
          return 'on'
        end
      end
      if car and car._brakeLightSignal then return 'brake' end
      return headlights and 'tail' or 'off'
    end
    if role:sub(1,10)=='headlight_' then return headlights and 'on' or 'off' end
    if role:sub(1,9)=='foglight_' then return car and car._fogLights and 'on' or 'off' end
    if role=='reverse' then return car and car.ai.reversing and 'on' or 'off' end
    if role:sub(1,10)=='indicator_' then
      local side=role:sub(-4)=='left' and 'left' or 'right'
      return car and car._indicatorOn and
        car[side=='left' and '_indicatorLeft' or '_indicatorRight'] and 'on' or 'off'
    end
    return 'off'
  end

  local function build(part,mirror)
    local source=materialDefs(part)
    serial=serial+1
    local prefix='envt_upgrade_'..part.name..'_mat_'
    local skinTag='u'..tostring(instanceId):gsub('[^%w]','')..'x'..serial
    local owned,runtime,paint,remaps,glassBindings={},{},{},{},{}
    local paintSlots={}
    local names,lamps={},{}
    local states=(part.lighting or {}).matchedMaterials or {}
    local variants={}
    for _,rec in pairs(states) do
      for state,name in pairs(rec.states) do
        if state~='off' then variants[name]=true end
      end
    end
    local objects,plateActors={},{}
    local ok,result=pcall(function()
      for name,def in pairs(source) do
        if name:sub(1,#prefix)~=prefix then error('Unexpected upgrade material name '..name) end
        if name:sub(-5)~='_base' then error('Upgrade lacks base-skin material '..name) end
        if not variants[name] then
          local stem=name:sub(1,-6)
          local nativePlate=name:match('_carplate_base$') or name:match('_carpback_base$')
          local dest=nativePlate and skinTag..'_'..stem or stem..'_'..skinTag
          local authored=states[name]
          local lamp
          if authored then
            lamp={name=dest,role=authored.role,intensity={off=0},last=0}
            for state,material in pairs(authored.states) do
              if state~='off' then
                local stage=source[material].Stages[1]
                lamp.intensity[state]=stage.emissiveIntensityNits
                if not lamp.glow then lamp.glow=stage.emissiveMap end
              end
            end
            if not lamp.glow then error('Upgrade lamp '..name..' lacks emissive map') end
            -- Emissive map is bound once. Intensity=0 is the off state.
            def.Stages[1].emissiveMap=lamp.glow
            def.Stages[1].emissiveFactor={1,1,1}
            def.Stages[1].emissiveIntensityNits=0
            lamps[#lamps+1]=lamp
          end
          if not materialRenderer.register(dest,plate.override(def),owned,runtime,colors,finish,true,nil,true) then
            error('Unable to register upgrade PM material '..dest)
          end
          if plate.isPlateMaterial(def) then plateBindings[dest]=def end
          names[name]=dest
          if glassTint.hasGlass(def) then
            glassBindings[#glassBindings+1]={name=dest,definition=def}
            glassTint.tintRuntime(dest,def,glassColor)
          end
          local paintSlot=materialRenderer.paintSlot(def)
          if paintSlot then
            paint[#paint+1]={name=dest,definition=def}
            paintSlots[paintSlot]=true
          end
          for index,stage in ipairs(def.Stages or {}) do
            local source=stage.baseColorMap
            if (index==1 and name:find('_remap',1,true)) or
                (source and source:match('/remap[^/]*%.color%.png$')) then
                remaps[#remaps+1]={name=dest,stage=index-1,source=source}
                if selectedPaintJob then
                  local mat=scenetree.findObject(dest)
                  mat:setField('baseColorMap',index-1,selectedPaintJob.texture)
                  mat:flush();mat:reload()
                end
              break
            end
          end
        end
      end
      local obj=scene.newMesh('envTraffic_upgrade_'..part.name..'_'..serial,
        meshSections(part.dae,names),'Upgrades',part.category)
      objects[#objects+1]=obj
      local damObj
      if part.damagedDae then
        damObj=scene.newMesh('envTraffic_upgrade_'..part.name..'_dam_'..serial,
          meshSections(part.damagedDae,names),'Upgrades',part.category)
        objects[#objects+1]=damObj
      end
      local mirrorObj
      if mirror then
        mirrorObj=scene.newMesh('envTraffic_upgrade_'..part.name..'_mirror_'..serial,
          meshSections(part.mirroredDae,names),'Upgrades',part.category)
        objects[#objects+1]=mirrorObj
      end
      local plateShapes
      if part.plateDae then
        plateShapes={}
        local actor,why=hybridNative.createUpgradePlateShape(nativeCar,part,
          part.plateDae,skinTag,serial,'ok',source)
        if not actor then error('Cannot create upgrade native plate: '..tostring(why)) end
        plateActors[#plateActors+1]=actor
        plateShapes.ok=actor
        if part.damagedPlateDae then
          actor,why=hybridNative.createUpgradePlateShape(nativeCar,part,
            part.damagedPlateDae,skinTag,serial,'dam',source)
          if not actor then error('Cannot create damaged upgrade native plate: '..tostring(why)) end
          plateActors[#plateActors+1]=actor
          plateShapes.dam=actor
        end
      end
      local slots={}
      for slot in pairs(paintSlots) do slots[#slots+1]=slot end
      table.sort(slots)
      return {obj=obj,damObj=damObj,mirrorObj=mirrorObj,owned=owned,paint=paint,remaps=remaps,lamps=lamps,
        part=part,materialNames=names,serial=serial,paintSlots=slots,glass=glassBindings,
        paintJobEnabled=true,customPaint=false,scale={1,1,1},rotation={0,0,0},hidden=false,mirrored=mirror,smartMirror=true,
        plateShapes=plateShapes,point={x=0,y=0,z=0},mirrorPoint=mirror and {x=0,y=0,z=0}}
    end)
    if not ok then
      for _,obj in ipairs(objects) do scene.removeObject(obj) end
      for _,actor in ipairs(plateActors) do hybridNative.releaseUpgradePlateShape(actor) end
      for name in pairs(owned) do
        local mat=scenetree.findObject(name)
        if mat then mat:delete() end
      end
      error(result)
    end
    return result
  end
  local function applyScale(rec)
    local scale=rec.scale
    local v=vec3(scale[1],scale[2],scale[3])
    rec.obj:setScale(v)
    if rec.lightObjects then
      for state,obj in pairs(rec.lightObjects) do
        if state~='off' then obj:setScale(v) end
      end
    end
    if rec.damObj then rec.damObj:setScale(v) end
    if rec.mirrorObjects then
      for _,obj in pairs(rec.mirrorObjects) do obj:setScale(v) end
    elseif rec.mirrorObj then
      rec.mirrorObj:setScale(v)
    end
    if rec.plateShapes then
      if rec.plateShapes.ok then rec.plateShapes.ok:setScale(v) end
      if rec.plateShapes.dam then rec.plateShapes.dam:setScale(v) end
    end
  end
  local newOtherRecord
  local function mirrorPose(rec)
    local p=rec.position
    local partner=rec.mirrorCompanion
    if partner and rec.mirrorSource then
      -- Authoritative opposite-side source center, plus reflected user offset.
      local base=rec.original and rec.original.position or p
      rec.mirrorPosition={partner.position[1]-(p[1]-base[1]),
        partner.position[2]+p[2]-base[2],partner.position[3]+p[3]-base[3]}
    else
      rec.mirrorPosition={-p[1],p[2],p[3]}
    end
    rec.mirrorAxes=mirroredAxes(rec.axes)
  end
  local function toggleMirror(rec,enabled)
    if enabled and not rec.mirrorObj then
      local counterpart
      if rec.smartMirror and rec.mirrorSource then
        counterpart=newOtherRecord(rec.mirrorSource,rec.part.name)
      elseif rec.smartMirror and rec.mirrorAsset then
        counterpart=build(rec.mirrorAsset,false)
      end
      if counterpart then
        -- The counterpart owns its original mesh and independent material
        -- definitions. The instance owns its lifetime and transform.
        rec.mirrorCompanion=counterpart
        rec.mirrorObjects=counterpart.lightObjects or {off=counterpart.obj}
        rec.mirrorObj=counterpart.obj
        for _,binding in ipairs(counterpart.paint) do
          materialRenderer.recolor(binding.name,binding.definition,
            rec.customPaint and rec.customColors or colors,
            rec.customPaint and rec.customFinish or finish)
        end
      elseif rec.sourceSectionsByState then
        local objects={}
        for state,sections in pairs(rec.sourceSectionsByState) do
          objects[state]=scene.newMesh('envTraffic_other_mirror_'..rec.part.name..'_'..rec.serial..'_'..state,
            mirrorSectionGeometry(sections),'Upgrades','Other Cosmetics')
          objects[state]:setHidden(true)
        end
        rec.mirrorObjects=objects
        rec.mirrorObj=objects.off
      else
        local sections=rec.part.mirroredDae and
          meshSections(rec.part.mirroredDae,rec.materialNames) or
          mirrorSections(rec.part.dae,rec.materialNames)
        rec.mirrorObj=scene.newMesh('envTraffic_upgrade_'..rec.part.name..'_mirror_'..rec.serial,
          sections,'Upgrades',rec.part.category)
      end
      rec.mirrorPoint={x=0,y=0,z=0}
      rec.mirrorRotX={x=0,y=0,z=0}
      rec.mirrorRotY={x=0,y=0,z=0}
      rec.mirrorRotZ={x=0,y=0,z=0}
      applyScale(rec)
    elseif not enabled and rec.mirrorObj then
      if rec.mirrorCompanion then
        free({rec.mirrorCompanion})
        rec.mirrorCompanion=nil
      elseif rec.mirrorObjects then
        for _,obj in pairs(rec.mirrorObjects) do scene.removeObject(obj) end
      else
        scene.removeObject(rec.mirrorObj)
      end
      rec.mirrorObjects=nil
      rec.mirrorObj=nil
    end
    rec.mirrored=enabled
    if enabled then mirrorPose(rec) end
    rec.visible=nil
  end
  local function snapshot(rec)
    return {parent=rec.parent,position=copyVec3(rec.position),axes=copyAxes(rec.axes),
      damPosition=rec.damPosition and copyVec3(rec.damPosition),
      damAxes=rec.damAxes and copyAxes(rec.damAxes),
      scale=copyVec3(rec.scale),rotation=copyVec3(rec.rotation),
      hidden=rec.hidden,mirrored=rec.mirrored,smartMirror=rec.smartMirror,customPaint=rec.customPaint,
      customColors=rec.customColors and copyColors(rec.customColors),
      customFinish=rec.customFinish and copyFinish(rec.customFinish),
      paintJobEnabled=rec.paintJobEnabled}
  end
  local function restore(rec,state)
    local scaleChanged=not sameValues(rec.scale,state.scale)
    local paintChanged=rec.customPaint~=state.customPaint or
      (state.customPaint and
       (not sameValues(rec.customColors,state.customColors) or
        not sameValues(rec.customFinish,state.customFinish)))
    local paintJobChanged=rec.paintJobEnabled~=state.paintJobEnabled
    rec.parent=state.parent
    rec.position=copyVec3(state.position)
    rec.axes=copyAxes(state.axes)
    rec.damPosition=state.damPosition and copyVec3(state.damPosition)
    rec.damAxes=state.damAxes and copyAxes(state.damAxes)
    rec.scale=copyVec3(state.scale)
    rec.rotation=copyVec3(state.rotation)
    rec.hidden=state.hidden
    rec.customPaint=state.customPaint
    rec.customColors=state.customColors and copyColors(state.customColors)
    rec.customFinish=state.customFinish and copyFinish(state.customFinish)
    rec.paintJobEnabled=state.paintJobEnabled
    local smartMirror=state.smartMirror~=false
    if rec.mirrored and rec.smartMirror~=smartMirror then toggleMirror(rec,false) end
    rec.smartMirror=smartMirror
    toggleMirror(rec,state.mirrored)
    rec.visible=nil
    if scaleChanged then applyScale(rec) end
    if paintChanged then
      for _,target in ipairs(rec.mirrorCompanion and {rec,rec.mirrorCompanion} or {rec}) do
        for _,binding in ipairs(target.paint) do
          materialRenderer.recolor(binding.name,binding.definition,
            rec.customPaint and rec.customColors or colors,
            rec.customPaint and rec.customFinish or finish)
        end
      end
    end
    if paintJobChanged then
      for _,binding in ipairs(rec.remaps) do
        local mat=scenetree.findObject(binding.name)
        mat:setField('baseColorMap',binding.stage,
          selectedPaintJob and rec.paintJobEnabled and selectedPaintJob.texture or binding.source or '')
        mat:flush();mat:reload()
      end
    end
  end
  local function recordChange(id,before,after,gesture)
    if sameValues(before,after) then return end
    if activeGesture==gesture and gesture and historyIndex==#history and historyIndex>0
        and history[historyIndex].id==id then
      history[historyIndex].after=after
      return
    end
    for i=#history,historyIndex+1,-1 do history[i]=nil end
    history[#history+1]={id=id,before=before,after=after}
    if #history>128 then table.remove(history,1) end
    historyIndex=#history
    activeGesture=gesture
  end
  local function wanted(rec)
    if rec.lightObjects then return rec.lightObjects[rec.lightState] or rec.obj end
    return rec.damObj and rec.parent and nativeCar and
      nativeCar._hybridDamage[rec.parent] and rec.damObj or rec.obj
  end
  local function selectedPlate(rec,obj)
    local plates=rec.plateShapes
    if not plates then return nil end
    if obj==rec.damObj then return plates.dam end
    return plates.ok
  end
  local function show(rec,obj)
    if rec.visible==obj then return end
    rec.obj:setHidden(rec.hidden or obj~=rec.obj)
    if rec.lightObjects then
      for state,lightObj in pairs(rec.lightObjects) do
        if state~='off' then lightObj:setHidden(rec.hidden or lightObj~=obj) end
      end
    end
    if rec.damObj then rec.damObj:setHidden(rec.hidden or obj~=rec.damObj) end
    if rec.mirrorObjects then
      local mirrorState=rec.mirrorCompanion and rec.mirrorCompanion.lightState or rec.lightState
      local active=rec.mirrorObjects[mirrorState] or rec.mirrorObjects.off
      for _,mirror in pairs(rec.mirrorObjects) do
        mirror:setHidden(rec.hidden or mirror~=active)
      end
    elseif rec.mirrorObj then
      rec.mirrorObj:setHidden(rec.hidden)
    end
    if rec.plateShapes then
      if rec.plateShapes.ok then rec.plateShapes.ok:setHidden(rec.hidden or obj~=rec.obj) end
      if rec.plateShapes.dam then rec.plateShapes.dam:setHidden(rec.hidden or obj~=rec.damObj) end
    end
    rec.visible=obj
  end
  local function indexAdjustments()
    adjustable={}
    selectedList={}
    local counts={}
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        local label=rec.part.displayName or rec.part.name
        counts[label]=(counts[label] or 0)+1
      end
    end
    local duplicates={}
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        adjustable[rec.part.name]=rec
        if not rec.fragmentOverlay then
          local offset={x=0,y=0,z=0}
          rec.fragmentOverlay={offset=offset}
          rec.fragmentPlateOverlay={offset=offset,plateRecord={}}
          rec.fragmentMirrorOverlay={offset={x=0,y=0,z=0}}
        end
        local label=rec.part.displayName or rec.part.name
        if otherCosmetics[rec.part.name] then
          label=label..' #'..rec.part.name:match('%d+$')
        elseif counts[label]>1 then
          local anchor=rec.anchorName or ''
          local side=(anchor:find('left',1,true) or rec.part.name:match('^wg_l')) and 'left' or
            (anchor:find('right',1,true) or rec.part.name:match('^wg_r')) and 'right' or
            (rec.position[1]<-0.001 and 'left' or rec.position[1]>0.001 and 'right')
          duplicates[label]=(duplicates[label] or 0)+1
          label=label..' ('..(side or tostring(duplicates[label]))..')'
        end
        selectedList[#selectedList+1]={id=rec.part.name,label=label,category=rec.part.category}
      end
    end
    table.sort(selectedList,function(a,b)
      if a.category==b.category then return a.label<b.label end
      return a.category<b.category
    end)
  end
  function owner.bind(self,def,paintColors,paintFinish,car,renderer,materialsOwner)
    self:clear()
    vehicle,nativeCar,closures=def,car,renderer
    local flags=def.handlingValues and def.handlingValues.model_flags
    doubleExhaust=flags and math.floor(tonumber(flags,16)/0x2000)%2==1 or false
    colors,finish=paintColors,paintFinish
    bodyOwner=require('envTraffic/manual/carBodyCosmetics').new(renderer,materialsOwner,
      function() return colors,finish end,function() return vehicle end,applyGlass,
      function() return nativeCar end)
    selectedPaintJob=car.paintJob
    allowAll=false
    glassColor={color={255,255,255},darkness=0}
    anchorsByName={}
    local data=def.dummies
    if data and data.coordinateSpace=='beamng_vehicle_local_meters' then
      for _,entry in ipairs(data.entries or {}) do
        if entry.name and entry.position then anchorsByName[entry.name:lower()]=entry end
      end
    end
  end
  function owner.clear(self)
    for _,record in pairs(rendered) do free(record.parts) end
    rendered,installed,anchorsByName={},{},{}
    choiceProjection=nil
    otherCosmetics,otherSerial={},0
    otherChoiceCache=nil
    adjustable,selectedList,lastBasis={},{},nil
    history,historyIndex,activeGesture={},0,nil
    vehicle,nativeCar,closures,doubleExhaust=nil,nil,nil,nil
    colors,finish=nil,nil
    selectedPaintJob=nil
    allowAll=false
    bodyOwner=nil
    plateBindings={}
  end
  function owner.setAllowAll(self,value)
    allowAll=value==true
  end
  function owner.getAllowAll(self) return allowAll end
  function owner.choices(self)
    if not vehicle then return {},0,0,{} end
    local wheelClass=(vehicle.ide or {}).wheel_upgrade_class
    local groups,count,assets,errors=inventory.forModel(vehicle.model,wheelClass,allowAll)
    if not next(installed) then return groups,count,assets,errors end
    if choiceProjection and choiceProjection.source==groups then
      return choiceProjection.result,count,assets,errors
    end
    -- Catalog rows are cached and shared across actors. Project installed state
    -- into fresh group records; never add an incompatible part to install choices.
    local result,byCategory={},{}
    for _,group in ipairs(groups) do
      local row={name=group.name,options=group.options,unsupported=group.unsupported}
      result[#result+1]=row
      byCategory[row.name]=row
    end
    local fullGroups=inventory.forModel(vehicle.model,wheelClass,true)
    local fullByCategory={}
    for _,group in ipairs(fullGroups) do fullByCategory[group.name]=group end
    local missing={}
    for category,id in pairs(installed) do
      local entry=rendered[category]
      local row=byCategory[category]
      if not row then
        row={name=category,options={},unsupported=true}
        byCategory[category]=row
        missing[category]=row
      end
      local first=entry and entry.parts[1]
      row.adjustPart=first and first.part.name
      for _,option in ipairs(row.options) do
        if option.id==id then row.installedOption=option;break end
      end
      if not row.installedOption then
        local full=fullByCategory[category]
        if full then
          row.labelOptions=full.options
          for _,option in ipairs(full.options) do
            if option.id==id then row.installedOption=option;break end
          end
        end
        -- The rendered instance still owns its metadata even after an asset refresh.
        if not row.installedOption then
          local part=first and first.part
          row.installedOption={id=id,label=part and part.displayName or id,
            compatible=part and part.compatible}
        end
      end
    end
    -- Preserve catalog category order even for installed-only categories.
    if next(missing) then
      result={}
      for _,group in ipairs(fullGroups) do
        local row=byCategory[group.name]
        if row then result[#result+1]=row;byCategory[group.name]=nil end
      end
      local remainder={}
      for category in pairs(byCategory) do remainder[#remainder+1]=category end
      table.sort(remainder)
      for _,category in ipairs(remainder) do result[#result+1]=byCategory[category] end
    end
    choiceProjection={source=groups,result=result}
    return result,count,assets,errors
  end
  function owner.installed(self) return installed end
  function owner.installMode(self,category)
    local entry=rendered[category]
    if entry then return entry.allowAll end
  end
  function owner.set(self,category,partId,installMode)
    if not vehicle then return false,'No active GELua car' end
    if installMode==nil then installMode=allowAll end
    local groups=inventory.forModel(vehicle.model,(vehicle.ide or {}).wheel_upgrade_class,installMode)
    local option
    for _,group in ipairs(groups) do
      if group.name==category then
        if partId==nil then break end
        for _,candidate in ipairs(group.options) do
          if candidate.id==partId then option=candidate;break end
        end
        break
      end
    end
    if partId and not option then return false,'Upgrade is not compatible with '..vehicle.model end
    if installed[category]==partId then return true end
    local old=rendered[category]
    if old then
      for _,rec in ipairs(old.parts) do
        if rec.detached then return false,'Repair the detached '..rec.parent..' before changing upgrades' end
      end
    end
    local prepared={}
    if option then
      for _,part in ipairs(option.parts) do
        local anchorName=anchorFor(part)
        local anchor=anchorName and anchorsByName[anchorName]
        local estimated=false
        if not anchor and installMode then
          anchor=estimatedAnchor(part,anchorsByName,vehicle)
          estimated=anchor~=nil
        end
        if not anchor then
          return false,'Missing GTA attachment frame '..tostring(anchorName)..' for '..part.name
        end
        if not anchor.axes then
          return false,'Reconvert '..vehicle.model..': upgrade dummy rotations are missing'
        end
        local parent=part.damageParent
        if installMode and (estimated or not part.compatible[vehicle.model]) and
            (not parent or not (closures and closures.parts[parent])) then
          local suggested=({Spoilers='boot',Bonnets='bonnet',Vents='bonnet',
            FrontBumpers='bump_front',RearBumpers='bump_rear',
            FrontBullbars='bump_front',RearBullbars='bump_rear'})[part.category]
          local authored=vehicle.hybrid and suggested and
            (((vehicle.hybrid.closureHinges or {})[suggested]) or
             ((vehicle.hybrid.damageParts or {})[suggested]))
          parent=suggested and (authored or (closures and closures.parts[suggested])) and suggested or nil
        end
        if parent and closures and closures.detached[parent] then
          return false,'Repair the detached '..parent..' before installing an upgrade'
        end
        prepared[#prepared+1]={part=part,anchor=anchor,parent=parent,
          damagedAnchor=not estimated and anchorsByName[anchorName..'_dam'] or nil,
          mirror=part.category=='Exhausts' and doubleExhaust and part.mirroredDae~=nil}
      end
    end
    local nextParts={}
    local ok,reason=pcall(function()
      for _,spec in ipairs(prepared) do
        local rec=build(spec.part,spec.mirror)
        rec.parent=spec.parent
        rec.anchorName=anchorFor(spec.part)
        rec.position=copyVec3(spec.anchor.position)
        rec.axes=copyAxes(spec.anchor.axes)
        if spec.damagedAnchor then
          rec.damPosition=copyVec3(spec.damagedAnchor.position)
          rec.damAxes=copyAxes(spec.damagedAnchor.axes)
        end
        if spec.mirror then
          local p=rec.position
          rec.mirrorPosition={-p[1],p[2],p[3]}
          rec.mirrorAxes=mirroredAxes(rec.axes)
          rec.mirrorRotX={x=0,y=0,z=0}
          rec.mirrorRotY={x=0,y=0,z=0}
          rec.mirrorRotZ={x=0,y=0,z=0}
        end
        if rec.axes then
          rec.rotX={x=0,y=0,z=0}
          rec.rotY={x=0,y=0,z=0}
          rec.rotZ={x=0,y=0,z=0}
        end
        rec.original=snapshot(rec)
        nextParts[#nextParts+1]=rec
      end
    end)
    if not ok then free(nextParts);return false,tostring(reason) end
    if old then free(old.parts) end
    rendered[category]=option and {parts=nextParts,allowAll=installMode} or nil
    installed[category]=partId
    choiceProjection=nil
    history,historyIndex,activeGesture={},0,nil
    indexAdjustments()
    return true
  end
  -- Native donor materials contain donor-car RGB baked into their base factor.
  -- Recover the authored palette slot/multiplier before registering the PM
  -- material, so its paint comes exclusively from the receiving GELua car.
  local function donorMaterial(def,target)
    if not target then return def end
    local copy={}
    for key,value in pairs(def) do copy[key]=value end
    local stages={}
    for i,stage in ipairs(def.Stages or {}) do
      local new={}
      for key,value in pairs(stage) do new[key]=value end
      stages[i]=new
    end
    copy.Stages=stages
    copy._envtPaintSlot=target.slot
    copy._envtPaintStage=target.stage
    local stage=stages[target.stage]
    if not stage then error('Donor paint stage is missing') end
    local multiplier=target.baseMultiplier
    local baked=stage.baseColorFactor or {1,1,1,1}
    stage.baseColorFactor={multiplier[1],multiplier[2],multiplier[3],baked[4] or 1}
    return copy
  end
  newOtherRecord=function(source,id)
    local meshNames={}
    for _,name in ipairs(source.meshes) do meshNames[#meshNames+1]=name end
    if source.light then
      for _,name in pairs(source.light.states) do meshNames[#meshNames+1]=name end
    end
    local parsed,reason=daeVisual.getNamedParts(source.dae,meshNames)
    if not parsed then error('Cannot read donor geometry: '..tostring(reason)) end
    local nativeDefs=jsonReadFile(source.materials)
    if type(nativeDefs)~='table' then error('Donor material definitions missing: '..source.materials) end
    local originalDefs=materialRenderer.load(source.model)
    local surface=parsed.byName[source.meshes[1]]
    if not surface then error('Donor mesh '..source.meshes[1]..' is missing') end
    local minX,maxX,minY,maxY,minZ,maxZ
    for _,mesh in ipairs(source.meshes) do
      local part=parsed.byName[mesh]
      if not part then error('Donor mesh '..mesh..' is missing from '..source.dae) end
      for _,section in ipairs(part.submeshes) do
        for _,p in ipairs(section.verts) do
          if not minX or p.x<minX then minX=p.x end
          if not maxX or p.x>maxX then maxX=p.x end
          if not minY or p.y<minY then minY=p.y end
          if not maxY or p.y>maxY then maxY=p.y end
          if not minZ or p.z<minZ then minZ=p.z end
          if not maxZ or p.z>maxZ then maxZ=p.z end
        end
      end
    end
    if not minX then error('Donor part '..source.part..' has no geometry') end
    local cx,cy,cz=(minX+maxX)*0.5,(minY+maxY)*0.5,(minZ+maxZ)*0.5
    local owned,runtime,paint,glass,slotSet={},{},{},{},{}
    local names,created={},{}
    serial=serial+1
    local serialTag=tostring(instanceId):gsub('[^%w]','')..'_'..id:match('%d+$')..'v'..serial
    local function makeSections(meshNames)
      local sections={}
      for _,mesh in ipairs(meshNames) do
        local part=parsed.byName[mesh]
        if not part then error('Missing light-state mesh '..mesh) end
        for _,section in ipairs(part.submeshes) do
          local srcName=section.material
          local dest=names[srcName]
          if not dest then
            local base=nativeDefs[srcName] or (originalDefs and originalDefs[srcName])
            if not base then error('Donor material '..srcName..' missing in '..source.model) end
            -- Native components expose base_ material names, while the converter
            -- paint-target map uses their unprefixed source names.
            local paintKey=srcName:match('^base_(.+)$') or srcName
            local def=donorMaterial(base,source.paintTargets and source.paintTargets[paintKey])
            dest='envt_other_'..serialTag..'_'..tostring(#runtime+1)
            -- Closure lamp backing faces inward. Double-sided rendering makes it
            -- obscure the outward lit lens, so retain its authored culling.
            local lampBacking=srcName:find('_closure_lamp_back',1,true)~=nil
            if not materialRenderer.register(dest,plate.override(def),owned,runtime,colors,finish,not lampBacking,nil,true) then
              error('Cannot register donor material '..srcName)
            end
            if plate.isPlateMaterial(def) then plateBindings[dest]=def end
            names[srcName]=dest
            if glassTint.hasGlass(def) then
              glass[#glass+1]={name=dest,definition=def}
              glassTint.tintRuntime(dest,def,glassColor)
            end
            local slot=materialRenderer.paintSlot(def)
            if slot then paint[#paint+1]={name=dest,definition=def};slotSet[slot]=true end
          end
          local vertices={}
          for i,p in ipairs(section.verts) do
            vertices[i]={x=p.x-cx,y=p.y-cy,z=p.z-cz}
          end
          sections[#sections+1]={verts=vertices,normals=section.normals,
            uvs=section.uvs,faces=section.faces,material=dest}
        end
      end
      return sections
    end
    local ok,result=pcall(function()
      local states={off=source.meshes[1]}
      if source.light then states=source.light.states end
      local objects,sourceSections={},{ }
      for _,state in ipairs({'off','tail','brake','on'}) do
        local mesh=states[state]
        if mesh then
          local sections=makeSections(source.light and {mesh} or source.meshes)
          local obj=scene.newMesh('envTraffic_other_cosmetic_'..serialTag..'_'..state,
            sections,'Upgrades','Other Cosmetics')
          objects[state]=obj
          sourceSections[state]=sections
          created[#created+1]=obj
        end
      end
      return {objects=objects,sections=sourceSections}
    end)
    if not ok then
      for _,obj in ipairs(created) do scene.removeObject(obj) end
      for name in pairs(owned) do
        local mat=scenetree.findObject(name)
        if mat then mat:delete() end
      end
      error(result)
    end
    local slots={}
    for slot in pairs(slotSet) do slots[#slots+1]=slot end
    table.sort(slots)
    local resultObjects=result.objects
    local record={obj=resultObjects.off,lightObjects=source.light and resultObjects or nil,
      sourceSectionsByState=result.sections,serial=serial,
      lightState='off',owned=owned,paint=paint,glass=glass,remaps={},lamps={},
      part={name=id,displayName=source.label..' ('..source.vehicle..') - '..source.variantLabel,
        category='Other Cosmetics'},
      paintSlots=slots,paintJobEnabled=true,customPaint=false,
      position={cx,cy,cz},axes={{1,0,0},{0,1,0},{0,0,1}},
      scale={1,1,1},rotation={0,0,0},hidden=false,mirrored=false,smartMirror=true,
      point={x=0,y=0,z=0},rotX={x=0,y=0,z=0},rotY={x=0,y=0,z=0},rotZ={x=0,y=0,z=0}}
    if source.light then
      record.lamps[1]={role=source.light.role,objects=resultObjects}
    end
    record.original=snapshot(record)
    return record
  end
  -- Custom upgrade parts are independent installed PMs, not a second use of
  -- the category's single installed-upgrade slot.  Reuse the existing material,
  -- lighting, mirror and adjustment renderer rather than a donor-body parser.
  function owner.addOtherUpgrade(self,category,partId,id,state)
    if not vehicle then return false,'No active GELua car' end
    local asset=inventory.cosmeticAsset(category,partId)
    if not asset then return false,'Upgrade part is not available in the catalog' end
    if id and otherCosmetics[id] then return false,'Custom part ID is already in use' end
    if id and not id:match('^other:%d+$') then return false,'Invalid custom part ID' end
    local count=0
    for _ in pairs(otherCosmetics) do count=count+1 end
    if count>=64 then return false,'A car supports at most 64 additional cosmetic parts' end
    if not id then
      otherSerial=otherSerial+1
      id='other:'..otherSerial
    else
      otherSerial=math.max(otherSerial,tonumber(id:match('%d+$')))
    end
    local ok,rec=pcall(build,asset,false)
    if not ok then return false,tostring(rec) end
    local anchorName=anchorFor(asset)
    local anchor=anchorName and anchorsByName[anchorName] or nil
    if not anchor then anchor=estimatedAnchor(asset,anchorsByName,vehicle) end
    rec.position=anchor and copyVec3(anchor.position) or {0,0,0}
    rec.axes=anchor and anchor.axes and copyAxes(anchor.axes) or
      {{1,0,0},{0,1,0},{0,0,1}}
    rec.anchorName=anchorName
    rec.parent=nil
    rec.rotX={x=0,y=0,z=0}
    rec.rotY={x=0,y=0,z=0}
    rec.rotZ={x=0,y=0,z=0}
    local unique={}
    for key,value in pairs(asset) do unique[key]=value end
    unique.name=id
    unique.category='Other Cosmetics'
    unique.displayName=(asset.displayName or asset.name)..' (Upgrade Parts)'
    rec.part=unique
    rec.mirrorAsset=inventory.cosmeticCounterpart(asset)
    rec.original=snapshot(rec)
    rendered[id]={parts={rec}}
    otherChoiceCache=nil
    otherCosmetics[id]={kind='upgrade',category=category,part=partId,
      label=asset.displayName or asset.name,variantCount=1}
    indexAdjustments()
    if state then restore(rec,state) end
    if lastBasis then self:update(lastBasis) end
    return true,id
  end
  function owner.listOtherCosmetics(self)
    if otherChoiceCache then return otherChoiceCache end
    local list={}
    for id,source in pairs(otherCosmetics) do
      local upgrade=source.kind=='upgrade'
      list[#list+1]={id=id,kind=upgrade and 'upgrade' or 'vehicle',
        category=source.category,model=source.model,part=source.part,
        variant=source.variant,variantIndex=source.variantIndex,
        variantCount=source.variantCount,
        label=upgrade and (source.label..' (Upgrade Parts)') or
          (source.label..' ('..source.vehicle..') - '..source.variantLabel)}
    end
    table.sort(list,function(a,b) return tonumber(a.id:match('%d+$'))<tonumber(b.id:match('%d+$')) end)
    otherChoiceCache=list
    return list
  end
  function owner.captureOtherCosmetic(self,id)
    local source=otherCosmetics[id]
    local rec=adjustable[id]
    if not source or not rec then return nil end
    if source.kind=='upgrade' then
      return {source='upgrade',category=source.category,part=source.part,
        adjustment=snapshot(rec)}
    end
    return {source='vehicle',model=source.model,part=source.part,variant=source.variant,
      variantLabel=source.variantLabel,adjustment=snapshot(rec)}
  end
  function owner.addOtherCosmetic(self,model,part,id,state,variant)
    if not vehicle then return false,'No active GELua car' end
    local source=donorCatalog.source(model,part,variant)
    if not source then return false,'Donor part is not available in the current catalog' end
    if id and otherCosmetics[id] then return false,'Custom part ID is already in use' end
    if id and not id:match('^other:%d+$') then return false,'Invalid custom part ID' end
    local count=0
    for _ in pairs(otherCosmetics) do count=count+1 end
    if count>=64 then return false,'A car supports at most 64 additional cosmetic parts' end
    if not id then
      otherSerial=otherSerial+1
      id='other:'..otherSerial
    else
      otherSerial=math.max(otherSerial,tonumber(id:match('%d+$')))
    end
    local ok,rec=pcall(newOtherRecord,source,id)
    if not ok then return false,tostring(rec) end
    rec.mirrorSource=donorCatalog.counterpart(model,part,source.variant)
    rendered[id]={parts={rec}}
    otherCosmetics[id]=source
    otherChoiceCache=nil
    indexAdjustments()
    if state then
      restore(rec,state)
    end
    if lastBasis then self:update(lastBasis) end
    return true,id
  end
  -- Change one copy's visible donor surface without replacing its identity.
  -- Its world adjustment is preserved relative to each variant's source pivot.
  function owner.setOtherCosmeticVariant(self,id,variant,state)
    local previous=otherCosmetics[id]
    local group=rendered[id]
    if not previous or not group then return false,'Custom part no longer exists' end
    if previous.kind=='upgrade' then return false,'Upgrade parts do not have light-surface variants' end
    if variant==previous.variant then
      if state then return self:restoreAdjustment(id,state) end
      return true
    end
    local source=donorCatalog.source(previous.model,previous.part,variant)
    if not source then return false,'Donor variant does not exist' end
    local ok,new=pcall(newOtherRecord,source,id)
    if not ok then return false,tostring(new) end
    new.mirrorSource=donorCatalog.counterpart(previous.model,previous.part,source.variant)
    local old=group.parts[1]
    local adjusted=state or snapshot(old)
    if not state then
      for i=1,3 do
        adjusted.position[i]=new.position[i]+old.position[i]-old.original.position[i]
      end
    end
    restore(new,adjusted)
    free(group.parts)
    rendered[id]={parts={new}}
    otherCosmetics[id]=source
    otherChoiceCache=nil
    indexAdjustments()
    if lastBasis then self:update(lastBasis) end
    return true
  end
  function owner.cycleOtherCosmetic(self,id,direction)
    local source=otherCosmetics[id]
    if not source then return false,'Custom part no longer exists' end
    if source.kind=='upgrade' then return false,'Upgrade parts do not have light-surface variants' end
    local variants=donorCatalog.variants(source.model,source.part)
    if #variants<2 then return false,'This part has no alternate light surfaces' end
    local index=(source.variantIndex-1+direction)%#variants+1
    return self:setOtherCosmeticVariant(id,variants[index].key)
  end
  function owner.removeOtherCosmetic(self,id)
    local group=rendered[id]
    if not otherCosmetics[id] or not group then return false,'Custom part no longer exists' end
    free(group.parts)
    rendered[id]=nil
    otherCosmetics[id]=nil
    otherChoiceCache=nil
    indexAdjustments()
    return true
  end
  function owner.restoreOtherCosmetic(self,id,spec)
    if not spec then
      if not otherCosmetics[id] then return true end
      return self:removeOtherCosmetic(id)
    end
    local prior=otherCosmetics[id]
    if spec.source=='upgrade' then
      if prior then
        if prior.kind~='upgrade' or prior.category~=spec.category or prior.part~=spec.part then
          return false,'Custom upgrade identity differs from history'
        end
        return self:restoreAdjustment(id,spec.adjustment)
      end
      return self:addOtherUpgrade(spec.category,spec.part,id,spec.adjustment)
    end
    if prior then
      if prior.kind=='upgrade' or prior.model~=spec.model or prior.part~=spec.part then
        return false,'Custom part identity differs from history'
      end
      if prior.variant~= (spec.variant or 'body') then
        return self:setOtherCosmeticVariant(id,spec.variant or 'body',spec.adjustment)
      end
      return self:restoreAdjustment(id,spec.adjustment)
    end
    return self:addOtherCosmetic(spec.model,spec.part,id,spec.adjustment,spec.variant)
  end
  local function place(obj,position,axes,point,rotX,rotY,rotZ,frame,pivot)
    local origin,x,y,z=frame.origin,frame.x,frame.y,frame.z
    local px,py,pz=position[1],position[2],position[3]
    if pivot then px,py,pz=px-pivot.x,py-pivot.y,pz-pivot.z end
    point.x=origin.x+x.x*px+y.x*py+z.x*pz
    point.y=origin.y+x.y*px+y.y*py+z.y*pz
    point.z=origin.z+x.z*px+y.z*py+z.z*pz
    local ax,ay,az=axes[1],axes[2],axes[3]
    rotX.x=x.x*ax[1]+y.x*ax[2]+z.x*ax[3]
    rotX.y=x.y*ax[1]+y.y*ax[2]+z.y*ax[3]
    rotX.z=x.z*ax[1]+y.z*ax[2]+z.z*ax[3]
    rotY.x=x.x*ay[1]+y.x*ay[2]+z.x*ay[3]
    rotY.y=x.y*ay[1]+y.y*ay[2]+z.y*ay[3]
    rotY.z=x.z*ay[1]+y.z*ay[2]+z.z*ay[3]
    rotZ.x=x.x*az[1]+y.x*az[2]+z.x*az[3]
    rotZ.y=x.y*az[1]+y.y*az[2]+z.y*az[3]
    rotZ.z=x.z*az[1]+y.z*az[2]+z.z*az[3]
    setBasis(obj,point,rotX,rotY,rotZ)
  end
  local function updateLamps(target,ownerRec,car,headlights)
    local changed=false
    for _,lamp in ipairs(target.lamps) do
      local state=lampState(lamp.role,car,
        not ownerRec.detached and headlights)
      if lamp.objects then
        if not lamp.objects[state] then state='off' end
        if target.lightState~=state then
          target.lightState=state
          ownerRec.visible=nil
          changed=true
        end
      else
        local intensity=lamp.intensity[state] or 0
        if lamp.last~=intensity then
          local mat=scenetree.findObject(lamp.name)
          mat:setField('emissiveIntensityNits',0,tostring(intensity))
          mat:flush()
          mat:reload()
          lamp.last=intensity
        end
      end
    end
    return changed
  end
  function owner.updateLights(self,car,headlights)
    local changed=false
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        if updateLamps(rec,rec,car,headlights) then changed=true end
        if rec.mirrorCompanion and updateLamps(rec.mirrorCompanion,rec,car,headlights) then changed=true end
      end
    end
    if changed and lastBasis then self:update(lastBasis) end
  end
  function owner.update(self,basis)
    if not basis or not basis.origin then return end
    lastBasis=basis
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        if not rec.detached then
          local obj=wanted(rec)
          show(rec,obj)
          local parent=rec.parent and closures and closures.parts[rec.parent]
          local moving=parent and parent.external and parent.attachmentFrame
          local frame=moving or basis
          local pivot=moving and parent.pivot or nil
          local damaged=obj==rec.damObj
          place(obj,damaged and rec.damPosition or rec.position,
            damaged and rec.damAxes or rec.axes,rec.point,rec.rotX,rec.rotY,rec.rotZ,
            frame,pivot)
          local plateActor=selectedPlate(rec,obj)
          if plateActor then
            place(plateActor,damaged and rec.damPosition or rec.position,
              damaged and rec.damAxes or rec.axes,rec.point,rec.rotX,rec.rotY,rec.rotZ,
              frame,pivot)
          end
          if rec.mirrorObj then
            local mirrorState=rec.mirrorCompanion and rec.mirrorCompanion.lightState or rec.lightState
            local active=rec.mirrorObjects and
              (rec.mirrorObjects[mirrorState] or rec.mirrorObjects.off) or rec.mirrorObj
            place(active,rec.mirrorPosition,rec.mirrorAxes,rec.mirrorPoint,
              rec.mirrorRotX,rec.mirrorRotY,rec.mirrorRotZ,frame,pivot)
          end
        end
      end
    end
  end
  -- Fragment-local overlay points ride the existing detached closure body.
  -- No extra fragment physics bodies are created for visual upgrades.
  function owner.fragmentOverlays(self,id,pivot,center,overlays)
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        if rec.parent==id and not rec.hidden then
          local obj=wanted(rec)
          local damaged=obj==rec.damObj
          local p=damaged and rec.damPosition or rec.position
          local axes=damaged and rec.damAxes or rec.axes
          local row=rec.fragmentOverlay
          local offset=row.offset
          offset.x,offset.y,offset.z=p[1]-pivot.x-center.x,p[2]-pivot.y-center.y,p[3]-pivot.z-center.z
          row.mesh,row.axes=obj,axes
          overlays[#overlays+1]=row
          local plateActor=selectedPlate(rec,obj)
          if plateActor then
            local plate=rec.fragmentPlateOverlay
            plate.plateRecord.actor,plate.axes=plateActor,axes
            overlays[#overlays+1]=plate
          end
          if rec.mirrorObj then
            local mp=rec.mirrorPosition
            local mirrorState=rec.mirrorCompanion and rec.mirrorCompanion.lightState or rec.lightState
            local active=rec.mirrorObjects and
              (rec.mirrorObjects[mirrorState] or rec.mirrorObjects.off) or rec.mirrorObj
            local mirror=rec.fragmentMirrorOverlay
            mirror.mesh,mirror.axes=active,rec.mirrorAxes
            local o=mirror.offset
            o.x,o.y,o.z=mp[1]-pivot.x-center.x,mp[2]-pivot.y-center.y,mp[3]-pivot.z-center.z
            overlays[#overlays+1]=mirror
          end
        end
      end
    end
  end
  function owner.onDetached(self,id)
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        if rec.parent==id then
          show(rec,wanted(rec))
          rec.detached=true
        end
      end
    end
  end
  function owner.reattachAll(self)
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        rec.detached=nil
        rec.visible=nil
        local row,plate,mirror=rec.fragmentOverlay,rec.fragmentPlateOverlay,rec.fragmentMirrorOverlay
        row.mesh,row.axes=nil,nil
        plate.plateRecord.actor,plate.axes=nil,nil
        mirror.mesh,mirror.axes=nil,nil
      end
    end
  end
  function owner.excludeDetachedMeshes(self,excluded)
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        if rec.detached then
          if rec.obj then excluded[rec.obj]=true end
          if rec.damObj then excluded[rec.damObj]=true end
          if rec.mirrorObj then excluded[rec.mirrorObj]=true end
          for _,obj in pairs(rec.mirrorObjects or {}) do excluded[obj]=true end
          for _,obj in pairs(rec.lightObjects or {}) do excluded[obj]=true end
        end
      end
    end
  end
  function owner.rebindMeshes(self,replacements)
    for _,group in pairs(rendered) do
      for _,rec in ipairs(group.parts) do
        if not rec.detached then
          rec.obj=replacements[rec.obj] or rec.obj
          if rec.damObj then rec.damObj=replacements[rec.damObj] or rec.damObj end
          if rec.mirrorObjects then
            for state,obj in pairs(rec.mirrorObjects) do
              rec.mirrorObjects[state]=replacements[obj] or obj
            end
            rec.mirrorObj=rec.mirrorObjects.off
            if rec.mirrorCompanion then
              local companion=rec.mirrorCompanion
              companion.obj=rec.mirrorObj
              if companion.lightObjects then
                for state in pairs(companion.lightObjects) do
                  companion.lightObjects[state]=rec.mirrorObjects[state]
                end
              end
            end
          elseif rec.mirrorObj then
            rec.mirrorObj=replacements[rec.mirrorObj] or rec.mirrorObj
          end
          if rec.lightObjects then
            for state,obj in pairs(rec.lightObjects) do
              rec.lightObjects[state]=replacements[obj] or obj
            end
            rec.obj=rec.lightObjects.off
          end
          rec.visible=nil
          applyScale(rec)
        end
      end
    end
  end

  function owner.applyPaint(self,newColors,newFinish)
    colors,finish=newColors,newFinish
    for _,group in pairs(rendered) do
      for _,record in ipairs(group.parts) do
        for _,target in ipairs(record.mirrorCompanion and {record,record.mirrorCompanion} or {record}) do
          for _,binding in ipairs(target.paint) do
            materialRenderer.recolor(binding.name,binding.definition,
              record.customPaint and record.customColors or newColors,
              record.customPaint and record.customFinish or newFinish)
          end
          for _,binding in ipairs(target.glass) do
            glassTint.tintRuntime(binding.name,binding.definition,glassColor)
          end
        end
      end
    end
  end
  function owner.applyLicensePlate(self)
    for name,def in pairs(plateBindings) do plate.updateRuntime(name,def) end
  end
  function owner.applyGlassTint(self,tint)
    glassColor=tint
    for _,group in pairs(rendered) do
      for _,record in ipairs(group.parts) do
        for _,target in ipairs(record.mirrorCompanion and {record,record.mirrorCompanion} or {record}) do
          for _,binding in ipairs(target.glass) do
            glassTint.tintRuntime(binding.name,binding.definition,tint)
          end
        end
      end
    end
  end
  function owner.applyPaintJob(self,job)
    selectedPaintJob=job
    for _,group in pairs(rendered) do
      for _,record in ipairs(group.parts) do
        for _,binding in ipairs(record.remaps) do
          local mat=scenetree.findObject(binding.name)
          mat:setField('baseColorMap',binding.stage,
            job and record.paintJobEnabled and job.texture or binding.source or '')
          mat:flush();mat:reload()
        end
      end
    end
  end
  function owner.gizmoPose(self,id)
    if id:sub(1,5)=='body:' then
      if id:sub(6,19)=='license_plate_' then
        return bodyOwner and bodyOwner.plateGizmoPose(id:sub(6))
      end
      local part=bodyOwner and closureProcedural.bodyPart(closures,id:sub(6))
      if not part or part.adjustment.hidden or not part.visible then return nil end
      local frame=part.attachmentFrame
      local last=part.last[part.visible]
      if not frame and not last then return nil end
      local point=frame and frame.origin or {x=last[1],y=last[2],z=last[3]}
      local x=frame and frame.x or {x=last[4],y=last[5],z=last[6]}
      local y=frame and frame.y or {x=last[7],y=last[8],z=last[9]}
      local z=frame and frame.z or {x=x.y*y.z-x.z*y.y,y=x.z*y.x-x.x*y.z,z=x.x*y.y-x.y*y.x}
      local axes={x,y,z}
      local r=rotationMatrix(part.adjustment.rotation)
      local base={}
      for i=1,3 do
        base[i]={x=x.x*r[i][1]+y.x*r[i][2]+z.x*r[i][3],
          y=x.y*r[i][1]+y.y*r[i][2]+z.y*r[i][3],
          z=x.z*r[i][1]+y.z*r[i][2]+z.z*r[i][3]}
      end
      return {position=point,axes=axes,offsetAxes=base,adjustment=part.adjustment}
    end
    local rec=adjustable[id]
    if not rec or rec.detached or rec.hidden or not lastBasis then return nil end
    local parent=rec.parent and closures.parts[rec.parent]
    local moving=parent and parent.external and parent.attachmentFrame
    local frame=moving or lastBasis
    local pivot=moving and parent.pivot or nil
    local damaged=wanted(rec)==rec.damObj
    local pos,axes=worldPose(damaged and rec.damPosition or rec.position,
      damaged and rec.damAxes or rec.axes,frame,pivot)
    return {position=pos,axes=axes,offsetAxes={frame.x,frame.y,frame.z},adjustment=rec}
  end
  function owner.adjustmentChoices(self) return selectedList end
  function owner.bodyChoices(self) return bodyOwner and bodyOwner.choices() or {} end
  function owner.adjustmentState(self,id)
    if id:sub(1,5)=='body:' then
      local state=bodyOwner and bodyOwner.state(id:sub(6))
      if state then
        state.canUndo=historyIndex>0
        state.canRedo=historyIndex<#history
      end
      return state
    end
    local rec=adjustable[id]
    if not rec then return nil end
    local attachments={{id='Body',label='Body'}}
    for name in pairs(closures.parts) do
      attachments[#attachments+1]={id=name,label=name:gsub('_',' ')}
    end
    table.sort(attachments,function(a,b)
      if a.id=='Body' then return true end
      if b.id=='Body' then return false end
      return a.label<b.label
    end)
    return {id=id,attachment=rec.parent or 'Body',attachments=attachments,
      position=rec.position,rotation=rec.rotation,scale=rec.scale,hidden=rec.hidden,mirrored=rec.mirrored,
      smartMirror=rec.smartMirror,smartMirrorSupported=rec.mirrorSource~=nil or rec.mirrorAsset~=nil,
      defaults={position=rec.original.position,rotation=rec.original.rotation,scale=rec.original.scale},
      mirrorSupported=rec.plateShapes==nil,
      paintSlots=rec.paintSlots,customPaint=rec.customPaint,
      colors=rec.customPaint and rec.customColors or colors,
      finish=rec.customPaint and rec.customFinish or finish,
      paintJobSupported=vehicle.paintJobs and #vehicle.paintJobs.options>0 and #rec.remaps>0,
      paintJobEnabled=rec.paintJobEnabled,detached=rec.detached==true,
      canUndo=historyIndex>0,canRedo=historyIndex<#history}
  end
  function owner.captureAdjustment(self,id)
    if id:sub(1,5)=='body:' then
      return bodyOwner and bodyOwner.snapshot(id:sub(6))
    end
    local rec=adjustable[id]
    return rec and snapshot(rec)
  end
  function owner.restoreAdjustment(self,id,values)
    if id:sub(1,5)=='body:' then
      if not bodyOwner then return false,'Body component is unavailable' end
      return bodyOwner.restore(id:sub(6),values)
    end
    local rec=adjustable[id]
    if not rec then return false,'Cosmetic is not installed' end
    if rec.detached then return false,'Repair the detached cosmetic first' end
    if values.parent and closures.detached[values.parent] then
      return false,'Repair the target attachment first'
    end
    restore(rec,values)
    return true
  end
  function owner.captureAllAdjustments(self)
    local states={}
    for id,rec in pairs(adjustable) do states[id]=snapshot(rec) end
    if bodyOwner then
      for _,part in ipairs(bodyOwner.choices()) do
        states['body:'..part.id]=bodyOwner.snapshot(part.id)
      end
    end
    return states
  end
  function owner.restoreAllAdjustments(self,states)
    for id,values in pairs(states) do
      if id:sub(1,5)=='body:' or adjustable[id] then
        local ok,reason=self:restoreAdjustment(id,values)
        if not ok then return false,reason end
      end
    end
    return true
  end
  function owner.endAdjustmentGesture(self) activeGesture=nil end
  local function stepHistory(undo)
    activeGesture=nil
    local index=undo and historyIndex or historyIndex+1
    local entry=history[index]
    if not entry then return false,'No adjustment history in that direction' end
    local state=undo and entry.before or entry.after
    if entry.id:sub(1,5)=='body:' then
      if not bodyOwner then return false,'Body component is unavailable' end
      local ok,reason=bodyOwner.restore(entry.id:sub(6),state)
      if not ok then return false,reason end
    else
      local rec=adjustable[entry.id]
      if not rec then return false,'The original cosmetic is no longer installed' end
      if rec.detached then return false,'Repair the detached part before undo or redo' end
      if state.parent and closures.detached[state.parent] then
        return false,'Repair the target attachment before undo or redo'
      end
      restore(rec,state)
    end
    historyIndex=undo and index-1 or index
    return true
  end
  function owner.undo(self) return stepHistory(true) end
  function owner.redo(self) return stepHistory(false) end
  function owner.adjust(self,id,field,value,gesture)
    if id:sub(1,5)=='body:' then
      if not bodyOwner then return false,'Body component is unavailable' end
      local bodyId=id:sub(6)
      local before=bodyOwner.snapshot(bodyId)
      if not before then return false,'Body component is unavailable' end
      local ok,reason=bodyOwner.adjust(bodyId,field,value)
      if not ok then return false,reason end
      recordChange(id,before,bodyOwner.snapshot(bodyId),gesture)
      return true
    end
    local rec=adjustable[id]
    if not rec then return false,'Selected cosmetic is no longer installed' end
    if rec.detached then return false,'Repair the detached part before adjusting it' end
    local before=snapshot(rec)
    if field=='attachment' then
      local newParent=value~='Body' and value or nil
      if newParent and not closures.parts[newParent] then return false,'Unknown attachment '..value end
      if newParent and closures.detached[newParent] then return false,'Repair the target attachment first' end
      if newParent==rec.parent then return true end
      if not lastBasis then return false,'Vehicle pose is not initialized' end
      local function frameFor(parentName)
        local parent=parentName and closures.parts[parentName]
        local moving=parent and parent.external and parent.attachmentFrame
        return moving or lastBasis,moving and parent.pivot or nil
      end
      local oldFrame,oldPivot=frameFor(rec.parent)
      local newFrame,newPivot=frameFor(newParent)
      local world,axes=worldPose(rec.position,rec.axes,oldFrame,oldPivot)
      local newPosition,newAxes=localPose(world,axes,newFrame,newPivot)
      if rec.damPosition then
        local damaged,damAxes=worldPose(rec.damPosition,rec.damAxes or rec.axes,oldFrame,oldPivot)
        rec.damPosition,rec.damAxes=localPose(damaged,damAxes,newFrame,newPivot)
      end
      rec.position,rec.axes=newPosition,newAxes
      rec.parent=newParent
      if rec.mirrorObj then mirrorPose(rec) end
    elseif field=='position' then
      local axis,n=value.axis,value.value
      if axis<1 or axis>3 or n<-20 or n>20 then return false,'Position must be within 20 m' end
      local delta=n-rec.position[axis]
      rec.position[axis]=n
      if rec.damPosition then rec.damPosition[axis]=rec.damPosition[axis]+delta end
      if rec.mirrorObj then mirrorPose(rec) end
    elseif field=='rotation' then
      local axis,n=value.axis,value.value
      if axis<1 or axis>3 or n<-360 or n>360 then return false,'Rotation must be within 360 degrees' end
      local angles=copyVec3(rec.rotation)
      rec.rotation[axis]=n
      rec.axes=rotateAxes(rec.axes,angles,rec.rotation)
      if rec.damAxes then rec.damAxes=rotateAxes(rec.damAxes,angles,rec.rotation) end
      if rec.mirrorObj then rec.mirrorAxes=mirroredAxes(rec.axes) end
    elseif field=='scale' then
      local axis,n=value.axis,value.value
      if axis<1 or axis>3 or n<0.05 or n>10 then return false,'Scale must be between 0.05 and 10' end
      rec.scale[axis]=n
      applyScale(rec)
    elseif field=='hidden' then
      if value~=true and value~=false then return false,'Invalid visibility state' end
      rec.hidden=value
      rec.visible=nil
    elseif field=='mirror' then
      if value~=true and value~=false then return false,'Invalid mirror state' end
      if rec.plateShapes then return false,'Mirroring plate-bearing upgrades is not supported' end
      toggleMirror(rec,value)
    elseif field=='smartMirror' then
      if value~=true and value~=false then return false,'Invalid smart mirror state' end
      if not rec.mirrored or not (rec.mirrorSource or rec.mirrorAsset) then
        return false,'No enabled authored counterpart for this part'
      end
      if rec.smartMirror~=value then
        toggleMirror(rec,false)
        rec.smartMirror=value
        toggleMirror(rec,true)
      end
    elseif field=='customPaint' then
      if #rec.paintSlots==0 then return false,'Part has no paintable materials' end
      if value~=true and value~=false then return false,'Invalid individual paint state' end
      rec.customPaint=value
      if value and not rec.customColors then
        rec.customColors=copyColors(colors)
        rec.customFinish=copyFinish(finish)
      end
      for _,target in ipairs(rec.mirrorCompanion and {rec,rec.mirrorCompanion} or {rec}) do
        for _,binding in ipairs(target.paint) do
          materialRenderer.recolor(binding.name,binding.definition,
            value and rec.customColors or colors,value and rec.customFinish or finish)
        end
      end
    elseif field=='color' then
      if not rec.customPaint then return false,'Enable individual paint first' end
      local slot,rgb=value.slot,value.rgb
      if not rec.customColors[slot] or #rgb~=3 then return false,'Invalid paint slot' end
      for i=1,3 do
        if rgb[i]<0 or rgb[i]>255 then return false,'Invalid colour' end
      end
      rec.customColors[slot]={rgb[1],rgb[2],rgb[3]}
      for _,target in ipairs(rec.mirrorCompanion and {rec,rec.mirrorCompanion} or {rec}) do
        for _,binding in ipairs(target.paint) do
          materialRenderer.recolor(binding.name,binding.definition,rec.customColors,rec.customFinish)
        end
      end
    elseif field=='finish' then
      if not rec.customPaint then return false,'Enable individual paint first' end
      if value.value<0 or value.value>1 or
          (value.field~='metallicFactor' and value.field~='roughnessFactor' and
          value.field~='clearCoatFactor' and value.field~='clearCoatRoughnessFactor') then
        return false,'Invalid paint finish'
      end
      rec.customFinish[value.field]=value.value
      for _,target in ipairs(rec.mirrorCompanion and {rec,rec.mirrorCompanion} or {rec}) do
        for _,binding in ipairs(target.paint) do
          materialRenderer.recolor(binding.name,binding.definition,rec.customColors,rec.customFinish)
        end
      end
    elseif field=='paintJob' then
      if not vehicle.paintJobs or #vehicle.paintJobs.options==0 or #rec.remaps==0 then
        return false,'Part has no remappable material'
      end
      if value~=true and value~=false then return false,'Invalid paintjob state' end
      rec.paintJobEnabled=value
      for _,binding in ipairs(rec.remaps) do
        local mat=scenetree.findObject(binding.name)
        mat:setField('baseColorMap',binding.stage,
          selectedPaintJob and value and selectedPaintJob.texture or binding.source or '')
        mat:flush();mat:reload()
      end
    elseif field=='reset' then
      if rec.original.parent and closures.detached[rec.original.parent] then
        return false,'Repair the original attachment before resetting'
      end
      restore(rec,rec.original)
    else return false,'Unknown cosmetic adjustment' end
    recordChange(id,before,snapshot(rec),gesture)
    return true
  end
  return owner
end
return M
