-- V218: Capture-only population admission attribution. No per-frame path when off.
-- Search rejection counts are candidate-level, not unique vehicles or exclusive failures.
local M={}
local enabled=false
local counters,rejections,decisions,contexts,recent={},{},{},{},{}
local RECENT_CAP=32
local latest={}
local samples=0
local totals={active=0,dormant=0,inside=0,target=0,insideTarget=0,waitingPose=0}
local peaks={dormant=0,shortfall=0,waitingPose=0}
local maxSearchMs=0
local totalSearchMs=0
local lastCycleAt=0
local cachedSnapshot=nil
local cachedAt=0
local function increment(row,key)
  row[key]=(row[key] or 0)+1
end
local function shallowCopy(row)
  local out={}
  for k,v in pairs(row) do out[k]=v end
  return out
end
function M.reset()
  counters={searches=0,successes=0,failures=0,candidateAttempts=0,
    activations=0,repositions=0,retirements=0,workerRepositionRejected=0,initialDemand=0,
    initialPlaced=0,initialUnplaced=0,initialPolicyReserve=0}
  rejections={};decisions={};contexts={};recent={}
  latest={};samples=0;lastCycleAt=0
  totals={active=0,dormant=0,inside=0,target=0,insideTarget=0,waitingPose=0}
  peaks={dormant=0,shortfall=0,waitingPose=0}
  maxSearchMs=0;totalSearchMs=0
  cachedSnapshot=nil;cachedAt=0
end
function M.setEnabled(value) enabled=(not not value) end
function M.isEnabled() return enabled end
function M.reject(reason)
  if enabled then increment(rejections,reason or 'unspecified') end
end
function M.decision(reason)
  if enabled then increment(decisions,reason or 'unknown') end
end
function M.initialDemand() if enabled then counters.initialDemand=counters.initialDemand+1 end end
function M.initialOutcome(placed,policyReserve)
  if not enabled then return end
  if placed then counters.initialPlaced=counters.initialPlaced+1
  elseif policyReserve then counters.initialPolicyReserve=counters.initialPolicyReserve+1
  else counters.initialUnplaced=counters.initialUnplaced+1 end
end
function M.markDormant(car,reason,clock)
  car._ambientDormantReason=reason or 'unknown'
  car._ambientDormantSince=clock or 0
  if enabled then
    if reason~='density_reserve' and reason~='initial_no_safe_slot' then
      counters.retirements=counters.retirements+1
      increment(decisions,'retired.'..car._ambientDormantReason)
    end
  end
end
function M.failedDormant(car,reason)
  if not car or not car.dormant then return end
  -- Retain original dormantSince: an unsuccessful refill does not start a new dormancy.
  car._ambientDormantReason=reason or 'refill_failed'
  if enabled then increment(decisions,'dormant_retry.'..car._ambientDormantReason) end
end
function M.markActive(car,reason,wasDormant)
  if enabled then
    if wasDormant then counters.activations=counters.activations+1
    else counters.repositions=counters.repositions+1 end
    increment(decisions,(wasDormant and 'activated.' or 'repositioned.')..tostring(reason or 'unknown'))
  end
  car._ambientDormantReason=nil
  car._ambientDormantSince=nil
end
function M.workerRejected()
  if enabled then counters.workerRepositionRejected=counters.workerRepositionRejected+1 end
end
function M.beginSearch()
  if enabled then return os.clock() end
