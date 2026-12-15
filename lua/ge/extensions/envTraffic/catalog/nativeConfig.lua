-- Native loader retains format-2 metadata in the live configuration bundle.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local ROOT='/vehicles/envtrafficcontrol/'
local kinds={car=true,helicopter=true,plane=true,boat=true,hovercraft=true}

local function configPath(value)
  if type(value)~='string' then return nil end
  local name=value:match('^/?vehicles/envtrafficcontrol/([%w_%-]+%.pc)$') or
    value:match('^([%w_%-]+%.pc)$')
  return name and ROOT..name
end
local function named(path) return path and path:match('^/vehicles/envtrafficcontrol/et_')~=nil end
local function live(id)
  local v=id and id>0 and be:getObjectByID(id)
  if not v or v:getJBeamFilename()~='envtrafficcontrol' then return end
  local bundle=core_vehicle_manager.getVehicleData(id)
  return v,bundle and bundle.config
end
function M.isSelector(id)
  local v,cfg=live(id)
  return v~=nil and ((cfg and (cfg.envTraffic~=nil or named(configPath(cfg.partConfigFilename)))) or named(configPath(v.partConfig))) or false
end
function M.resolve(id)
  local v,cfg=live(id)
  if not v then return nil end
  local raw=cfg and cfg.envTraffic
  local path=configPath(cfg and cfg.partConfigFilename)
  local objectPath=configPath(v.partConfig)
  local selector=raw~=nil or named(path) or named(objectPath) or false
  local result={id=id,selector=selector,status='no_selector_metadata'}
  if not selector then
    result.status=not cfg and 'bundle_unavailable' or ((path or objectPath)==ROOT..'base.pc' and 'base' or 'no_selector_metadata')
    return result
  end
  if type(raw)~='table' or not kinds[raw.kind] or type(raw.model)~='string' or
    not raw.model:match('^[a-z0-9_%-]+$') or type(raw.packId)~='string' or
    not raw.packId:match('^[a-z0-9][a-z0-9_]*$') or raw.packId:sub(-1)=='_' or raw.packId:find('__',1,true) then
    result.status=raw==nil and 'missing_live_metadata' or 'invalid_live_metadata'
    return result
  end
  result.kind,result.model,result.packId=raw.kind,raw.model,raw.packId
  local key='et_'..raw.packId..'__'..raw.model
  local expected=ROOT..key..'.pc'
  -- Match the converter's literal pc -> p-c workaround on the key only.
  local escaped=ROOT..key:gsub('pc','p-c')..'.pc'
  if (path and path~=expected and path~=escaped) or
    (objectPath and objectPath~=expected and objectPath~=escaped) then
    result.status='metadata_path_conflict';return result
  end
  local descriptor,reason=catalog.nativeConfigPath(raw.kind,raw.model,raw.packId)
  if not descriptor then result.status=reason;return result end
  result.status='resolved';result.source='live';result.descriptorPath=descriptor
  return result
end
function M.trace(event,id,player)
  local result=M.resolve(id)
  if result then
    result.event=event;result.player=player
    log(result.selector and result.status~='resolved' and 'W' or 'I','EnvTraffic.NativeConfig',jsonEncode(result))
  end
  return result
end
return M
