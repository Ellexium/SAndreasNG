-- EnvTraffic V029AA - bounded timing, heap timeline and optional allocation attribution.
--
-- Measures named traffic sections with HighPerfTimer when available and can
-- also track Lua heap deltas. Profiling can be disabled entirely from the UI.

local M = {}
local spawnTrace = require("envTraffic/diagnostics/spawnTrace")

local enabled = false
local trackGC = false
local clock = (type(HighPerfTimer)=="function") and HighPerfTimer() or nil
local stats = {}
local resetTime = 0
local lastExportPath = nil
local lastExportError = nil

-- Fixed-size rings. Records are reused; no per-frame event/table allocations
-- after their slots have been filled. They are observational only.
local FRAME_CAP=7200        -- max 60 s at 120 fps
local EVENT_CAP=512
local QUANTILE_CAP=1024     -- recent timing samples per scope, not all-time
local FRAME_WINDOW=60
local frames,events={},{}
local frameIndex,frameCount,eventIndex,eventCount=0,0,0,0
local frameSamplesTotal,eventSamplesTotal=0,0
local prevFrameClock,prevHeapKB=nil,nil
local prevBody,prevWheel,prevClaims,prevReleases,prevWakes,prevSleeps=nil,nil,nil,nil,nil,nil
local prevMaterialTransitions=nil
local frameCost={update=0,bridge=0,render=0,dynamic=0,
  glow=0,pose=0,body=0,wheels=0,spots=0,carVisual=0}
local peakFrameDeltaMs=0
local peakHeapDropKB=0
local heapDropEvents=0
local frameHitches=0
local slowScopes=0
local gcAvailable=nil
local quantilesLastAt=-1
-- These deltas are sampled around GELua handler entry/exit. The before-entry
-- interval includes EVERY other GELua operation, not just incoming Lua parsing.
local poseIngress={calls=0,betweenPositiveKB=0,betweenNegativeKB=0,
  insidePositiveKB=0,insideNegativeKB=0}
-- V221 visual breakdown: aggregate stage timings per presentation callback.
-- No per-car arrays, sorting, or per-car profiler.add calls. Child stages of
-- poseSmoothing are informative ONLY, never part of the additive total.
local visualStageNames={'earlyGate','glow','lodRules','visibility','presentationGate',
  'pose','transformPrep','body','postTransform','lamps','wheels','completion'}
local visualChildNames={'poseBuild','poseTraceBefore','poseFilter','poseTraceAfter'}
local visualStages,visualChildren,visualReasons={},{},{}
local visualFrameStages,visualFrameChildren={},{}
local visualFrameOpen=false
local visualFrames,visualCarVisits,visualLoopSeconds,visualResidualSeconds=0,0,0,0
local visualWorstLoopMs,visualWorstResidualMs=0,0
local function resetVisual()
  visualFrames,visualCarVisits,visualLoopSeconds,visualResidualSeconds=0,0,0,0
  visualWorstLoopMs,visualWorstResidualMs=0,0
  visualFrameOpen=false
  for _,key in ipairs(visualStageNames) do visualStages[key]=0;visualFrameStages[key]=0 end
  for _,key in ipairs(visualChildNames) do visualChildren[key]=0;visualFrameChildren[key]=0 end
  for key in pairs(visualReasons) do visualReasons[key]=nil end
end
resetVisual()

local lastPoseIngressExitKB=nil
-- SR20: bounded actual pose-ingress work. Table construction is measured from
-- the profiler-only marker emitted before the Lua table literal is evaluated.
-- Native chunk compilation is NOT included. Events are retained by severity.
local POSE_STAGE_CAP=120
local poseStage={calls=0,peakMs=0,events={},over2Ms=0,totalBytes=0,totalRows=0,
  totalTableMs=0,totalBridgeMs=0,totalDispatchMs=0,totalRoutingMs=0,totalRouteCommandMs=0,totalHandlerMs=0}
local function clearPoseStage()
  poseStage.calls=0;poseStage.peakMs=0;poseStage.over2Ms=0
  poseStage.totalBytes=0;poseStage.totalRows=0
  poseStage.totalTableMs=0;poseStage.totalBridgeMs=0
  poseStage.totalDispatchMs=0;poseStage.totalRoutingMs=0
  poseStage.totalRouteCommandMs=0;poseStage.totalHandlerMs=0
  poseStage.events={}
