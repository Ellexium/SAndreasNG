-- Independent session-only ambient startup profiling. All instrumentation is
-- installed only for the capture, and restored on every exit.
local M={enabled=false,active=false,autoNative=false}
local timing=require('envTraffic/startupTiming')
local storage=require('envTraffic/config/storage')
local C,report,expected,remaining,workerAttempt,serial,cancelWorker
local lastPath,lastError,lastStatus
local modules={
  'fleet/core','fleet/vehicleResources','fleet/ambientDamage','catalog/catalog',
  'traffic/populationManager','traffic/parkingSlots','traffic/roadPolicy','ai/driver',
  'presentation/fleetVisuals','presentation/pmMaterialFirst','presentation/daeVisual','presentation/compiledPM',
  'presentation/hybridNative','presentation/materials','presentation/customCarSkin',
  'presentation/carLicensePlates','presentation/closureProcedural','presentation/sceneFolders',
  'presentation/spotlights','presentation/wheels','presentation/source2DFXLights','physics/fleetGroundContacts',
  'bridge/workerBridge','audio/preparedEmitters','audio/ambientEngineSfx',
}
local function write(status,reason)
  report.status=status;report.reason=reason;report.wallMs=C.now()
  if report.syncStartMs then report.wallMsFromStartAmbient=report.wallMs-report.syncStartMs end
  if report.primaryReadyMs then report.deferredReadyMs=report.primaryReadyMs-report.syncFinishedMs end
  if report.nativeBenchmarkPreludeMs then report.wallMsIncludingBenchmark=report.wallMs+report.nativeBenchmarkPreludeMs end
  report.ge=C.export()
  report.ge.unattributedWallMs=math.max(0,report.wallMs-report.ge.rootTotalMs)
  report.ge.attributedPercent=report.wallMs>0 and 100*report.ge.rootTotalMs/report.wallMs or 0
  report.ge.wallByPhase={setup=report.syncStartMs or report.wallMs,
    sync=report.syncDurationMs or 0,deferred=report.syncFinishedMs and math.max(0,report.wallMs-report.syncFinishedMs) or 0}
  report.ge.unattributedByPhase={}
  for phase,ms in pairs(report.ge.wallByPhase) do
    report.ge.unattributedByPhase[phase]=math.max(0,ms-(C.rootByPhase[phase] or 0))
  end
  if report.queuedBeforeCaptureMs then
    local prelude=report.queuedBeforeCaptureMs+(report.nativeBenchmarkPreludeMs or 0)
    report.wallMsFromGERequest=report.wallMs+prelude
    if report.primaryReadyMs then report.readyMsFromGERequest=report.primaryReadyMs+prelude end
  end
  report.milestoneIntervals={}
  local prev=0
  for _,event in ipairs(C.timeline) do
    report.milestoneIntervals[#report.milestoneIntervals+1]={endingAt=event.name,atMs=event.atMs,elapsedSincePriorMs=event.atMs-prev}
    prev=event.atMs
  end
  report.remainingActivePoses=remaining
  report.pendingActiveIds={}
  for id in pairs(expected) do report.pendingActiveIds[#report.pendingActiveIds+1]=id end
  table.sort(report.pendingActiveIds)
  local t=C.now()
  local ok,err
  if M.active then ok,err=pcall(C.call,'GE.profiler.checkpointIO',jsonWriteFile,lastPath,report,true)
  else ok,err=pcall(jsonWriteFile,lastPath,report,true) end
  if M.active then report.checkpointWriteMs=C.now()-t end
  if not ok or err==false or not FS:fileExists(lastPath) then
    lastError=ok and 'Startup JSON write failed or file missing' or tostring(err)
    log('E','EnvTraffic.AmbientStartup',lastError)
  else
    lastError=nil;lastStatus=status
    log('I','EnvTraffic.AmbientStartup',status..': '..lastPath)
  end
end
function M.finish(reason)
  if not M.active then return end
  M.active=false
  C.mark('capture.end',reason)
  C.uninstall()
  if cancelWorker and not report.workerDone then cancelWorker(serial,workerAttempt) end
  write(reason=='complete' and 'complete' or 'partial',reason)
  C=nil;report=nil;expected=nil;remaining=nil;workerAttempt=nil;cancelWorker=nil
end
function M.setEnabled(value)
  M.enabled=value==true
  if not M.enabled then M.autoNative=false;M.finish('disabled') end
end
function M.setAutoNative(value)
  M.autoNative=value==true
  if M.autoNative then M.setEnabled(true) end
end
function M.status()
  return {enabled=M.enabled,autoNative=M.autoNative,active=M.active,lastPath=lastPath,lastError=lastError,lastStatus=lastStatus}
end
function M.attach(module)
  if M.active then module._installStartupTiming(C) end
end
function M.mark(name,data) if M.active then C.mark(name,data) end end
function M.primaryPending() return M.active and not report.primaryReadyMs end
function M.call(name,fn,...) if M.active then return C.call(name,fn,...) end return fn(...) end
function M.expect(cars,mode,warmup)
  if not M.active then return end
  local count={allocated=#cars,active=0,dormant=0,parked=0,activeParked=0}
  for _,car in ipairs(cars) do
    if car.parkedStatus then count.parked=count.parked+1 end
    if car.dormant then count.dormant=count.dormant+1
    else
      count.active=count.active+1;expected[car.id]=true;remaining=remaining+1
      if car.parkedStatus then count.activeParked=count.activeParked+1 end
    end
  end
  report.fleet=count;report.visualMode=mode
  report.warmupDone=not warmup
  C.mark('fleet.allocated',count)
  if not warmup then C.mark('render.warmup.skipped',mode) end
end
function M.meshBatch(count,failed,skipped)
  if not M.active then return end
  report.meshJobs=(report.meshJobs or 0)+count
  report.meshFailures=(report.meshFailures or 0)+failed
  report.meshSkipped=(report.meshSkipped or 0)+skipped
  report.meshDone=true
  C.mark('render.meshBatch',{jobs=count,failures=failed,skipped=skipped})
end
function M.warmupDone()
  if M.active and not report.warmupDone then report.warmupDone=true;C.mark('render.warmup.done') end
end
function M.pose(id)
  if not M.active or not expected[id] then return end
  expected[id]=nil;remaining=remaining-1
  if not report.firstPoseMs then report.firstPoseMs=C.now();C.mark('worker.firstAcceptedPose',id) end
  if remaining==0 then report.allActivePosesMs=C.now();C.mark('worker.allInitialActivePoses') end
end
function M.workerBegin(cancel)
  if not M.active then return nil end
  workerAttempt=workerAttempt+1;report.workerDone=false;report.workerInstrumentationError=nil;cancelWorker=cancel
  report.workerWindows[workerAttempt]={queueBeginMs=C.now()}
  C.mark('worker.configureQueued.begin',workerAttempt)
  return serial,workerAttempt
end
function M.workerReport(token,attempt,data)
  if not M.active or token~=serial then return end
  local row=report.workerWindows[attempt]
  if row then row.reportReceivedMs=C.now();row.beginToReportMs=row.reportReceivedMs-row.queueBeginMs
    if row.queueEndMs then row.queueEndToReportMs=row.reportReceivedMs-row.queueEndMs end
    if row.enteredReceivedMs then row.enteredToReportMs=row.reportReceivedMs-row.enteredReceivedMs end
  end
  report.workerAttempts[#report.workerAttempts+1]={attempt=attempt,receivedAtMs=C.now(),data=data}
  if attempt==workerAttempt then
    report.workerDone=true;cancelWorker=nil
    if data.error then report.workerInstrumentationError=data.error end
  end
  C.mark('worker.configured.ack',attempt)
end
function M.workerQueued(token,attempt)
  if not M.active or token~=serial then return end
  local row=report.workerWindows[attempt]
  row.queueEndMs=C.now();row.queueSubmissionMs=row.queueEndMs-row.queueBeginMs
  C.mark('worker.configureQueued.end',attempt)
end
function M.workerEntered(token,attempt)
  if not M.active or token~=serial then return end
  local row=report.workerWindows[attempt]
  row.enteredReceivedMs=C.now();row.beginToEnteredAckMs=row.enteredReceivedMs-row.queueBeginMs
  C.mark('worker.begin.ack',attempt)
end
function M.audioBank(bank,demand,target,before,after,ms)
  report.audioBanks[#report.audioBanks+1]={bank=bank,demand=demand,targetPairs=target,existingPairs=before,preparedPairs=after,newPairs=after-before,allocationMs=ms}
end
function M.audioEmittersReady(pairs,mapped,unmapped,enabled,configured,newPairs)
  if not M.active then return end
  report.audio={enabled=enabled,configured=configured,preparedPairs=pairs,emitters=pairs*2,mapped=mapped,unmapped=unmapped,newPairs=newPairs,newEmitters=newPairs and newPairs*2}
  C.mark('audio.emitters.ready',report.audio)
end
function M.renderFrame(dtReal)
  if not M.active or report.primaryReadyMs then return end
  local f=report.renderFrames
  local ms=(dtReal or 0)*1000
  report.renderFrameCount=report.renderFrameCount+1
  report.maxRenderFrameDeltaMs=math.max(report.maxRenderFrameDeltaMs,ms)
  local at=C.now()
  local previous=report.lastRenderCallbackMs
  local previousRoot=report.lastRenderRootMs
  report.lastRenderCallbackMs=at
  report.lastRenderRootMs=C.rootMs
  local gap=previous and at-previous or 0
  report.maxRenderCallbackGapMs=math.max(report.maxRenderCallbackGapMs or 0,gap)
  local measured=previousRoot and math.max(0,C.rootMs-previousRoot) or 0
  local phase=report.lastWarmupPhase or 'preWarmup'
  local unmeasured=math.max(0,gap-measured)
  local groups=report.renderGapByPriorPhase
  local row=groups[phase]
  if not row then row={count=0,gapMs=0,instrumentedMs=0,unattributedMs=0,maxGapMs=0};groups[phase]=row end
  if previous then
    row.count=row.count+1;row.gapMs=row.gapMs+gap;row.instrumentedMs=row.instrumentedMs+measured
    row.unattributedMs=row.unattributedMs+unmeasured;row.maxGapMs=math.max(row.maxGapMs,gap)
  end
  if #f<2048 then f[#f+1]={atMs=at,deltaMs=ms,callbackGapMs=gap,priorPhase=phase,instrumentedMs=measured,unattributedMs=unmeasured} end
end
function M.renderPhase(phase)
  if M.active and not report.primaryReadyMs then report.lastWarmupPhase=phase end
end
-- Called by stable extension entry points, not replaced engine hook references.
function M.observe(key,original,...)
  local capture,rec=C,report
  if capture.observing or #capture.stack>0 then return original(...) end
  capture.observing=true
  if key=='onPreRender' then M.renderFrame(...) end
  local start,prior=capture.now(),capture.rootMs
  local function done(ok,...)
    capture.observing=false
    if C==capture and M.active then
      local elapsed=capture.now()-start
      local measured=capture.rootMs-prior
      local residual=math.max(0,elapsed-measured)
      capture.account('GE.callback.'..key..'.other',residual)
      local row=rec.callbackTotals[key]
      if not row then row={calls=0,totalMs=0,instrumentedChildMs=0,residualMs=0,maxMs=0};rec.callbackTotals[key]=row end
      row.calls=row.calls+1;row.totalMs=row.totalMs+elapsed;row.instrumentedChildMs=row.instrumentedChildMs+measured
      row.residualMs=row.residualMs+residual;row.maxMs=math.max(row.maxMs,elapsed)
      if key=='onUpdate' then M.poll() end
    end
    if not ok then error((...),0) end
    return ...
  end
  return done(pcall(original,...))
end
function M.run(fn,pool,benchmark,queuedMs)
  if not M.enabled then return fn(pool) end
  M.finish('superseded')
  local nativeBenchmark,benchmarkMs
  if M.autoNative and benchmark then
    local timer=hptimer()
    local ok,result=pcall(benchmark)
    benchmarkMs=timer:stop()
    nativeBenchmark=ok and result or {status='partial',error=tostring(result),unsafeCleanup=true}
  end
  serial=(serial or 0)+1;workerAttempt=0
  C=timing.new();expected={};remaining=0
  report={version=3,build='V1515',nativeActorFactory='direct-staticshape',requestedPool=pool or false,startedAt=os.date('!%Y-%m-%dT%H:%M:%SZ'),
    mission=getMissionFilename(),workerAttempts={},workerWindows={},audioBanks={},callbackTotals={},queuedBeforeCaptureMs=queuedMs,meshDone=false,warmupDone=false,workerDone=false,
    renderFrames={},renderGapByPriorPhase={},renderFrameCount=0,maxRenderFrameDeltaMs=0,
    notes={'Wall clock milliseconds from hptimer:stop(); inclusive scopes overlap their children, selfMs is exclusive of measured children.',
      'GE uses hptimer wall milliseconds; VLUA uses platform-dependent os.clock milliseconds. Never add worker time to GE elapsed wall time.',
      'Engine calls include blocking native work. Native asynchronous resource loading, GPU execution and IPC compilation are not directly instrumented.',
      'Deferred mesh batch may also contain unrelated PMs; see object-name categories. Dormant jobs do not send poses.',
      'Engine emitter preparation is synchronous; the audio result records allocation, not proof of audible playback.',
      'GE update/presentation scopes after the synchronous call include ordinary traffic work during the readiness wait; they are not pure setup cost.',
      'Capture adds timer, scope bookkeeping and checkpoint IO overhead. Unattributed wall time includes callback gaps, other engine work and concurrent activity.',
      'Callback residuals are exclusive of already measured child roots. Callbacks interrupted by capture termination and the initiating callback tail are not fully covered.',
      'Worker begin acknowledgement is a GE round trip, not isolated one-way queue latency. Worker CPU clock and GE wall clock are not subtracted from one another.',
      'GE request latency starts when the Lua queue request arrives; UI/IPC before that point is not measured. Final export time is outside readiness.',
      'Mission-load resource preparation completed before Start Ambient is outside this capture. Other GE extensions and asynchronous native work are not attributed individually.'}}
  report.nativeBenchmark=nativeBenchmark
  report.nativeBenchmarkPreludeMs=benchmarkMs
  report.settings=require('envTraffic/traffic/populationManager').getSettings()
  report.generalProfilerEnabled=require('envTraffic/diagnostics/profiler').isEnabled()
  local prefix='envtraffic_ambient_startup_'..os.date('%Y%m%d_%H%M%S')..'_'
  lastPath=storage.profile(prefix..serial..'.json')
  while FS:fileExists(lastPath) do serial=serial+1;lastPath=storage.profile(prefix..serial..'.json') end
  lastError=nil;M.active=true
  if nativeBenchmark and nativeBenchmark.unsafeCleanup then
    report.error='Native benchmark cleanup could not be verified; ambient spawn aborted'
    M.finish('native_benchmark_cleanup_failed')
    return false,'Native benchmark cleanup could not be verified; inspect startup JSON'
  end
  local installed,installError=pcall(function()
    C.call('GE.profiler.install',function()
      for _,path in ipairs(modules) do
        local module=require('envTraffic/'..path)
        M.attach(module)
      end
    end)
  end)
  if not installed then
    report.error=tostring(installError);M.finish('instrumentation_install_failed')
    return fn(pool)
  end
  report.syncStartMs=C.now();C.phase="sync"
  local ok,a,b=pcall(C.call,'GE.Start Ambient',fn,pool)
  report.syncFinishedMs=C.now();C.phase="deferred"
  report.syncDurationMs=report.syncFinishedMs-report.syncStartMs
  report.syncSucceeded=ok and a==true
  C.mark('GE.start.return',{ok=report.syncSucceeded})
  if not ok or not a then
    report.error=tostring(ok and b or a)
    M.finish('start_failed')
    if not ok then error(a,0) end
    return a,b
  end
  report.meshDone=require('envTraffic/presentation/pmMaterialFirst').snapshot().pendingMeshes==0
  if report.meshDone then C.mark('render.meshBatch.skipped') end
  write('waiting','deferred_startup') -- checkpoint even if the game is closed before readiness.
  return a,b
end
function M.poll()
  if not M.active or not report.syncFinishedMs then return end
  if not report.primaryReadyMs and report.meshDone and report.warmupDone and report.workerDone and remaining==0 then
    report.primaryReadyMs=C.now();report.primaryReadyDurationMs=report.primaryReadyMs-report.syncStartMs;C.mark('primary.ready')
  end
  if report.primaryReadyMs then M.finish(report.workerInstrumentationError and 'worker_instrumentation_failed' or 'complete')
  elseif C.now()-report.syncFinishedMs>=120000 then M.finish('readiness_timeout') end
end
return M
