-- Helicopter-owned native forest wind and bounded hover-water spray ring.
-- All nodes belong to the same scene-tree vehicle owner as the helicopter mesh.
local M={}
local particleTime=require('envTraffic/presentation/particleTime')
local settings=require('envTraffic/config/heliRotorWashSettings')
local washGeometry=require('envTraffic/presentation/washGeometry')
local groundWash=require('envTraffic/presentation/heliGroundWash')
local terra=require('envTraffic/bridge/terraEnvironment')
local scene=require('envTraffic/presentation/sceneFolders')
local sin,cos,pi,max,min,sqrt,floor=math.sin,math.cos,math.pi,math.max,math.min,math.sqrt,math.floor
-- Move the emitter nodes themselves across the water rather than rotating the
-- native particle jet. Emitted particles remain behind when a node wraps.
local owners={}
local trails={}
local HIGH_SURFACE_OFFSETS={0,2,5,10,15,20,25}
local storage=require('envTraffic/config/storage')
-- Independent, bounded forensic capture. No additional Terra queries are made
-- unless the user starts a recording; native water/ground query outcomes from
-- the real presentation path are captured rather than inferred afterward.
local capture=nil
local lastCapturePath=nil
local lastCaptureError=nil
local SAMPLE_PERIOD=.2
local MAX_SAMPLES=3000
local MAX_NODE_DETAILS=24
local function positionTable(v)
  return v and {x=v.x,y=v.y,z=v.z} or nil
