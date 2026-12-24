-- Camera-relative near-field exception to the VLua spotlight frustum gate.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='vlua_spotlight_camera_radius.json'
local radius,radiusSq,saveError
local function normalize(v)
  local n=tonumber(v)
  if not n or n~=n or n==math.huge or n==-math.huge then return nil end
  return math.floor(math.max(15,math.min(100,n))+0.5)
end
local function load()
  if not radius then
    local saved=storage.readSetting(FILE)
    radius=normalize(saved and saved.radiusMeters) or 30
    radiusSq=radius*radius
  end
end
function M.get() load();return radius end
function M.getSquared() load();return radiusSq end
function M.getSaveError() return saveError end
function M.set(value)
  local n=normalize(value)
  if not n then return false,'Camera spotlight radius must be a number' end
  load()
  if radius==n then return true end
  local ok,err=storage.writeSetting(FILE,{version=1,radiusMeters=n})
  if ok then saveError=nil else saveError=err end
  if not ok then return false,err end
  radius,radiusSq=n,n*n
  return true
end
return M