end

local function rawHeapKB()
  if gcAvailable==false then return nil end
  if type(collectgarbage)~="function" then gcAvailable=false; return nil end
  local ok,value=pcall(collectgarbage,"count")
  if not ok or type(value)~="number" then gcAvailable=false;return nil end
  gcAvailable=true
  return value
end

local function addEvent(kind,name,ms,t,extra)
  eventIndex=eventIndex%EVENT_CAP+1
  local e=events[eventIndex]
  if not e then e={};events[eventIndex]=e end
  e.t=math.max(0,t-resetTime)
  e.kind=kind;e.name=name;e.ms=ms;e.extra=extra
  eventCount=math.min(EVENT_CAP,eventCount+1)
  eventSamplesTotal=eventSamplesTotal+1
end


local function now()
  if clock and clock.elapsed then return clock:elapsed() end
  return os.clock()
end

local function heapKB()
  if not trackGC then return 0 end
  local ok,v = pcall(collectgarbage,"count")
  return (ok and tonumber(v)) or 0
end

local function reset()
  spawnTrace.reset()
  -- Build recording slots once, before the timed capture. A steadily growing
  -- per-frame table pool would itself contaminate the GC-hitch experiment.
  if #frames==0 then
    for i=1,FRAME_CAP do
      frames[i]={t=0,frameDeltaMs=0,callbackIntervalMs=0,heapKB=0,heapDeltaKB=0,
        updateMs=0,bridgeMs=0,renderMs=0,dynamicMs=0,
        bodyWrites=0,wheelWrites=0,claims=0,releases=0,wakes=0,sleeps=0,
        materialReloads=0,
        glowMs=0,poseMs=0,bodyTransformMs=0,wheelVisualMs=0,spotlightMs=0,carVisualMs=0}
    end
    for i=1,EVENT_CAP do events[i]={t=0,kind="",name="",ms=0,extra=false} end
  end
  stats = {}
  resetTime = now()
  frameIndex,frameCount,eventIndex,eventCount=0,0,0,0
  frameSamplesTotal,eventSamplesTotal=0,0
  prevFrameClock,prevHeapKB=nil,nil
  prevBody,prevWheel,prevClaims,prevReleases,prevWakes,prevSleeps=nil,nil,nil,nil,nil,nil
  prevMaterialTransitions=nil
  frameCost.update,frameCost.bridge,frameCost.render,frameCost.dynamic=0,0,0,0
  frameCost.glow,frameCost.pose,frameCost.body,frameCost.wheels,frameCost.spots,frameCost.carVisual=0,0,0,0,0,0
  peakFrameDeltaMs,peakHeapDropKB,heapDropEvents,frameHitches,slowScopes=0,0,0,0,0
  quantilesLastAt=-1
  poseIngress.calls=0
  poseIngress.betweenPositiveKB=0;poseIngress.betweenNegativeKB=0
  poseIngress.insidePositiveKB=0;poseIngress.insideNegativeKB=0
  lastPoseIngressExitKB=nil
  clearPoseStage()
  resetVisual()
  -- Collision counters are capture-relative; never zero physics module state.
end
reset()

function M.isEnabled() return enabled end
function M.timestamp() return enabled and now() or nil end
function M.recordPoseStages(data)
  if not enabled or not data then return end
  local p=poseStage
  p.calls=p.calls+1
  p.totalBytes=p.totalBytes+(data.sourceBytes or 0)
  p.totalRows=p.totalRows+(data.rows or 0)
  p.totalTableMs=p.totalTableMs+(data.tableMs or 0)
  p.totalBridgeMs=p.totalBridgeMs+(data.bridgeMs or 0)
  p.totalDispatchMs=p.totalDispatchMs+(data.dispatchMs or 0)
  p.totalRoutingMs=p.totalRoutingMs+(data.routingMs or 0)
  p.totalRouteCommandMs=p.totalRouteCommandMs+(data.routeCommandMs or 0)
  p.totalHandlerMs=p.totalHandlerMs+(data.handlerMs or 0)
  local elapsed=(data.tableMs or 0)+(data.handlerMs or 0)
  if elapsed>p.peakMs then p.peakMs=elapsed end
  if elapsed>=2 then p.over2Ms=p.over2Ms+1 end
  local events=p.events
  if #events<POSE_STAGE_CAP then events[#events+1]=data;return end
  local lowest=1
  for i=2,#events do
    if (events[i].totalMs or 0)<(events[lowest].totalMs or 0) then lowest=i end
  end
  if (data.totalMs or 0)>(events[lowest].totalMs or 0) then events[lowest]=data end