end
local function waterResultSummary(result)
  local out={status=result and result.status or 'nil',reason=result and result.reason,
    matches={},unknown={}}
  for _,listName in ipairs({'matches','unknown'}) do
    for _,v in ipairs((result and result[listName]) or {}) do
      local row={}
      for _,k in ipairs({'status','reason','surfaceZ','depth','objectId','id','name',
        'type','kind','waterType','objectType','source','flowMagnitude','confidence',
        'class','evidence','depthM','material'}) do
        local value=v[k]
        if type(value)=='string' or type(value)=='number' or type(value)=='boolean' then row[k]=value end
      end
      out[listName][#out[listName]+1]=row
    end
  end
  return out
end
local function levelName()
  if type(getMissionFilename)=='function' then
    local ok,value=pcall(getMissionFilename)
    if ok and type(value)=='string' then return value end
  end
  return 'unavailable'
end
local function worldInfo()
  return {mission=levelName(),terra=terra.getStatus(),waterInventory=terra.waterSnapshot(),
    terrainInventory=terra.snapshot()}
end
function M.getCaptureStatus()
  return {recording=capture~=nil,samples=capture and #capture.samples or 0,
    elapsed=capture and (os.clock()-capture.startedClock) or 0,
    lastPath=lastCapturePath,lastError=lastCaptureError,
    maxSamples=MAX_SAMPLES,sampleHz=1/SAMPLE_PERIOD}
end
function M.startCapture()
  if capture then return false,'Rotor-wash capture already running' end
  lastCaptureError=nil
  capture={format='envtraffic_rotor_wash_forensics_v1',build='EnvTraffic V1515',
    startedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ'),startedClock=os.clock(),
    samplePeriodSeconds=SAMPLE_PERIOD,maxSamples=MAX_SAMPLES,
    maxNodeDetailsPerSample=MAX_NODE_DETAILS,
    worldStart=worldInfo(),settingsStart={},samples={},droppedSamples=0,
    settingsChanges={}}
  for k,v in pairs(settings.get()) do capture.settingsStart[k]=v end
  for _,o in pairs(owners) do
    o.captureTimer=0;o.lastWaterResult=nil;o.lastWaterQueryOffset=nil;o.lastWaterSearchProbes=nil
  end
  return true,'Rotor-wash diagnostic recording started'
end
function M.stopCapture(reason)
  if not capture then return false,'No rotor-wash capture running' end
  local session=capture
  capture=nil
  for _,o in pairs(owners) do
    o.lastWaterResult=nil;o.lastWaterSearchProbes=nil;o.lastWaterQueryOffset=nil
  end
  session.endedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ')
  session.elapsedSeconds=os.clock()-session.startedClock
  session.startedClock=nil
  session.stopReason=reason or 'manual'
  session.worldEnd=worldInfo()
  session.settingsEnd={}
  for k,v in pairs(settings.get()) do session.settingsEnd[k]=v end
  local stamp=os.date('%Y%m%d_%H%M%S')
  local path=storage.profile('envtraffic_rotor_wash_'..stamp..'.json')
  if type(jsonWriteFile)~='function' then
    lastCaptureError='jsonWriteFile unavailable'
    return false,lastCaptureError
  end
  local ok,result=pcall(jsonWriteFile,path,session,true)
  if not ok or result==false then
    lastCaptureError=ok and 'jsonWriteFile returned false' or tostring(result)
    log('E','EnvTrafficRotorWashCapture','Save failed: '..lastCaptureError)
    return false,lastCaptureError
  end
  lastCapturePath=path;lastCaptureError=nil
  log('I','EnvTrafficRotorWashCapture','Saved '..#session.samples..' samples: '..path)
  return true,path
end
local function sampleCapture(o,id,p,dt,rotor,intensity,radius,result,surface,altitude,eligible,desired,reason)
  if not capture then return nil end
  o.captureTimer=(o.captureTimer or 0)+(tonumber(dt) or 0)
  if o.captureTimer<SAMPLE_PERIOD then return nil end
  o.captureTimer=o.captureTimer%SAMPLE_PERIOD
  if #capture.samples>=MAX_SAMPLES then
    capture.droppedSamples=capture.droppedSamples+1
    return nil
  end
  local c=settings.get()
  local sample={t=os.clock()-capture.startedClock,helicopterId=tostring(id),
    position=positionTable(p),waterQueryPosition={x=p.x,y=p.y,z=p.z-(o.lastWaterQueryOffset or 25)},
    waterQuery=result and waterResultSummary(result) or nil,
    waterQueryOffsetBelowHelicopter=o.lastWaterQueryOffset,
    waterSearchProbes=o.lastWaterSearchProbes,
    waterQueryAgeSeconds=o.waterTimer and (.12-o.waterTimer) or nil,
    detectedSurfaceZ=surface,altitudeAboveWater=surface and altitude,
    baseRadius=o.radius,influenceRadius=radius,innerRingRadius=radius*.68,
    outerRingRadius=radius*c.outerRadiusScale,
    rotorNormalized=rotor,washResponse=o.washResponse,windIntensity=intensity,
    splashStrength=c.splashStrength,waterSplashesEnabled=c.waterSplashes,
    vegetationEnabled=c.enabled,terrainMaskEnabled=c.terrainMask,
    eligible=eligible==true,desiredEmitters=desired or 0,pooledEmitters=#o.ring,
    suppressionReason=reason,activeEmitters=0,insideSphere=0,outsideSphere=0,
    maskPassed=0,maskBlocked=0,emitterDetails={},
    terraStatus=terra.getStatus(),waterProbeResults={},ringWaterProbes={}}
  -- Capture-only alternative heights: distinguish 'above', 'unverified',
  -- 'below volume', and actual containment. Does not affect presentation.
  for _,offset in ipairs({0,5,10,25,50}) do
    local qz=p.z-offset
    sample.waterProbeResults[#sample.waterProbeResults+1]={z=qz,
      offsetBelowHelicopter=offset,query=waterResultSummary(terra.waterAt(p.x,p.y,qz))}
  end
  -- Four cardinal directions, both inside and outside the influence sphere.
  -- These expose whether a narrow river intersects the moving emitter ring.
  for _,scale in ipairs({.68,c.outerRadiusScale}) do
    for direction=1,4 do
      local a=(direction-1)*pi*.5
      local x,y=p.x+cos(a)*radius*scale,p.y+sin(a)*radius*scale
      sample.ringWaterProbes[#sample.ringWaterProbes+1]={x=x,y=y,
        ring=scale==.68 and 'inner' or 'outer',
        queryZ=p.z-25,query=waterResultSummary(terra.waterAt(x,y,p.z-25))}
    end
  end
  capture.samples[#capture.samples+1]=sample
  return sample
end
local serial=0
-- Rotor wash owns a small gradient of particle datablocks. Each ring node
-- changes tier as it travels outward, so the particles already emitted retain
-- their sizes and continue following their natural ballistic trajectories.
-- Unlike modifying one shared ParticleData every frame, the cost of this
-- approach scales with the small fixed number of size tiers, not node count.
local dataPrefix='EnvTrafficHeliRotorWashV533'
local TIER_COUNT=8
local sprayTiers={}
local sprayNodeData
local baseSizes={.4,.7,.95,1.2}
local appliedInner,appliedOuter,appliedMultiplier
local function createData(class,name,values,arrays)
  local obj=assert(createObject(class),'Cannot create '..class)
  obj.canSave=false
  for key,value in pairs(values) do obj:setField(key,0,tostring(value)) end
  if arrays then
    for key,items in pairs(arrays) do
      for i,value in ipairs(items) do obj:setField(key,i-1,tostring(value)) end
    end
  end
  obj:registerObject(name)
  return obj
end
local function clearData()
  if sprayNodeData then particleTime.untrack(sprayNodeData);sprayNodeData:delete();sprayNodeData=nil end
  for i=1,TIER_COUNT do
    local tier=sprayTiers[i]
    if tier then
      if tier.emitter then tier.emitter:delete() end
      if tier.particle then tier.particle:delete() end
      sprayTiers[i]=nil
    end
  end
  appliedInner,appliedOuter,appliedMultiplier=nil,nil,nil
end
local function updateSizes(inner,outer,multiplier)
  if appliedInner==inner and appliedOuter==outer and appliedMultiplier==multiplier then return end
  if not sprayTiers[1] then return end
  for i=1,TIER_COUNT do
    local tier=sprayTiers[i]
    local fraction=(i-1)/(TIER_COUNT-1)
    local size=multiplier*(inner+(outer-inner)*fraction)
    for j,value in ipairs(baseSizes) do
      tier.particle:setField('sizes',j-1,tostring(value*size))
    end
    if tier.particle.reload then
      local ok,err=pcall(tier.particle.reload,tier.particle)
      if not ok or err==false then
        log('W','EnvTrafficHeliRotorWash','Particle size reload failed for tier '..i..': '..tostring(err))
      end
    end
  end
  appliedInner,appliedOuter,appliedMultiplier=inner,outer,multiplier
end
local function prepareData()
  if sprayNodeData then return true end
  local ok,err=pcall(function()
    for i=1,TIER_COUNT do
      -- Store the partial tier before creating its resources so a failed
      -- registration is cleaned up with the other successfully built tiers.
      local tier={}
      sprayTiers[i]=tier
      local particleName=dataPrefix..'Particle'..i
      tier.particle=createData('ParticleData',particleName,{
        textureName='art/shapes/particles/sea_splash2.dds',
        animTexName='art/shapes/particles/sea_splash2.dds',
        dragCoefficient=1.15,gravityCoefficient=.85,inheritedVelFactor=.1,
        lifetimeMS=300,lifetimeVarianceMS=100,spinRandomMin=-708,
        spinRandomMax=833,useInvAlpha='1',
      },{colors={'1 1 1 0','1 1 1 0.47','1 1 1 0.30','1 1 1 0'},
        sizes=baseSizes,times={0,.3,.7,1}})
      tier.emitter=createData('ParticleEmitterData',dataPrefix..'Emitter'..i,{
        particles=particleName,ejectionPeriodMS=125,periodVarianceMS=18,
        ejectionVelocity=3.8,velocityVariance=1.1,ejectionOffset=.12,
        thetaMin=0,thetaMax=25,phiVariance=360,blendStyle='NORMAL',
      })
    end
    sprayNodeData=createData('ParticleEmitterNodeData',dataPrefix..'NodeData',{timeMultiple=1})
    particleTime.track(sprayNodeData)
  end)
  if not ok then clearData();return false,tostring(err) end
  local c=settings.get()
  updateSizes(c.innerParticleSize,c.outerParticleSize,c.particleSize)
  return true
end
local function field(obj,key,value) obj:setField(key,0,tostring(value)) end
local function destroy(o)
  if not o then return end
  if o.wind then o.wind:delete() end
  for i=1,#o.ring do local n=o.ring[i];n:setActive(false);n:delete() end
end
function M.destroy()
  if capture then M.stopCapture('mission_end_or_unload') end
  for id in pairs(owners) do M.release(id) end
  for id in pairs(trails) do M.releaseTrail(id) end
  clearData()
  groundWash.destroy()
end
function M.release(id)
  groundWash.release(id)
  local o=owners[id]
  if not o then return end
  owners[id]=nil
  destroy(o)
end
local function makeNode(o,tag,i)
  local node=assert(createObject('ParticleEmitterNode'),'Rotor-water particle node unavailable')
  local ok,err=pcall(function()
    node.canSave=false
    field(node,'dataBlock',dataPrefix..'NodeData')
    field(node,'emitter',dataPrefix..'Emitter1')
    field(node,'velocity',1)
    field(node,'active','0')
    node:registerObject(tag..'Water'..i)
    node:setEmitterDataBlock(sprayTiers[1].emitter)
    node:setActive(false)
    scene.add(o.visual.owner,'RotorWash',node,'WaterRing')
  end)
  if not ok then node:delete();error(err) end
  return node
end
-- Recreate the requested ring as an owned scene-tree resource. Build new nodes
-- first, leaving the old ring intact if allocation or registration fails.
local function rebuild(o,count)
  local nodes={}
  local tag='EnvTrafficHeliRotorWash'..o.serial..'Rebuild'..(o.rebuildSerial+1)
  local ok,err=pcall(function()
    for i=1,count do nodes[i]=makeNode(o,tag,i) end
  end)
  if not ok then
    for i=1,#nodes do nodes[i]:setActive(false);nodes[i]:delete() end
    return false,tostring(err)
  end
  for i=1,#o.ring do o.ring[i]:setActive(false);o.ring[i]:delete() end
  o.ring=nodes
  o.rebuildSerial=o.rebuildSerial+1
  o.active=false
  o.activeNodes=0
  o.travelDistance=0
  o.nodeTiers={}
  o.nodeVisible={}
  o.maskRows={}
  o.maskCells=0
  return true
end
function M.counts()
  local helicopters,pooled,active=0,0,0
  for _,o in pairs(owners) do
    helicopters=helicopters+1
    pooled=pooled+#o.ring
    active=active+o.activeNodes
  end
  return helicopters,pooled,active
end
function M.rebuildAll(count)
  count=tonumber(count)
  if not count or count~=count or count<0 or count%1~=0 or count==math.huge then
    return false,'Emitter count must be a nonnegative whole number'
  end
  local oldCount=settings.get().emitterCount
  -- Resize currently spawned helicopter groups without respawning the craft.
  for id,o in pairs(owners) do
    local ok,err=rebuild(o,count)
    if not ok then
      for _,other in pairs(owners) do
        if #other.ring~=oldCount then rebuild(other,oldCount) end
      end
      return false,'Helicopter '..tostring(id)..': '..tostring(err)
    end
  end
  local ok,err=settings.set('emitterCount',count)
  if not ok then
    for _,o in pairs(owners) do rebuild(o,oldCount) end
    return false,err
  end
  return true
end
function M.prepare(id,visual,width,length)
  M.release(id)
  if not (visual and visual.owner) then return false,'Helicopter scene owner is unavailable' end
  local resourcesOK,resourcesWhy=prepareData()
  if not resourcesOK then return false,resourcesWhy end
  serial=serial+1
  local tag='EnvTrafficHeliRotorWash'..serial
  local o={ring={},radius=max(2,sqrt(width*width+length*length)*.55),
    active=false,water=nil,waterTimer=0,surface=nil,wind=nil,visual=visual,activeNodes=0,
    serial=serial,rebuildSerial=0,travelDistance=0,nodeTiers={},nodeVisible={},
    maskRows={},maskCells=0,
    washResponse=0,windStrength=-1,windRadius=-1,captureTimer=0,lastWaterResult=nil,
    lastKnownSurface=nil,lastKnownWaterX=nil,lastKnownWaterY=nil,
    lastWaterQueryOffset=nil,lastWaterSearchProbes=nil}
  owners[id]=o
  local ok,err=pcall(function()
    local wind=assert(createObject('ForestWindEmitter'),'ForestWindEmitter unavailable')
    wind.canSave=false
    field(wind,'radialEmitter','1')
    field(wind,'radius',o.radius)
    field(wind,'strength',0)
    field(wind,'windEnabled','0')
    wind:registerObject(tag..'Wind')
    scene.add(visual.owner,'RotorWash',wind,'VegetationWind')
    o.wind=wind
    local count=settings.get().emitterCount
    for i=1,count do o.ring[i]=makeNode(o,tag,i) end
  end)
  if not ok then M.release(id);return false,tostring(err) end
  local groundOK,groundReason=groundWash.prepare(id,visual,o.radius)
  if not groundOK then log('W','EnvTrafficHeliRotorWash','Ground wash: '..tostring(groundReason)) end
  return true
end
-- The water volume can extend underneath dry terrain.  Query Terra's native
-- solid-surface height at each spray location, not only at the helicopter's
-- center.  Cache by 1m XY cell: static terrain cannot change during a mission,
-- and moving hundreds of particle nodes should not require hundreds of native
-- ground queries every render frame.  Rebuilds and vehicle despawns own/reset
-- the cache; it is never kept across maps.  A bounded cache also protects long
-- flights and high-count performance experiments from unbounded memory growth.
local MAX_MASK_CELLS=4096
local function waterExposed(o,x,y,surface,queryTop)
  local cx,cy=floor(x),floor(y)
  local row=o.maskRows[cx]
  if row then
    local cached=row[cy]
    if cached then
      -- An earlier frame can have sampled a different water elevation.
      if math.abs(cached.surface-surface)<.25 then return cached.exposed,cached.ground end
    end
  end
  local ground=terra.getSurfaceHeightBelow(x,y,queryTop)
  -- A terrain/road surface above the water obscures the water plane.  A
  -- missing result is not evidence of land, so keep existing spray behavior.
  local exposed=not ground or ground<=surface+.22
  if o.maskCells>=MAX_MASK_CELLS then
    o.maskRows={};o.maskCells=0;row=nil
  end
  if not row then row={};o.maskRows[cx]=row end
  if row[cy]==nil then o.maskCells=o.maskCells+1 end
  row[cy]={surface=surface,exposed=exposed,ground=ground}
  return exposed,ground
end
local function stopWater(o)
  if not o.active then return end
  o.active=false
  for i=1,#o.ring do
    if o.nodeVisible[i] then o.ring[i]:setActive(false);o.nodeVisible[i]=false end
  end
  o.activeNodes=0
end
-- Hovercraft share particle datablocks, not the helicopter wind/ring or
-- terrain search. Eight water and four dust nodes around the four support anchors.
function M.prepareTrail(id,visual)
  M.releaseTrail(id)
  local groundOK,groundWhy=groundWash.prepareTrail(id,visual)
  local o={visual=visual,ring={},nodeTiers={},nodeVisible={},active=false,
    activeNodes=0,rows={{},{},{},{}}}
  trails[id]=o
  local ok,err=prepareData()
  if ok then
    serial=serial+1
    local tag='EnvTrafficHovercraftTrail'..serial
    ok,err=pcall(function()
      for i=1,8 do o.ring[i]=makeNode(o,tag,i) end
    end)
    if not ok then
      destroy(o)
      o.ring={}
    end
  end
  return ok and groundOK,err or groundWhy
end
function M.suspendTrail(id)
  local o=trails[id]
  if o then stopWater(o) end
  groundWash.suspend(id)
end
function M.releaseTrail(id)
  local o=trails[id]
  if o then destroy(o);trails[id]=nil end
  groundWash.release(id)
end

local dustKind={[2]='hover_dust',[3]='hover_dirt',[4]='hover_sand',[6]='hover_dirt'}
local function fillTrailRow(row,index,landing,contacts,materials,p,vx,vy,tiltSin,tiltCos)
  row.water,row.dust=false,nil
  local c,k=landing[index],contacts[index]
  if not c.hit or k.fraction>=1 then return end
  local point=c.point
  -- Expand the sampled support footprint outward by 35%; retain sampled height.
  row.x,row.y,row.z=p.x+(point.x-p.x)*1.35,p.y+(point.y-p.y)*1.35,point.z
  if k.waterSupport then row.water=true
  else
    local m=materials[index]
    row.dust=dustKind[m.id]
    if m.id==3 then
      if row.paint~=m.paintName then
        row.paint=m.paintName
        row.dirtKind=m.paintName and m.paintName:lower():find('dust',1,true) and 'hover_dust' or 'hover_dirt'
      end
      row.dust=row.dirtKind or 'hover_dirt'
    end
  end
  if not row.water and not row.dust then return end
  -- Outward cushion flow, biased against actual travel. No new surface probes.
  local dx,dy=point.x-p.x,point.y-p.y
  local length=sqrt(dx*dx+dy*dy)
  if length>0 then dx,dy=dx/length,dy/length end
  dx,dy=dx-vx*.35,dy-vy*.35
  local norm=sqrt(dx*dx+dy*dy)
  local scale=norm>0 and tiltSin/norm or 0
  row.qx,row.qy,row.qw=-dy*scale,dx*scale,norm>0 and tiltCos or 1
end
-- Each extra water node sits between two verified wet support points.
local edgeA,edgeB={1,1,2,3},{2,3,4,4}
function M.presentTrail(id,pose,dt,landing,contacts,materials)
  local o=trails[id]
  if not o then return end
  if dt<=0 or pose.waterDisabled then M.suspendTrail(id);return end
  local v,p=pose.vel,pose.pos
  local speed=sqrt(v.x*v.x+v.y*v.y)
  if speed<=1.5 then M.suspendTrail(id);return end
  local power=min(1,(speed-1.5)/18.5)
  local rows=o.rows
  local vx,vy=v.x/speed,v.y/speed
  local tilt=.45+.15*power
  local tiltSin,tiltCos=sin(tilt),cos(tilt)
  for i=1,4 do fillTrailRow(rows[i],i,landing,contacts,materials,p,vx,vy,tiltSin,tiltCos) end
  groundWash.presentTrail(id,pose,rows,power)
  local c=settings.get()
  if #o.ring==0 or not c.enabled or not c.waterSplashes or c.strength<=0 or c.splashStrength<=0 then stopWater(o);return end
  if not groundWash.withinCameraDistance(p,130) then stopWater(o);return end
  if not (rows[1].water or rows[2].water or rows[3].water or rows[4].water) then stopWater(o);return end
  updateSizes(c.innerParticleSize,c.outerParticleSize,c.particleSize)
  local strength=power*min(1,c.strength*c.splashStrength/settings.fullSprayReference)
  local tier=min(8,3+floor(strength*5))
  local active=0
  for i,node in ipairs(o.ring) do
    local a,b
    if i<=4 then a=rows[i];b=a else a=rows[edgeA[i-4]];b=rows[edgeB[i-4]] end
    if a.water and b.water and (i<=4 or strength>=.35) then
      if o.nodeTiers[i]~=tier then
        node:setEmitterDataBlock(sprayTiers[tier].emitter);o.nodeTiers[i]=tier
      end
      -- Average the adjacent contact positions, not their quaternion. Aim
      -- the jet out from the hull center with the same travel bias.
      local x,y,z=(a.x+b.x)*.5,(a.y+b.y)*.5,(a.z+b.z)*.5
      if i<=4 then
        node:setPosRot(x,y,z+.055,a.qx,a.qy,0,a.qw)
      else
      local dx,dy=x-p.x,y-p.y
      local len=sqrt(dx*dx+dy*dy)
      if len>0 then dx,dy=dx/len,dy/len end
      dx,dy=dx-vx*.35,dy-vy*.35
      len=sqrt(dx*dx+dy*dy)
      local scale=len>0 and tiltSin/len or 0
      node:setPosRot(x,y,z+.055,-dy*scale,dx*scale,0,len>0 and tiltCos or 1)
      end
      if not o.nodeVisible[i] then node:setActive(true);o.nodeVisible[i]=true end
      active=active+1
    elseif o.nodeVisible[i] then node:setActive(false);o.nodeVisible[i]=false end
  end
  o.active=active>0;o.activeNodes=active
end

function M.suspend(id)
  groundWash.suspend(id)
  local o=owners[id]
  if not o then return end
  o.washResponse=0
  o.waterTimer=0
  stopWater(o)
  if o.wind and o.windStrength~=-1 then
    field(o.wind,'windEnabled','0')
    o.windStrength=-1
  end
end
local paused=false
function M.setPaused(value)
  if value==paused then return end
  paused=value
  if not value then return end
  groundWash.setPaused(value)
  for _,o in pairs(trails) do stopWater(o) end
  for _,o in pairs(owners) do
    stopWater(o)
    if o.wind then
      field(o.wind,'windEnabled','0')
      o.windStrength=-1
    end
  end
end
local function advanceResponse(current,rotor,dt,c)
  local target=max(0,min(1,(rotor*100-c.minRotorPct)/(c.fullRotorPct-c.minRotorPct)))^c.responseExponent
  -- Durations describe a full 0-to-1 or 1-to-0 linear slew in simulation seconds.
  if target>current and c.buildupS>0 then return min(target,current+dt/c.buildupS) end
  if target<current and c.decayS>0 then return max(target,current-dt/c.decayS) end
  return target
end
function M.present(id,pose,dt,rotorRPM,nx,ny,nz)
  local o=owners[id]
  if not o or not pose then return end
  if dt<=0 then M.setPaused(true);return end
  local c=settings.get()
  updateSizes(c.innerParticleSize,c.outerParticleSize,c.particleSize)
  local radius=o.radius*c.radiusScale
  local rotor=max(0,min(1,tonumber(rotorRPM) or 0))
  local response=advanceResponse(o.washResponse,rotor,dt,c)
  o.washResponse=response
  local p=pose.pos
  if nx==nil then nx,ny,nz=-pose.up.x,-pose.up.y,-pose.up.z end
  local downward=max(0,-nz)
  response=response*downward
  local intensity=c.enabled and response*c.strength or 0
  local sprayPower=c.enabled and c.waterSplashes and response*min(1,c.strength*c.splashStrength/settings.fullSprayReference) or 0
  local canSpray=#o.ring*sprayPower>=.5
  local windStrength=intensity*1.75
  local z=p.z-0.35
  local w=o.wind
  if w then
    if o.windRadius~=radius then field(w,'radius',radius);o.windRadius=radius end
    if o.windStrength~=windStrength then
      field(w,'strength',windStrength)
      field(w,'windEnabled',windStrength>0.02 and '1' or '0')
      o.windStrength=windStrength
    end
    w:setPosition(vec3(p.x,p.y,z))
  end
  -- Water discovery is not a fixed-depth volume test. Shallow rivers can be
  -- missed by a probe 25m down, even though a near-surface probe succeeds.
  -- A successful previous surface offers the cheapest first probe as we move;
  -- a bounded height sweep is the fallback on the first encounter or when the
  -- craft crosses into another water object. Nothing is accepted on a stale
  -- cached height alone: each successful result must be verified by Terra.
  if not canSpray and not capture then
    o.surface=nil
    o.waterTimer=0
    o.higherWaterScanTimer=0
  else
    o.higherWaterScanTimer=(o.higherWaterScanTimer or 0)-dt
    o.waterTimer=o.waterTimer-dt
  end
  if (canSpray or capture) and o.waterTimer<=0 then
    o.waterTimer=.12
    o.surface=nil
    local foundResult,foundOffset
    local probes=capture and {} or nil
    local function probe(qz)
      local result=probes and terra.waterAt(p.x,p.y,qz) or nil
      local ceiling=p.z+radius*1.8
      local highest=not result and terra.waterSurfaceAt(p.x,p.y,qz) or nil
      -- If a higher water plane is outside the wash altitude, a lower
      -- valid surface must still be considered. That rare case uses the
      -- detailed query rather than changing the original selection rule.
      if result or (highest and highest>ceiling) then
        result=result or terra.waterAt(p.x,p.y,qz)
        highest=nil
        for _,item in ipairs(result.matches or {}) do
          if (item.status=='submerged' or item.status=='submerged_approx') and
            type(item.surfaceZ)=='number' and item.surfaceZ<=ceiling then
            highest=highest and max(highest,item.surfaceZ) or item.surfaceZ
          end
        end
      end
      if probes then
        probes[#probes+1]={z=qz,offsetBelowHelicopter=p.z-qz,
          result=waterResultSummary(result),acceptedSurfaceZ=highest}
      end
      if highest then
        o.surface=highest
        foundResult=result
        foundOffset=p.z-qz
        return true
      end
      return false
    end
    local remembered=o.lastKnownSurface
    local sameArea=remembered and o.lastKnownWaterX and o.lastKnownWaterY
      and (p.x-o.lastKnownWaterX)^2+(p.y-o.lastKnownWaterY)^2<35*35
    -- A previously found WaterPlane may sit below a River. A cached hit is
    -- not proof that no higher surface exists. Rescan from ABOVE the cached
    -- surface on acquisition and periodically during tracking. The first
    -- valid near-to-far probe wins, so an upper River precedes an underground
    -- Ocean. Cached revalidation stays cheap between upper-surface scans.
    local scanHigher=not sameArea or o.higherWaterScanTimer<=0
    local found=false
    if not scanHigher then
      found=probe(min(p.z,remembered-.35))
      if not found then scanHigher=true end
    end
    if scanHigher then
      -- Preserve the successful shallow-river probes from V538. Search
      -- top-down rather than accepting a deeper cached WaterPlane first.
      for i=1,#HIGH_SURFACE_OFFSETS do
        if probe(p.z-HIGH_SURFACE_OFFSETS[i]) then found=true;break end
      end
      if not found then
        local maximum=min(70,max(25,radius*1.8+5))
        for offset=30,maximum,5 do
          if probe(p.z-offset) then found=true;break end
        end
      end
      o.higherWaterScanTimer=.6
    end
    -- Failed searches are throttled; successful water tracking retains the
    -- original responsive cadence. This avoids running a multi-height search
    -- eight times per second while flying over dry land.
    o.waterTimer=found and .12 or .35
    o.waterQueryInterval=o.waterTimer
    if found then
      o.lastKnownSurface=o.surface
      o.lastKnownWaterX,o.lastKnownWaterY=p.x,p.y
    else
      o.lastKnownSurface=nil
      o.lastKnownWaterX,o.lastKnownWaterY=nil,nil
    end
    -- Record diagnostics only while profiling. No profiling tables or
    -- additional forensic water queries are created during normal play.
    if capture then
      o.lastWaterResult=foundResult
      o.lastWaterQueryOffset=foundOffset
      o.lastWaterSearchProbes=probes
    end
  end
  local surface=o.surface
  local altitude=surface and p.z-surface or 1000
  -- A surface above the source is not downstream of downward wash.
  local eligible=canSpray and surface and altitude>0 and altitude<radius*1.8
  local sample
  if capture then
    local sampleReason=not c.enabled and 'vegetation_disabled' or
      not c.waterSplashes and 'water_splashes_disabled' or
      not surface and 'no_accepted_water_surface' or
      altitude>=radius*1.8 and 'above_altitude_limit' or
      not canSpray and 'wash_or_splash_density_low' or nil
    sample=sampleCapture(o,id,p,dt,rotor,intensity,radius,o.lastWaterResult,
      surface,altitude,eligible,0,sampleReason)
  end
  if not eligible then
    stopWater(o)
  else
    local sprayScale=max(0,min(1,(radius*1.8-altitude)/max(1,radius*1.8)))
    local count=#o.ring
    local desired=min(count,math.floor(count*sprayScale*sprayPower+.5))
    if sample then sample.desiredEmitters=desired end
    if desired<1 then
      if sample then sample.suppressionReason='emitter_count_rounded_to_zero' end
      stopWater(o)
    else
      o.active=true
      local actualActive=0
      -- Inner ring stays within the existing influence sphere. The outer ring
      -- is independently adjustable and can extend beyond that sphere.
      local innerRadius=radius*.68
      local outerRadius=radius*c.outerRadiusScale
      local span=outerRadius-innerRadius
      local reach=radius*(1.8+c.outerRadiusScale)
      local ox,oy=washGeometry.offset(altitude,nx,ny,nz,reach)
      -- One accumulated distance shared by all nodes avoids per-node timer
      -- state. Distinct offsets stagger the visible travel paths.
      o.travelDistance=o.travelDistance+max(0,tonumber(dt) or 0)*c.travelSpeed
      if o.travelDistance>=span then o.travelDistance=o.travelDistance%span end
      local phase=o.travelDistance/span
      for i=1,count do
        local node=o.ring[i]
        if i<=desired then
          local a=(i-1)*2*pi/desired
          local dx,dy=cos(a),sin(a)
          local progress=(phase+(i-1)*.618033988749895)%1
          local distance=innerRadius+span*progress
          -- Switch to a larger particle variant as this node travels outward.
          -- Each previously spawned particle keeps its original size; no
          -- shared datablock is continuously rewritten during presentation.
          local tierIndex=min(TIER_COUNT,1+math.floor(progress*TIER_COUNT))
          if o.nodeTiers[i]~=tierIndex then
            node:setEmitterDataBlock(sprayTiers[tierIndex].emitter)
            o.nodeTiers[i]=tierIndex
          end
          -- Check the actual moving node, since a water plane can continue
          -- underneath dry shorelines and hills.  This masks only rotor-wash
          -- spray; underwater helicopter rotor continuity stays unchanged.
          local sx,sy=p.x+ox+dx*distance,p.y+oy+dy*distance
          local visibleWater,groundHeight=not c.terrainMask,nil
          if not washGeometry.contains(sx-p.x,sy-p.y,-altitude,nx,ny,nz,radius,reach) then
            visibleWater=false
          elseif c.terrainMask then
            visibleWater,groundHeight=waterExposed(o,sx,sy,surface,surface+max(70,radius*5))
          end
          if sample then
            if distance<=radius then sample.insideSphere=sample.insideSphere+1
            else sample.outsideSphere=sample.outsideSphere+1 end
            if visibleWater then sample.maskPassed=sample.maskPassed+1
            else sample.maskBlocked=sample.maskBlocked+1 end
            if #sample.emitterDetails<MAX_NODE_DETAILS then
              sample.emitterDetails[#sample.emitterDetails+1]={index=i,
                x=sx,y=sy,z=surface+.055,radialDistance=distance,
                insideSphere=distance<=radius,progress=progress,tier=tierIndex,
                allowed=visibleWater,terrainHeight=groundHeight,
                waterSurfaceZ=surface}
            end
          end
          if visibleWater then
            -- Position before reactivating so an emitter coming off land
            -- cannot emit a burst at its previous dry location.
            node:setPosRot(sx,sy,surface+.055,0,0,0,1)
            if not o.nodeVisible[i] then
              node:setActive(true)
              o.nodeVisible[i]=true
            end
            actualActive=actualActive+1
          elseif o.nodeVisible[i] then
            node:setActive(false)
            o.nodeVisible[i]=false
          end
        elseif o.nodeVisible[i] then
          node:setActive(false)
          o.nodeVisible[i]=false
        end
      end
      o.activeNodes=actualActive
      if sample then sample.activeEmitters=actualActive end
    end
  end
  groundWash.present(id,pose,dt,response,nx,ny,nz)
  if c.showSphere and debugDrawer then
    -- Visualize the influence radius; no persistent debug meshes required.
    debugDrawer:drawSphere(vec3(p.x,p.y,z),radius,ColorF(.2,.7,1,.2))
  end
end
return M