end
local function recentFailure(kind,reason,carId,attempts,ms)
  if #recent>=RECENT_CAP then table.remove(recent,1) end
  recent[#recent+1]={context=kind,reason=reason,carId=carId,attempts=attempts,ms=ms}
end
function M.endSearch(start,kind,ok,reason,attempts,carId)
  if not enabled or not start then return end
  local ms=math.max(0,(os.clock()-start)*1000)
  counters.searches=counters.searches+1
  counters.candidateAttempts=counters.candidateAttempts+(attempts or 0)
  totalSearchMs=totalSearchMs+ms
  if ms>maxSearchMs then maxSearchMs=ms end
  local context=kind or 'general'
  local group=contexts[context]
  if not group then group={calls=0,success=0,fail=0,totalMs=0,maxMs=0};contexts[context]=group end
  group.calls=group.calls+1;group.totalMs=group.totalMs+ms
  if ms>group.maxMs then group.maxMs=ms end
  if ok then counters.successes=counters.successes+1;group.success=group.success+1
  else
    counters.failures=counters.failures+1;group.fail=group.fail+1
    recentFailure(context,reason or 'no_safe_slot',carId,attempts,ms)
  end
end
-- Called only on low-frequency population management cycles; zero allocations
-- in the physics, draw, pose or worker paths. Dormancy is an actual paused job.
function M.sample(cars,clock,pop)
  if not enabled then return end
  local dormant,active,waitingPose,pausedActive=0,0,0,0
  local reasons={}
  local dormantExamples={}
  for i=1,#cars do
    local car=cars[i]
    if car.dormant then
      dormant=dormant+1
      increment(reasons,car._ambientDormantReason or 'unclassified_reserve')
      if #dormantExamples<12 then
        dormantExamples[#dormantExamples+1]={id=car.id,model=car.vehicleModel or '?',
          reason=car._ambientDormantReason or 'unclassified_reserve',
          seconds=math.max(0,(clock or 0)-(car._ambientDormantSince or 0))}
      end
    else
      active=active+1
      if car._ambientAwaitingPose then waitingPose=waitingPose+1 end
      if car.paused then pausedActive=pausedActive+1 end
    end
  end
  local target=pop and pop.target or 0
  local inside=pop and pop.insideActive or 0
  local insideTarget=pop and pop.insideTarget or 0
  samples=samples+1
  totals.active=totals.active+active;totals.dormant=totals.dormant+dormant
  totals.inside=totals.inside+inside;totals.target=totals.target+target
  totals.insideTarget=totals.insideTarget+insideTarget
  totals.waitingPose=totals.waitingPose+waitingPose
  peaks.dormant=math.max(peaks.dormant,dormant)
  peaks.shortfall=math.max(peaks.shortfall,math.max(0,target-active))
  peaks.waitingPose=math.max(peaks.waitingPose,waitingPose)
  lastCycleAt=clock or 0
  latest={active=active,dormant=dormant,pool=#cars,target=target,
    targetShortfall=math.max(0,target-active),
    insideActive=inside,insideTarget=insideTarget,
    insideShortfall=math.max(0,insideTarget-inside),
    forwardActive=pop and pop.forwardActive or 0,
    forwardTarget=pop and pop.forwardTarget or 0,
    waitingPose=waitingPose,pausedActive=pausedActive,
    dormantReasons=reasons,dormantExamples=dormantExamples,lastSlotFailure=pop and pop.lastSlotFailure or 'none',
    nextInsideDelay=pop and pop.nextInsideDelay or 0,
    nextForwardDelay=pop and pop.nextForwardDelay or 0,
    indexedRoads=pop and pop.roadSegments or 0, -- virtual spawn spans
    indexedGraphEdges=pop and pop.roadIndexedEdges or 0,
    splitGraphEdges=pop and pop.roadSplitEdges or 0,
    roadFilteredPrivate=pop and pop.roadFilteredPrivate or 0,
    roadFilteredDrivability=pop and pop.roadFilteredDrivability or 0,
    roadFilteredWidth=pop and pop.roadFilteredWidth or 0,
    roadFilteredLength=pop and pop.roadFilteredLength or 0,
    roadFilteredRedundant=pop and pop.roadFilteredRedundant or 0,
    roadFilteredParking=pop and pop.roadFilteredParking or 0,
    roadFilteredTerminal=pop and pop.roadFilteredTerminal or 0,
    lastCycleAt=lastCycleAt}
end
function M.snapshot()
  -- Profiler UI can request a snapshot every drawn frame. Cache the bulky
  -- detail tables for half a second instead of allocating them at frame rate.
  local t=os.clock()
  if cachedSnapshot and t-cachedAt<0.5 then return cachedSnapshot end
  local contextsCopy={}
  for k,v in pairs(contexts) do contextsCopy[k]=shallowCopy(v) end
  local recentCopy={}
  for i=1,#recent do recentCopy[i]=shallowCopy(recent[i]) end
  local averages={}
  if samples>0 then
    for k,v in pairs(totals) do averages[k]=v/samples end
  end
  cachedSnapshot={enabled=enabled,samples=samples,latest=latest,averages=averages,
    peaks=shallowCopy(peaks),counters=shallowCopy(counters),
    rejectionCounts=shallowCopy(rejections),managerDecisions=shallowCopy(decisions),
    searchContexts=contextsCopy,recentFailures=recentCopy,
    searchTotalMs=totalSearchMs,searchMaxMs=maxSearchMs,
    searchAvgMs=counters.searches>0 and totalSearchMs/counters.searches or 0,
    note='Candidate rejections count every rejected road sample, not unique cars. Dormant reasons are current job states. Activity averages sample only management cycles while the profiler is on; rejected route work is not the same as a successful spawn.'}
  cachedAt=t
  return cachedSnapshot
end
M.reset()
return M