end
local function poseStageExport()
  return {version=1,calls=poseStage.calls,peakMs=poseStage.peakMs,
    over2Ms=poseStage.over2Ms,totalBytes=poseStage.totalBytes,totalRows=poseStage.totalRows,
    totalTableMs=poseStage.totalTableMs,totalBridgeMs=poseStage.totalBridgeMs,
    totalDispatchMs=poseStage.totalDispatchMs,totalRoutingMs=poseStage.totalRoutingMs,
    totalRouteCommandMs=poseStage.totalRouteCommandMs,totalHandlerMs=poseStage.totalHandlerMs,events=poseStage.events,
    note='tableMs measures runtime GELua table-literal construction beginning AFTER native command compilation; handlerMs covers dispatch and routing. The two clocks are the same GELua profiler clock. Chunk parsing/compilation is not measurable through the original IPC API.'}
end
function M.elapsedSeconds() return math.max(0,now()-resetTime) end

function M.setEnabled(v)
  local newEnabled = (not not v)
  enabled = newEnabled
  spawnTrace.setEnabled(enabled)
  return enabled
end

function M.setTrackGC(v)
  trackGC = (not not v)
  lastPoseIngressExitKB=nil
  return trackGC
end

function M.isTrackingGC() return trackGC end

function M.beginPoseIngress()
  if not enabled or not trackGC then return nil end
  local before=rawHeapKB()
  if not before then return nil end
  poseIngress.calls=poseIngress.calls+1
  if lastPoseIngressExitKB then
    local change=before-lastPoseIngressExitKB
    if change>0 then poseIngress.betweenPositiveKB=poseIngress.betweenPositiveKB+change
    elseif change<0 then poseIngress.betweenNegativeKB=poseIngress.betweenNegativeKB-change end
  end
  return before
end

function M.endPoseIngress(before)
  if not before then return end
  local after=rawHeapKB()
  if not after then return end
  local change=after-before
  if change>0 then poseIngress.insidePositiveKB=poseIngress.insidePositiveKB+change
  elseif change<0 then poseIngress.insideNegativeKB=poseIngress.insideNegativeKB-change end
  lastPoseIngressExitKB=after
end

local function poseIngressSnapshot()
  return {calls=poseIngress.calls,
    betweenPositiveKB=poseIngress.betweenPositiveKB,
    betweenNegativeKB=poseIngress.betweenNegativeKB,
    insidePositiveKB=poseIngress.insidePositiveKB,
    insideNegativeKB=poseIngress.insideNegativeKB,
    note="Between pose callbacks includes arbitrary GELua updates, rendering, GC and incoming command compilation. It does NOT isolate compilation allocations. Inside samples encompass the handler only; neither is an exact allocation count."}
end

-- Additional visual measurements use the SAME GELua clock as named scopes.
-- Called only during captures. Timings are accumulated in reused frame slots.
function M.visualBeginFrame()
  if not enabled then return false end
  visualFrameOpen=true
  for _,key in ipairs(visualStageNames) do visualFrameStages[key]=0 end
  for _,key in ipairs(visualChildNames) do visualFrameChildren[key]=0 end
  return true
end
function M.visualStage(key,started)
  if not visualFrameOpen or not started then return end
  local dt=now()-started
  if dt<0 then return end
  if visualFrameStages[key]~=nil then visualFrameStages[key]=visualFrameStages[key]+dt
  elseif visualFrameChildren[key]~=nil then visualFrameChildren[key]=visualFrameChildren[key]+dt end
end
function M.visualOutcome(reason)
  if not visualFrameOpen then return end
  visualReasons[reason]=(visualReasons[reason] or 0)+1
