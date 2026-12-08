-- Named GELua car configs, one file per config. Store data and asset IDs, never engine objects.
local storage=require('envTraffic/config/storage')
local M={}
local DIR=storage.setting('SAndreasNGConfigs/')
local SUFFIX='_gelua_config.json'
local cached

local function identity(value)
  return type(value)=='string' and #value>0 and #value<=90 and value:match('^[%w_%-]+$')~=nil
end
local function validName(value)
  return type(value)=='string' and #value>0 and #value<=64 and value:match('%S')
    and not value:find('[%c\\/:*?"<>|]') and not value:find('##',1,true)
    and not value:find('[%. ]$') and value:lower()~='default'
end
local function copy(value)
  if type(value)~='table' then return value end
  local result={}
  for k,v in pairs(value) do result[k]=copy(v) end
  return result
end
local function pathFor(name)
  return DIR..name..SUFFIX
end
local function mismatch(a,b,path)
  local ta,tb=type(a),type(b)
  if ta~=tb then return path..' (expected '..ta..', got '..tb..')' end
  if ta=='number' then
    if a==b or (a==a and b==b and
        math.abs(a-b)<=1e-11*math.max(1,math.abs(a),math.abs(b))) then return nil end
    return path..' (expected '..tostring(a)..', got '..tostring(b)..')'
  end
  if ta~='table' then
    if a~=b then return path..' (value changed)' end
    return nil
  end
  for k,v in pairs(a) do
    local key=path..'['..tostring(k)..']'
    local error=mismatch(v,b[k],key)
    if error then return error end
  end
  for k in pairs(b) do
    if a[k]==nil then return path..'['..tostring(k)..'] (unexpected field)' end
  end
  return nil
end
local function verify(path,value)
  local ok,decoded=pcall(jsonReadFile,path)
  if not ok then return false,'read failed: '..tostring(decoded) end
  if type(decoded)~='table' then return false,'read returned '..type(decoded) end
  local difference=mismatch(value,decoded,'config')
  return difference==nil,difference,decoded
end
local function write(path,data)
  local ok,result=pcall(jsonWriteFile,path,data,true,17)
  return ok and result~=false
end
local function ensureDirectory()
  FS:directoryCreate(DIR:sub(1,-2))
end
local function fileOwner(library,name)
  local key=name:lower()
  return library.byFilename[key]
end
local function validateRecord(model,name,data)
  return identity(model) and validName(name) and type(data)=='table'
    and data.format=='EnvTrafficGELuaCarConfig' and data.version==1
    and data.name==name and type(data.vehicle)=='table' and data.vehicle.model==model
end
-- Commit a single config, preserving its previous data before any replacement or removal.
local function commit(model,name,data,previous)
  local target=pathFor(name)
  local present=FS:fileExists(target)
  if previous and not present then return false,'Saved configuration file has disappeared: '..target end
  if not previous and present then return false,'A configuration file already uses the name '..name end
  if not data and not present then return true end
  if data then
    local pending=target..'.pending'
    if not write(pending,data) then return false,'Could not stage car configuration' end
    local verified,reason=verify(pending,data)
    if not verified then return false,'Staged car configuration failed verification: '..reason end
  end
  if previous then
    local backup=target..'.backup'
    if not write(backup,previous) then return false,'Could not back up saved configuration' end
    local verified,reason=verify(backup,previous)
    if not verified then return false,'Car configuration backup failed verification: '..reason end
  end
  if data then
    if not write(target,data) then
      if previous then write(target,previous) else FS:removeFile(target) end
      return false,'Could not commit saved configuration'
    end
    local verified,reason,readback=verify(target,data)
    if not verified then
      if previous then write(target,previous) else FS:removeFile(target) end
      return false,'Saved configuration failed readback verification: '..reason
    end
    FS:removeFile(target..'.pending')
    return true,nil,readback
  end
  FS:removeFile(target)
  if FS:fileExists(target) then return false,'Could not delete saved configuration' end
  return true
end
local function insert(library,model,name,data)
  library.names[model]=nil
  library.models[model]=library.models[model] or {}
  library.models[model][name]=data
  if not next(library.models[model]) then library.models[model]=nil end
  if data then library.byFilename[name:lower()]={model=model,name=name}
  else library.byFilename[name:lower()]=nil end
end
local function scan()
  ensureDirectory()
  local library={models={},byFilename={},names={}}
  local paths=FS:findFiles(DIR,'*'..SUFFIX,0,true,false) or {}
  for _,path in ipairs(paths) do
    local filename=path:gsub('\\','/'):match('([^/]+)$')
    local name=filename and filename:sub(1,-#SUFFIX-1)
    if not validName(name) or filename~=name..SUFFIX then
      return nil,'Invalid configuration filename: '..tostring(path)
    end
    local ok,data=pcall(jsonReadFile,path)
    local model=ok and type(data)=='table' and data.vehicle and data.vehicle.model
    if not validateRecord(model,name,data) then
      return nil,'Unreadable or mismatched saved configuration: '..path
    end
    local existing=fileOwner(library,name)
    if existing then return nil,'Configuration filenames collide: '..name..' and '..existing.name end
    insert(library,model,name,data)
  end
  return library
end
local function read()
  if cached then return cached end
  local library,reason=scan()
  if not library then return nil,reason end
  cached=library
  return library
end
function M.list(model)
  if not identity(model) then return nil,'Invalid car model' end
  local library,reason=read()
  if not library then return nil,reason end
  local names=library.names[model]
  if not names then
    names={}
    local configs=library.models[model]
    if configs then
      for name in pairs(configs) do names[#names+1]=name end
      table.sort(names,function(a,b) return a:lower()<b:lower() end)
    end
    library.names[model]=names
  end
  return names
end
function M.get(model,name)
  if not identity(model) or not validName(name) then return nil,'Invalid car configuration identity or filename' end
  local library,reason=read()
  if not library then return nil,reason end
  local data=(library.models[model] or {})[name]
  return data and copy(data) or nil,data and nil or 'Saved configuration not found'
end
function M.set(model,name,data)
  if not identity(model) or not validName(name) then
    return false,'Config name must be 1-64 characters and cannot contain Windows filename characters, ##, or end in a dot/space'
  end
  if data and not validateRecord(model,name,data) then
    return false,'Configuration does not belong to the selected car or name'
  end
  local library,reason=read()
  if not library then return false,reason end
  local owner=fileOwner(library,name)
  if owner and (owner.model~=model or owner.name~=name) then
    return false,'Configuration name already belongs to '..owner.model..': '..owner.name
  end
  local previous=(library.models[model] or {})[name]
  local written,error,readback=commit(model,name,data,previous)
  if not written then return false,error end
  insert(library,model,name,data and readback or nil)
  return true
end
return M
