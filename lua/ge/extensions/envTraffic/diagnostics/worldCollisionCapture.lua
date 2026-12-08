-- V284: opt-in, one-vehicle forensic capture. No disk work or tracing while off.
-- GE owns static rays; pooled VLUA owns physics. Their timestamps are distinct.
local M={}
local storage=require('envTraffic/config/storage')
local capturing=false
local stopping=false
local stopDelay=0
local seq=0
local t=0
local target=nil
local mode=nil
local data=nil
local n=0
local dropped=0
local session=0
local lastPath,lastError=nil,nil
local LIMIT=65000
local function v3(p,units)
  if not p then return nil end
  local scale=units or 1
  return {p.x*scale,p.y*scale,p.z*scale}
end
function M.pose(s)
  if not s then return nil end
  return {positionM=v3(s.pos),velocityMps=v3(s.moveSpeed,50),angularVelocityRadS=v3(s.turnSpeed,50),
    forward=v3(s.forward),up=v3(s.up),massKg=s.mass,turnMass=s.turnMass,
    physicsTicks=s.ageTicks}
end
function M.active() return capturing and not stopping end
function M.matches(kind,id) return capturing and not stopping and mode==kind and (kind=='manual' or target==id) end
function M.target() return mode,target,session end
-- Filter audio diagnostics to the selected capture target.
function M.audioMatches(source)
  if not capturing or stopping then return false end
  source=tostring(source or '')
  if mode=='manual' then
    return source:sub(1,7)=='manual-' or source=='heli-worker' or source=='plane-worker' or source:sub(1,5)=='heli:' or source:sub(1,10)=='hovercraft:' or source:sub(1,9)=='airplane:'
  end
  if mode=='aircraft' then
    -- Airplane/heli sounds use instance-suffixed source names, unlike the
    -- prior aircraft World Capture mode, which accidentally traced none.
    return source=='manual-airplane'..(target==0 and '' or '_'..tostring(target))
      or source=='manual-helicopter'..(target==0 and '' or '_'..tostring(target))
  end
  if mode=='traffic' then return source=='vlua:'..tostring(target) end
  return false
end
function M.begin(kind,id,meta)
  if capturing then return false,'World capture already active' end
  if kind~='manual' and ((kind~='traffic' and kind~='aircraft') or type(id)~='number') then
    return false,'Select a manual GELua vehicle or traffic car'
  end
  session=session+1
  capturing=true;stopping=false;stopDelay=0;seq=0;t=0;n=0;dropped=0;lastError=nil
  mode=kind;target=id
  data={format='EnvTrafficWorldCollisionCaptureV1',build='V443',session=session,
    startedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ'),kind=kind,carId=id,meta=meta,
    units={position='metres',velocity='m/s',angularVelocity='rad/s',
      internalVelocity='GTA world metres per 1/50 s',solverImpulse='GTA mass * internal velocity',
      correction='metres',timeGE='simulation seconds',timeVLUA='carrier-local seconds'},
    notes={
      'GE sample times and VLUA solver times are independent. Pair by traffic car ID, GE sample sequence and world contact data.',
      'GE static rays return distance, not actual triangle identities or normals; world normal is reconstructed from companion rays.',
      'Rejected probe events explain absence of a collision plane; solver events explain whether a delivered plane actually constrained motion.',
      'V292 adds capture-only terrain_hole_corridor, terrain_height_crosscheck, and terrain_world_hit_crosscheck events comparing native height queries to narrow static rays. These tests do not modify physics or invalidate any surface.',
      'A ray miss is not definitive proof of a hole: castRayStatic may not represent every collision provider and does not expose hit object identity. Calibrate against known solid ground.',
      'V292 retains V290 normal validation and ramp reconstruction; the contact solver is unchanged.',
      'V293 indexes .ter v9 layer maps at level load and excludes layer 255 terrain heights from GE/manual and GE/worker ground support, with static-mesh fallback in those cells. Terrain-hole exclusion is controlled in the Terrain tab.',
      'World capture is a separate opt-in trace and does not change collisions, meshes, StaticShape flags or drawing.',
      'Finite event cap retains earliest events and reports dropped rows; keep problematic captures short.',
      'V441 adds AUDIO collision_sfx_evaluated, collision_sfx_play_requested, collision_sfx_accepted and collision_sfx_rejected rows. play_requested means the emitter API was called, not proof of audible playback.',
      'If a collision has no AUDIO rows, it was filtered before collisionSfx.hit or its source was outside the selected capture target. Inspect collision and delivery events for upstream rejection.',
      'V442 shallow-surface filtering extends to non-TerrainBlock floors. hitObjectClass=unavailable means native static ray did not supply object identity. surfaceClassCandidate is NOT a verified collision target class.',
      'V442 raised-ray verification protects real walls standing at the same height as a floor. Uncertain results preserve wall constraints.',
      'V443 includes manual-airplane/helicopter instance sources in aircraft audio capture mode and records new authored COL hull-ground impact candidates, excluding wheel suspension.'},
    rows={}}
  return true,session
