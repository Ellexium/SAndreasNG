-- EnvTraffic -> Atlas native JBeam COL interface. Atlas V042 is optional;
-- when absent, native player collision is disabled, not approximated.
local M={}
local managedAI=require('envTraffic/ai/managedVehicles')
local nativeVehicles=require('envTraffic/manual/nativeVehicles')
local envelope=require("envTraffic/physics/predictiveEnvelope")
local contactGuard=require('envTraffic/bridge/nativeContactGuard')
local angularEstimate=require('envTraffic/bridge/nativeAngularEstimate')
local OWNER='envTraffic'
local pushConfig={stiffness=116000,damping=1,budget=2,depenShare=58,depenGain=238,depenSlop=.025,depenMax=20,supportScale=1,angularScale=1,heavyAssist=1,impactScale=1,linearMax=120,angularMax=45}
local pushStats={batches=0,rows=0,peakForceN=0,lastForceN=0,lastTorqueNm=0,clears=0,stale=0,pushRows=0,equivalentRows=0,combinedRows=0,rejectedPacketRows=0,depenRows=0,lastDepenAccel=0,peakDepenAccel=0}
local crumpleConfig={crumpleEnabled=1,crumpleStrength=1,crumpleDepth=1,crumpleRadius=.85,crumpleRate=4,crumpleForce=40000,crumpleEnergy=.35,crumpleSpeed=8,crumpleMassLimit=30000,crumpleDuration=.25}
local crumpleRanges={crumpleEnabled={0,1},crumpleStrength={0,2},crumpleDepth={0,2},crumpleRadius={.2,2},crumpleRate={.5,8},crumpleForce={1000,100000},crumpleEnergy={.05,.5},crumpleSpeed={5,50},crumpleMassLimit={3000,60000},crumpleDuration={.1,.75}}
local crumpleStats={requests=0,noPatch=0,lastEnergyJ=0,lastDepthM=0}
local atlas=nil
local math3d=nil
local sampled=nil
local currentId=nil
-- Each native JBeam owns its own Atlas pose, worker generation, reply serials
-- and contact-sweep history. Camera focus never changes collision ownership.
local natives={}
local debrisRequests={}
local scheduledDebrisFires={}
local debrisSerial=0
local tick=0
local DEBRIS_DELAY=0.18
local DEBRIS_MAX_FIRES=3
local function parseDebrisPatterns(text)
  local patterns={}
  for part in text:gmatch('[^,;\n]+') do
    local trimmed=part:match('^%s*(.-)%s*$')
    if trimmed~='' then patterns[#patterns+1]=trimmed end
  end
  return patterns
end
local debrisSurveyCommand=[[
  local patterns=@PATTERNS@
  for i=1,#patterns do
    patterns[i]='^'..patterns[i]:lower():gsub('([%.%+%-%?%^%$%(%)%[%]%%])','%%%1'):gsub('%*','.*')..'$'
  end
  local function matches(name)
    if type(name)~='string' then return false end
    name=name:lower()
    for i=1,#patterns do
      if name:match(patterns[i]) then return true end
    end
    return false
  end
  local groups={}
  for cid,node in pairs(v.data.nodes) do
    local part=node.partPath and node.partPath:match('[^/]+$') or ''
    local name=node.name or ''
    if matches(part) or matches(name) then
      local key=(node.partPath and node.partPath~='' and node.partPath) or name
      local group=groups[key]
      if not group then group={part=key,nodes={}};groups[key]=group end
      group.nodes[#group.nodes+1]=node.cid or cid
    end
  end
  local result={}
  for _,group in pairs(groups) do
    local chosen=group.nodes[1]
    if chosen then result[#result+1]={node=chosen,part=group.part} end
  end
  obj:queueGameEngineLua('extensions.envTraffic._nativeDetachedFireNodes(@VEHICLE@,@TOKEN@,'..serialize(result)..')')
]]
local function surveyDebris(vehicle,vehicleId,token,patterns)
  local command=debrisSurveyCommand:gsub('@PATTERNS@',function() return serialize(patterns) end)
    :gsub('@VEHICLE@',tostring(vehicleId)):gsub('@TOKEN@',tostring(token))
  vehicle:queueLuaCommand(command)
end
function M.nativeDetachedFireNodes(vehicleId,token,nodes)
  local request=debrisRequests[token]
  if not request or request.id~=vehicleId then return end
  debrisRequests[token]=nil
  if not be or be:getObjectByID(vehicleId)~=request.vehicle then return end
  local vfx=require('envTraffic/presentation/destructionVfx')
  local candidates={}
  local origin=request.vehicle:getPosition()
  for i=1,#nodes do
    local candidate=nodes[i]
    local node=candidate.node
    local position=request.vehicle:getNodePosition(node)
    if position then
      local x,y,z=origin.x+position.x,origin.y+position.y,origin.z+position.z
      local dx,dy,dz=x-request.x,y-request.y,z-request.z
      candidates[#candidates+1]={node=node,dist=dx*dx+dy*dy+dz*dz,x=x,y=y,z=z}
    end
  end
  table.sort(candidates,function(a,b) return a.dist<b.dist end)
  for i=1,math.min(DEBRIS_MAX_FIRES,#candidates) do
    local candidate=candidates[i]
    if i==1 then
      vfx.spawn({x=candidate.x,y=candidate.y,z=candidate.z},
        {kind='native',id=vehicleId,node=candidate.node})
    else
      scheduledDebrisFires[#scheduledDebrisFires+1]={id=vehicleId,vehicle=request.vehicle,
        node=candidate.node,at=tick+i-1}
    end
  end
end
local nativeSamples={}
local nextDiscoveryAt=0
local nativeScanPeriod=0.25
local currentBoxes=nil
local generation=0
local serial=0
local acquired=false
local currentVehicle=nil
local missingUntil=0
local nextSampleAt=0
local reason='not sampled'
local lastMassScale=1.0
local lastTurnMassFactor=3.0
local lastPropSpeed,lastPropUpSpeed,lastPropRestitution
local nativeGuardStats={delivered=0,discarded=0,frictionOnly=0,staleFrictionRemoved=0,unchecked=0,
  spinAdding=0,spinBraking=0,latestSpinIndicator=0,latestNormalSpeedMps=0,
  angularEstimatedBatches=0,angularUnavailableBatches=0,
  angularWorkerPoseSamples=0,pointMotionValidated=0}
local debugEnabled=false
local debugClock=0
local debugMarks={}
local debugColors=nil
-- V259 opt-in predictive *collision probe*. The immutable Atlas geometry,
-- native rigid pose, reaction patches and all unrelated consumers stay real.
local predictionMs=33
local predictionMaxDistanceM=0.55
local simRate=1
local ghostShellEnabled=false
local ghostShellMarginM=0.15
local ghostShellHeightChangeM=0
local ghostShellVerticalOffsetM=0
-- V302: one body-relative growth scalar, measured in multiples of each
-- shell axis dimension per 10 m/s of velocity on that vehicle-local axis.
-- No legacy lookahead-length stretch is added to the speculative shape.
local ghostGrowthScale=0.22
local ghostStretchCurve=0
local previewEnabled=false
local previewSpeedKmh=60
local previewDirection=0 -- 0=live/fallback forward, 1..6=local +/-Y,+/-X,+/-Z
local previewNames={'Live direction / forward at rest','Forward','Reverse','Left','Right','Up','Down'}
local function nonnegativeGrowth(value)
  local v=tonumber(value)
  return v and v==v and v>=0 and v<math.huge and v
end
function M.setGhostGrowthScale(value)
  local v=nonnegativeGrowth(value)
  if v then
    ghostGrowthScale=v
    for _,entry in pairs(natives) do
      if entry.sampled then entry.sampled.ghostGrowthScale=v end
    end
  end
  return ghostGrowthScale
end
function M.getGhostGrowthScale() return ghostGrowthScale end
function M.setGhostStretchCurve(value)
  local v=nonnegativeGrowth(value)
  if v then
    ghostStretchCurve=math.min(v,3)
    for _,entry in pairs(natives) do
      if entry.sampled then entry.sampled.ghostStretchCurve=ghostStretchCurve end
    end
  end
  return ghostStretchCurve
end
function M.getGhostStretchCurve() return ghostStretchCurve end
function M.setGhostPreviewEnabled(value) previewEnabled=(value==true);return previewEnabled end
function M.isGhostPreviewEnabled() return previewEnabled end
function M.setGhostPreviewSpeedKmh(value)
  local v=nonnegativeGrowth(value)
  if v then previewSpeedKmh=v end
  return previewSpeedKmh
end
function M.getGhostPreviewSpeedKmh() return previewSpeedKmh end
function M.setGhostPreviewDirection(value)
  local n=tonumber(value)
  if n and n==math.floor(n) and n>=0 and n<=6 then previewDirection=n end
  return previewDirection
end
function M.getGhostPreviewDirection() return previewDirection end
function M.getGhostPreviewDirectionName() return previewNames[previewDirection+1] end
-- Pure geometry and projected speed. Two call sites share the result: GE draw
-- and the UI readout. The carrier independently applies this same contract.
local function ghostGrowthFor(sample,simulate)
  if not sample or not sample.shape or #sample.shape==0 then return nil end
  local x0,x1,y0,y1,z0,z1
  for i=1,#sample.shape do
    local b=sample.shape[i]
    x0=math.min(x0 or math.huge,b[1]-b[4]);x1=math.max(x1 or -math.huge,b[1]+b[4])
    y0=math.min(y0 or math.huge,b[2]-b[5]);y1=math.max(y1 or -math.huge,b[2]+b[5])
    z0=math.min(z0 or math.huge,b[3]-b[6]);z1=math.max(z1 or -math.huge,b[3]+b[6])
  end
  local vx,vy,vz=(sample.vx or 0)*50,(sample.vy or 0)*50,(sample.vz or 0)*50
  local right=vx*(sample.rx or 0)+vy*(sample.ry or 0)+vz*(sample.rz or 0)
  local forward=vx*(sample.fx or 0)+vy*(sample.fy or 0)+vz*(sample.fz or 0)
  local up=vx*(sample.ux or 0)+vy*(sample.uy or 0)+vz*(sample.uz or 0)
  local actualSpeed=math.sqrt(right*right+forward*forward+up*up)
  if simulate then
    local target=previewSpeedKmh/3.6
    if previewDirection==0 then
      if actualSpeed>0.0001 then
        local factor=target/actualSpeed
        right,forward,up=right*factor,forward*factor,up*factor
      else right,forward,up=0,target,0 end
    elseif previewDirection==1 then right,forward,up=0,target,0
    elseif previewDirection==2 then right,forward,up=0,-target,0
    elseif previewDirection==3 then right,forward,up=-target,0,0
    elseif previewDirection==4 then right,forward,up=target,0,0
    elseif previewDirection==5 then right,forward,up=0,0,target
    else right,forward,up=0,0,-target end
  end
  local displaySpeed=math.sqrt(right*right+forward*forward+up*up)*3.6
  -- Curve 0 matches V328. Above 100 km/h the original stretch is unchanged.
  local curveWeight=envelope.curveWeightKmh(displaySpeed,ghostStretchCurve)
  -- Match the worker's PADDED original ghost dimensions, not raw Atlas boxes.
  local bodyWidth=x1-x0+2*ghostShellMarginM
  local bodyLength=y1-y0+2*ghostShellMarginM
  local bodyHeight=math.max(.10,z1-z0+ghostShellHeightChangeM)
  local rawX,rawY,rawZ=envelope.localGrowth(right,forward,up,bodyWidth,bodyLength,
    bodyHeight,ghostGrowthScale)
  local xr,yf,zu=rawX*curveWeight,rawY*curveWeight,rawZ*curveWeight
  if xr~=xr or yf~=yf or zu~=zu or
     math.abs(xr)==math.huge or math.abs(yf)==math.huge or math.abs(zu)==math.huge then
    xr,yf,zu=0,0,0
  end
  -- Keep the source box and six directional extensions separate; don't move
  -- the actual green contact hull or alter worker pose in preview mode.
  local out={xPlus=math.max(0,xr),xMinus=math.max(0,-xr),
    yPlus=math.max(0,yf),yMinus=math.max(0,-yf),
    zPlus=math.max(0,zu),zMinus=math.max(0,-zu),
    bodyWidthM=bodyWidth,bodyLengthM=bodyLength,bodyHeightM=bodyHeight,
    rawX=rawX,rawY=rawY,rawZ=rawZ,
    actualSpeedKmh=actualSpeed*3.6,displaySpeedKmh=displaySpeed,curveWeight=curveWeight,
    preview=simulate,direction=previewNames[previewDirection+1]}
  return out
end
-- Signed directional extension shared by the worker and the debug outline.
-- Preview only changes the displayed vector, never the worker packet.
local function collisionOffsetFor(sample,preview)
  if not sample then return {x=0,y=0,z=0,meters=0,localX=0,localY=0,localZ=0,enabled=false} end
  local active=preview
  local g=active and ghostGrowthFor(sample,preview) or nil
  local lx=g and g.rawX or 0
  local ly=g and g.rawY or 0
  local lz=g and g.rawZ or 0
  local growthX=sample.rx*lx+sample.fx*ly+sample.ux*lz
  local growthY=sample.ry*lx+sample.fy*ly+sample.uy*lz
  local growthZ=sample.rz*lx+sample.fz*ly+sample.uz*lz
  local px,py,pz=envelope.weightedDisplacement(
    not preview and active and (sample.predictionX or 0) or 0,
    not preview and active and (sample.predictionY or 0) or 0,
    not preview and active and (sample.predictionZ or 0) or 0,
    growthX,growthY,growthZ,g and g.curveWeight or 1)
  return {x=px,y=py,z=pz,meters=math.sqrt(px*px+py*py+pz*pz),
    localX=px*sample.rx+py*sample.ry+pz*sample.rz,
    localY=px*sample.fx+py*sample.fy+pz*sample.fz,
    localZ=px*sample.ux+py*sample.uy+pz*sample.uz,
    enabled=(not not active),
    baseLeadM=not preview and (sample.predictedMeters or 0)*(g and g.curveWeight or 1) or 0,preview=preview or false}
end
function M.getCollisionShiftInfo() return collisionOffsetFor(sampled,false) end
-- Diagnostic-only source: the same player Atlas state used to populate worker
-- box packets. Do not call updatePose() here or alter collision sweep history.
function M.getLiveTriangleDebugSource()
  if not atlas or not sampled then return nil,'No active Atlas JBeam packet' end
  local entry=natives[sampled.id]
  if not entry or entry.sampled~=sampled then return nil,'Atlas player registration changed' end
  local ctx=atlas.getActiveState and atlas.getActiveState(entry.consumer)
  -- A consumer has a sweep wrapper that inherits from an immutable Atlas
  -- source. The source holds the actual JBeam topology and build-time points.
  local state=ctx and (ctx.atlasState or ctx)
  if not state or state.vehicleObject~=entry.vehicle then
    return nil,'Atlas native geometry source unavailable'
  end
  local pose=entry.trianglePose
  if not pose or pose.serial~=sampled.serial then
    return nil,'Waiting for worker-aligned native pose'
  end
  -- EnvTraffic worker generation differs from Atlas' own proxy generation.
  -- Live triangle packets MUST use the EnvTraffic body generation from the
  -- same sampled pose, otherwise workerBridge silently rejects every frame.
  return {vehicle=entry.vehicle,state=state,pose=pose,poseSerial=pose.serial,
    workerGeneration=entry.sampled.generation}
end
function M.getGhostPreviewInfo()
  return ghostGrowthFor(sampled,previewEnabled) or {status='no_native_sample',preview=previewEnabled}
end
function M.setGhostShellEnabled(v)
  ghostShellEnabled=(v==true)
  for _,entry in pairs(natives) do if entry.sampled then entry.sampled.ghostMode=ghostShellEnabled end end
  return ghostShellEnabled
end
function M.isGhostShellEnabled() return ghostShellEnabled end
function M.setGhostShellMarginM(value)
  local v=tonumber(value)
  if v and v==v and v~=math.huge and v~=-math.huge and v>=0 then
    ghostShellMarginM=v
    for _,entry in pairs(natives) do if entry.sampled then entry.sampled.ghostMarginM=v end end
  end
  return ghostShellMarginM
end
function M.getGhostShellMarginM() return ghostShellMarginM end
function M.setGhostShellHeightChangeM(value)
  local v=tonumber(value)
  if v and v==v and v~=math.huge and v~=-math.huge then
    ghostShellHeightChangeM=v
    for _,entry in pairs(natives) do if entry.sampled then entry.sampled.ghostHeightChangeM=v end end
  end
  return ghostShellHeightChangeM
end
function M.getGhostShellHeightChangeM() return ghostShellHeightChangeM end
function M.setGhostShellVerticalOffsetM(value)
  local v=tonumber(value)
  if v and v==v and v~=math.huge and v~=-math.huge then
    ghostShellVerticalOffsetM=v
    for _,entry in pairs(natives) do if entry.sampled then entry.sampled.ghostVerticalOffsetM=v end end
  end
  return ghostShellVerticalOffsetM
end
function M.getGhostShellVerticalOffsetM() return ghostShellVerticalOffsetM end
-- The horizon and displacement cap are independent user settings. Finite,
-- nonnegative numbers are allowed without a hidden, hard-coded upper limit.
local function nonnegativeFinite(value)
  local v=tonumber(value)
  if not v or v~=v or v==math.huge or v==-math.huge or v<0 then return nil end
  return v
end
function M.setPredictionMs(value)
  local v=nonnegativeFinite(value)
  if v then predictionMs=v end
  return predictionMs
end
function M.getPredictionMs() return predictionMs end
function M.setPredictionMaxDistanceM(value)
  local v=nonnegativeFinite(value)
  if v then predictionMaxDistanceM=v end
  return predictionMaxDistanceM
end
function M.getPredictionMaxDistanceM() return predictionMaxDistanceM end
function M.setDebugEnabled(v)
  debugEnabled=(v==true)
  if not debugEnabled and #debugMarks>0 then debugMarks={} end
end
function M.getStatus()
  return {reason=reason,playerId=currentId,vehicleCount=#nativeSamples,boxCount=sampled and #sampled.shape or 0,
    serial=sampled and sampled.serial or 0,contactRowsReceived=pushStats.combinedRows,atlasLoaded=atlas~=nil,
    nativeContactValidation=nativeGuardStats,pushConfig=pushConfig,pushStats=pushStats,
    nativeBudgetRefillOk=atlas~=nil and atlas.supportsNativeConsumerBudgetClock==true,
    predictionMs=predictionMs,predictionMaxDistanceM=predictionMaxDistanceM,
    ghostShellEnabled=ghostShellEnabled,ghostShellMarginM=ghostShellMarginM,
    ghostShellHeightChangeM=ghostShellHeightChangeM,ghostShellVerticalOffsetM=ghostShellVerticalOffsetM,
    ghostGrowthScale=ghostGrowthScale,ghostStretchCurve=ghostStretchCurve,previewEnabled=previewEnabled,previewSpeedKmh=previewSpeedKmh,
    simRate=simRate,predictedMeters=sampled and sampled.predictedMeters or 0,
    collisionShift=collisionOffsetFor(sampled,false)}
end
local function getMass(v) return v:getMass() end
local function getVelocity(v) return v:getVelocity() end
local function getPosition(v) return v:getPosition() end
local function releaseNative(id,invalidate)
  local entry=natives[id]
  if not entry then return end
  natives[id]=nil
  if atlas and atlas.clearContactAcceleration and be:getObjectByID(id)==entry.vehicle then
    atlas.clearContactAcceleration(entry.vehicle)
  end
  if atlas then
    atlas.clear(OWNER..':'..tostring(id))
    if invalidate then atlas.invalidateVehicle(id,'nativeRemoved') end
  end
end
function M.getContactResponse() return pushConfig,pushStats,crumpleConfig,crumpleStats end
function M.setContactResponse(key,value)
  local cr=crumpleRanges[key]
  if cr then
    value=tonumber(value)
    if not value or value~=value then return end
    value=math.max(cr[1],math.min(cr[2],value))
    if crumpleConfig[key]==value then return end
    crumpleConfig[key]=value
    for _,entry in pairs(natives) do
      if atlas and atlas.supportsControlledCrumple then atlas.clearCrumple(entry.vehicle) end
      entry.crumpleLast=nil
    end
    return
  end
  local ranges={stiffness={5000,200000},damping={.1,2},budget={.25,5},depenShare={0,100},depenGain={0,400},depenSlop={.025,.25},depenMax={0,20},supportScale={0,2},angularScale={0,2},heavyAssist={0,1},impactScale={0,2},linearMax={10,300},angularMax={5,150}}
  local range=ranges[key]
  value=tonumber(value)
  if not range or not value or value~=value then return end
  value=math.max(range[1],math.min(range[2],value))
  if pushConfig[key]==value then return end
  pushConfig[key]=value
  for _,entry in pairs(natives) do
    if atlas and atlas.clearContactAcceleration then atlas.clearContactAcceleration(entry.vehicle) end
    entry.sampled=nil;entry.boxes=nil;entry.pushCarriers=nil;entry.crumpleLast=nil
  end
end
local function reset()
  debrisRequests={}
  scheduledDebrisFires={}
  if atlas then
    for id in pairs(natives) do releaseNative(id,false) end
  else
    for id in pairs(natives) do natives[id]=nil end
  end
  nativeSamples={};sampled=nil;currentId=nil;currentBoxes=nil;currentVehicle=nil
  serial=0;generation=generation+1;nextDiscoveryAt=0
  debugMarks={}
  for key in pairs(nativeGuardStats) do nativeGuardStats[key]=0 end
end
local function getNativeId(v) return v:getID() end
local function getModelName(v) return v:getJBeamFilename() end
-- BeamNG's vehicle enumeration is independent of the currently focused car.
-- Prefer the vehicle engine list; the global helper is a compatibility path.
local function discoverVehicles()
  local found={}
  if be and type(be.getObjectCount)=='function' and type(be.getObject)=='function' then
    local count=be:getObjectCount()
    for i=0,count-1 do
      local v=be:getObject(i)
      if v then found[#found+1]=v end
    end
  elseif type(getAllVehicles)=='function' then
    local all=getAllVehicles()
    if type(all)=='table' then
      for _,v in pairs(all) do found[#found+1]=v end
    end
  elseif be and be.getPlayerVehicle then
    local v=be:getPlayerVehicle(0)
    if v then found[1]=v end
  end
  return found
end
local function refreshNativeRegistry()
  local seen={}
  local available=discoverVehicles()
  for i=1,#available do
    local v=available[i]
    local ok,id=pcall(getNativeId,v)
    if ok and type(id)=='number' then
      local modelOk,model=pcall(getModelName,v)
      -- Do not feed EnvTraffic's JBeam worker/audio carriers back to itself.
      local isCarrier=modelOk and type(model)=='string' and
        model:lower():find('envtraffic',1,true)~=nil
      if modelOk and type(model)=='string' and model~='' and not isCarrier then
        seen[id]=true
        local entry=natives[id]
        if entry and entry.vehicle~=v then releaseNative(id,true);entry=nil end
        if not entry then
          entry={id=id,vehicle=v,consumer=OWNER..':'..tostring(id),
            serial=0,nextSampleAt=0,lastImpulseByCarrier={}}
          natives[id]=entry
        end
      end
    end
  end
  for id in pairs(natives) do
    if not seen[id] then releaseNative(id,true) end
  end
end
function M.sample(dt,enabled,simulationRate,trianglesOn)
  tick=tick+(dt or 0)
  for i=#scheduledDebrisFires,1,-1 do
    local fire=scheduledDebrisFires[i]
    if tick>=fire.at then
      table.remove(scheduledDebrisFires,i)
      if be:getObjectByID(fire.id)==fire.vehicle then
        local rel=fire.vehicle:getNodePosition(fire.node)
        if rel then
          local pos=fire.vehicle:getPosition()
          require('envTraffic/presentation/destructionVfx').spawn(
            {x=pos.x+rel.x,y=pos.y+rel.y,z=pos.z+rel.z},
            {kind='native',id=fire.id,node=fire.node})
        end
      end
    end
  end
  for token,request in pairs(debrisRequests) do
    if request.expires<tick then debrisRequests[token]=nil end
  end
  simRate=math.max(0,math.min(1,tonumber(simulationRate) or 1))
  if not enabled then
    if next(natives) then reset() end
    reason='disabled (no active traffic or unsupported simulation speed)'
    return nil
  end
  if not atlas then
    if tick<missingUntil then return nil end
    local ok,mod=pcall(require,'atlasShared/vehicleAtlas')
    if not ok or not mod then
      reason='Atlas require failed: '..tostring(mod)
      missingUntil=tick+5;return nil
    end
    atlas=mod; math3d=require('atlasShared/math3d')
  end
  if not atlas.queueExplosionAtPoint then
    reason='Atlas V095 explosion executor required (update Atlas installation)'
    return nil
  end
  if not atlas.supportsUnifiedContactResponse or not atlas.supportsOccupantProtectedExplosion then
    reason='Atlas V076 Occupant-Protected Explosion required';return nil
  end
  if not acquired then atlas.acquire(OWNER,false);acquired=true end
  if tick>=nextDiscoveryAt then
    refreshNativeRegistry()
    nextDiscoveryAt=tick+nativeScanPeriod
  end
  local tune=atlas.getReactionTuning and atlas.getReactionTuning(OWNER)
  local massScale=tune and tune.solverMassScale or 1
  local turnFactor=tune and tune.turnMassFactor or 12
  local propSpeed,propUpSpeed,propRestitution=tune and tune.propSpeed,tune and tune.propUpSpeed,tune and tune.propRestitution
  if propSpeed~=lastPropSpeed or propUpSpeed~=lastPropUpSpeed or propRestitution~=lastPropRestitution then
    lastPropSpeed,lastPropUpSpeed,lastPropRestitution=propSpeed,propUpSpeed,propRestitution
    for _,entry in pairs(natives) do
      if entry.sampled and entry.sampled.propSpeed then entry.boxes=nil end
    end
  end
  if massScale~=lastMassScale or turnFactor~=lastTurnMassFactor then
    lastMassScale=massScale;lastTurnMassFactor=turnFactor
    for _,entry in pairs(natives) do entry.boxes=nil end
  end
  -- Native vehicle IDs are stable, and their individual consumer contexts
  -- preserve independent 30 Hz sweeps across camera focus changes.
  local n=0
  for id,entry in pairs(natives) do
    local v=entry.vehicle
    if entry.sampled and entry.boxes and tick<entry.nextSampleAt then
      n=n+1; nativeSamples[n]=entry.sampled
    else
      local state,valid=atlas.updatePose(v)
      if valid and state and state.boxes and #state.boxes>0 then
        -- The carrier receives mass only with its cold geometry packet. If
        -- BeamNG's actual mass becomes available after that first packet, the
        -- worker otherwise keeps a stale 1500 kg fallback indefinitely.
        -- Re-register this ONE JBeam when mass drifts; never per-frame.
        if entry.sampled and entry.boxes and tick>=(entry.nextMassCheckAt or 0) then
          entry.nextMassCheckAt=tick+2
          local good,measured=pcall(getMass,v)
          local actual=good and tonumber(measured) or nil
          if not actual or actual<=(state.prop and 0 or 100) then actual=state.vehicleMass end
          if actual and entry.sourceMass and
             math.abs(actual-entry.sourceMass)>math.max(state.prop and 0.1 or 15,entry.sourceMass*0.01) then
            entry.boxes=nil
          end
        end
        if entry.boxes~=state.boxes or not entry.sampled then
          entry.serial=0
          entry.angularState=nil -- cold geometry generation invalidates old angular history
          entry.boxes=state.boxes
          generation=generation+1
          entry.generation=generation
          entry.lastImpulseByCarrier={}
          if entry.pushCarriers or entry.crumpleLast then atlas.clearContactAcceleration(v);entry.pushCarriers=nil;entry.crumpleLast=nil end
          atlas.ensureVehicle(v)
          local mass=state.vehicleMass or 1500
          local good,measured=pcall(getMass,v)
          if good and tonumber(measured) and measured>(state.prop and 0 or 100) then mass=measured end
          atlas.setVehicleMass(id,mass)
          entry.sourceMass=mass
          entry.nextMassCheckAt=tick+2
          local raw={}
          for i=1,#state.boxes do
            local b=state.boxes[i]
            raw[i]={b.cx,b.cy,b.cz,b.hx,b.hy,b.hz}
          end
          entry.sampled={id=id,generation=entry.generation,serial=0,shape=raw,
            mass=state.prop and mass or mass*massScale,actualMass=mass,turnMassFactor=turnFactor,pushConfig=pushConfig,
            propSpeed=state.prop and propSpeed or nil,propUpSpeed=state.prop and propUpSpeed or nil,
            propRestitution=state.prop and propRestitution or nil}
          if state.prop then
            local b=state.bounds
            local dx,dy,dz=b.maxx-b.minx,b.maxy-b.miny,b.maxz-b.minz
            -- Box inertia proxy, rather than the car-specific 3 kg m^2/kg.
            entry.sampled.turnMassFactor=(dx*dx+dy*dy+dz*dz)/18
          end
        end
        -- V320: ONE angular-motion source for both the VLua worker and
        -- GE guard. Sample the real JBeam body quaternion from Atlas.
        entry.angularState=angularEstimate.sample(entry.angularState,state.q,tick)
        atlas.beginContactSample(v,1/30,entry.consumer)
        local s=entry.sampled
        s.ghostMode=ghostShellEnabled;s.ghostMarginM=ghostShellMarginM
        s.ghostHeightChangeM=ghostShellHeightChangeM
        s.ghostVerticalOffsetM=ghostShellVerticalOffsetM
        s.ghostGrowthScale=ghostGrowthScale
        s.ghostStretchCurve=ghostStretchCurve
        entry.serial=entry.serial+1;s.serial=entry.serial
        entry.nextSampleAt=tick+1/30
        local p,q=state.pos,state.q
        -- Capture the EXACT native pose used for this worker packet. Atlas'
        -- active state is mutable (and may advance for other vehicles), so a
        -- later draw must not take its latest quaternion as the packet pose.
        if trianglesOn then
          entry.trianglePose={pos={x=p.x,y=p.y,z=p.z},
            q={x=q.x,y=q.y,z=q.z,w=q.w},serial=entry.serial}
        else entry.trianglePose=nil end
        local rx,ry,rz=math3d.quatRotate(q,1,0,0)
        local fx,fy,fz=math3d.quatRotate(q,0,1,0)
        local ux,uy,uz=math3d.quatRotate(q,0,0,1)
        local ok,vel=pcall(getVelocity,v)
        -- The worker needs this angular velocity to calculate contact-point
        -- approach/separation and friction before it computes an impulse.
        local ang=angularEstimate.read(entry.angularState,tick,0.12)
        s.x,s.y,s.z=p.x,p.y,p.z
        s.rx,s.ry,s.rz=rx,ry,rz
        s.fx,s.fy,s.fz=fx,fy,fz
        -- Atlas axes own the box transform, not the native nose direction.
        s.heading=v:getDirectionVector()
        s.ux,s.uy,s.uz=ux,uy,uz
        s.vx,s.vy,s.vz=ok and vel and vel.x/50 or 0,ok and vel and vel.y/50 or 0,ok and vel and vel.z/50 or 0
        s.tx,s.ty,s.tz=ang and ang.x/50 or 0,ang and ang.y/50 or 0,ang and ang.z/50 or 0
        if ang then nativeGuardStats.angularWorkerPoseSamples=nativeGuardStats.angularWorkerPoseSamples+1 end
        s.predictionX,s.predictionY,s.predictionZ,s.predictedMeters=0,0,0,0
        n=n+1;nativeSamples[n]=s
      else
        -- Leave the last sample out of the worker until Atlas can build it.
        entry.sampled=nil;entry.boxes=nil
      end
    end
  end
  for i=n+1,#nativeSamples do nativeSamples[i]=nil end
  local focused=be and be.getPlayerVehicle and be:getPlayerVehicle(0)
  local fid=focused and focused:getID()
  local display=natives[fid]
  -- Atlas V049 retains a legacy global 'activeState' for consumers/debug UI.
  -- Restore its focused-vehicle meaning after sampling all JBeams; per-native
  -- collision sessions retain their independent, already-sampled box poses.
  if display and display.sampled and n>1 then atlas.updatePose(display.vehicle) end
  sampled=display and display.sampled or nativeSamples[1]
  currentId=sampled and sampled.id
  reason=(n>0) and ('ready ('..n..' JBeam vehicles)'..
    (atlas.supportsNativeConsumerBudgetClock and '' or '; ATLAS V051 REQUIRED for native impact-budget refill'))
    or 'no available native JBeam vehicles'
  return n>0 and nativeSamples
end
-- Read-only, current native Atlas box packets. The collision bridge owns pose
-- refresh and per-vehicle lifetime; closure contact consumers must not sample Atlas.
function M.getClosureContactBoxes()
  return nativeSamples
end
function M.onImpulse(id,gen,seq,rows,carrierId)
  local entry=natives[tonumber(id)]
  if not entry or not entry.sampled or entry.sampled.generation~=gen or
     seq<=0 or seq>entry.serial or
     (carrierId and seq<=(entry.lastImpulseByCarrier[carrierId] or 0)) or
     not be or be:getObjectByID(id)~=entry.vehicle then return false end
  if carrierId then entry.lastImpulseByCarrier[carrierId]=seq end
  -- Per-JBeam Atlas sweep sessions prevent receiver-node crossover.
  local boxes=atlas.getBoxes(entry.consumer)
  if not boxes or #boxes~=#entry.sampled.shape then
    local state=atlas.beginContactSample(entry.vehicle,1/30,entry.consumer)
    boxes=state and state.boxes
  end
  if not boxes then return false end
  local px,py,pz,tx,ty,tz=0,0,0,0,0,0
  local ex,ey,ez,etx,ety,etz=0,0,0,0,0,0
  local pushes,equivalents=0,0
  local dx,dy,dz,depenRows=0,0,0,0
  local crushRow,crushBox,crushEnergy
  local recordGuard=atlas.isRecorderCaptureActive and atlas.isRecorderCaptureActive(id)
  local decisions=recordGuard and {} or nil
  -- Read the latest GE vehicle motion once per incoming worker batch, not
  -- the 30 Hz motion snapshot that launched the worker collision query.
  local okv,linear=pcall(getVelocity,entry.vehicle)
  local okp,origin=pcall(getPosition,entry.vehicle)
  if not okv then linear=nil end
  if not okp then origin=nil end
  -- V320: The same Atlas quaternion-derived angular velocity sent to the
  -- worker is the only angular-motion source for GE contact validation.
  -- A missing/stale measurement is unavailable, never silently treated as 0.
  local angular=angularEstimate.read(entry.angularState,tick,0.12)
  if angular then nativeGuardStats.angularEstimatedBatches=nativeGuardStats.angularEstimatedBatches+1
  else nativeGuardStats.angularUnavailableBatches=nativeGuardStats.angularUnavailableBatches+1 end
  for i=1,#rows do
    local r=rows[i];local box=boxes[r[1]]
    if r[28]~=4 then
      pushStats.rejectedPacketRows=pushStats.rejectedPacketRows+1
      if decisions then decisions[i]={action='invalid_contact_packet',nativeHandoffImpulseXYZNs={0,0,0}} end
    elseif entry.serial-seq>2 then
      pushStats.stale=pushStats.stale+1
    elseif box then
      local check=contactGuard.check(r,linear,angular,origin)
      local jx,jy,jz=(check and check.ix or r[2]),
        (check and check.iy or r[3]),(check and check.iz or r[4])
      local action=check and check.action or 'unchecked'
      local g=nativeGuardStats
      if action=='unchecked' then g.unchecked=g.unchecked+1
      elseif action=='delivered' or action=='delivered_without_stale_friction' then
        g.delivered=g.delivered+1
        if action=='delivered_without_stale_friction' then g.staleFrictionRemoved=g.staleFrictionRemoved+1 end
      elseif action=='friction_only_separating' then g.frictionOnly=g.frictionOnly+1
      else g.discarded=g.discarded+1 end
      if check and check.spinWorkIndicator and (jx*jx+jy*jy+jz*jz)>1e-14 then
        g.latestSpinIndicator=check.spinWorkIndicator
        if check.spinWorkIndicator>1e-5 then g.spinAdding=g.spinAdding+1
        elseif check.spinWorkIndicator < -1e-5 then g.spinBraking=g.spinBraking+1 end
      end
      if check and check.nativeNormalSpeedMps then
        g.latestNormalSpeedMps=check.nativeNormalSpeedMps
        g.pointMotionValidated=g.pointMotionValidated+1
      end
      -- Correction-only rows must also reach the native actuator. Reuse the
      -- existing fresh-motion guard; no additional force on separating rows.
      if r[32]>0 and check and
          (action=='delivered' or action=='delivered_without_stale_friction') then
        local a=r[32]
        dx,dy,dz=dx+a*r[8],dy+a*r[9],dz+a*r[10]
        depenRows=depenRows+1
      end
      if crumpleConfig.crumpleEnabled>=.5 and crumpleConfig.crumpleStrength>0 and crumpleConfig.crumpleDepth>0
        and r[34] and r[34]*3.6>=crumpleConfig.crumpleSpeed
        and r[35]>0 and check and (action=='delivered' or action=='delivered_without_stale_friction')
        and jx*r[8]+jy*r[9]+jz*r[10]>1e-7 and (not crushEnergy or r[35]>crushEnergy) then
        crushRow,crushBox,crushEnergy=r,box,r[35]
      end
      local magnitude=math.sqrt(jx*jx+jy*jy+jz*jz)
      if decisions then
        decisions[i]={action=action,nativeNormalSpeedMps=check and check.nativeNormalSpeedMps,
          signedSpinWorkIndicator=check and check.spinWorkIndicator,
          tangentialWorkIndicator=check and check.tangentialWorkIndicator,
          nativeHandoffImpulseXYZNs={jx,jy,jz},validNativeMotion=check and check.nativeNormalSpeedMps~=nil or false}
      end
      if debugEnabled and magnitude<=1e-7 and r[10] then
        if #debugMarks>=16 then table.remove(debugMarks,1) end
        debugMarks[#debugMarks+1]={vehicleId=id,x=r[5],y=r[6],z=r[7],
          solverX=r[22] or r[5],solverY=r[23] or r[6],solverZ=r[24] or r[7],
          speculative=r[19]==1,action=action,expires=debugClock+.65}
      end
      if (magnitude>1e-7 or (r[32]>0 and check and
          (action=='delivered' or action=='delivered_without_stale_friction'))) then
        pushStats.combinedRows=pushStats.combinedRows+1
      end
      if magnitude>1e-7 then
        -- The lever is measured at the native contact point.
        local ax,ay,az=r[29],r[30],r[31]
        local mx,my,mz=ay*jz-az*jy,az*jx-ax*jz,ax*jy-ay*jx
        -- The guard already evaluated the combined vector. A rejected normal
        -- cannot reappear as residual support; split only the accepted part.
        if r[33]>0 and (action=='delivered' or action=='delivered_without_stale_friction') then
          local nx,ny,nz=r[8],r[9],r[10]
          local residual=math.min(r[33],math.max(0,jx*nx+jy*ny+jz*nz))
          local sx,sy,sz=nx*residual,ny*residual,nz*residual
          local stx,sty,stz=ay*sz-az*sy,az*sx-ax*sz,ax*sy-ay*sx
          px,py,pz=px+sx,py+sy,pz+sz
          tx,ty,tz=tx+stx,ty+sty,tz+stz
          jx,jy,jz=jx-sx,jy-sy,jz-sz
          mx,my,mz=mx-stx,my-sty,mz-stz
          if residual>0 then pushes=pushes+1 end
        end
        ex,ey,ez=ex+jx,ey+jy,ez+jz
        etx,ety,etz=etx+mx,ety+my,etz+mz
        if jx*jx+jy*jy+jz*jz>1e-14 then equivalents=equivalents+1 end
        local modeAction='cluster_combined'
        if decisions then decisions[i].action=modeAction end
        if debugEnabled then
          if #debugMarks>=16 then table.remove(debugMarks,1) end
          debugMarks[#debugMarks+1]={vehicleId=id,x=r[5],y=r[6],z=r[7],jx=jx,jy=jy,jz=jz,
            speculative=r[19]==1,solverX=r[22] or r[5],solverY=r[23] or r[6],solverZ=r[24] or r[7],
            action=modeAction,expires=debugClock+.65}
        end
      end
    end
  end
  if crushRow then
    -- One strongest physical witness per batch, one episode until a quiet gap.
    -- Native ownership independently rejects another load while active.
    local last=entry.crumpleLast
    if not last or tick-last>.35 then
      local c=crumpleConfig
      local energy=math.min(25000,crushEnergy*c.crumpleEnergy)
      local depth=math.min(.4,math.sqrt(energy/125000)*c.crumpleDepth)
      if atlas.queueCrumple(entry.vehicle,crushBox,crushRow,energy,depth,c) then
        entry.crumpleLast=tick
        crumpleStats.requests=crumpleStats.requests+1
        crumpleStats.lastEnergyJ=energy;crumpleStats.lastDepthM=depth
      else crumpleStats.noPatch=crumpleStats.noPatch+1;entry.crumpleLast=nil end
    else entry.crumpleLast=tick end
  end
  local source=carrierId or 0
  local wasPushing=entry.pushCarriers and entry.pushCarriers[source]
  if pushes>0 or equivalents>0 or depenRows>0 or wasPushing then
    local depenAccel=math.sqrt(dx*dx+dy*dy+dz*dz)
    -- Multiple SA bodies in one worker may contact the same native cluster.
    -- Cap their net correction separately from physical push acceleration.
    if depenAccel>pushConfig.depenMax then
      local scale=pushConfig.depenMax/depenAccel
      dx,dy,dz=dx*scale,dy*scale,dz*scale
      depenAccel=pushConfig.depenMax
    end
    local hasPush=pushes>0 or depenRows>0
    local mass=entry.sourceMass
    local invMass=30/mass
    local invInertia=invMass/entry.sampled.turnMassFactor*pushConfig.angularScale
    atlas.queueContactAcceleration(entry.vehicle,source,
      {px*invMass+dx,py*invMass+dy,pz*invMass+dz,tx*invInertia,ty*invInertia,tz*invInertia},
      {ex*invMass,ey*invMass,ez*invMass,etx*invInertia,ety*invInertia,etz*invInertia},
      1/30,hasPush,equivalents>0,pushConfig.linearMax,pushConfig.angularMax,
      entry.sampled.propSpeed or 0,entry.sampled.propUpSpeed or 0)
    if not entry.pushCarriers then entry.pushCarriers={} end
    entry.pushCarriers[source]=hasPush or nil
    pushStats.batches=pushStats.batches+1
    pushStats.rows=pushStats.rows+pushes+equivalents
    pushStats.pushRows=pushStats.pushRows+pushes
    pushStats.equivalentRows=pushStats.equivalentRows+equivalents
    pushStats.lastForceN=30*math.sqrt((px+ex)^2+(py+ey)^2+(pz+ez)^2)
    pushStats.lastTorqueNm=30*math.sqrt((tx+etx)^2+(ty+ety)^2+(tz+etz)^2)
    pushStats.peakForceN=math.max(pushStats.peakForceN,pushStats.lastForceN)
    pushStats.depenRows=pushStats.depenRows+depenRows
    pushStats.lastDepenAccel=depenAccel
    pushStats.peakDepenAccel=math.max(pushStats.peakDepenAccel,depenAccel)
    if wasPushing and not hasPush then pushStats.clears=pushStats.clears+1 end
  end
  return pushes>0 or equivalents>0 or depenRows>0,decisions
end
-- A per-blast sustained reaction retains the contacted Atlas box index, not a second collider.
local function nativeSustain(blast,id,entry,state)
  if state.vehicle~=entry.vehicle or not entry.sampled then
    blast.nativeSustain[id]=nil
    return
  end
  local age=blast.age-state.startAge
  local t=math.min(1,age/state.duration)
  local remain=1-t
  local cumulative=(1-state.decay)*t+state.decay*(1-remain*remain*remain)
  local share=cumulative-state.delivered
  if share>0 then
    local boxes=atlas.getBoxes(entry.consumer)
    local pose=entry.sampled
    local shape=pose.shape[state.boxIndex]
    local box=boxes and boxes[state.boxIndex]
    if not shape or not box then
      blast.nativeSustain[id]=nil
      return
    end
    local bx=pose.x+pose.rx*shape[1]+pose.fx*shape[2]+pose.ux*shape[3]
    local by=pose.y+pose.ry*shape[1]+pose.fy*shape[2]+pose.uy*shape[3]
    local bz=pose.z+pose.rz*shape[1]+pose.fz*shape[2]+pose.uz*shape[3]+state.lift
    local impulse=state.total*share
    local nx,ny,nz=state.nx,state.ny,state.nz
    local count=atlas.queueExplosionAtPoint(box,bx,by,bz,nx,ny,nz,
      nx*impulse,ny*impulse,nz*impulse+state.upBias*impulse,
      24,0.065,OWNER,pose.propSpeed and pose.mass or 1000,impulse/(pose.propSpeed and pose.mass or 1000))
    if count>0 then
      atlas.flushImpulses(entry.vehicle,OWNER)
      state.delivered=cumulative
    end
  end
  if t>=1 then blast.nativeSustain[id]=nil end
end
function M.explosionContact(blast)
  if not atlas or (blast.nativeStrength==0 and blast.fireRadius==0) then return end
  for id,pending in pairs(blast.nativeDebrisPending) do
    if blast.age>=pending.at then
      blast.nativeDebrisPending[id]=nil
      local request=debrisRequests[pending.token]
      if request and natives[id] and natives[id].vehicle==pending.vehicle then
        surveyDebris(pending.vehicle,id,pending.token,request.patterns)
      else
        debrisRequests[pending.token]=nil
      end
    end
  end
  for id,entry in pairs(natives) do
    if atlas.supportsDetachedExplosionNodes and blast.nativeStrength>0 and not blast.nativeDetachedHit[id] and entry.sampled then
      local pose=entry.sampled
      local dx,dy,dz=pose.x-blast.x,pose.y-blast.y,pose.z-blast.z
      local reach=blast.maxRadius+1000
      if dx*dx+dy*dy+dz*dz<=reach*reach then
        blast.nativeDetachedHit[id]=true
        local packet={x=blast.x,y=blast.y,z=blast.z,radius=blast.maxRadius,
          impulse=blast.impulse*blast.nativeStrength,falloff=blast.falloff,upBias=blast.upBias,
          prop=pose.propSpeed and {speed=pose.propSpeed,up=pose.propUpSpeed} or nil}
        entry.vehicle:queueLuaCommand('if extensions.atlasSharedVehicle then extensions.atlasSharedVehicle.queueDetachedExplosion('..serialize(packet)..') end')
      end
    end
    local sustain=blast.nativeSustain[id]
    if sustain then
      nativeSustain(blast,id,entry,sustain)
    end
    if (not blast.nativeHit[id] or (blast.fireRadius>0 and not blast.nativeFireHit[id])) and entry.sampled then
      local pose=entry.sampled
      local boxes=atlas.getBoxes(entry.consumer)
      if boxes then
        local best,bestIndex,bestDistance,bx,by,bz=nil,nil,math.huge
        for i=1,#boxes do
          local shape=pose.shape[i]
          if shape then
            local x=pose.x+pose.rx*shape[1]+pose.fx*shape[2]+pose.ux*shape[3]
            local y=pose.y+pose.ry*shape[1]+pose.fy*shape[2]+pose.uy*shape[3]
            local z=pose.z+pose.rz*shape[1]+pose.fz*shape[2]+pose.uz*shape[3]
            local dx,dy,dz=x-blast.x,y-blast.y,z-blast.z
            local length=math.sqrt(dx*dx+dy*dy+dz*dz)
            local radius=math.sqrt(shape[4]^2+shape[5]^2+shape[6]^2)
            local distance=math.max(0,length-radius)
            if distance<bestDistance then
              best,bestIndex,bestDistance,bx,by,bz=boxes[i],i,distance,x,y,z
            end
          end
        end
        if best and bestDistance<=blast.radius and bestDistance<=blast.maxRadius then
          if blast.fireRadius>0 and bestDistance<=blast.fireRadius and not blast.nativeFireHit[id] then
            blast.nativeFireHit[id]=true
            local patterns=parseDebrisPatterns(blast.nativeDebrisPatterns)
            entry.vehicle:queueLuaCommand('extensions.atlasSharedVehicle.igniteExplosion()')
            debrisSerial=debrisSerial+1
            local token=debrisSerial
            debrisRequests[token]={id=id,vehicle=entry.vehicle,x=blast.x,y=blast.y,z=blast.z,patterns=patterns,expires=tick+2}
            blast.nativeDebrisPending[id]={token=token,vehicle=entry.vehicle,at=blast.age+DEBRIS_DELAY}
          end
          if blast.nativeStrength>0 and not blast.nativeHit[id] then
            local dx,dy,dz=bx-blast.x,by-blast.y,bz-blast.z
            local length=math.sqrt(dx*dx+dy*dy+dz*dz)
            if length<0.001 then dx,dy,dz=0,0,1;length=1 end
            local nx,ny,nz=dx/length,dy/length,dz/length
            local impulse=blast.impulse*blast.nativeStrength*(1-bestDistance/blast.maxRadius)^blast.falloff
            local lift=blast.cogBias*0.65
            local count=atlas.queueExplosionAtPoint(best,
              bx,by,bz+lift,nx,ny,nz,
              nx*impulse,ny*impulse,nz*impulse+blast.upBias*impulse,
              24,0.065,OWNER,pose.propSpeed and pose.mass or 1000,impulse/(pose.propSpeed and pose.mass or 1000))
            if count>0 then
              atlas.flushImpulses(entry.vehicle,OWNER)
              blast.nativeHit[id]=true
              if blast.nativeSustainDuration>0 and blast.nativeSustainStrength>0 then
                blast.nativeSustain[id]={vehicle=entry.vehicle,boxIndex=bestIndex,startAge=blast.age,
                  duration=blast.nativeSustainDuration,decay=blast.nativeSustainDecay,
                  total=impulse*blast.nativeSustainStrength,delivered=0,
                  nx=nx,ny=ny,nz=nz,lift=lift,upBias=blast.upBias}
              end
            end
          end
        end
      end
    end
  end
  -- A deleted native vehicle must not keep a shockwave alive.
  for id in pairs(blast.nativeSustain) do
    if not natives[id] then blast.nativeSustain[id]=nil end
  end
end
-- Traffic Debug draws Atlas's true native source (blue) and the directional
-- extents of the ONE worker box array (green). Blue preview is diagnostic.
-- Contact markers come directly from the returned worker packet. This overlay is sampled at GE's last
-- dispatched pose; contact markers come from the returned worker packet.
local function drawNativeDebug(entry,dt,shellOnly,cars,sweepEnabled,sweepMs,sweepScale,sweepCurve)
  local s=entry.sampled
  if not s or not s.shape then return end
  if not debugColors then
    debugColors={box=ColorF(.22,1,.43,.95),predicted=ColorF(1,.83,.12,.95),backdrop=ColorI(0,0,0,230),
      ghostPreview=ColorF(.15,.64,1,.95),contact=ColorF(1,.90,.08,1),
      suppressed=ColorF(.58,.59,.62,1),spinBraking=ColorF(.10,.95,.96,1),spinAdding=ColorF(1,.48,.11,1),
      solverContact=ColorF(1,.55,.15,1),impulse=ColorF(.25,1,.35,1)}
  end
  local hypothetic=previewEnabled and collisionOffsetFor(s,true) or nil
  local nearest,nearestD2=nil,45*45
  if cars and not shellOnly then
    for i=1,#cars do
      local car=cars[i]
      if car.state and car.state.moveSpeed and not car.dormant then
        local p=car.state.pos
        local dx,dy,dz=p.x-s.x,p.y-s.y,p.z-s.z
        local d2=dx*dx+dy*dy+dz*dz
        if d2<nearestD2 then nearest,nearestD2=car,d2 end
      end
    end
  end
  local sweepInfo=nil
  if nearest then
    local v=nearest.state.moveSpeed
    local vx,vy,vz=v.x-s.vx,v.y-s.vy,v.z-s.vz
    local factor=sweepEnabled and envelope.saSweepFactor(vx,vy,vz,sweepMs*0.001,
      sweepScale,sweepCurve) or 0
    local dx,dy,dz=vx*factor,vy*factor,vz*factor
    -- Moving A relative to B is equivalent to sweeping B by -relative motion.
    local rx,ry,rz=-dx,-dy,-dz
    local m=math.sqrt(dx*dx+dy*dy+dz*dz)
    sweepInfo={localX=rx*s.rx+ry*s.ry+rz*s.rz,
      localY=rx*s.fx+ry*s.fy+rz*s.fz,
      localZ=rx*s.ux+ry*s.uy+rz*s.uz,
      meters=m,speedKmh=math.sqrt(vx*vx+vy*vy+vz*vz)*180}
  end
  -- Draw directly from the SAME sampled pose + cold box dimensions sent to
  -- the worker. The GE Atlas cache can already be one frame newer, so it is
  -- intentionally not used here to avoid showing non-authoritative geometry.
  for i=1,#s.shape do
    local b=s.shape[i]
    local function point(lx,ly,lz)
      return vec3(s.x+s.rx*lx+s.fx*ly+s.ux*lz,
        s.y+s.ry*lx+s.fy*ly+s.uy*lz,
        s.z+s.rz*lx+s.fz*ly+s.uz*lz)
    end
    local cx,cy,cz,hx,hy,hz=b[1],b[2],b[3],b[4],b[5],b[6]
    local points={point(cx-hx,cy-hy,cz-hz),point(cx+hx,cy-hy,cz-hz),
      point(cx-hx,cy+hy,cz-hz),point(cx+hx,cy+hy,cz-hz),
      point(cx-hx,cy-hy,cz+hz),point(cx+hx,cy-hy,cz+hz),
      point(cx-hx,cy+hy,cz+hz),point(cx+hx,cy+hy,cz+hz)}
    local function drawWire(dx,dy,dz,color,thickness,ext)
      local corners=points
      if ext then
        local lx,ly,lz=ext.localX,ext.localY,ext.localZ
        local mnx,mxx=math.min(0,lx),math.max(0,lx)
        local mny,mxy=math.min(0,ly),math.max(0,ly)
        local mnz,mxz=math.min(0,lz),math.max(0,lz)
        corners={point(cx-hx+mnx,cy-hy+mny,cz-hz+mnz),point(cx+hx+mxx,cy-hy+mny,cz-hz+mnz),
          point(cx-hx+mnx,cy+hy+mxy,cz-hz+mnz),point(cx+hx+mxx,cy+hy+mxy,cz-hz+mnz),
          point(cx-hx+mnx,cy-hy+mny,cz+hz+mxz),point(cx+hx+mxx,cy-hy+mny,cz+hz+mxz),
          point(cx-hx+mnx,cy+hy+mxy,cz+hz+mxz),point(cx+hx+mxx,cy+hy+mxy,cz+hz+mxz)}
      end
      for k=1,4 do
        local a=(k==1 and 1 or k==2 and 2 or k==3 and 4 or 3)
        local bIdx=(k==1 and 2 or k==2 and 4 or k==3 and 3 or 1)
        local u,v=corners[a],corners[bIdx]
        local w,t=corners[a+4],corners[bIdx+4]
        local function shift(pt) return vec3(pt.x+dx,pt.y+dy,pt.z+dz) end
        debugDrawer:drawLine(shift(u),shift(v),color,thickness)
        debugDrawer:drawLine(shift(w),shift(t),color,thickness)
        debugDrawer:drawLine(shift(u),shift(w),color,thickness)
      end
    end
    if not shellOnly then
      drawWire(0,0,0,debugColors.box,1)
      if sweepInfo and sweepInfo.meters>1e-6 then
        drawWire(0,0,0,debugColors.predicted,2,sweepInfo)
      end
    end
    if hypothetic and hypothetic.meters>1e-6 then
      drawWire(0,0,0,debugColors.ghostPreview,1,hypothetic)
    end
  end
  if not shellOnly then
    local top=0
    for i=1,#s.shape do
      local b=s.shape[i]
      top=math.max(top,b[3]+b[6])
    end
    local msg=' JBEAM #'..entry.id
    if nearest then
    local kind=(nearest._debugManualCar or nearest._debugManualAircraft or
      nearest._debugManualBoat) and 'GELUA' or 'VLUA'
    local name=nearest._debugEntityId or nearest.id
    local recent=false
    for i=1,#debugMarks do
      local mark=debugMarks[i]
      if mark.vehicleId==entry.id and mark.expires>debugClock and
          not mark.speculative and
          mark.action=='cluster_combined' then
        recent=true;break
      end
    end
    msg=string.format(' JBEAM #%s | %s #%s | REL %.1f km/h | SWEEP %.2f m | %s ',
      tostring(entry.id),kind,tostring(name),sweepInfo.speedKmh,
      sweepInfo.meters,recent and 'RECENT JBEAM CONTACT' or 'NO JBEAM CONTACT')
    end
    local assignment=managedAI.status('native',entry.id)
    if assignment then msg=msg..' | '..assignment end
    debugDrawer:drawTextAdvanced(vec3(s.x,s.y,s.z+top+0.75),String(msg),
      debugColors.predicted,true,false,debugColors.backdrop)
  end
  if not shellOnly then
    for i=#debugMarks,1,-1 do
      local m=debugMarks[i]
      if m.expires<debugClock then
        table.remove(debugMarks,i)
      elseif m.vehicleId==entry.id then
        local p=vec3(m.x,m.y,m.z)
        local activeColor=debugColors.contact
        if m.action and (m.action:find('discarded',1,true) or m.action=='atlas_no_receiver_or_budget') then
          activeColor=debugColors.suppressed
        elseif m.spinWorkIndicator and m.spinWorkIndicator < -1e-5 then
          activeColor=debugColors.spinBraking
        elseif m.spinWorkIndicator and m.spinWorkIndicator > 1e-5 then
          activeColor=debugColors.spinAdding
        end
        debugDrawer:drawSphere(p,.085,activeColor)
        -- Color reports PRE-ATLAS angular-impulse tendency, not final JBeam
      -- torque after Atlas structural projection and native force clipping.
      -- When predictive, the actual solver point is ahead of the native
        -- contact; drawing the line exposes the lever-arm compensation.
        if m.speculative then
          local q=vec3(m.solverX,m.solverY,m.solverZ)
          debugDrawer:drawSphere(q,.065,debugColors.solverContact)
          debugDrawer:drawLine(p,q,debugColors.solverContact,1)
        end
        local mag=math.sqrt((m.jx or 0)^2+(m.jy or 0)^2+(m.jz or 0)^2)
        if mag>1e-6 then
          local scale=math.min(2.5,0.16*math.log(1+mag))
          debugDrawer:drawLine(p,vec3(m.x+m.jx/mag*scale,
            m.y+m.jy/mag*scale,m.z+m.jz/mag*scale),debugColors.impulse,3)
        end
      end
    end
  end
end
function M.drawDebug(dt,cars,sweepEnabled,sweepMs,sweepScale,sweepCurve)
  if not (debugEnabled or previewEnabled) or not debugDrawer then return end
  debugClock=debugClock+math.max(0,dt or 0)
  for _,entry in pairs(natives) do
    if not previewEnabled or (sampled and entry.sampled==sampled) then
      drawNativeDebug(entry,dt,previewEnabled,cars,sweepEnabled,sweepMs,sweepScale,sweepCurve)
    end
  end
  if debugEnabled and not previewEnabled then
    for _,row in ipairs(nativeVehicles.list()) do
      local entry=natives[row.id]
      if not entry or not entry.sampled or not entry.sampled.shape then
        local vehicle=be:getObjectByID(row.id)
        if vehicle then
          local p=vehicle:getPosition()
          local assignment=managedAI.status('native',row.id)
          local msg=' JBEAM #'..row.id..(assignment and ' | '..assignment or '')..' '
          debugDrawer:drawTextAdvanced(vec3(p.x,p.y,p.z+2.3),String(msg),ColorF(1,.83,.12,.95),true,false,ColorI(0,0,0,230))
        end
      end
    end
  end
end
function M.onVehicleSwitched()
  -- Camera changes cannot reassign collision owners or cause cold rebuilds.
end
function M.cancelNativeDebrisFire(id)
  for token,request in pairs(debrisRequests) do
    if request.id==id then debrisRequests[token]=nil end
  end
  for i=#scheduledDebrisFires,1,-1 do
    if scheduledDebrisFires[i].id==id then table.remove(scheduledDebrisFires,i) end
  end
end
function M.onVehicleLifecycle(id)
  M.cancelNativeDebrisFire(id)
  releaseNative(id,true)
  -- A burst of worker/audio carrier lifecycle events must not force one
  -- full BeamNG native-vehicle enumeration per carrier at warm-up.
  nextDiscoveryAt=math.min(nextDiscoveryAt,tick+0.05)
end
function M.shutdown()
  debrisRequests={}
  scheduledDebrisFires={}
  previewEnabled=false
  reset()
  if atlas and acquired then atlas.release(OWNER) end
  atlas=nil;math3d=nil;acquired=false
end
return M
