-- V188.20: one authoritative vehicle.json per model, discovered through BeamNG VFS.
-- No catalog.json, GTA model roster or runtime filesystem walk in frame loops.
local M={}
local engineProfiles=require('envTraffic/audio/saEngineProfiles')
local weaponDummies=require('envTraffic/catalog/weaponDummies')
local CAR_ROOT='/EnvTraffic_Vehicles/'
local HELI_ROOT='/EnvTraffic_Helicopters/'
local PLANE_ROOT='/EnvTraffic_Airplanes/'
local HOVER_ROOT='/EnvTraffic_Hovercraft/'
local BOAT_ROOT='/EnvTraffic_Boats/'
local snapshot=nil
local generation=0
local function safeId(id)
  return type(id)=='string' and #id>0 and #id<=90 and id:match('^[%w_%-]+$')~=nil
end
local function safeFolder(folder,model)
  if folder==model then return true end
  if #folder>100 then return false end
  local suffix=' ('..model..')'
  if folder:sub(-#suffix)~=suffix then return false end
  local label=folder:sub(1,#folder-#suffix)
  return #label>0 and label:match('^[%w_%- %[%]]+$')~=nil
end
local function heliDescriptor(desc)
  if desc.format=='EnvTrafficHelicopter' then return true end
  local ide=type(desc.ide)=='table' and desc.ide.values
  local kind=type(ide)=='table' and ide.vehicle_type
  return type(kind)=='string' and (kind:lower()=='heli' or kind:lower()=='helicopter')
end
local function read(path)
  local ok,value=pcall(function() return jsonReadFile(path) end)
  return ok and type(value)=='table' and value
end
local function retireAudioMetadata(desc)
  local sfx=desc.audioSFX
  if type(sfx)=='table' then
    local heli=sfx.helicopter
    if type(heli)=='table' then heli.engineMain=nil;heli.engineLayer=nil;heli.extraLayer=nil end
    local plane=sfx.airplane
    if type(plane)=='table' then
      plane.engineMain=nil;plane.engineLayer=nil;plane.propeller=nil;plane.overlays=nil;plane.overlayGains=nil
    end
  end
  local audio=desc.audio
  local pool=type(audio)=='table' and audio.pool
  if type(pool)=='table' then
    audio.pool=pool.preferredVoice and {preferredVoice=pool.preferredVoice} or nil
  end
end
local function metadata(desc)
  local g=desc.geometry or {}
  return {format=desc.format,id=desc.id,displayName=desc.displayName,packId=desc.packId,packName=desc.packName,
    paintSlots=desc.paintSlots,carcols=desc.carcols and {colorChoices=desc.carcols.colorChoices},
    ide=desc.ide,handling=desc.handling,flyingHandling=desc.flyingHandling,flightHandling=desc.flightHandling,
    boatHandling=desc.boatHandling,audioSFX=desc.audioSFX,saEngineProfile=desc.saEngineProfile,dummies=desc.dummies,collision=desc.collision,
    geometry={dae=g.dae,bounds=g.bounds,chassisBounds=g.chassisBounds}}
end
function M.loadDescriptor(row)
  local desc=read(row.path)
  if not desc or desc.id~=row.model or desc.format~=row.descriptor.format then
    return nil,'Descriptor changed or unreadable: '..row.path..'; refresh catalog'
  end
  weaponDummies.augment(desc)
  retireAudioMetadata(desc)
  desc.saEngineProfile=row.descriptor.saEngineProfile
  return desc
end
local function scan(root,items,errors,visitCar)
  if not FS or type(FS.findFiles)~='function' then
    errors[root]='BeamNG VFS FS:findFiles is unavailable'
    return
  end
  -- Only direct model/vehicle.json children; depth deliberately bounded.
  -- Full VFS paths work with both ZIP-mounted and unpacked asset libraries.
  local ok,paths=pcall(function() return FS:findFiles(root,'vehicle.json',2,true,false) end)
  if not ok or type(paths)~='table' then
    errors[root]='BeamNG VFS descriptor search failed: '..tostring(paths)
    return
  end
  table.sort(paths)
  local seen={}
  for _,raw in ipairs(paths) do
    if type(raw)=='string' then
      local path=raw:gsub('\\','/')
      local folder=path:match('^'..root..'([^/]+)/vehicle%.json$')
      if folder then
        local desc=read(path)
        local model=desc and desc.id
        if not desc then
          errors[path]='Unreadable vehicle.json'
        elseif not safeId(model) then
          errors[path]='Invalid descriptor model ID'
        elseif not safeFolder(folder,model) then
          errors[path]='Model folder must match ID or use Friendly Name (ID)'
        elseif seen[model] then
          errors[path]='Duplicate exported model ID: '..model
        elseif not ((root==CAR_ROOT and (desc.format=='EnvTrafficVehicle' or desc.format=='EnvTrafficHelicopter'))
            or (root==HELI_ROOT and desc.format=='EnvTrafficHelicopter')
            or (root==PLANE_ROOT and desc.format=='EnvTrafficAirplane')
            or (root==HOVER_ROOT and desc.format=='EnvTrafficHovercraft')
            or (root==BOAT_ROOT and desc.format=='EnvTrafficBoat')) then
          errors[path]='Unsupported descriptor format: '..tostring(desc.format)
        else
          seen[model]=true
          weaponDummies.augment(desc)
          local heli=heliDescriptor(desc)
          local kind=heli and 'heli' or root==CAR_ROOT and 'car' or root==PLANE_ROOT and 'plane'
          if kind then desc.saEngineProfile=engineProfiles.resolve(desc,kind) end
          retireAudioMetadata(desc)
          local row={model=model,folder=folder,path=path,base=root..folder..'/',helicopter=heli,preview=desc.preview}
          if root==CAR_ROOT and not heli then
            row.descriptor={format=desc.format}
            if visitCar then visitCar(row,desc) end
          else
            row.descriptor=metadata(desc)
          end
          items[#items+1]=row
        end
      elseif path:find(root,1,true)==1 then
        errors[path]='Descriptor must be directly inside /<model>/vehicle.json'
      end
    end
  end
end
function M.refresh(visitCar)
  local all,errors={},{}
  if FS and type(FS.findFiles)=='function' then engineProfiles.refresh() end
  scan(CAR_ROOT,all,errors,visitCar)
  scan(HELI_ROOT,all,errors)
  scan(PLANE_ROOT,all,errors)
  scan(HOVER_ROOT,all,errors)
  scan(BOAT_ROOT,all,errors)
  local cars,helicopters,heliById={}, {}, {}
  local planes,planeById,hovercrafts,hoverById={},{},{},{}
  local boats,boatById={},{}
  -- Prefer dedicated helicopter library over legacy helicopter-in-car library.
  for _,root in ipairs({HELI_ROOT,CAR_ROOT}) do
    for _,row in ipairs(all) do
      if row.base:sub(1,#root)==root and row.helicopter and not heliById[row.model] then
        helicopters[#helicopters+1]=row
        heliById[row.model]=row
      end
    end
  end
  for _,row in ipairs(all) do
    if row.base:sub(1,#CAR_ROOT)==CAR_ROOT and not row.helicopter and row.descriptor.format=='EnvTrafficVehicle' then
      cars[#cars+1]=row
    end
  end
  for _,row in ipairs(all) do
    if row.base:sub(1,#PLANE_ROOT)==PLANE_ROOT then
      planes[#planes+1]=row;planeById[row.model]=row
    elseif row.base:sub(1,#HOVER_ROOT)==HOVER_ROOT then
      hovercrafts[#hovercrafts+1]=row;hoverById[row.model]=row
    elseif row.base:sub(1,#BOAT_ROOT)==BOAT_ROOT then
      boats[#boats+1]=row;boatById[row.model]=row
    end
  end
  table.sort(boats,function(a,b) return a.model<b.model end)
  table.sort(planes,function(a,b) return a.model<b.model end)
  table.sort(hovercrafts,function(a,b) return a.model<b.model end)
  table.sort(cars,function(a,b) return a.model<b.model end)
  table.sort(helicopters,function(a,b) return a.model<b.model end)
  generation=generation+1
  snapshot={cars=cars,helicopters=helicopters,heliById=heliById,
    planes=planes,planeById=planeById,hovercrafts=hovercrafts,hoverById=hoverById,
    boats=boats,boatById=boatById,errors=errors,generation=generation}
  return snapshot
end
function M.get() return snapshot or M.refresh() end
function M.helicopters() return M.get().helicopters end
function M.helicopter(model) return M.get().heliById[model] end
function M.planes() return M.get().planes end
function M.plane(model) return M.get().planeById[model] end
function M.boats() return M.get().boats end
function M.boat(model) return M.get().boatById[model] end
function M.hovercrafts() return M.get().hovercrafts end
function M.hovercraft(model) return M.get().hoverById[model] end
return M