end
function M.tick(dt,realDt)
  if not capturing then return end
  t=t+math.max(0,dt or 0)
  if stopping then
    stopDelay=stopDelay+math.max(0,realDt or dt or 0)
    if stopDelay>=0.4 then M.finish() end
  end
end
function M.record(kind,phase,details)
  if not capturing then return end
  if n>=LIMIT then dropped=dropped+1;return end
  n=n+1;seq=seq+1
  data.rows[n]={seq=seq,tGE=t,vm=kind,phase=phase,details=details}
end
function M.worker(carrierId,carId,token,rows)
  if not capturing or token~=session or mode~='traffic' or carId~=target or type(rows)~='table' then return end
  for i=1,#rows do
    local row=rows[i]
    M.record('VLUA',row[2],{tVLUA=row[1],tick=row[3],values=row[4],carrierId=carrierId})
  end
end
function M.requestStop()
  if not capturing or stopping then return false,'World capture not active' end
  stopping=true;stopDelay=0
  return true,'Finishing pending worker batch'
end
function M.finish(reason)
  if not capturing then return false,'No world capture' end
  capturing=false;stopping=false
  data.stoppedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ')
  data.elapsedGESimSeconds=t
  data.droppedRows=dropped
  local phases,reasons={},{}
  local audio={evaluated=0,playRequested=0,accepted=0,rejected=0,rejectionReasons={}} 
  local peakWallDepth=0
  local minGroundGap=nil
  local sourceCounts={}
  local terrainHoleSummary={corridorSamples=0,usedGroundCrosschecks=0,worldHitCrosschecks=0,
    highHeightWithoutNearbyStatic=0,lowHeightWithoutNearbyStatic=0,
    acceptedPhysicsHeightWithoutNearbyStatic=0,confirmedPhysicsHeightWithStatic=0,
    heightQueryMisses=0,highQueryAboveRoad=0,byCorridorLabel={}}
  for i=1,n do
    local r=data.rows[i]
    phases[r.phase]=(phases[r.phase] or 0)+1
    if r.vm=='AUDIO' then
      if r.phase=='collision_sfx_evaluated' then audio.evaluated=audio.evaluated+1 end
      if r.phase=='collision_sfx_play_requested' then audio.playRequested=audio.playRequested+1 end
      if r.phase=='collision_sfx_accepted' then audio.accepted=audio.accepted+1 end
      if r.phase=='collision_sfx_rejected' then
        audio.rejected=audio.rejected+1
        local why=r.details and r.details.reason or 'unknown'
        audio.rejectionReasons[why]=(audio.rejectionReasons[why] or 0)+1
      end
    end
    sourceCounts[r.vm]=(sourceCounts[r.vm] or 0)+1
    local d=r.details
    if d and d.values then d=d.values end
    if d then
      if r.phase=='terrain_hole_corridor' and d.comparison then
        local c=d.comparison
        terrainHoleSummary.corridorSamples=terrainHoleSummary.corridorSamples+1
        local label=d.label or 'unknown'
        local counts=terrainHoleSummary.byCorridorLabel[label]
        if not counts then counts={total=0,highUnconfirmed=0,lowUnconfirmed=0};terrainHoleSummary.byCorridorLabel[label]=counts end
        counts.total=counts.total+1
        if c.highHeightM and c.highHeightM-c.roadReferenceZ>1.0 then
          terrainHoleSummary.highQueryAboveRoad=terrainHoleSummary.highQueryAboveRoad+1
        end
        if c.highQueryStatus=='no_valid_height' then terrainHoleSummary.heightQueryMisses=terrainHoleSummary.heightQueryMisses+1 end
        if c.highStatic and c.highStatic.status=='height_without_nearby_static_ray' then
          terrainHoleSummary.highHeightWithoutNearbyStatic=terrainHoleSummary.highHeightWithoutNearbyStatic+1
          counts.highUnconfirmed=counts.highUnconfirmed+1
        end
        if c.lowStatic and c.lowStatic.status=='height_without_nearby_static_ray' then
          terrainHoleSummary.lowHeightWithoutNearbyStatic=terrainHoleSummary.lowHeightWithoutNearbyStatic+1
          counts.lowUnconfirmed=counts.lowUnconfirmed+1
        end
      elseif r.phase=='terrain_world_hit_crosscheck' then
        terrainHoleSummary.worldHitCrosschecks=terrainHoleSummary.worldHitCrosschecks+1
      elseif r.phase=='terrain_height_crosscheck' and d.physicalSurface then
        terrainHoleSummary.usedGroundCrosschecks=terrainHoleSummary.usedGroundCrosschecks+1
        local status=d.physicalSurface.status
        if status=='height_without_nearby_static_ray' then
          terrainHoleSummary.acceptedPhysicsHeightWithoutNearbyStatic=terrainHoleSummary.acceptedPhysicsHeightWithoutNearbyStatic+1
        elseif status=='height_matches_static_ray' then
          terrainHoleSummary.confirmedPhysicsHeightWithStatic=terrainHoleSummary.confirmedPhysicsHeightWithStatic+1
        end
      end
      if d.reason then reasons[d.reason]=(reasons[d.reason] or 0)+1 end
      if type(d.depthM)=='number' and d.depthM>peakWallDepth then peakWallDepth=d.depthM end
      if type(d.gapM)=='number' and (not minGroundGap or d.gapM<minGroundGap) then minGroundGap=d.gapM end
      if d.points then
        for j=1,#d.points do
          local p=d.points[j]
          if p and type(p.depthM)=='number' and p.depthM>peakWallDepth then
            peakWallDepth=p.depthM
          end
        end
      end
    end
  end
  data.summary={rows=n,dropped=dropped,reason=reason or 'user_stop',
    eventsByPhase=phases,eventsByVM=sourceCounts,probeReasons=reasons,
    largestRecordedWallPenetrationM=peakWallDepth,
    smallestRecordedGroundGapM=minGroundGap,
    terrainHoleEvidence=terrainHoleSummary,collisionAudio=audio}
  local filename=string.format('envtraffic_world_collision_%s_%s_%03d.json',mode,
    os.date('%Y%m%d_%H%M%S'),session)
  local path=storage.profile(filename)
  local ok,res=pcall(jsonWriteFile,path,data,true)
  data=nil
  if not ok or res==false then lastError=tostring(ok and 'jsonWriteFile returned false' or res);return false,lastError end
  lastPath=path;lastError=nil
  if log then log('I','EnvTrafficWorldCapture','saved '..path) end
  return true,path
end
function M.status()
  return {active=capturing and not stopping,saving=stopping,kind=mode,carId=target,
    rows=n,dropped=dropped,path=lastPath,error=lastError,session=session}
end
return M
