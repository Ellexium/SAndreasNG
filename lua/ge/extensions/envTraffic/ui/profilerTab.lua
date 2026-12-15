local M={}
local im=ui_imgui
local ffi=require('ffi')
local benchmarkModel=im.ArrayChar(128)
ffi.copy(benchmarkModel,'alpha',5)
local benchmarkRepeats=im.IntPtr(3)
local benchmarkDirect=im.BoolPtr(false)
local benchmarkFirstSkinMode='dynamic'
local benchmarkMessage
local function runNativeBenchmark(split)
  local ok,path=envTraffic.runNativeActorBenchmark(ffi.string(benchmarkModel),split,benchmarkDirect[0],benchmarkRepeats[0],benchmarkFirstSkinMode)
  benchmarkMessage=(ok and 'Benchmark JSON: ' or 'Benchmark partial/error: ')..tostring(path)
end
local stallWatch=im.BoolPtr(false)
local profilerStride=im.IntPtr(5)
local simulationSpeed=im.IntPtr(1)
local rotorCaptureMessage=nil
local referencePlayers,referenceCameras={},{}
local profilerSections={['Capture summary']=true}
local function profilerGroup(name)
  local expanded=profilerSections[name]==true
  if im.Button((expanded and '[-] ' or '[+] ')..name..'##profilerGroup_'..name) then
    expanded=not expanded
    profilerSections[name]=expanded
  end
  return expanded
end

function M.toggleRotorWashCapture()
  local cap=envTraffic.getHelicopterRotorWashCaptureStatus()
  local ok,path
  if cap.recording then ok,path=envTraffic.stopHelicopterRotorWashCapture()
  else ok,path=envTraffic.startHelicopterRotorWashCapture() end
  rotorCaptureMessage=(ok and 'Profile: ' or 'Capture error: ')..tostring(path)
end

function M.getRotorWashCaptureMessage()
  return rotorCaptureMessage
end

local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

