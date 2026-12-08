local M={}
local im=ui_imgui
local ffi=require('ffi')
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

local ambientPool = im.IntPtr(50)
local ambientActiveTarget = im.IntPtr(35)
local parkedBudget = im.IntPtr(30)
local ambientRange = im.IntPtr(500)
local ambientRoadPriority = im.IntPtr(75)
local ambientForwardPressure = im.IntPtr(100)
local ambientForwardWindow = im.IntPtr(166)
local decisionTimingPercent = im.IntPtr(40)
local ambientAudioRadius = im.IntPtr(50)
local ambientSearch = im.ArrayChar(128)
local function renderAmbientControls(tf,audio,profileRows,snapshot)
  snapshot=snapshot or {}
  local a=tf.ambient or {}
  local standard=a.standardSettings or a
  local standardRunning=a.mode=='ambient'
  section('Ambient traffic population')
  if a.settingsError then im.TextWrapped('Population settings save failed: '..tostring(a.settingsError)) end
  im.TextWrapped('Standard ambient with a separate active-car target and reserve pool. Reserve cars stay dormant and hidden; off-camera recycling cycles their models into traffic for variety.')
  im.Text(string.format('Mode: %s    Allocated: %d    Active: %d    Dormant: %d',
    standardRunning and 'STANDARD' or 'OFF',a.allocated or 0,a.active or 0,a.dormant or 0))
  im.Text(string.format('Desired active: %d    Spawn spans indexed: %d',a.target or 0,a.roadSegments or 0))
  local ps=((snapshot.profiler or {}).populationSpawn or {})
  if ps.enabled and ps.samples>0 then
    local p=ps.latest or {}
    im.Text(string.format('Spawn trace: active deficit %d | inside deficit %d | awaiting pose %d | rejected candidates %d',
      p.targetShortfall or 0,p.insideShortfall or 0,p.waitingPose or 0,
      (ps.counters or {}).candidateAttempts or 0))
    im.TextWrapped('See Profiler > Ambient spawn and dormancy profiler for detailed causes.')
  end
  im.Text(string.format('Current-road segments: %d    Player speed: %.0f km/h    Forward bias: %.0f%%',
    a.priorityRoadSegments or 0,a.playerSpeedKph or 0,(a.directionBias or 0)*100))
  if not standardRunning then
    ambientPool[0]=standard.pool or 50
    if im.SliderInt('Total pool capacity (Active + Reserved) (next start)',ambientPool,10,200) then
      envTraffic.saTrafficSetAmbientSetting('pool',ambientPool[0])
    end
  else
    ambientPool[0]=a.allocated or 0
    im.Text(string.format('Reserved vehicles locked at %d until restart (active target is live)',a.allocated or 0))
  end
  ambientActiveTarget[0]=math.min(standard.activeTarget or 35,ambientPool[0])
  if im.SliderInt('Active cars target (live)',ambientActiveTarget,0,ambientPool[0]) then
    envTraffic.saTrafficSetAmbientSetting('activeTarget',ambientActiveTarget[0])
  end
  if not standardRunning then
    parkedBudget[0]=standard.parkedBudget or 30
    if im.SliderInt('Parked cars pool (next start)',parkedBudget,0,300) then
      envTraffic.saTrafficSetAmbientSetting('parkedBudget',parkedBudget[0])
    end
  end
  im.Text(string.format('Parked: %d placed | %d disturbed | %d reserve | %d allocated',a.parkedActive or 0,a.parkedDisturbed or 0,(a.parkedPool or 0)-(a.parkedActive or 0),a.parkedPool or 0))
  if a.parkedStatus then im.TextWrapped(a.parkedStatus) end
  im.Text(string.format('Effective active target: %d / %d reserved  |  Reserve swaps: %d (failed: %d)',
    math.min(standard.activeTarget or 35,standardRunning and (a.allocated or 0) or (standard.pool or 50)),
    standardRunning and (a.allocated or 0) or (standard.pool or 50),
    standardRunning and (a.reserveSwaps or 0) or 0,standardRunning and (a.reserveSwapFailures or 0) or 0))
  ambientRange[0]=standard.range or 500
  if im.SliderInt('Population radius (metres)',ambientRange,150,600) then
    envTraffic.saTrafficSetAmbientSetting('range',ambientRange[0])
  end
  ambientRoadPriority[0]=standard.roadPriority or 75
  if im.SliderInt('Current road priority (%)',ambientRoadPriority,0,100) then
    envTraffic.saTrafficSetAmbientSetting('roadPriority',ambientRoadPriority[0])
  end
  ambientForwardPressure[0]=standard.forwardPressure or 100
  if im.SliderInt('Forward density (%)',ambientForwardPressure,0,200) then
    envTraffic.saTrafficSetAmbientSetting('forwardPressure',ambientForwardPressure[0])
  end
  ambientForwardWindow[0]=standard.forwardSpawnWindow or 166
  if im.SliderInt('Forward spawn window (m)',ambientForwardWindow,100,500) then
    envTraffic.saTrafficSetAmbientSetting('forwardSpawnWindow',ambientForwardWindow[0])
  end
  local minimum=standardRunning and a.forwardSpawnMinimum or (standard.forwardSpawnWindow or 166)
  local maximum=standard.range or 500
  im.Text(string.format('Forward spawn: %.0f-%.0f m  |  Active above 40 km/h: %s',
    minimum,maximum,standardRunning and a.forwardSpawnActive and 'YES' or 'NO'))
  if (standard.forwardSpawnWindow or 166)>minimum+0.5 then
    im.Text(string.format('Minimum capped at %.0f m by the %.0f m population radius.',
      minimum,standard.range or 500))
  end
  im.TextWrapped('Visible-camera spawn rule: new vehicles within the minimum distance (166 m by default) are rejected; from that distance to the population radius, camera-visible spawns are allowed. Off-camera closer spawning keeps its existing distance/road rules. Above 40 km/h, forward placements also obey the minimum regardless of camera direction. Rear recycling is unchanged.')
  im.TextWrapped('Reserved capacity allocates distinct persistent vehicle/model slots (10-200) only when Standard traffic starts; the live active target (0-200, capped by the reserve) controls how many actually drive. Dormant reserves do not drive or show. Safe off-camera recycling swaps a different reserved vehicle into service, rotating model variety without exceeding the active target. This reuses the existing worker/PM fleet but a large reserve still costs startup memory and warmup time. Forward density controls how those active cars are distributed ahead.')
  if im.Button(standardRunning and 'Restart standard ambient' or 'Start standard ambient') then
    local ok,err=envTraffic.saTrafficQueueAmbient(ambientPool[0])
    if not ok then log('E','EnvTrafficUI','ambient traffic start failed: '..tostring(err)) end
  end
  im.SameLine()
  if standardRunning and im.Button('Stop standard traffic##ambient') then envTraffic.saTrafficDelete() end
  if standardRunning and im.Button('Force safe off-camera recycle') then
    envTraffic.saTrafficForceAmbientRecycle()
  end
  section('Ambient engine audio carriers')
  audio=audio or {}
  im.TextWrapped('V185: Fixed native sound hosts discovered from converter vehicle.json audio.pool metadata. Each car requests its preferred sound then ordered compatible fallbacks. No native host reload on traffic reassignment.')
  if im.Button(audio.standardEnabled and '[X] Standard engine audio' or '[ ] Standard engine audio') then
    envTraffic.saAudioAmbientSetEnabled(not audio.standardEnabled)
  end
  im.SameLine()
  if im.Button('Rebuild ALL sound voices (one-time)') then envTraffic.saAudioAmbientReset() end
  im.Text(string.format('Metadata voices: %d | prewarmed %d | assigned %d | audible %d',
    audio.familyCount or 0,audio.spawned or 0,audio.active or 0,audio.audible or 0))
  im.Text(string.format('Vehicle JSONs: %d enabled audio policies / %d selected | fallbacks active: %d | in-range unvoiced: %d',
    audio.metadataVehicles or 0,audio.metadataDiscovered or 0,audio.fallbackAssignments or 0,audio.unvoiced or 0))
  ambientAudioRadius[0]=math.floor(audio.standardRadius or 50)
  if im.SliderInt('Audio radius (metres)',ambientAudioRadius,10,200) then
    envTraffic.saAudioAmbientSetRadius(ambientAudioRadius[0])
  end
  im.TextWrapped('One carrier per preloaded sound type. When preferred is busy, compatible fallback hosts may serve other nearby cars. Reassignment is sticky and selection runs at 10 Hz.')
  im.Text(string.format('Candidates: %d scanned | %d in sphere | %d selected | Peak assigned: %d',
    audio.considered or 0,audio.inside or 0,audio.selected or 0,audio.peakActive or 0))
  im.Text(string.format('Carriers: spawned %d | failures %d | assignments %d | releases %d',
    audio.spawns or 0,audio.failedSpawns or 0,audio.assignments or 0,audio.releases or 0))
  im.Text(string.format('Profile counters: audio packets %d | continuous moves %d | move errors %d | volume writes %d | gain errors %d',
    audio.commands or 0,audio.moves or 0,audio.moveFails or 0,audio.fadeWrites or 0,audio.fadeFails or 0))
  im.Text(string.format('Discontinuous recycled-car jumps suppressed: %d',audio.teleportGuards or 0))
  im.Text(string.format('Spatial step: latest %.3f m, peak %.3f m | Gain API: %s',
    audio.lastStepMeters or 0,audio.maxStepMeters or 0,tostring(audio.volumeApi or 'unknown')))
  local audioCosts={}
  for _,r in ipairs(profileRows or {}) do
    if r.name=='audio.poolUpdate' or r.name=='audio.poolFollow' or r.name=='audio.candidateSelect' then
      audioCosts[r.name]=r
    end
  end
  local updateCost=audioCosts['audio.poolUpdate']
  local followCost=audioCosts['audio.poolFollow']
  local selectCost=audioCosts['audio.candidateSelect']
  if updateCost or followCost then
    im.Text(string.format('Measured GELua: pool update %.3f ms/s | follow %.3f ms/s | candidate scan %.3f ms/s (nested)',
      updateCost and updateCost.msPerSec or 0,followCost and followCost.msPerSec or 0,
      selectCost and selectCost.msPerSec or 0))
    im.Text(string.format('Audio follow p95 %.3f ms/frame, p99 %.3f ms/frame',
      followCost and followCost.p95Ms or 0,followCost and followCost.p99Ms or 0))
  else
    im.TextWrapped('Enable Profiler to measure audio.poolUpdate, audio.candidateSelect and audio.poolFollow.')
  end
  im.TextWrapped('GELua scopes omit native JBeam/FMOD cost. Compare frame pacing with V183.7 (8 generic voices): this metadata-driven pool prewarms one host per distinct requested sound (typically 14), plus an optional dedicated manual I6.')
  if audio.families then
    for _,family in ipairs(audio.families) do
      local who=family.manual and 'Manual test' or (family.model or (family.ownerId and tostring(family.ownerId) or 'unassigned'))
      im.Text(string.format('%s  :  %s%s',family.preset,who,family.spawned and '' or ' [prewarming]'))
    end
  end
  if audio.lastError then im.TextWrapped('Audio warning: '..tostring(audio.lastError)) end
  section('AI decision timing')
  decisionTimingPercent[0]=envTraffic.saTrafficGetDecisionTimingPercent() or 40
  if im.SliderInt('AI decision timing (%)',decisionTimingPercent,25,100) then
    envTraffic.saTrafficSetDecisionTimingPercent(decisionTimingPercent[0])
  end
  im.SameLine()
  if im.Button('Default timing (40%)') then envTraffic.saTrafficSetDecisionTimingPercent(40) end
  im.SameLine()
  if im.Button('SR15 (100%)') then envTraffic.saTrafficSetDecisionTimingPercent(100) end
  im.TextWrapped('40% default shortens stall/recovery/reroute patience. Physics and AI update Hz, collision, and the duration of active manoeuvres are unchanged.')
  section('Population diagnostics')
  im.Text(string.format('Active fleet: %d / %d allocated | Dormant reserves: %d | Requested active: %d',
    a.active or 0,a.allocated or 0,a.dormant or 0,a.target or 0))
  im.Text(string.format('Initially placed: %d    Forward active/target: %d/%d    Shortfall: %d',
    a.initialPlaced or 0,a.forwardActive or 0,a.forwardTarget or 0,a.forwardDeficit or 0))
  im.Text(string.format('Approaching: %d    Available donors: %d    Forward protected: %d',
    a.approachActive or 0,a.forwardSourceCandidates or 0,a.forwardProtected or 0))
  im.Text(string.format('Forward flow: %d same direction | %d oncoming',
    a.forwardSameDirection or 0,a.forwardOncoming or 0))
  im.Text(string.format('Forward moves: %d    Forward searches: %d    Far visible arrivals: %d',
    a.forwardMoves or 0,a.forwardAttempts or 0,a.visibleFarAdmitted or 0))
  im.Text(string.format('Activated: %d    Retired: %d    Recycled: %d    Worker failures: %d',
    a.activated or 0,a.retired or 0,a.recycled or 0,a.workerFailures or 0))
  im.Text(string.format('Forward placement failures: %d', a.forwardSearchFailures or 0))
  im.Text(string.format('Emergency dormant: overspeed %d (300 km/h) | overspeed detections %d | Pending handoff %d',
    a.overspeedQuarantined or 0,a.overspeedDetections or 0,a.emergencyPending or 0))
  im.Text(string.format('Within %.0f m: %d / %d target | Outside: %d | Shortfall: %d',
    a.range or 500,a.insideActive or 0,a.insideTarget or 0,
    a.outsideActive or 0,a.insideShortfall or 0))
  im.Text(string.format('Radius refills: %d | Donor relocations: %d | Failed searches: %d',
    a.radiusRefills or 0,a.radiusRecycles or 0,a.radiusSearchFailures or 0))
  im.Text(string.format('Normal recycle: %.0f m | Forced recycle: %.0f m',
    a.normalRecycleMeters or 375,a.forcedRecycleMeters or 475))
  im.Text(string.format('Rear >100 m off-frustum: %d candidates | %d recycled | %d made dormant',
    a.rearRecycleCandidates or 0,a.forcedRearRecycles or 0,a.forcedRearDormant or 0))
  im.Text(string.format('Beyond forced ring: %d candidates | %d recycled | %d made dormant | %d placement failures',
    a.longRangeCandidates or 0,a.longRangeRecycled or 0,a.longRangeDormant or 0,a.longRangeNoSlot or 0))
  im.Text(string.format('Candidate tests: %d    Road rejected: %d    Occupied: %d',
    a.attempts or 0,a.rejectedRoad or 0,a.rejectedOccupied or 0))
  im.Text(string.format('Near-visible rejected: %d    Distance/direction rejected: %d',
    a.rejectedVisible or 0,a.rejectedRange or 0))
  im.Text(string.format('Indexed road edges: %d / %d graph | Spawn spans: %d (split edges: %d)',
    a.roadIndexedEdges or 0,a.roadGraphEdges or 0,a.roadSegments or 0,a.roadSplitEdges or 0))
  im.Text(string.format('Single-sided: %d | Map filters: private %d / drive %d / width %d / short length %d',
    a.roadSingleSided or 0,
    a.roadFilteredPrivate or 0,a.roadFilteredDrivability or 0,
    a.roadFilteredWidth or 0,a.roadFilteredLength or 0))
  im.Text(string.format('Purpose exclusions: redundant %d | parking access %d | terminal access %d',a.roadFilteredRedundant or 0,a.roadFilteredParking or 0,a.roadFilteredTerminal or 0))
  im.Text(string.format('Spawn: success %d | policy %d | direction %d | lane occupied %d | visible-near %d | distance %d',
    a.slotSuccess or 0,a.rejectedPolicy or 0,a.rejectedDirection or 0,
    a.rejectedOccupied or 0,a.rejectedVisible or 0,a.rejectedRange or 0))
  im.Text(string.format('Routes: build failed %d | wrong road %d | occupied %d | outside radius %d | budget %d',
    a.rejectedRouteBuild or 0,a.rejectedRouteMismatch or 0,
    a.rejectedRouteOccupied or 0,
    a.rejectedRouteRange or 0,a.rejectedRouteBudget or 0))
  im.Text(string.format('Search exhausted: %d | No eligible candidate: %d | Last slot failure: %s',
    a.searchExhausted or 0,a.noCandidateRoads or 0,tostring(a.lastSlotFailure or 'none')))
  im.TextWrapped('Last event: '..tostring(a.lastEvent or 'none'))
  section('Find traffic vehicles')
  im.InputText('Search by car ID, model or state##ambientSearch',ambientSearch,128)
  local needle=ffi.string(ambientSearch):lower()
  local found=0
  for _,r in ipairs(envTraffic.saTrafficGetAmbientRows()) do
    if needle=='' or tostring(r.id):find(needle,1,true) or (r.model or ''):lower():find(needle,1,true)
        or r.status:lower():find(needle,1,true) then
      found=found+1
      if found<=60 then
        im.Text(string.format('#%d  %-13s  %s  %s',r.id,r.model,r.status,
          r.distance and string.format('%.0fm',r.distance) or 'camera unavailable'))
      end
    end
  end
  if found>60 then im.Text(string.format('Showing 60 of %d matches. Narrow your search.',found))
  elseif found==0 then im.TextUnformatted('No matching traffic vehicles.') end
  if tf.lastError then im.TextWrapped('Fleet error: '..tostring(tf.lastError)) end
  im.Separator()
  im.TextWrapped('Radius is a distribution target, not only a spawn distance. Unseen cars outside the radius can be moved back in when needed; normal retirement begins 75 m beyond it and forced retirement begins 175 m beyond it. Cars outside the forced ring can be reclaimed even if visible, except for manual, player-interacted or physics-owned cars. Unusable road slots are rejected; dormant reserves remain allocated. Management is rate-limited to 2-3 Hz.')
end
function M.render(tf,snapshot)
  renderAmbientControls(tf,snapshot.ambientAudio,(snapshot.profiler or {}).rows,snapshot)
end

return M
