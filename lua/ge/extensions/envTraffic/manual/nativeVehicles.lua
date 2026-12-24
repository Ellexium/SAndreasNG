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

local function internal(id,model)
  return carrierRegistry.contains(id) or model=='envtrafficaudio' or model=='envtrafficcarrier' or model=='envtrafficcontrol'
end
local function playable(vehicle,model)
  return vehicle.playerUsable~=false and type(model)=='string' and model~=''
end
-- One native inventory pass; callers can supply their own internal-host policy.
function M.scan(visitor,isInternal)
  local aiIds=trafficIds()
  local classify=isInternal or internal
  for index=0,be:getObjectCount()-1 do
    local vehicle=be:getObject(index)
    if vehicle then
      local id,model=vehicle:getID(),vehicle:getJBeamFilename()
      local hidden=classify(id,model)
      visitor(vehicle,id,model,hidden,not hidden and not aiIds[id] and playable(vehicle,model))
    end
  end
end
local function find(id)
  local vehicle=be:getObjectByID(tonumber(id))
  if not vehicle then return nil,'BeamNG vehicle no longer exists: '..tostring(id) end
  local model=vehicle:getJBeamFilename()
  if internal(vehicle:getID(),model) then
    return nil,'EnvTraffic internal carrier is not a playable vehicle: '..tostring(id)
  end
  if trafficIds()[vehicle:getID()] or not playable(vehicle,model) then
    return nil,'AI traffic or non-playable JBeam vehicle is not controllable: '..tostring(id)
  end
  return vehicle
end

M.find=find
function M.assignedVehicles()
  local assigned={}
  for _,entry in ipairs(extensions.ui_multiseat_multiseatVehicles.getOwnedVehicles()) do
    assigned[entry.player]=entry.veh
  end
  return assigned
end
-- Native multiseat assigns its owned vehicles explicitly. A construction or
-- respawn without a player target must not invoke the loader's player-0 default.
function M.preventMultiseatAutoEntry(id,vehicle)
  if not settings.getValue('multiseat') or vehicle.autoEnterVehicle=='false' or
    tonumber(vehicle.autoEnterVehiclePlayer)~=nil then return end
  local roster=extensions.ui_multiseat_multiseatVehicles
  if not roster then return end
  for _,entry in ipairs(roster.getOwnedVehicles()) do
    if entry.vehId==id then
      vehicle:setDynDataFieldbyName('autoEnterVehicle',0,'false')
      log('I','EnvTraffic.OwnershipTrace','MULTISEAT_AUTO_ENTRY_SUPPRESSED vehicle='..id..' owner='..entry.player..' primary='..tostring(be:getPlayerVehicleID(0)))
      return
    end
  end
end
function M.enterPresence(player,vehicle,mode)
  local id=vehicle:getID()
  local usable=vehicle.playerUsable
  if usable==false then vehicle.playerUsable=true end
  local ok,result,reason=pcall(gameplay_seatOccupants.requestUnseatedPresence,player,id,mode)
  if usable==false then vehicle.playerUsable=false end
  if not ok then return false,result end
  if not result or be:getPlayerVehicleID(player)~=id then return false,reason or 'Native presence entry rejected' end
  local p=gameplay_seatOccupants.getPlayerPresence(player)
  if not p or p.vehicleId~=id or p.permissionMode~=mode then return false,'Native permission rejected' end
  return true
end
function M.leaveObsoleteHost(host,assigned,roster)
  if not host then return end
  for _,player in ipairs(roster) do
    if be:getPlayerVehicleID(player)==host then
      local v=assigned[player]
      if v and v:getID()~=host then
        local ok,why=M.enterPresence(player,v,'unrestricted')
        if not ok then
          log('W','EnvTraffic.OwnershipTrace','Passenger relocation failed player='..player..' reason='..tostring(why))
          be:exitVehicle(player)
        end
      else be:exitVehicle(player) end
    end
  end
end
function M.cyclePresence(player,id)
  local v,why=find(id)
  if not v then return false,why end
  local assigned=M.assignedVehicles()
  if assigned[player]==v then
    local driver=gameplay_seatOccupants.getDriverPlayer(id)
    if driver==nil or driver==player then
      local seated=gameplay_seatOccupants.requestEnterBestSeat(id,player)
      if seated~=nil then
        if seated then return seated end
        return seated,'Native seat entry rejected'
      end
      return M.enterPresence(player,v,'unrestricted')
    end
  end
  return M.enterPresence(player,v,'passenger')
end
function M.occupiedByOther(id,player)
  if not settings.getValue('multiseat') then return false end
  for _,other in ipairs(core_multiseat.getJoinedPlayers()) do
    if other~=player and be:getPlayerVehicleID(other)==id then return true end
  end
  return false
end

function M.list()
  local rows={}
  local player=be:getPlayerVehicle(0)
  local playerId=player and player:getID() or nil
  M.scan(function(_,id,model,_,eligible)
    if eligible then rows[#rows+1]={id=id,kind='BeamNG',model=model,selected=(id==playerId)} end
  end)
  table.sort(rows,function(a,b) return a.id<b.id end)
  return rows
end

function M.control(id)
  local vehicle,err=find(id)
  if not vehicle then return false,err end
  be:enterVehicle(0,vehicle)
  if be:getPlayerVehicleID(0)~=vehicle:getID() then return false,'Native vehicle entry rejected' end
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

function M.remove(id)
  local vehicle,err=find(id)
  if not vehicle then return false,err end
  vehicle:delete()
  return true
end
return M