end
function M.visualFinishFrame(seconds)
  if not visualFrameOpen then return end
  seconds=math.max(0,tonumber(seconds) or 0)
  visualFrameOpen=false
  visualFrames=visualFrames+1
  local covered=0
  for _,key in ipairs(visualStageNames) do
    local dt=visualFrameStages[key]
    visualStages[key]=visualStages[key]+dt
    covered=covered+dt
    if dt>0 then M.add('fleet.visual.'..key,dt,nil,1) end
  end
  for _,key in ipairs(visualChildNames) do
    local dt=visualFrameChildren[key]
    visualChildren[key]=visualChildren[key]+dt
    if dt>0 then M.add('fleet.visual.poseDetail.'..key,dt,nil,1) end
  end
  local residual=math.max(0,seconds-covered)
  visualLoopSeconds=visualLoopSeconds+seconds
  visualResidualSeconds=visualResidualSeconds+residual
  if seconds*1000>visualWorstLoopMs then visualWorstLoopMs=seconds*1000 end
  if residual*1000>visualWorstResidualMs then visualWorstResidualMs=residual*1000 end
  M.add('fleet.visual.unattributedAndProfiling',residual,nil,1)
end
function M.visualVisit()
  if visualFrameOpen then visualCarVisits=visualCarVisits+1 end
end
local function visualSnapshot()
  local elapsed=math.max(0.000001,now()-resetTime)
  local rows,detail={},{}
  for _,key in ipairs(visualStageNames) do
    local ms=visualStages[key]*1000
    rows[#rows+1]={name=key,totalMs=ms,msPerSec=ms/elapsed,sharePercent=
      visualLoopSeconds>0 and ms/(visualLoopSeconds*10) or 0}
  end
  table.sort(rows,function(a,b) return a.totalMs>b.totalMs end)
  for _,key in ipairs(visualChildNames) do
    detail[#detail+1]={name=key,totalMs=visualChildren[key]*1000,
      msPerSec=visualChildren[key]*1000/elapsed}
  end
  local reasons={}
  for name,count in pairs(visualReasons) do reasons[name]=count end
  return {version=1,frames=visualFrames,carVisits=visualCarVisits,
    loopTotalMs=visualLoopSeconds*1000,loopMsPerSec=visualLoopSeconds*1000/elapsed,
    residualMs=visualResidualSeconds*1000,residualMsPerSec=visualResidualSeconds*1000/elapsed,
    worstLoopMs=visualWorstLoopMs,worstResidualMs=visualWorstResidualMs,
    coveragePercent=visualLoopSeconds>0 and 100*(1-visualResidualSeconds/visualLoopSeconds) or 0,
    stages=rows,poseDetail=detail,outcomes=reasons,
    note='Stage timings include measurement overhead. Sum top-level stages ONLY. poseBuild/poseTraceBefore/poseFilter are included inside pose; poseTraceAfter is included inside postTransform. Residual includes uncategorized work, timing/bookkeeping, and profiler overhead; not necessarily waste. Counts are presentation/skip decisions, not distinct vehicles.'}
end

function M.begin(trackGarbage)
  if not enabled then return nil,nil end
  return now(), (trackGarbage and trackGC) and heapKB() or nil
end

function M.add(name, seconds, gcKB, units)
  if not enabled or not name then return end
  seconds = tonumber(seconds) or 0
  if seconds < 0 then seconds = 0 end
  local s = stats[name]
  if not s then
    s={calls=0,total=0,max=0,gcKB=0,gcPositiveKB=0,gcNegativeKB=0,units=0}
    stats[name]=s
  end
  s.calls=s.calls+1
  s.total=s.total+seconds
  if seconds>s.max then s.max=seconds end
  local deltaKB=gcKB or 0
  s.gcKB=s.gcKB+deltaKB
  if deltaKB>0 then s.gcPositiveKB=s.gcPositiveKB+deltaKB
  elseif deltaKB<0 then s.gcNegativeKB=s.gcNegativeKB-deltaKB end
  s.units=s.units+(tonumber(units) or 0)
  -- Store only the last 1024 timings per scope; no per-call arrays allocated.
  if not s.times then s.times={} end
  local n=(s.timeIndex or 0)%QUANTILE_CAP+1
  s.times[n]=seconds*1000
  s.timeIndex=n
  s.timeCount=math.min(QUANTILE_CAP,(s.timeCount or 0)+1)
end

