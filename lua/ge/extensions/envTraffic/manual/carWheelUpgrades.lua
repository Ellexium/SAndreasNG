-- Per-wheel GELua visual swaps. One PM per wheel, including dually inner tires.
-- Converter-owned wheel meshes remain the only upgrade geometry source.
local inventory=require('envTraffic/catalog/upgrades')
local catalog=require('envTraffic/catalog/catalog')
local daeVisual=require('envTraffic/presentation/daeVisual')
local materials=require('envTraffic/presentation/materials')
local wheelOpening=require('envTraffic/manual/wheelOpening')
local M={}

local function expanded(base,reference)
  if reference:sub(1,1)=='/' then return reference end
  local stack={}
  for token in (base..reference):gmatch('[^/]+') do
    if token=='..' then stack[#stack]=nil
    elseif token~='.' then stack[#stack+1]=token end
  end
  return '/'..table.concat(stack,'/')
end

local function materialDefs(asset)
  local defs=jsonReadFile(asset.materials)
  if type(defs)~='table' then error('Missing wheel materials: '..asset.materials) end
  for _,def in pairs(defs) do
    for _,stage in ipairs(def.Stages or {}) do
      for _,field in ipairs({'baseColorMap','normalMap','roughnessMap','opacityMap',
          'colorPaletteMap','detailNormalMap','emissiveMap'}) do
        local value=stage[field]
        if type(value)=='string' and value~='' then stage[field]=expanded(asset.base,value) end
      end
    end
  end
  return defs
end

local function bounds(meshes)
  local lowX,highX=math.huge,-math.huge
  local lowY,highY=math.huge,-math.huge
  local lowZ,highZ=math.huge,-math.huge
  for _,section in ipairs(meshes) do
    for _,v in ipairs(section.verts or {}) do
      lowX=math.min(lowX,v.x);highX=math.max(highX,v.x)
      lowY=math.min(lowY,v.y);highY=math.max(highY,v.y)
      lowZ=math.min(lowZ,v.z);highZ=math.max(highZ,v.z)
    end
  end
  if lowX==math.huge then error('Wheel upgrade has no geometry') end
  local cx,cy,cz=(lowX+highX)*.5,(lowY+highY)*.5,(lowZ+highZ)*.5
  local radius=0
  for _,section in ipairs(meshes) do
    for _,v in ipairs(section.verts or {}) do
      local y,z=v.y-cy,v.z-cz
      radius=math.max(radius,math.sqrt(y*y+z*z))
    end
  end
  if radius<0.01 or highX-lowX<0.005 then error('Invalid wheel upgrade dimensions') end
  return {x=cx,y=cy,z=cz,width=highX-lowX,radius=radius}
end

local function geometryFor(asset,slot)
  local source=asset.geometry
  local origin=asset.bounds
  local radial=slot.radius/origin.radius
  local axial=slot.width/origin.width
  -- Preserve stock wheel dimensions, particularly inner/outer dually widths.
  -- Upgrade DAE wheels are authored with their outward rim facing the side
  -- opposite the original V955 assumption. Mirror left, not right.
  local mirror=slot.side=='left' and -1 or 1
  local offset=slot.offset
  local result={}
  for i,s in ipairs(source) do
    local section={material=asset.names[s.material],verts={},normals=s.normals,uvs=s.uvs,faces=s.faces}
    if not section.material then error('Unmapped wheel upgrade material '..tostring(s.material)) end
    for k,v in ipairs(s.verts) do
      section.verts[k]={x=(v.x-origin.x)*axial*mirror+offset.x,
        y=(v.y-origin.y)*radial+offset.y,
        z=(v.z-origin.z)*radial+offset.z}
    end
    if mirror<0 then
      local normals={}
      for k,n in ipairs(s.normals) do normals[k]={x=-n.x,y=n.y,z=n.z} end
      section.normals=normals
      local faces={}
      for k=1,#s.faces,3 do
        faces[k]=s.faces[k];faces[k+1]=s.faces[k+2];faces[k+2]=s.faces[k+1]
      end
      section.faces=faces
    end
    result[i]=section
  end
  return result
end

function M.new(instanceId,scene,presentation,plate)
  local owner={}
  local vehicle,slots,installed={},{},{}
  local loaded={}
  local paintColors,paintFinish=nil,nil
  local serial=0
  local donorOptions,donorCategories,available,byId={},{},{},{}
  local upgradeGeneration,donorRevision=-1,-1

  local function releaseMaterials()
    for _,asset in pairs(loaded) do
      for name in pairs(asset.owned) do
        local obj=scenetree.findObject(name)
        if obj then obj:delete() end
      end
    end
    loaded={}
  end
  function owner.clear()
    releaseMaterials()
    vehicle,slots,installed=nil,{},{}
    donorOptions,donorCategories,available,byId={},{},{},{}
    upgradeGeneration,donorRevision=-1,-1
    paintColors,paintFinish=nil,nil
  end
  local function refreshOptions()
    available,byId={},{}
    for _,option in ipairs(donorOptions) do
      available[#available+1]=option
      byId[option.id]=option
    end
    for _,option in ipairs(inventory.allWheelOptions()) do
      available[#available+1]=option
      byId[option.id]=option
    end
    upgradeGeneration=inventory.generation()
  end
  local function ensureOptions()
    local revision=catalog.selectionRevision()
    if donorRevision~=revision then
      donorOptions,donorCategories={},{}
      local categories={}
      for _,entry in ipairs(catalog.getEntryList()) do
        local donor=catalog.getDefinition(entry.model)
        if donor and donor.hybrid and donor.hybrid.compiledPM then
          local option={id='vehicle:'..entry.model,label=entry.name,category=entry.category,
            source='Other SAndreasNG Vehicles',packId=entry.packId,packName=entry.packName,donor=donor}
          categories[entry.category]=true
          donorOptions[#donorOptions+1]=option
        end
      end
      table.sort(donorOptions,function(a,b)
        if a.label~=b.label then return a.label<b.label end
        return a.id<b.id
      end)
      for name in pairs(categories) do donorCategories[#donorCategories+1]=name end
      table.sort(donorCategories)
      donorRevision=revision
      refreshOptions()
    elseif upgradeGeneration~=inventory.generation() then
      refreshOptions()
    end
  end
  function owner.bind(self,def,resultSlots,colors,finish)
    self:clear()
    vehicle=def
    paintColors,paintFinish=colors,finish
    ensureOptions()
    for _,slot in ipairs(resultSlots or {}) do
      local obj=presentation.wheelVisuals[slot.id]
      if obj then
        assert(slot.radius>0.01 and slot.width>0.005,'Invalid stock wheel size for '..slot.label)
        slots[#slots+1]={id=slot.id,label=slot.label,side=slot.side,
          offset=slot.offset,radius=slot.radius,width=slot.width,openingRadius=slot.openingRadius,
          original=assert(scene.meshGeometry(obj),'Missing original wheel PM geometry')}
      end
    end
  end
  function owner.choices()
    if not vehicle then return {},{},{},{} end
    ensureOptions()
    return slots,available,installed,donorCategories
  end
  local function load(option)
    local asset=option.part
    local donor=option.donor
    local key=option.id
    local cached=loaded[key]
    if cached then return cached end
    local src,defs
    if donor then
      src=require('envTraffic/presentation/compiledPM').load(donor.hybrid).wheels.frontRight.sections
      defs=materialDefs({materials=donor.materials,
        base=donor.materials:match('^(.*/)')})
    else
      local parsed,err=daeVisual.get(asset.dae)
      if not parsed then error('Cannot load upgrade wheel '..asset.name..': '..tostring(err)) end
      src=parsed.submeshes
      defs=materialDefs(asset)
    end
    local size=bounds(src)
    local openingRatio=wheelOpening.radius(src,size,size.radius,-1)/size.radius
    local required,aliases={},{}
    for _,section in ipairs(src) do
      local name=section.material
      if not defs[name] then
        for _,candidate in ipairs(section.materialCandidates or {}) do
          if defs[candidate] then name=candidate;break end
        end
      end
      if not defs[name] then error('Unmapped wheel material '..tostring(section.material)) end
      required[name]=true
      aliases[section.material]=name
    end
    serial=serial+1
    local owned,names,paint,plateMaterials={},{},{},{}
    local ok,reason=pcall(function()
      for name in pairs(required) do
        local def=defs[name]
        local dest=name..'_wh_'..tostring(instanceId)..'_'..serial
        if not materials.register(dest,plate.override(def),owned,nil,paintColors,paintFinish,true,nil,true,nil,false) then
          error('Unable to register wheel material '..dest)
        end
        names[name]=dest
        if plate.isPlateMaterial(def) then plateMaterials[#plateMaterials+1]={name=dest,def=def} end
        if materials.paintSlot(def) then paint[#paint+1]={name=dest,def=def} end
      end
      for original,canonical in pairs(aliases) do names[original]=names[canonical] end
    end)
    if not ok then
      for name in pairs(owned) do
        local obj=scenetree.findObject(name)
        if obj then obj:delete() end
      end
      error(reason)
    end
    cached={geometry=src,bounds=size,owned=owned,names=names,paint=paint,plateMaterials=plateMaterials,
      openingRatio=openingRatio}
    loaded[key]=cached
    return cached
  end
  local function releaseUnused(name)
    local asset=name and loaded[name]
    if not asset then return end
    for _,selected in pairs(installed) do if selected==name then return end end
    for material in pairs(asset.owned) do
      local obj=scenetree.findObject(material)
      if obj then obj:delete() end
    end
    loaded[name]=nil
  end
  function owner.set(self,id,name)
    if not vehicle then return false,'No active GELua vehicle' end
    local slot=slots[id]
    if not slot or slot.id~=id then return false,'Unknown wheel '..tostring(id) end
    if installed[id]==name then return true end
    ensureOptions()
    local option=name and byId[name] or nil
    if name and not option then return false,'Unknown wheel selection '..tostring(name) end
    local obj=presentation.wheelVisuals[id]
    if not obj then return false,'Wheel PM is unavailable' end
    local opening=slot.openingRadius
    local ok,reason=pcall(function()
      local mesh=slot.original
      if option then
        local source=load(option)
        mesh=geometryFor(source,slot)
        opening=source.openingRatio*slot.radius
      end
      scene.updateMesh(obj,mesh)
    end)
    if not ok then releaseUnused(name);return false,tostring(reason) end
    presentation.wheelSlots[id].openingRadius=opening
    local previous=installed[id]
    installed[id]=name
    releaseUnused(previous)
    return true
  end
  function owner.applyLicensePlate(self)
    for _,asset in pairs(loaded) do
      for _,record in ipairs(asset.plateMaterials) do plate.updateRuntime(record.name,record.def) end
    end
  end
  function owner.applyPaint(self,colors,finish)
    paintColors,paintFinish=colors,finish
    for _,asset in pairs(loaded) do
      for _,entry in ipairs(asset.paint) do
        materials.recolor(entry.name,entry.def,colors,finish)
      end
    end
  end
  return owner
end
return M
