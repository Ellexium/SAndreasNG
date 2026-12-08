-- Native BeamNG vehicle inventory and vanilla lifecycle operations.
local M={}
local carrierRegistry=require('envTraffic/audio/carrierRegistry')

local modelMetadata
function M.clearModelMetadata() modelMetadata=nil end
function M.getModelMetadata(model)
  if not modelMetadata then
    local models=core_vehicles.getModelList()
    modelMetadata=models.models or models
  end
  return modelMetadata[model] or {}
end
local function modelText(value,default)
  if type(value)~='string' or value=='' then return default end
  if value:find('^vehiclesData%.') then return translateLanguage(value,default) end
  return value
end
function M.displayName(model)
  local md=M.getModelMetadata(model)
  local brand=modelText(md.Brand or md.brand,'')
  local name=modelText(md.Name or md.name,model)
  if brand~='' and not name:lower():find(brand:lower(),1,true) then return brand..' '..name end
  return name
end

local aiVehicleIds={}
local function trafficIds()
  local traffic=gameplay_traffic
  local ids=aiVehicleIds
  for id in pairs(ids) do ids[id]=nil end
  if traffic and type(traffic.getTrafficAiVehIds)=='function' then
    for _,id in ipairs(traffic.getTrafficAiVehIds()) do ids[id]=true end
  end
  if traffic and type(traffic.getTraffic)=='function' then
    for id,entry in pairs(traffic.getTraffic()) do
      if entry.isAi then ids[id]=true end
    end
  end
  return ids
end

local function playable(vehicle,aiIds)
  if not vehicle then return false end
  local id=vehicle:getID()
  if carrierRegistry.contains(id) or (aiIds and aiIds[id]) then return false end
  if vehicle.playerUsable==false then return false end
  local model=vehicle:getJBeamFilename()
  if model=='envtrafficaudio' or model=='envtrafficcarrier' or model=='envtrafficcontrol' then return false end
  return type(model)=='string' and model~=''
end

local function find(id)
  local vehicle=be:getObjectByID(tonumber(id))
  if not vehicle then return nil,'BeamNG vehicle no longer exists: '..tostring(id) end
  local model=vehicle:getJBeamFilename()
  if carrierRegistry.contains(vehicle:getID()) or model=='envtrafficaudio' or
     model=='envtrafficcarrier' or model=='envtrafficcontrol' then
    return nil,'EnvTraffic internal carrier is not a playable vehicle: '..tostring(id)
  end
  if not playable(vehicle,trafficIds()) then
    return nil,'AI traffic or non-playable JBeam vehicle is not controllable: '..tostring(id)
  end
  return vehicle
end

M.find=find

function M.list()
  local rows={}
  local player=be:getPlayerVehicle(0)
  local playerId=player and player:getID() or nil
  local aiIds=trafficIds()
  for index=0,be:getObjectCount()-1 do
    local vehicle=be:getObject(index)
    if vehicle then
      local id=vehicle:getID()
      if playable(vehicle,aiIds) then
        rows[#rows+1]={id=id,kind='BeamNG',model=vehicle:getJBeamFilename(),
          selected=(id==playerId)}
      end
    end
  end
  table.sort(rows,function(a,b) return a.id<b.id end)
  return rows
end

function M.control(id)
  local vehicle,err=find(id)
  if not vehicle then return false,err end
  be:enterVehicle(0,vehicle)
  return true
end

function M.repair(id)
  local vehicle,err=find(id)
  if not vehicle then return false,err end
  local p=vehicle:getPosition()
  local f=vehicle:getDirectionVector()
  local u=vehicle:getDirectionVectorUp()
  -- The native rotation setter expects the opposite of getDirectionVector().
  local rot
  if u.z<0 then
    local horizontal=math.sqrt(f.x*f.x+f.y*f.y)
    if horizontal>1e-6 then
      rot=quatFromDir(vec3(-f.x/horizontal,-f.y/horizontal,0),vec3(0,0,1))
    else
      local old=vehicle:getRotation()
      local heading=old*vec3(0,1,0)
      rot=quatFromDir(vec3(heading.x,heading.y,0),vec3(0,0,1))
    end
  else
    rot=quatFromDir(vec3(-f.x,-f.y,-f.z),vec3(u.x,u.y,u.z))
  end
  -- Capture the live soft-body basis before reset; getRotation can be stale.
  vehicle:reset()
  vehicle:setPositionRotation(p.x,p.y,p.z,rot.x,rot.y,rot.z,rot.w)
  vehicle:resetBrokenFlexMesh()
  return true
end

function M.reset(id)
  local vehicle,err=find(id)
  if not vehicle then return false,err end
  vehicle:reset()
  return true
end

function M.remove(id,deferSelection)
  local vehicle,err=find(id)
  if not vehicle then return false,err end
  local current=be:getPlayerVehicle(0)
  local wasControlled=current and current:getID()==vehicle:getID()
  local replacement=nil
  if wasControlled then
    for _,row in ipairs(M.list()) do
      if row.id~=vehicle:getID() then replacement=be:getObjectByID(row.id);break end
    end
  end
  vehicle:delete()
  if wasControlled and not deferSelection then
    if replacement then be:enterVehicle(0,replacement)
    else be:exitVehicle(0) end
  end
  return true
end
return M