function M.finish(name, t0, g0, units)
  if not enabled or not t0 then return 0 end
  local dt=now()-t0
  local dg=0
  if g0 then dg=heapKB()-g0 end
  M.add(name,dt,dg,units)
  if name=="fleet.onUpdate" then frameCost.update=frameCost.update+dt*1000
  elseif name=="bridge.onUpdate" then frameCost.bridge=frameCost.bridge+dt*1000
  elseif name=="fleet.renderVisuals" then frameCost.render=frameCost.render+dt*1000
  elseif name=="fleet.dynamicPairs" then frameCost.dynamic=frameCost.dynamic+dt*1000
  elseif name=='fleet.carGlow' then frameCost.glow=frameCost.glow+dt*1000
  elseif name=='fleet.poseSmoothing' then frameCost.pose=frameCost.pose+dt*1000
  elseif name=='fleet.bodyTransformWrites' then frameCost.body=frameCost.body+dt*1000
  elseif name=='fleet.wheelVisualUpdates' then frameCost.wheels=frameCost.wheels+dt*1000
  elseif name=='fleet.spotlightUpdates' then frameCost.spots=frameCost.spots+dt*1000
  elseif name=='fleet.carVisualUpdates' then frameCost.carVisual=frameCost.carVisual+dt*1000 end
  if visualFrameOpen then
    local stage= name=='fleet.carGlow' and 'glow'
      or name=='fleet.poseSmoothing' and 'pose'
      or name=='fleet.bodyTransformWrites' and 'body'
      or name=='fleet.lampVisualUpdates' and 'lamps'
      or name=='fleet.wheelVisualUpdates' and 'wheels'
    if stage then visualFrameStages[stage]=visualFrameStages[stage]+dt end
  end
  if dt>=0.008 then
    slowScopes=slowScopes+1
    addEvent("scope",name,dt*1000,now(),nil)
  end
  return dt
end

-- Called after the render callbacks. Captures both engine-supplied frame delta
-- and elapsed time between successive render callbacks. They are not a GPU
-- frame profiler and must not be interpreted as total BeamNG rendering CPU.
-- Counter deltas are taken from cumulative counters, not a fleet snapshot.
local function delta(current,previous)
  if previous==nil or current<previous then return 0 end
  return current-previous
end
function M.recordFrame(dtReal,body,wheel,claims,releases,wakes,sleeps,
  materialTransitions)
  if not enabled then prevFrameClock=nil;return end
  local t=now()
  local engineMs=(type(dtReal)=="number" and dtReal>=0) and dtReal*1000 or nil
  local intervalMs=prevFrameClock and (t-prevFrameClock)*1000 or nil
  prevFrameClock=t
  local mem=rawHeapKB() -- one heap sample per render, regardless of per-scope GC toggle
  local memDelta=(mem and prevHeapKB) and (mem-prevHeapKB) or nil
  prevHeapKB=mem
  local bodyDelta=delta(body,prevBody)
  local wheelDelta=delta(wheel,prevWheel)
  local claimDelta=delta(claims,prevClaims)
  local releaseDelta=delta(releases,prevReleases)
  local wakeDelta=delta(wakes,prevWakes)
  local sleepDelta=delta(sleeps,prevSleeps)
  local materialDelta=delta(materialTransitions or 0,prevMaterialTransitions)
  prevBody,prevWheel,prevClaims,prevReleases,prevWakes,prevSleeps=body,wheel,claims,releases,wakes,sleeps
  prevMaterialTransitions=materialTransitions or 0
  frameIndex=frameIndex%FRAME_CAP+1
  local f=frames[frameIndex]
  if not f then f={};frames[frameIndex]=f end
  f.t=t-resetTime;f.frameDeltaMs=engineMs;f.callbackIntervalMs=intervalMs
  f.heapKB=mem;f.heapDeltaKB=memDelta
  f.updateMs=frameCost.update;f.bridgeMs=frameCost.bridge
  f.renderMs=frameCost.render;f.dynamicMs=frameCost.dynamic
  f.bodyWrites=bodyDelta;f.wheelWrites=wheelDelta
  f.claims=claimDelta;f.releases=releaseDelta;f.wakes=wakeDelta;f.sleeps=sleepDelta
  f.materialReloads=materialDelta
  f.glowMs=frameCost.glow;f.poseMs=frameCost.pose
  f.bodyTransformMs=frameCost.body;f.wheelVisualMs=frameCost.wheels
  f.spotlightMs=frameCost.spots;f.carVisualMs=frameCost.carVisual
  frameCost.update,frameCost.bridge,frameCost.render,frameCost.dynamic=0,0,0,0
  frameCost.glow,frameCost.pose,frameCost.body,frameCost.wheels,frameCost.spots,frameCost.carVisual=0,0,0,0,0,0
  frameCount=math.min(FRAME_CAP,frameCount+1)
  frameSamplesTotal=frameSamplesTotal+1
  if engineMs and engineMs>peakFrameDeltaMs then peakFrameDeltaMs=engineMs end
  if engineMs and engineMs>=33.3 then
    frameHitches=frameHitches+1
    addEvent("frame","frameDelta",engineMs,t,nil)
  end
  if memDelta and memDelta< -128 then
    heapDropEvents=heapDropEvents+1
    peakHeapDropKB=math.max(peakHeapDropKB,-memDelta)
    addEvent("heapDrop","heap",-memDelta,t,nil)
  end
