-- Versioned user-data paths. Never remove old settings on migration.
local M={}
local SETTINGS='/settings/envtraffic/'
local PROFILING='/temp/envtraffic/profiling/'
local function ensure(dir)
  if not FS then return end
  if FS.directoryCreate then pcall(FS.directoryCreate,FS,dir)
  elseif FS.createDirectory then pcall(FS.createDirectory,FS,dir) end
end
function M.ensureSettings()
  ensure('/settings/envtraffic')
end
function M.ensureProfiling()
  ensure('/temp/envtraffic')
  ensure('/temp/envtraffic/profiling')
end
function M.setting(name)
  M.ensureSettings()
  return SETTINGS..name
end
function M.profile(name)
  M.ensureProfiling()
  return PROFILING..name
end
function M.readSetting(name,legacyName)
  local path=M.setting(name)
  local function load(file)
    local ok,obj=pcall(jsonReadFile,file)
    if ok and type(obj)=='table' then return obj end
  end
  local value=load(path)
  if value then return value end
  -- Never rescue an invalid NEW file from an older legacy copy: doing so could
  -- roll back exclusions that were changed after migration.
  if FS and FS.fileExists then
    local ok,exists=pcall(FS.fileExists,FS,path)
    if ok and exists then return nil end
  end
  if legacyName then
    value=load('/settings/'..legacyName)
    if value then
      -- Copy, don't move; data in older builds remains recoverable.
      pcall(jsonWriteFile,path,value,true)
    end
  end
  return value
end
function M.writeSetting(name,data)
  local ok,res=pcall(jsonWriteFile,M.setting(name),data,true)
  if not ok or res==false then return false,ok and 'jsonWriteFile returned false' or tostring(res) end
  return true
end
return M
