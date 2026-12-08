-- Per-instance scene-folder and ProceduralMesh lifetime ownership.
local sceneFolders=require('envTraffic/presentation/sceneFolders')
local pmMaterialFirst=require('envTraffic/presentation/pmMaterialFirst')
local M={}
local function safeDelete(obj)
  if obj then pmMaterialFirst.forget(obj);pcall(function() obj:delete() end) end
end
function M.new(instanceSuffix)
  local S={objects={},folder=nil,serial=0,safeDelete=safeDelete}
  local recipes={}
  function S.start(name)
    S.folder=sceneFolders.createVehicle(name)
    return S.folder
  end
  function S.addObject(obj)
    S.objects[#S.objects+1]=obj
    return obj
  end
  function S.newMesh(name,submeshes,kind,detail)
    name=name..instanceSuffix
    if scenetree.findObject(name) then error('GELua PM ownership conflict: '..name) end
    local obj=createObject('ProceduralMesh')
    if not obj then error('createObject(ProceduralMesh) returned nil for '..name) end
    S.addObject(obj)
    obj:registerObject(name)
    obj.canSave=false
    sceneFolders.add(S.folder,kind or 'Body',obj,detail)
    obj:setHidden(true)
    pmMaterialFirst.create(obj,name,submeshes)
    obj:setScale(vec3(1,1,1))
    recipes[name]={geometry=submeshes,kind=kind or 'Body',detail=detail}
    return obj
  end
  function S.replaceObject(old,new)
    for i=1,#S.objects do
      if S.objects[i]==old then
        S.objects[i]=new
        return true
      end
    end
    return false
  end
  function S.meshGeometry(obj)
    local recipe=recipes[obj:getName()]
    return recipe and recipe.geometry
  end
  function S.updateMesh(obj,submeshes)
    local recipe=recipes[obj:getName()]
    if not recipe then error('GELua wheel PM is not owned by this scene') end
    pmMaterialFirst.replace(obj,submeshes)
    recipe.geometry=submeshes
  end
  function S.removeObject(obj)
    for i=1,#S.objects do
      if S.objects[i]==obj then
        recipes[obj:getName()]=nil
        table.remove(S.objects,i)
        safeDelete(obj)
        return
      end
    end
  end
  function S.release()
    recipes={}
    for i=#S.objects,1,-1 do
      safeDelete(S.objects[i])
      S.objects[i]=nil
    end
    sceneFolders.destroyVehicle(S.folder)
    S.folder=nil
  end
  function S.rebindCollisionMeshes(replacements)
    pmMaterialFirst.rebindFields(S.objects,replacements)
  end
  function S.rebuild(excluded)
    local jobs={}
    for i=1,#S.objects do
      local obj=S.objects[i]
      local ok,name=pcall(function() return obj:getName() end)
      local recipe=ok and recipes[name]
      if recipe and not excluded[obj] then jobs[#jobs+1]={index=i,old=obj,name=name,recipe=recipe} end
    end
    if #jobs==0 then return nil,'no owned ProceduralMeshes were found' end
    S.serial=S.serial+1
    local replacements={}
    local count=0
    for _,job in ipairs(jobs) do
      local old=job.old
      pcall(function() old:setHidden(true) end)
      safeDelete(old)
      local ok,newOrErr=pcall(function()
        local obj=createObject('ProceduralMesh')
        assert(obj,'createObject(ProceduralMesh) returned nil')
        S.objects[job.index]=obj
        obj:registerObject(job.name)
        obj.canSave=false
        sceneFolders.add(S.folder,job.recipe.kind,obj,job.recipe.detail)
        obj:setHidden(true)
        pmMaterialFirst.create(obj,job.name,job.recipe.geometry)
        obj:setScale(vec3(1,1,1))
        return obj
      end)
      if not ok then
        return nil,'PM rebuild failed at '..job.name..': '..tostring(newOrErr)
      end
      S.objects[job.index]=newOrErr
      replacements[old]=newOrErr
      count=count+1
    end
    return replacements,count
  end
  return S
end
return M
