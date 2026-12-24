-- Angular extension of the camera frustum used only for VLua spotlight admission.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='vlua_spotlight_frustum_margin.json'
local degrees,saveError
local function normalize(value)
  local n=tonumber(value)
  if not n or n~=n or n==math.huge or n==-math.huge then return nil end
  return math.floor(math.max(0,math.min(180,n))+0.5)
end
local function load()
  if degrees==nil then
    local saved=storage.readSetting(FILE)
    degrees=normalize(saved and saved.marginDegrees) or 66
  end
end
function M.get() load();return degrees end
function M.getSaveError() return saveError end
function M.set(value)
  local n=normalize(value)
  if not n then return false,'Camera spotlight frustum margin must be a number' end
  load()
  if n==degrees then return true end
  local ok,err=storage.writeSetting(FILE,{version=1,marginDegrees=n})
  if ok then saveError=nil else saveError=err end
  if not ok then return false,err end
  degrees=n
  return true
end
return M
