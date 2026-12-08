-- Lightweight wheel-surface continuity, GELua only.
-- Native height queries have no object ID. Anchor the search to the previously
-- reached height and the current wheel position; never promote an overhead
-- tunnel roof into ground solely because a long ray crossed it.
local M={}
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local MAX_TRACK_XY=3.0
local MAX_TRACK_Z=2.0
local WHEEL_QUERY_UP=0.60

local function valid(candidate,start,wheelZ,anchored,last,distance)
  if type(candidate)~='number' or candidate~=candidate or candidate< -1e10 or candidate>start+0.012 then return false end
  if candidate>wheelZ+(anchored and 0.55 or 0.18) then return false end
  -- On steep ramps, a wheel can advance significantly between 10 Hz
  -- samples. The wheel-relative 0.55m ceiling still rejects overhead decks.
  if anchored and abs(candidate-last.z)>0.24+1.55*distance then return false end
  if wheelZ-candidate>1.35 then return false end
  return true
end

-- queryHeight(x,y,absoluteStartZ); queryStatic may be nil, and is only used
-- where a static deck is plausible / the primary query is missing.
function M.sample(history,index,x,y,wheelZ,queryHeight,queryStatic,counters,obs,diag)
  local last=history[index]
  local priorZ=last and last.z
  local anchored=false
  local distance=0
  if last then
    local dx,dy=x-last.x,y-last.y
    distance=sqrt(dx*dx+dy*dy)
    anchored=distance<=MAX_TRACK_XY and abs(wheelZ-last.z)<=MAX_TRACK_Z
  end
  -- A wheel can climb a real ramp, but may not suddenly acquire a ceiling
  -- metres above the surface it has been tracking.
  local rise=anchored and min(1.20,0.15+1.70*distance) or WHEEL_QUERY_UP
  -- Keep the ray above the previous support even if one bad physics step
  -- has already carried the wheel slightly under that surface.
  local start=anchored and (last.z+rise) or (wheelZ+WHEEL_QUERY_UP)
  -- EnvTraffic owns hole-exclusion policy, Terra owns the underlying .ter fact.
  -- Skip a known-rejected primary height without preventing an independent
  -- native static-road fallback inside tunnels and terrain apertures.
  local hole=terraEnvironment.isHole(x,y)
  local h=not hole and queryHeight(x,y,start) or nil
  local primary=h
  local retry=nil
  local staticCandidate=nil
  if obs then obs.sampleCalls=obs.sampleCalls+1;obs.primaryHeightQueries=obs.primaryHeightQueries+1 end
  if counters then counters.heightQueries=counters.heightQueries+1 end
  -- If we started inside a low ceiling/surface, a second query *below* that
  -- ceiling can still recover the drivable deck underneath it. This only
  -- costs another height query when an overhead candidate actually occurs.
  local reachableClimb=anchored and type(h)=='number' and
    h<=wheelZ+.55 and abs(h-last.z)<=.24+1.55*distance
  if type(h)=='number' and h>wheelZ+0.18 and h<1e10 and not reachableClimb then
    if obs then obs.overheadCandidates=obs.overheadCandidates+1 end
    local lowerStart=wheelZ+0.18
    if lowerStart<h-0.025 then
      h=queryHeight(x,y,lowerStart)
      retry=h
      if obs then obs.retryHeightQueries=obs.retryHeightQueries+1 end
      start=lowerStart
      if counters then counters.heightQueries=counters.heightQueries+1 end
    end
  end
  -- A .ter hole invalidates ONLY the terrain-height provider. A verified
  -- independent TSStatic/road surface can still be used through queryStatic.
  local terrainValid=not hole and valid(h,start,wheelZ,anchored,last,distance)
  local source='height'
  if obs and not terrainValid then obs.heightInvalid=obs.heightInvalid+1 end
  if queryStatic and (not terrainValid or (type(h)=='number' and wheelZ-h>0.58) or (last and last.source=='static')) then
    if obs then
      obs.staticQueries=obs.staticQueries+1
      if not terrainValid then obs.staticDueToInvalid=obs.staticDueToInvalid+1
      elseif type(h)=='number' and wheelZ-h>0.58 then obs.staticDueToGap=obs.staticDueToGap+1
      else obs.staticDueToSticky=obs.staticDueToSticky+1 end
    end
    local staticH=queryStatic(x,y,start,2.3,hole)
    staticCandidate=staticH
    if obs then
      if type(staticH)=='number' then obs.staticHits=obs.staticHits+1
      else obs.staticRejected=obs.staticRejected+1 end
    end
    if counters then counters.staticQueries=counters.staticQueries+1 end
    if valid(staticH,start,wheelZ,anchored,last,distance) and (not terrainValid or abs(wheelZ-staticH)<abs(wheelZ-h)-0.10 or (last and last.source=='static' and abs(staticH-last.z)<abs(h-last.z))) then
      h=staticH
      terrainValid=true
      source='static'
    end
  end
  if terrainValid then
    if obs then
      if source=='static' then obs.acceptedStatic=obs.acceptedStatic+1
      else obs.acceptedHeight=obs.acceptedHeight+1 end
      if last and last.source~=source then
        obs.sourceSwitches=obs.sourceSwitches+1
        if source=='static' then obs.sourceToStatic=obs.sourceToStatic+1
        else obs.sourceToHeight=obs.sourceToHeight+1 end
      end
    end
    local record=last or {}
    record.x,record.y,record.z,record.source,record.misses=x,y,h,source,0
    history[index]=record
    if counters then counters.accepted=counters.accepted+1 end
    if diag then diag('ground_query',{probe=index,point={x,y,wheelZ},startZ=start,anchored=anchored,
      historyZ=priorZ,primary=primary,retry=retry,static=staticCandidate,terrainHole=hole,
      acceptedHeight=h,acceptedSource=source,reason='accepted'}) end
    return h,source
  end
  -- Do not keep ghost support across an actual hole/ledge.
  -- No fictional support is returned. Retain the last *proven* layer for
  -- at most two missed samples, solely to permit a real steep surface to be
  -- reacquired after one undershooting height query. Never bridge an actual
  -- ledge/large XY jump with this history.
  if last and anchored and (last.misses or 0)<2 then
    last.misses=(last.misses or 0)+1
  else
    history[index]=nil
  end
  if obs then obs.unsupported=obs.unsupported+1 end
  if counters then counters.rejected=counters.rejected+1 end
  if diag then diag('ground_query',{probe=index,point={x,y,wheelZ},startZ=start,anchored=anchored,
    historyZ=priorZ,primary=primary,retry=retry,static=staticCandidate,terrainHole=hole,
    acceptedHeight=nil,reason=hole and 'terrain_layer_hole' or 'unsupported_or_layer_rejected'}) end
  return nil,nil
end
return M