function M.render(snapshot,tf)
  local gp=snapshot.profiler or {}
  local vp=((tf.vluaTraffic or {}).profiler) or {}

  section('Mission transition diagnostics')
  local missionLogging=envTraffic.getMissionTransitionLogging()
  if im.Button(missionLogging and 'Mission transition logging: ON' or 'Mission transition logging: OFF') then
    envTraffic.setMissionTransitionLogging(not missionLogging)
  end
  im.TextWrapped('Off by default. Writes event-only lifecycle markers, helper VM acknowledgements, target restoration, placement, drag matching and camera handback to beamng.log under EnvTraffic.MissionTransition. Enable before starting a mission; no performance capture or per-frame trace is required.')
  section('Traffic stall diagnostics')
  stallWatch[0]=envTraffic.saTrafficGetStallWatchEnabled()
  if im.Checkbox('Heavy traffic stall watching',stallWatch) then
    envTraffic.saTrafficSetStallWatchEnabled(stallWatch[0])
  end
  im.TextWrapped('Off by default; saved across restarts. Enable to log prolonged autonomous traffic stalls and nearby blockers at 5, 10 and 15 simulated seconds. Expensive forensic capture; independent of the performance profiler. Disable for normal gameplay and performance measurements.')
  if profilerGroup('Traffic reference sample') then
    if im.Button('Sample current traffic references') then
      envTraffic.sampleTrafficReferences(referencePlayers,referenceCameras)
    end
    if referencePlayers.count then
      im.Text(string.format('Physical sources: %d%s',referencePlayers.count,referencePlayers.complete and '' or ' (incomplete)'))
      for i=1,referencePlayers.count do
        local p=referencePlayers[i]
        local v=p.velocity
        im.Text(string.format('P%d | %s %d | host %d | %.1f, %.1f, %.1f | %.1f m/s',
          p.player+1,p.kind,p.id,p.host,p.pos.x,p.pos.y,p.pos.z,math.sqrt(v.x*v.x+v.y*v.y+v.z*v.z)))
      end
      im.Text(string.format('Rendered observers: %d%s',referenceCameras.count,referenceCameras.complete and '' or ' (incomplete)'))
      for i=1,referenceCameras.count do
        local c=referenceCameras[i]
        im.Text(string.format('%s | %dx%d | VFOV %.2f | HFOV %.2f | %.1f, %.1f, %.1f',
          c.context,c.width,c.height,c.fovDeg,math.deg(2*math.atan(c.tanH)),c.pos.x,c.pos.y,c.pos.z))
      end
    end
    im.TextWrapped('On-demand perspective camera and physical body sample. Shared seats count once. Existing traffic policies still use the original single-source references.')
  end
  section('Ambient startup profiling')
  local startup=envTraffic.getAmbientStartupProfiling()
  if im.Button(startup.enabled and 'Ambient startup profiling: ON' or 'Ambient startup profiling: OFF') then
    envTraffic.setAmbientStartupProfiling(not startup.enabled)
  end
  if startup.active then im.TextUnformatted('Capturing startup and deferred readiness...') end
  if startup.lastPath then im.TextWrapped('Last JSON: '..startup.lastPath) end
  if startup.lastStatus then im.TextUnformatted('Last status: '..startup.lastStatus) end
  if startup.lastError then im.TextWrapped('Startup export error: '..startup.lastError) end
  im.TextWrapped('Off by default. When ON, each Start Ambient writes a dedicated millisecond breakdown to /temp/envtraffic/profiling/. Includes exclusive spawn phases, per-bank emitter preparation, native audio calls, deferred callbacks, worker acknowledgements and unattributed wall time. Independent of the performance profiler.')
  if im.Button(startup.autoNative and 'Comprehensive Native Benchmark on Start Ambient: ON' or 'Comprehensive Native Benchmark on Start Ambient: OFF') then
    envTraffic.setAmbientNativeBenchmark(not startup.autoNative)
  end
  im.TextWrapped('Automatic mode enables startup profiling, samples up to 10 enabled models before spawning, and embeds the results in the startup JSON. Use an empty EnvTraffic fleet in Hybrid mode. Experimental actors are deleted before normal spawning. Engine caches are warmed by the benchmark. Disabling startup profiling also disables automatic benchmarking.')
  section('Native actor construction benchmark (manual, optional)')
  im.InputText('Converted model ID##nativeBench',benchmarkModel,128)
  im.SliderInt('Repeats per variant##nativeBench',benchmarkRepeats,1,10)
  if im.BeginCombo('First actor skin##nativeBench',benchmarkFirstSkinMode) then
    for _,mode in ipairs({'dynamic','authored','unskinned'}) do
      if im.Selectable1(mode,benchmarkFirstSkinMode==mode) then benchmarkFirstSkinMode=mode end
    end
    im.EndCombo()
  end
  im.Checkbox('Also compare direct GELua StaticShape##nativeBench',benchmarkDirect)
  if im.Button('Benchmark legacy combined factory##nativeBench') then runNativeBenchmark(false) end
  im.SameLine()
  if im.Button('Benchmark legacy split datablock / actor##nativeBench') then runNativeBenchmark(true) end
  if benchmarkMessage then im.TextWrapped(benchmarkMessage) end
  im.TextWrapped('Run on an empty map session before spawning EnvTraffic vehicles. For a first-use comparison, restart BeamNG between combined and split runs of the same model. Actors are created below the map and deleted; existing engine caches are not cleared. Results are written to /temp/envtraffic/profiling/.')
  section('Rotor-wash water forensic capture')
  local cap=envTraffic.getHelicopterRotorWashCaptureStatus()
  if im.Button(cap.recording and 'Stop and save water forensic JSON##profiler' or 'Start rotor-wash water forensic capture##profiler') then
    M.toggleRotorWashCapture()
  end
  if cap.recording then im.Text(string.format('Recording %.1f s | %d samples',cap.elapsed,cap.samples)) end
  if rotorCaptureMessage then im.TextWrapped(rotorCaptureMessage) end
  if cap.lastPath then im.TextWrapped('Last JSON: '..cap.lastPath) end
  im.TextWrapped('Water scene inventory, rivers, locations, accepted/rejected water statuses, height and power gates, and inner/outer emitter visibility. Saves to /temp/envtraffic/profiling/.')
  section('Traffic forensic replay (independent of performance profiling)')
  local replay=envTraffic.getTrafficReplayStatus()
  if replay.finishing then
    im.TextUnformatted('Finishing capture: flushing worker records...')
  elseif im.Button(replay.recording and 'Stop and export traffic replay JSON' or 'Start traffic forensic recording') then
    if replay.recording then envTraffic.stopTrafficReplay() else envTraffic.startTrafficReplay() end
  end
  if replay.recording or replay.finishing then
    im.Text(string.format('%.1fs | %d vehicle samples | %d AI decisions | %.1f MB worker data',replay.elapsed,replay.vehicleSamples,replay.decisions,replay.workerBytes/1048576))
  end
  if replay.lastPath then im.TextWrapped('Last traffic JSON: '..replay.lastPath) end
  if replay.lastReason then im.TextUnformatted('Last stop reason: '..replay.lastReason) end
  if replay.lastError then im.TextWrapped('Traffic export error: '..replay.lastError) end
  im.TextWrapped('Records all logical traffic at each completed worker step, actual AI decisions and recovery candidates, route geometry, contacts and camera/render poses. Automatically stops at the capture budget (120s, 96 MiB worker source, or 240,000 worker or render vehicle samples). Leave performance profiling off for traffic forensics. Saves to /temp/envtraffic/profiling/.')
  section("Performance profiler controls")
  im.TextWrapped("V200 collision stress capture: exact per-tick pair/contact counts, sampled VLUA chassis stages, and 60 one-second worker windows in exported JSON. Wheel/ground 'contacts' is separate from chassis collisions.")

  if im.Button(gp.enabled and "Disable profiler" or "Enable profiler") then
    envTraffic.saTrafficProfilerSetEnabled(not gp.enabled)
  end
  im.SameLine()
  if im.Button(gp.trackGC and "GC tracking: ON" or "GC tracking: off") then
    envTraffic.saTrafficProfilerSetGC(not gp.trackGC)
  end
  im.SameLine()
  if im.Button("Reset capture") then envTraffic.saTrafficProfilerReset() end
  im.SameLine()
  if im.Button("Log GELua snapshot") then envTraffic.saTrafficProfilerLog() end
  im.SameLine()
  if im.Button("Export profile JSON") then envTraffic.saTrafficProfilerExport() end

  profilerStride[0]=vp.stride or profilerStride[0]
  if im.SliderInt("VLUA profiler sample stride",profilerStride,1,30) then
    envTraffic.saTrafficProfilerSetStride(profilerStride[0])
  end
  im.SameLine()
  im.TextUnformatted("1 = every pool tick; 5 = default low-overhead sample")
  simulationSpeed[0]=snapshot.trafficSimulationSpeed or 1
  if im.SliderInt('Ambient simulation speed (1x-20x)',simulationSpeed,1,20) then
    envTraffic.saTrafficSetSimulationSpeed(simulationSpeed[0])
  end
  im.TextWrapped('Accelerates EnvTraffic only. Fixed 30 Hz physics steps are retained; profiler times remain real. Requested 20x may exceed CPU capacity: use observed acceleration and dropped-step totals to judge throughput.')

  if profilerGroup('Capture summary') then
  local worker=tf.vluaTraffic or {}
  im.Text(string.format('Simulation: %dx requested | approx %.1fx observed worker pacing | %d dropped ticks',
    snapshot.trafficSimulationSpeed or 1,worker.observedMultiplier or 0,worker.droppedTicks or 0))
  im.Text(string.format("GELua capture: %.1fs    sections: %d",gp.elapsed or 0,#(gp.rows or {})))
  local ht=gp.hitchSummary or {}
  im.Text(string.format("Hitch timeline: %d frames / %d events (60 s window)", ht.frameSamplesStored or 0,ht.eventsStored or 0))
  im.Text(string.format("Frame spikes >=33.3 ms: %d    scope spikes >=8 ms: %d",ht.frameHitches or 0,ht.slowScopes or 0))
  im.Text(string.format("Largest frame delta: %.1f ms    heap drops >128 KB: %d",ht.peakFrameDeltaMs or 0,ht.heapDropEvents or 0))
  im.TextUnformatted("30s run: Enable profiler, Reset capture, let traffic collide ~30s, then Export profile JSON. Leave GC tracking OFF for timing fidelity.")
  im.TextUnformatted('SR19 VLUA spike trace: worst six controller updates per second, plus ground/neighbor input spikes. Export key: traffic.physicsCapture.vluaSpikeTrace. Drive the player for 30-60s while profiling; compare with parked baseline. Be aware that PhysicsAndVLUA contains other BeamNG work too.')
  im.Text(string.format('VLUA spikes: %d updates >=2.5ms | peak %.2f ms | %d trace events',
    vp.spikeOverThreshold or 0,vp.spikePeakMs or 0,vp.spikeEventsStored or 0))
  im.TextUnformatted("Export includes traffic.physicsCapture.chassisWindows, workerWindows and chassisTotals plus GELua frame timeline.")
  end

  if profilerGroup('Visual presentation breakdown') then
  section('V221 visual presentation breakdown')
  local vb=gp.visualBreakdown or {}
  if (vb.frames or 0)==0 then
    im.TextWrapped('Enable profiler to measure visual stage costs and why vehicle presentations skip. Timings and reason counts are capture-only.')
  else
    im.Text(string.format('Car loop %.2f ms/s | %d vehicle visits | %d render callbacks | %.1f%% attributed',
      vb.loopMsPerSec or 0,vb.carVisits or 0,vb.frames or 0,vb.coveragePercent or 0))
    im.Text(string.format('Unattributed + profiler overhead %.2f ms/s | worst callback %.2f ms | worst residual %.2f ms',
      vb.residualMsPerSec or 0,vb.worstLoopMs or 0,vb.worstResidualMs or 0))
    for _,stage in ipairs(vb.stages or {}) do
      if (stage.totalMs or 0)>0 then
        im.Text(string.format('  %-22s %7.2f ms/s  %5.1f%% of loop',
          tostring(stage.name),stage.msPerSec or 0,stage.sharePercent or 0))
      end
    end
    im.TextUnformatted('Nested substage probes (already included in top-level timings):')
    for _,stage in ipairs(vb.poseDetail or {}) do
      im.Text(string.format('  %-22s %.2f ms/s',tostring(stage.name),stage.msPerSec or 0))
    end
    im.TextUnformatted('Visual decisions (cumulative calls, not distinct cars):')
    local reasons={}
    for reason,count in pairs(vb.outcomes or {}) do reasons[#reasons+1]={reason=reason,count=count} end
    table.sort(reasons,function(a,b) return a.count>b.count end)
    for i=1,math.min(10,#reasons) do
      im.Text(string.format('  %s: %d',reasons[i].reason,reasons[i].count))
    end
    im.TextWrapped('Top-level stages are additive approximations. Residual includes unmeasured work AND profiler timing overhead, not necessarily waste. The profile JSON contains gelua.visualBreakdown.')
  end
  end

  if profilerGroup('GELua update stage timings') then
  section('V221 onUpdate stage timings')
  for _,r in ipairs(gp.rows or {}) do
    if tostring(r.name or ''):find('fleet.update.',1,true)==1 then
      im.Text(string.format('  %-29s %.2f ms/s | max %.2f ms',
        r.name,r.msPerSec or 0,r.maxMs or 0))
    end
  end
  end

  if profilerGroup('Ambient spawn and dormancy') then
  section('Ambient spawn and dormancy profiler')
  local sp=gp.populationSpawn or {}
  local live=sp.latest or {}
  local cn=sp.counters or {}
  if not sp.enabled then
    im.TextWrapped('Enable profiler and run ambient traffic to capture placement rejection causes, refill decisions, slot-search CPU and dormant job reasons. No detailed tracing while disabled.')
  else
    im.Text(string.format('Allocated %d | moving %d | dormant %d | requested %d | deficit %d',
      live.pool or 0,live.active or 0,live.dormant or 0,live.target or 0,live.targetShortfall or 0))
    im.Text(string.format('Inside radius: %d / %d | forward corridor: %d / %d | awaiting worker pose: %d',
      live.insideActive or 0,live.insideTarget or 0,live.forwardActive or 0,
      live.forwardTarget or 0,live.waitingPose or 0))
    im.Text(string.format('Capture samples: %d | mean active %.1f | mean dormant %.1f | peak shortfall %d',
      sp.samples or 0,(sp.averages or {}).active or 0,(sp.averages or {}).dormant or 0,
      (sp.peaks or {}).shortfall or 0))
    im.Text(string.format('Spawn searches %d (success %d, fail %d) | candidate samples %d',
      cn.searches or 0,cn.successes or 0,cn.failures or 0,cn.candidateAttempts or 0))
    im.Text(string.format('Search cost total %.1f ms | mean %.2f ms | worst %.2f ms',
      sp.searchTotalMs or 0,sp.searchAvgMs or 0,sp.searchMaxMs or 0))
    im.Text(string.format('Initial placed %d | no safe slot %d | deliberate reserve %d | worker rejects %d',
      cn.initialPlaced or 0,cn.initialUnplaced or 0,cn.initialPolicyReserve or 0,
      cn.workerRepositionRejected or 0))
    im.Text(string.format('Woken from reserve %d | other relocations %d | retired %d',
      cn.activations or 0,cn.repositions or 0,cn.retirements or 0))
    im.Text(string.format('Spawn spans %d (original edges %d, split edges %d) | filters: private %d, low drive %d, width %d, short length %d',
      live.indexedRoads or 0,live.indexedGraphEdges or 0,live.splitGraphEdges or 0,live.roadFilteredPrivate or 0,
      live.roadFilteredDrivability or 0,live.roadFilteredWidth or 0,live.roadFilteredLength or 0))
    im.Text(string.format('Refill cooldown remaining: inside %.2fs, forward %.2fs',
      live.nextInsideDelay or 0,live.nextForwardDelay or 0))
    im.TextWrapped('Search rejection counts are per candidate, not unique vehicles; several causes may occur in one failed search. Dormant reasons are the current paused-job state.')
    local function showTopCounts(label,counts,limit)
      local ranking={}
      for name,n in pairs(counts or {}) do ranking[#ranking+1]={name=name,n=n} end
      table.sort(ranking,function(a,b) return a.n>b.n end)
      im.TextUnformatted(label)
      for i=1,math.min(limit,#ranking) do
        im.Text(string.format('  %s: %d',ranking[i].name,ranking[i].n))
      end
      if #ranking==0 then im.TextUnformatted('  none yet') end
    end
    local decisions=sp.managerDecisions or {}
    local rejected=sp.rejectionCounts or {}
    im.Text(string.format('Low-speed far candidates: %d toward player | %d fallback away | %d deferred samples',
      decisions.low_speed_far_approaching_candidate or 0,
      decisions.low_speed_far_outbound_fallback or 0,
      rejected.low_speed_far_nonapproaching_deferred or 0))
    showTopCounts('Current dormant causes:',live.dormantReasons,9)
    showTopCounts('Rejected spawn candidates:',sp.rejectionCounts,12)
    showTopCounts('Population manager decisions:',sp.managerDecisions,10)
    im.TextUnformatted('Slot search contexts:')
    for context,row in pairs(sp.searchContexts or {}) do
      im.Text(string.format('  %s: %d accepted / %d failed | total %.1f ms',
        context,row.success or 0,row.fail or 0,row.totalMs or 0))
    end
    im.TextUnformatted('Dormant vehicle examples (up to 12):')
    for _,car in ipairs(live.dormantExamples or {}) do
      im.Text(string.format('  #%s %s: %s (%.0fs)',tostring(car.id),tostring(car.model),
        tostring(car.reason),car.seconds or 0))
    end
    im.TextUnformatted('Recent failed searches (newest last):')
    local failed=sp.recentFailures or {}
    for i=math.max(1,#failed-7),#failed do
      local f=failed[i]
      im.Text(string.format('  #%s %s: %s | %d tries, %.2fms',tostring(f.carId or '-'),
        tostring(f.context),tostring(f.reason),f.attempts or 0,f.ms or 0))
    end
    im.TextUnformatted('Export key: gelua.populationSpawn. Capture a 30-60 second drive with GC tracking off.')
  end
  end

  if profilerGroup('Vehicle Lua worker cost') then
  section("Vehicle Lua worker cost")
  if not vp.enabled then
    im.TextUnformatted("VLUA profiling is disabled.")
  else
    im.Text(string.format("Reporting workers: %d    logical jobs represented: %d    sample stride: %d",vp.workers or 0,vp.jobs or 0,vp.stride or 0))
    im.Text(string.format("Estimated VLUA traffic CPU: %.2f ms/s across all workers",vp.estimatedMsPerSec or 0))
    im.Text(string.format("Pool solver total: %.2f ms/s    slowest sampled worker tick: %.3f ms",vp.poolMsPerSec or 0,vp.slowestWorkerPoolMaxMs or 0))
    im.Text(string.format("  AI: %.2f    contacts: %.2f    physics step: %.2f    floor safety: %.2f    load/save job state: %.2f ms/s",
      vp.aiMsPerSec or 0,vp.contactsMsPerSec or 0,vp.physicsMsPerSec or 0,vp.floorMsPerSec or 0,vp.loadSaveMsPerSec or 0))
    im.Text(string.format("  Pose encode/send: %.2f    ground input decode: %.2f    neighbor input decode: %.2f ms/s",
      vp.reportMsPerSec or 0,vp.groundInputMsPerSec or 0,vp.neighborInputMsPerSec or 0))
    im.Text(string.format("CHASSIS collisions: %.2f ms/s (includes narrowphase and response)",vp.chassisMsPerSec or 0))
    im.Text(string.format("  SAT %.2f    impact/friction %.2f    penetration recovery %.2f ms/s (nested within chassis)",
      vp.chassisSatMsPerSec or 0,vp.chassisImpulseMsPerSec or 0,vp.chassisRecoverMsPerSec or 0))
    im.Text(string.format("  Narrowphase candidates %.1f/s    touching pairs %.1f/s    touched cars %.1f / active %.1f per tick",
      vp.chassisCandidatesPerSec or 0,vp.chassisHitsPerSec or 0,
      vp.chassisCarsTouchedPerTick or 0,vp.chassisActiveCarsPerTick or 0))
  end
  end

  if profilerGroup('GELua hot sections') then
  section("GELua hot sections")
  im.TextUnformatted("Sorted by measured CPU milliseconds per wall-clock second. GC tracking is optional because allocation measurement adds overhead.")
  if gp.trackGC then im.TextWrapped("GC ON: export JSON for gcPositiveKBPerSec and gcNegativeKBPerSec. Scope deltas are net, and parent/child scopes overlap; do not sum them. GC OFF is the low-overhead performance baseline.") end
  local rows=gp.rows or {}
  local stop=math.min(#rows,16)
  for i=1,stop do
    local r=rows[i]
    im.Text(string.format("%2d. %-26s %6.2f ms/s  p95 %5.2f  p99 %5.2f  max %6.2f ms",
      i,tostring(r.name or "?"),r.msPerSec or 0,r.p95Ms or 0,r.p99Ms or 0,r.maxMs or 0))
  end
  if stop==0 then im.TextUnformatted("No GELua samples yet. Spawn traffic and drive for a few seconds.") end
  end

end

return M
