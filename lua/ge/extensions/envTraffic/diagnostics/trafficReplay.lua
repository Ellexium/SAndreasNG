-- Independent traffic forensics capture. No performance-profiler dependency.
local M={recording=false,active=false}
local schema=require('envTraffic/diagnostics/trafficReplaySchema')
local roadPolicy=require("envTraffic/traffic/roadPolicy")
local storage=require('envTraffic/config/storage')
local poseTrace=require('envTraffic/diagnostics/poseTrace')
local lod=require('envTraffic/presentation/lod')
local MAX_BYTES=96*1024*1024
local MAX_VEHICLE_SAMPLES=240000
local MAX_RENDER_SAMPLES=240000
local MAX_SECONDS=120
local serial=0
local data,streams,senders,activeByCarrier,elapsed,lastRender,stopAt,phase,geDefs,latest
local lastPath,lastError,lastReason
local function opt(v)
  if v==nil or (type(v)=="number" and (v~=v or v==math.huge or v==-math.huge)) then return false end
  return v
end
local function graphSnapshot()
  local result={nodes={},links={},truncated=false}
  if not map or not map.getMap then result.unavailable=true;return result end
  local ok,graph=pcall(map.getMap)
  if not ok or not graph or not graph.nodes then result.unavailable=true;return result end
  for id,n in pairs(graph.nodes) do
    if #result.nodes>=30000 then result.truncated=true;break end
    local p=n.pos
    if p then result.nodes[#result.nodes+1]={id,p.x,p.y,p.z,opt(n.radius)} end
    for to,l in pairs(n.links or {}) do
      if #result.links>=100000 then result.truncated=true;break end
      result.links[#result.links+1]={id,to,l.oneWay==true,opt(l.inNode),opt(l.lanes),opt(l.speedLimit),opt(l.drivability)}
    end
  end
  result.roadPurpose=roadPolicy.purposeSnapshot(graph.nodes)
  return result
end
local function geRoute(c)
  local path=c.ai and c.ai.path
  if not path then return false end
  local epoch=c._populationEpoch or 0
  local old=geDefs[c]
  if old and old.path==path and old.epoch==epoch then return old.id end
  local id=#data.geRoutes+1
  geDefs[c]={id=id,path=path,epoch=epoch}
  local rows={}
  for i=1,#path do
    local n=path[i];local p,q,l=n.pos,n.roadPos,n.link
    rows[i]={opt(n.id),p.x,p.y,p.z,q and q.x or false,q and q.y or false,q and q.z or false,opt(n.radius),opt(n.lane),opt(n.laneCount),n.flowJunction==true,n.oneWay==true,opt(n.laneOffset),l and opt(l.speedLimit) or false,l and opt(l.drivability) or false,opt(n.opposingSide)}
  end
  data.geRoutes[id]={id,c.id,epoch,rows}
  return id
end
local function finish()
  poseTrace.setEnabled(false)
  data.elapsedReal=elapsed;data.complete=not data.truncated
  for _,s in ipairs(data.streams) do
    if not s.started or not s.ended or s.missingPackets>0 then data.complete=false end
  end
  data.selectedPosePipeline=poseTrace.export()
  local path=storage.profile('envtraffic_traffic_replay_'..os.date('%Y%m%d_%H%M%S')..'_'..serial..'.json')
  local ok,result=pcall(jsonWriteFile,path,data,false)
  lastReason=data.stopReason
  if ok and result~=false then lastPath=path;lastError=nil;log('I','EnvTrafficReplay','wrote '..path)
  else lastError=ok and 'jsonWriteFile returned false' or tostring(result);log('E','EnvTrafficReplay',lastError) end
  data=nil;streams=nil;senders=nil;activeByCarrier=nil;phase=nil;geDefs=nil;latest=nil;M.recording=false;M.active=false
  poseTrace.reset()
  return ok and result~=false,path
end
function M.start()
  if phase then return false,'capture already active or finishing' end
  serial=serial+1;elapsed=0;lastRender=-1;stopAt=nil;phase='recording';M.recording=true;M.active=true
  lastError=nil;lastReason=nil
  data={version=schema.version,build='V1239',capturedAt=os.date('!%Y-%m-%dT%H:%M:%SZ'),mission=getMissionFilename and getMissionFilename() or false,fields=schema.fields,
    streams={},presentation={},geRoutes={},geRouteRequests={},roadGraph=graphSnapshot(),workerBytes=0,vehicleSamples=0,renderSamples=0,decisions=0,contacts=0,routes=0,limits={seconds=MAX_SECONDS,workerBytes=MAX_BYTES,vehicleSamples=MAX_VEHICLE_SAMPLES,renderSamples=MAX_RENDER_SAMPLES},
    notes={'geRouteRequests rows: elapsedReal, id, epoch, attempt, blocker, laneAction, laneRejection, outcome, requestCode (2 detour, 3 lane only)','worker frame is after all pool contacts; decision records are before integration; velocities m/s, angular speeds in native tick units, angles radians unless stated','false in optional scalar positions means absent; booleans retain true/false','Each stream has a separate worker clock and tick origin. GE receipt and render clocks are observational, not hardware-synchronized. 20 Hz jobs may repeat a pose on 30 Hz pool ticks.','Candidate list contains only actually evaluated phases; static probe results exist only for candidates actually queried.','Rendered poses are the last prepared/submitted chassis poses, not GPU frames. Complete static map meshes and native physics are not recorded.'}}
  streams=data.streams;senders={};activeByCarrier={};geDefs=setmetatable({},{__mode="k"});latest={}
  poseTrace.reset();poseTrace.setEnabled(true)
  return true
end
function M.routeRequest(id,epoch,attempt,blocker,action,reason,outcome,requestCode)
  if phase~='recording' then return end
  local rows=data.geRouteRequests
  rows[#rows+1]={elapsed,id,epoch,attempt,opt(blocker),opt(action),opt(reason),opt(outcome),requestCode}
end
function M.attach(carrier,send)
  if phase~='recording' then return end
  local old=activeByCarrier[carrier]
  if old then streams[old].interrupted=true;activeByCarrier[carrier]=nil end
  local id=#streams+1
  streams[id]={id=id,carrier=carrier,attachedAt=elapsed,batches={},lastPacket=0,missingPackets=0,ended=false}
  senders[id]=send;activeByCarrier[carrier]=id
  local ok,err=pcall(send,true,serial,id)
  if not ok then streams[id].startError=tostring(err);activeByCarrier[carrier]=nil end
end
function M.detach(carrier)
  if not phase then return end
  local id=activeByCarrier[carrier]
  if id then streams[id].interrupted=true;activeByCarrier[carrier]=nil end
end
function M.stop(reason)
  if phase~='recording' then return false,'capture is not recording' end
  phase='finishing';M.recording=false;stopAt=elapsed;data.stopReason=reason or 'manual'
  poseTrace.setEnabled(false)
  -- Keep the capture alive until every live worker has flushed its last batch.
  for carrier,id in pairs(activeByCarrier) do
    local ok,err=pcall(senders[id],false,serial,id)
    if not ok then streams[id].stopError=tostring(err);activeByCarrier[carrier]=nil end
  end
  return true
end
local function checkLimits()
  if phase=='recording' and (elapsed>=MAX_SECONDS or data.workerBytes>=MAX_BYTES or data.vehicleSamples>=MAX_VEHICLE_SAMPLES or data.renderSamples>=MAX_RENDER_SAMPLES) then
    data.limitReached=true;M.stop('capture_limit')
  end
end
function M.receive(sid,id,carrier,packet,bytes,records)
  if not phase or sid~=serial then return false end
  local s=streams[id]
  if not s or s.carrier~=carrier or s.ended or packet<=s.lastPacket then return false end
  s.missingPackets=s.missingPackets+packet-s.lastPacket-1;s.lastPacket=packet
  -- At accelerated simulation speed commands may already be queued after a
  -- limit. Refuse excess data explicitly rather than silently filling RAM.
  if data.workerBytes+bytes>MAX_BYTES+2*1024*1024 then data.truncated=true;if phase=="recording" then M.stop("capture_limit") end;return false end
  data.workerBytes=data.workerBytes+bytes
  for i=1,#records do
    local r=records[i]
    if r[1]=='start' then s.started=true;s.workerStartClock=r[2]
    elseif r[1]=='frame' then data.vehicleSamples=data.vehicleSamples+#r[5]
    elseif r[1]=='decision' then data.decisions=data.decisions+1;latest[r[3]]=r
    elseif r[1]=='route' then data.routes=data.routes+1
    elseif r[1]=='contact' then data.contacts=data.contacts+1 end
  end
  s.batches[#s.batches+1]={packet=packet,receivedAt=elapsed,records=records}
  checkLimits();return true
end
function M.ended(sid,id,carrier,packet,tick)
  if not phase or sid~=serial then return end
  local s=streams[id]
  if not s or s.carrier~=carrier then return end
  s.ended=true;s.finalTick=tick;s.finalPacket=packet
  if packet>s.lastPacket then s.missingPackets=s.missingPackets+packet-s.lastPacket end
  if activeByCarrier[carrier]==id then activeByCarrier[carrier]=nil end
end
function M.tick(cars,dtReal,dtSim)
  if not phase then return end
  elapsed=elapsed+math.max(0,dtReal or 0)
  if phase=='finishing' then
    if not next(activeByCarrier) or elapsed-stopAt>=2 then finish() end
    return
  end
  -- Record all fleet render poses, including parked/dormant identity and the
  -- exact camera basis. Cap at 30 Hz; this does not wake a sleeping body.
  if elapsed-lastRender>=1/30-1e-6 then
    lastRender=math.floor(elapsed*30+1e-6)/30
    local cam=lod.camera();local camera=false
    if cam then local p,f,u=cam.pos,cam.forward,cam.up;camera={p.x,p.y,p.z,f.x,f.y,f.z,u.x,u.y,u.z,cam.tanV,cam.tanH} end
    local rows={}
    for _,c in ipairs(cars) do
      local s=c.renderPose or c.state;local a=c.ai
      if s and s.pos then
        local p,f,u=s.pos,s.forward,s.up
        rows[#rows+1]={c.id,c._populationEpoch or 0,opt(c.vehicleModel),p.x,p.y,p.z,f.x,f.y,f.z,u.x,u.y,u.z,opt(c.parkedStatus),c.disabled==true,c.paused==true,c.dormant==true,c.manualControlled==true,opt(c.health),a and opt(a.workerStatus) or false,a and opt(a.routeError) or false,opt(c._roadPolicyFailures),c._ambientAwaitingPose==true,c.renderPose~=nil,c._spotlightBodyPublished==true,opt(c._lastGeometryPresentedAt),geRoute(c),c._playerInteracted==true,c.renderPose and "renderPose" or "authoritativeFallback"}
      end
    end
    data.renderSamples=data.renderSamples+#rows
    data.presentation[#data.presentation+1]={elapsed,dtReal or 0,dtSim or 0,camera,rows}
  end
  checkLimits()
end
function M.forceFinish(reason)
  if not phase then return end
  if phase=='recording' then M.stop(reason) end
  data.truncated=true
  finish()
end
-- Inspector consumes only the last captured decision; no second history.
local decisionIndex={}
for i,name in ipairs(schema.fields.decision) do decisionIndex[name]=i end
function M.latestForCar(id,epoch)
  local row=latest and latest[id]
  if not row or row[4]~=epoch then return nil end
  local out={}
  for _,name in ipairs({'simTime','normalReason','normalBlocker','finalAllowed','finalLimiter','finalBlocker','preparedSpeed','desiredSpeed','rawAllowed','drive','brake','steer','recovery'}) do out[name]=row[decisionIndex[name]] end
  return out
end
function M.status()
  return {recording=phase=='recording',finishing=phase=='finishing',elapsed=phase and elapsed or 0,vehicleSamples=data and data.vehicleSamples or 0,decisions=data and data.decisions or 0,workerBytes=data and data.workerBytes or 0,lastPath=lastPath,lastError=lastError,lastReason=lastReason}
end
return M
