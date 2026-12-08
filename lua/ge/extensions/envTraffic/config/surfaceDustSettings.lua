-- Mod-owned terrain dust settings. Surface IDs come from the verified wheel-contact classifier.
local M={}
local storage=require('envTraffic/config/storage')
local surfaces=require('envTraffic/physics/surfaceTypes')
local FILE='surface_dust.json'
local defaults={
  [1]={false,1,1,1,1,0,1,1,1,1},
  [2]={true,0.66,0.56,0.43,0.9,0.75,0.9,0.8,1,1},
  [3]={true,0.69,0.49,0.29,3.61999989,1,1.35,0.65,1,2.46000004},
  [4]={true,0.9,0.8,0.57,4.59000015,0.0900000036,1.6,0.55,1,1},
  [5]={true,0.56,0.51,0.33,5.76999998,0.330000013,1,1.1,1,1},
  [6]={true,0.39,0.32,0.23,1.05,0.65,0.65,0.75,1,1},
  [7]={true,0.59,0.55,0.49,0.68,0.4,0.85,1.4,1,1},
  [8]={true,0.9,0.94,1,0.92,0.75,1.05,0.7,1,1},
  [9]={false,0.9,0.94,1,0.85,0.45,0.8,1,1,1},
}
local keys={'enabled','r','g','b','size','density','lifetimeS','minSpeedMps','rolling','slip'}
-- Debris shares the accepted wheel material, but has independent emission and appearance.
local debrisDefaults={
  [1]={false,1,1,1,1,0,0.7,1,0,0,2,5,1.5,1,3,1},
  [2]={true,0.66,0.59,0.47,0.7,0.38,0.85,2,0.25,0.95,2,4.6,1.7,1.35,3,1},
  [3]={true,0.55,0.37,0.23,0.620000005,1.80999994,0.9,1.5,0.25,1.3,1,4,1.8,1.4,3,1},
  [4]={true,0.85,0.7,0.48,0.65,0.6,0.8,1,0.2,1.5,2,3.2,1.2,1.25,3,1},
  [5]={true,0.73,0.66,0.379999995,0.949999988,1.03999996,0.85,1.5,0.25,1.1,2,4.8,1.9,1.1,3,2},
  [6]={true,0.35,0.27,0.19,0.519999981,6.03999996,0.72,1,0.2,1.7,1,2.6,1.3,1.9,3,1},
  [7]={true,0.65,0.64,0.61,0.6,0.18,0.65,3,0.1,0.65,2,5.8,2.4,1.1,3,1},
  [8]={true,0.87,0.92,0.98,0.7,0.32,0.95,2.5,0.2,0.95,2,4.3,2,1,3,1},
  [9]={false,0.83,0.89,0.96,0.65,0,0.8,1,0,0,2,4.5,1.6,1,3,1},
}
local debrisKeys={'enabled','r','g','b','size','density','lifetimeS','minSpeedMps','rolling','slip','textureMode','ejectionVelocity','velocityVariance','gravity','drag','spin'}
local debrisLimits={
  r={0,1},g={0,1},b={0,1},size={0,50},density={0,10},
  lifetimeS={.05,20},minSpeedMps={0,100},rolling={0,1},slip={0,10},
  textureMode={1,2},ejectionVelocity={0,50},velocityVariance={0,30},
  gravity={0,10},drag={0,15},spin={0,15},
}
local limits={
  r={0,1},g={0,1},b={0,1},size={0,50},density={0,10},
  lifetimeS={0.05,20},minSpeedMps={0,100},rolling={0,1},slip={0,10},
}
local values={enabled=true,debrisEnabled=true,scrapeEnabled=true,drawDistanceM=110,slipThresholdMps=1.5,debrisSlipThresholdMps=1.5}
local loaded,dirty=false,false
local clock,saveAt,revision=0,0,0
local lastError
local function finite(v) return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge end
local function accept(field,value)
  if field=='enabled' or field=='debrisEnabled' or field=='scrapeEnabled' then if type(value)=='boolean' then return value end;return nil end
  if not finite(value) then return nil end
  local bounds=limits[field]
  if bounds then return math.max(bounds[1],math.min(bounds[2],value)) end
  if field=='drawDistanceM' then return math.max(1,math.min(1000,value)) end
  if field=='slipThresholdMps' or field=='debrisSlipThresholdMps' then return math.max(0,math.min(50,value)) end
end
local function debrisAccept(key,value)
  if key=='enabled' then return accept('enabled',value) end
  if not finite(value) then return nil end
  local bounds=debrisLimits[key]
  if not bounds then return nil end
  if key=='textureMode' then
    if value%1~=0 then return nil end
  end
  return math.max(bounds[1],math.min(bounds[2],value))