end

local function timelineSummary()
  return {windowSeconds=FRAME_WINDOW,frameCapacity=FRAME_CAP,eventCapacity=EVENT_CAP,
    frameSamplesStored=frameCount,frameSamplesTotal=frameSamplesTotal,
    eventsStored=eventCount,eventsTotal=eventSamplesTotal,
    frameHitches=frameHitches,slowScopes=slowScopes,heapDropEvents=heapDropEvents,
    peakFrameDeltaMs=peakFrameDeltaMs,peakHeapDropKB=peakHeapDropKB,
    memorySamplesAvailable=gcAvailable==true,
    note="Heap drops are GC candidates, not confirmed pause attribution. Positive/negative per-scope heap changes are net measurements and nested scopes overlap; do not sum them."}
end

local function orderedRing(ring,index,count,cap,cutoff)
  local out={}
  for i=1,count do
    local slot=(index-count+i-1)%cap+1
    local v=ring[slot]
    if v and (not cutoff or v.t>=cutoff) then
      local copy={}
      for k,value in pairs(v) do copy[k]=value end
      out[#out+1]=copy
    end
  end
  return out
end

local function exportTrace()
  local cutoff=math.max(0,now()-resetTime-FRAME_WINDOW)
  local recentFrames=orderedRing(frames,frameIndex,frameCount,FRAME_CAP,cutoff)
  local recentEvents=orderedRing(events,eventIndex,eventCount,EVENT_CAP,cutoff)
  local deltas={}
  for i=1,#recentFrames do
    local dt=recentFrames[i].frameDeltaMs
    if dt then deltas[#deltas+1]=dt end
  end
  table.sort(deltas)
  local function percentileLocal(p)
    return #deltas>0 and deltas[math.max(1,math.ceil(#deltas*p))] or 0
  end
  local summary=timelineSummary()
  summary.frameP95Ms=percentileLocal(0.95)
  summary.frameP99Ms=percentileLocal(0.99)
  summary.windowFrameCount=#recentFrames
  summary.windowEventCount=#recentEvents
  return {summary=summary,frames=recentFrames,
    events=recentEvents,
    thresholds={scopeMs=8,frameMs=33.3,heapDropKB=128},
    interpretation="Frame delta from onPreRender dtReal; callbackIntervalMs is wall time between callbacks. Memory drops indicate possible GC, not GC pause durations. A frame containing a spike does not prove causality."}
end

function M.reset()
  reset()
  local ok,spots=pcall(require,'envTraffic/presentation/spotlights')
  if ok and spots and spots.resetInstrumentation then spots.resetInstrumentation() end
  lastExportError=nil
end

local function percentile(sorted,p)
  if #sorted==0 then return 0 end
  return sorted[math.max(1,math.ceil(#sorted*p))]
end

local function sortedRows(forceQuantiles)
  local t=now()
  local elapsed=math.max(0.000001,t-resetTime)
  local recalc=forceQuantiles or quantilesLastAt<0 or t-quantilesLastAt>=1
  if recalc then quantilesLastAt=t end
  local rows={}
  for name,s in pairs(stats) do
    if recalc then
      local times={}
      if s.times then
        for i=1,s.timeCount or 0 do times[i]=s.times[i] end
        table.sort(times)
      end
      s.p95Ms=percentile(times,0.95)
      s.p99Ms=percentile(times,0.99)
    end
    rows[#rows+1]={
      name=name,
      calls=s.calls,
      callsPerSec=s.calls/elapsed,
      totalMs=s.total*1000,
      msPerSec=(s.total*1000)/elapsed,
      avgMs=s.calls>0 and (s.total*1000/s.calls) or 0,
      maxMs=s.max*1000,
      p95Ms=s.p95Ms or 0,
      p99Ms=s.p99Ms or 0,
      percentileSampleCount=s.timeCount or 0,
      gcKB=s.gcKB,
      gcKBPerSec=s.gcKB/elapsed,
      gcPositiveKB=s.gcPositiveKB,
      gcPositiveKBPerSec=s.gcPositiveKB/elapsed,
      gcNegativeKB=s.gcNegativeKB,
      gcNegativeKBPerSec=s.gcNegativeKB/elapsed,
      units=s.units,
      unitsPerSec=s.units/elapsed,
      avgUnitsPerCall=s.calls>0 and s.units/s.calls or 0,
    }
  end
  table.sort(rows,function(a,b) return a.msPerSec>b.msPerSec end)
  return rows,elapsed
end

function M.getSnapshot()
  local rows,elapsed=sortedRows()
  return {
    enabled=enabled,
    trackGC=trackGC,
    elapsed=elapsed,
    rows=rows,
    hitchSummary=timelineSummary(),
    poseIngressObservation=poseIngressSnapshot(),
    populationSpawn=spawnTrace.snapshot(),
    visualBreakdown=visualSnapshot(),
    spotlightInstrumentation=(function() local ok,spots=pcall(require,'envTraffic/presentation/spotlights'); return ok and spots and spots.getInstrumentation and spots.getInstrumentation() or nil end)(),
    lastExportPath=lastExportPath,
    lastExportError=lastExportError,
  }
end

function M.logSnapshot()
  local rows,elapsed=sortedRows()
  log("I","EnvTrafficProfiler",string.format("GELua profiler %.2fs, %d sections",elapsed,#rows))
  for i=1,#rows do
    local r=rows[i]
    log("I","EnvTrafficProfiler",string.format(
      "%-34s %8.3f ms/s  avg %7.4f ms  max %7.3f ms  %7.1f calls/s  GC %+8.2f KB/s",
      r.name,r.msPerSec,r.avgMs,r.maxMs,r.callsPerSec,r.gcKBPerSec
    ))
  end
  local ps=spawnTrace.snapshot()
  if ps.enabled then
    log('I','EnvTrafficSpawn',string.format('Pool %d, active %d, dormant %d, target %d, inside %d/%d; attempts %d, searches %d, failed %d',
      ps.latest.pool or 0,ps.latest.active or 0,ps.latest.dormant or 0,
      ps.latest.target or 0,ps.latest.insideActive or 0,ps.latest.insideTarget or 0,
      ps.counters.candidateAttempts or 0,ps.counters.searches or 0,ps.counters.failures or 0))
    for reason,count in pairs(ps.rejectionCounts) do
      log('I','EnvTrafficSpawn',tostring(reason)..': '..tostring(count))
    end
  end
  return true
end

function M.export(extra)
  local rows,elapsed=sortedRows(true)
  local data={
    version="EnvTraffic V198",
    instrumentationBuild="V222 ground sleep and sampled AI attribution",
    physicsBaseline="V191 simple car-car chassis contacts: wheel/suspension preserved",
    capturedAt=os.date("!%Y-%m-%dT%H:%M:%SZ"),
    gelua={enabled=enabled,trackGC=trackGC,elapsed=elapsed,rows=rows,
      hitchTrace=exportTrace(),poseIngressObservation=poseIngressSnapshot(),
      poseBatchStages=poseStageExport(),
      populationSpawn=spawnTrace.snapshot(),
      visualBreakdown=visualSnapshot(),
      spotlightInstrumentation=(function() local ok,spots=pcall(require,'envTraffic/presentation/spotlights'); return ok and spots and spots.getInstrumentation and spots.getInstrumentation() or nil end)()},
    traffic=extra,
  }
  local stamp=os.date("%Y%m%d_%H%M%S")
  local path=require('envTraffic/config/storage').profile('envtraffic_profile_'..stamp..'.json')
  if type(jsonWriteFile)~="function" then
    lastExportError="jsonWriteFile unavailable"
    return false,lastExportError
  end
  local ok,err=pcall(function() jsonWriteFile(path,data,true) end)
  if ok then
    lastExportPath=path
    lastExportError=nil
    log("I","EnvTrafficProfiler","wrote "..path)
    return true,path
  end
  lastExportError=tostring(err)
  log("E","EnvTrafficProfiler","export failed: "..lastExportError)
  return false,lastExportError
end

return M
