-- V098: Scene Tree organization for all EnvTraffic ProceduralMesh cars.
-- SimGroups are purely editor organization: no parenting-based transforms.
local M={}
local pm=require('envTraffic/presentation/pmMaterialFirst')
local ROOT='EnvTrafficPMVehicle'
local nextSerial={}

local function find(name)
  return scenetree and scenetree.findObject and scenetree.findObject(name) or nil
end

local function makeGroup(name,parent,label)
  local obj=find(name)
  if obj then return obj end
  obj=createObject('SimGroup')
  assert(obj,'cannot create EnvTraffic SimGroup '..name)
  obj.canSave=false
  obj:registerObject(name)
  if label then pcall(function() obj:setInternalName(label) end) end
  parent:addObject(obj.obj)
  return obj
end

local function root()
  local obj=find(ROOT)
  if obj then return obj end
  assert(scenetree and scenetree.MissionGroup,'EnvTraffic MissionGroup unavailable')
  return makeGroup(ROOT,scenetree.MissionGroup)
end

local function modelName(model)
  local s=tostring(model or 'Vehicle'):gsub('[^%w]','')
  if s=='' then s='Vehicle' end
  return s:sub(1,1):upper()..s:sub(2)
end

function M.createVehicle(model)
  local base=modelName(model)
  local serial=nextSerial[base] or 0
  local name=base..serial
  while find(name) do
    serial=serial+1
    name=base..serial
  end
  nextSerial[base]=serial+1
  return {name=name,group=makeGroup(name,root()),folders={}}
end

function M.folder(owner,kind,detail)
  if not owner or not owner.group then return nil end
  local branch=owner.folders[kind]
  if not branch then
    branch={group=makeGroup(owner.name..'_'..kind,owner.group,kind),types={}}
    owner.folders[kind]=branch
  end
  if not detail then return branch.group end
  local typed=branch.types[detail]
  if not typed then
    typed=makeGroup(owner.name..'_'..kind..'_'..detail,branch.group,detail)
    branch.types[detail]=typed
  end
  return typed
end

-- One location for categorizing lamp materials, shared by manual and fleet.
function M.lampType(role)
  role=tostring(role or '')
  if role:find('headlight',1,true) then return 'Headlights' end
  if role:find('foglight',1,true) then return 'Foglights' end
  if role=='nightlights' then return 'Taillights' end
  if role:find('brake',1,true) then return 'Brakes' end
  if role=='reverse' then return 'Reverse' end
  if role:find('indicator_front',1,true) then return 'IndicatorsFront' end
  if role:find('indicator_rear',1,true) then return 'IndicatorsRear' end
  return 'OtherLights'
end

function M.add(owner,kind,obj,detail)
  if not owner or not obj then return end
  local folder=M.folder(owner,kind,detail)
  -- SimGroup:addObject reparents an existing SceneObject. Do not recreate it.
  folder:addObject(obj.obj)
end

-- Native StaticShape belongs directly under the vehicle's own SimGroup.
-- Unlike M.add, this creates no intermediate category folder.
-- A detached closure can be reclaimed by a later spawn of the same car.
-- Move its existing PMs out of the soon-to-be-deleted vehicle SimGroup.
function M.parkObject(obj)
  if obj then root():addObject(obj.obj) end
end

function M.addToVehicle(owner,obj)
  assert(owner and owner.group and obj,'EnvTraffic native actor missing vehicle scene folder')
  owner.group:addObject(obj.obj)
end

local function hideMeshes(group,visible)
  group=Sim.upcast(group)
  for i=0,group:getCount()-1 do
    local obj=group:getObject(i)
    local class=obj:getClassName()
    if class=='SimGroup' then hideMeshes(obj,visible)
    elseif class=='ProceduralMesh' or class=='StaticShape' or class=='TSStatic' then
      if not obj:isHidden() then
        visible[#visible+1]=obj:getName()
        obj:setHidden(true)
      end
    end
  end
end
function M.setMissionDormant(owner,value)
  if not owner then return end
  if value then
    local visible={}
    hideMeshes(owner.group,visible)
    owner.missionVisible=visible
  else
    for _,name in ipairs(owner.missionVisible) do
      local obj=scenetree.findObject(name)
      if obj then obj:setHidden(false) end
    end
    owner.missionVisible=nil
  end
end

function M.destroyVehicle(owner)
  if not owner then return end
  if owner.group then
    pm.forgetGroup(owner.group)
    pcall(function() owner.group:delete() end)
  end
  owner.group=nil
  owner.folders={}
end


function M._installStartupTiming(C)
  C.wrap(M,'createVehicle','presentation.sceneFolders.createVehicle',false)
  C.wrap(M,'add','presentation.sceneFolders.add',false)
  C.wrap(M,'addToVehicle','presentation.sceneFolders.addToVehicle',false)
  C.wrap(M,'destroyVehicle','presentation.sceneFolders.destroyVehicle',false)
  C.bind('presentation.sceneFolders.makeGroup',makeGroup,function(f) makeGroup=f end,false)
end
return M