end
local function defaultProfiles()
  for id=1,9 do
    local row={}
    for i,key in ipairs(keys) do row[key]=defaults[id][i] end
    local debris={}
    for i,key in ipairs(debrisKeys) do debris[key]=debrisDefaults[id][i] end
    row.debris=debris
    values[id]=row
  end
end
function M.get()
  if loaded then return values end
  loaded=true
  defaultProfiles()
  local saved=storage.readSetting(FILE)
  if type(saved)=='table' then
    local enabled=accept('enabled',saved.enabled)
    if enabled~=nil then values.enabled=enabled end
    local scrapeEnabled=accept('enabled',saved.scrapeEnabled)
    if scrapeEnabled~=nil then values.scrapeEnabled=scrapeEnabled end
    local debrisEnabled=accept('enabled',saved.debrisEnabled)
    if debrisEnabled~=nil then values.debrisEnabled=debrisEnabled end
    local distance=accept('drawDistanceM',saved.drawDistanceM)
    if distance then values.drawDistanceM=distance end
    local slip=accept('slipThresholdMps',saved.slipThresholdMps)
    if slip then values.slipThresholdMps=slip end
    local debrisSlip=accept('debrisSlipThresholdMps',saved.debrisSlipThresholdMps)
    if debrisSlip then values.debrisSlipThresholdMps=debrisSlip end
    if type(saved.profiles)=='table' then
      for id=1,9 do
        local candidate=saved.profiles[tostring(id)] or saved.profiles[id]
        if type(candidate)=='table' then
          for _,key in ipairs(keys) do
            local v=accept(key,candidate[key])
            if v~=nil then values[id][key]=v end
          end
          if type(candidate.debris)=='table' then
            for _,key in ipairs(debrisKeys) do
              local v=debrisAccept(key,candidate.debris[key])
              if v~=nil then values[id].debris[key]=v end
            end
          end
        end
      end
    end
  end
  return values
end
function M.revision() M.get();return revision end
function M.snapshot()
  M.get()
  local out={enabled=values.enabled,debrisEnabled=values.debrisEnabled,scrapeEnabled=values.scrapeEnabled,drawDistanceM=values.drawDistanceM,
    slipThresholdMps=values.slipThresholdMps,debrisSlipThresholdMps=values.debrisSlipThresholdMps,savePending=dirty,saveError=lastError}
  for id=1,9 do
    local row={}
    for _,key in ipairs(keys) do row[key]=values[id][key] end
    row.debris={}
    for _,key in ipairs(debrisKeys) do row.debris[key]=values[id].debris[key] end
    out[id]=row
  end
  return out
end
function M.set(id,key,value)
  M.get()
  local slot
  local debrisKey=type(key)=='string' and key:match('^debris%.([%a]+)$')
  if id==0 then
    if key~='enabled' and key~='debrisEnabled' and key~='scrapeEnabled' and key~='drawDistanceM' and key~='slipThresholdMps' and key~='debrisSlipThresholdMps' then return false,'Invalid global terrain particle control' end
    slot=values
  else
    if type(id)~='number' or id<1 or id>9 or id%1~=0 or not surfaces.names[id] or (not debrisKey and not limits[key] and key~='enabled') or (debrisKey and debrisKey~='enabled' and not debrisLimits[debrisKey]) then
      return false,'Invalid terrain dust material or control'
    end
    slot=debrisKey and values[id].debris or values[id]
  end
  local validated
  if debrisKey then validated=debrisAccept(debrisKey,value);key=debrisKey
  else validated=accept(key,value) end
  if validated==nil then return false,'Invalid terrain dust value' end
  if slot[key]==validated then return true end
  slot[key]=validated
  revision=revision+1;dirty=true;saveAt=clock+0.4
  return true
end
function M.flush()
  if not dirty then return true end
  local data={enabled=values.enabled,debrisEnabled=values.debrisEnabled,scrapeEnabled=values.scrapeEnabled,drawDistanceM=values.drawDistanceM,
    slipThresholdMps=values.slipThresholdMps,debrisSlipThresholdMps=values.debrisSlipThresholdMps,profiles={}}
  for id=1,9 do data.profiles[tostring(id)]=values[id] end
  local ok,err=storage.writeSetting(FILE,data)
  if not ok then lastError=tostring(err);return false,lastError end
  lastError=nil;dirty=false
  return true
end
function M.tick(dt)
  clock=clock+math.max(0,math.min(dt or 0,0.2))
  if dirty and clock>=saveAt then M.flush() end
end
function M.reset()
  M.get()
  values.enabled=true;values.debrisEnabled=true;values.scrapeEnabled=true;values.drawDistanceM=110;values.slipThresholdMps=1.5;values.debrisSlipThresholdMps=1.5
  defaultProfiles()
  revision=revision+1;dirty=true
  return M.flush()
end
return M
