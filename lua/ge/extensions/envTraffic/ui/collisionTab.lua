local M={}
local im=ui_imgui
local worldCaptureMessage=nil
local carrierCaptureMessage=nil
local function renderCarrierCaptureControl()
  local status=envTraffic.saCarrierCaptureStatus()
  im.SameLine()
  if im.Button(status.active and 'Stop & Save Carrier Capture##carrier' or 'Start Carrier Capture (Manual)##carrier') then
    local ok,why
    if status.active then ok,why=envTraffic.saCarrierCaptureStop()
    else ok,why=envTraffic.saCarrierCaptureStart() end
    if not ok then carrierCaptureMessage=tostring(why);log('W','EnvTrafficUI',carrierCaptureMessage)
    else carrierCaptureMessage=nil end
  end
end

local atlasPredictionMs = im.FloatPtr(33.0)
local atlasGhostShellMarginM = im.FloatPtr(0.15)
local atlasGhostShellHeightChangeM = im.FloatPtr(0)
local atlasGhostShellVerticalOffsetM = im.FloatPtr(0)
local atlasGhostGrowthScale = im.FloatPtr(0.22)
local atlasGhostStretchCurve = im.FloatPtr(0)
local atlasSaSweepScale = im.FloatPtr(1)
local atlasSaSweepCurve = im.FloatPtr(0)
local atlasSaSweepSquish = im.FloatPtr(0)
local atlasGhostPreviewEnabled = im.BoolPtr(false)
local atlasGhostPreviewSpeedKmh = im.FloatPtr(60)
local function controlsHelp(short,detail)
  im.TextUnformatted(short..'  [?]')
  if type(im.IsItemHovered)=='function' and type(im.SetTooltip)=='function'
    and im.IsItemHovered() then
    im.SetTooltip(detail)
  end
end
local function controlsInputWidth()
  if type(im.PushItemWidth)=='function' and type(im.PopItemWidth)=='function' then
    im.PushItemWidth(180)
    return true
  end
  return false
end
local function controlsEndInputWidth(pushed)
  if pushed and type(im.PopItemWidth)=='function' then im.PopItemWidth() end
end
function M.renderJBeamCollision(tf)
  if im.Button('Atlas JBeam Impact Tuner (separate window)') then
    if extensions and extensions.load then
      extensions.load('atlasSharedUI')
      if extensions.atlasSharedUI then extensions.atlasSharedUI.show() end
    end
  end
  local snap=envTraffic.saCrashSnapshotStatus()
  if snap.active then
    if im.Button(snap.saving and 'Saving Crash Snapshot...' or 'Stop Crash Snapshot##nativeCrash') and not snap.saving then
      local ok,why=envTraffic.saCrashSnapshotStop()
      if not ok then log('E','EnvTrafficUI','Crash snapshot: '..tostring(why)) end
    end
    im.Text(string.format('Recording: %.1fs | %d frames | %d worker impulses | %d Atlas reactions | %d native batches',
      snap.elapsedS or 0,snap.frames or 0,snap.workerImpulses or 0,snap.atlasReactions or 0,snap.nativePackets or 0))
  else
    if im.Button('Start Crash Snapshot##nativeCrash') then
      local ok,why=envTraffic.saCrashSnapshotStart()
      if not ok then log('E','EnvTrafficUI','Crash snapshot: '..tostring(why)) end
    end
    if snap.path then im.TextWrapped('Last crash JSON: '..snap.path) end
    if snap.error then im.TextWrapped('Crash snapshot error: '..tostring(snap.error)) end
  end
  im.TextWrapped('Records native player rotation, worker contact/ghost rows, Atlas JBeam node impacts and native forces. Stop to save JSON in /temp/envtraffic/profiling/. Requires Atlas V054 for full native recording.')
  local modes=tf.presentationAB or {}
  im.Separator()
  im.TextUnformatted('Predictive contacts')
  atlasPredictionMs[0]=modes.atlasPredictionMs or 33
  local pushed=controlsInputWidth()
  if im.InputFloat('SA-to-JBeam relative sweep horizon (ms)',atlasPredictionMs,0,0,'%.3f') then
    atlasPredictionMs[0]=envTraffic.saTrafficSetAtlasPredictionMs(atlasPredictionMs[0])
  end
  controlsEndInputWidth(pushed)
  im.TextWrapped("Native rigid boxes retain their true dimensions. The SA-to-JBeam sweep uses each pair's relative velocity over the horizon above. Traffic Debug draws yellow predictions and a label above the JBeam vehicle.")
  im.Separator()
  im.TextUnformatted('SA COL presentation alignment (V326)')
  if im.Button(modes.atlasVisualAlignmentEnabled and 'SA visual contact alignment: ON' or 'SA visual contact alignment: OFF') then
    envTraffic.saTrafficSetAtlasVisualAlignmentEnabled(not modes.atlasVisualAlignmentEnabled)
  end
  im.TextWrapped('Real SA COL overlap is tested first. When absent, the SA spheres/faces use the latest displayed chassis pose for a predictive JBeam-only contact. No positional depenetration is applied to presentation-only contacts. Traffic/world collisions remain physical.')
  im.TextUnformatted('SA authored COL directional sweep (fleet + manual GELua)')
  if im.Button(modes.pairPredictionEnabled~=false and 'SA-to-SA predictive contacts (B1): ON' or 'SA-to-SA predictive contacts (B1): OFF') then
    envTraffic.saTrafficSetPairPredictionEnabled(modes.pairPredictionEnabled==false)
  end
  im.TextWrapped('B1 predicts synchronized relative COL motion for fleet-to-fleet and manual-to-fleet impacts. Physical COL is always tested first; prediction has no penetration correction or friction. Uses the SA sweep scale, curve, squish and lookahead below, but has an independent ON/OFF switch.')
  if im.Button(modes.atlasSaSweepEnabled and 'SA-to-JBeam swept collision: ON' or 'SA-to-JBeam swept collision: OFF') then
    envTraffic.saTrafficSetAtlasSaSweepEnabled(not modes.atlasSaSweepEnabled)
  end
  atlasSaSweepScale[0]=modes.atlasSaSweepScale or 1
  if im.SliderFloat('SA sweep scale##saCapsule',atlasSaSweepScale,0,3,'%.3f') then
    atlasSaSweepScale[0]=envTraffic.saTrafficSetAtlasSaSweepScale(atlasSaSweepScale[0])
  end
  atlasSaSweepCurve[0]=modes.atlasSaSweepCurve or 0
  if im.SliderFloat('SA low-speed reduction curve##saSweepCurve',atlasSaSweepCurve,0,3,'%.2f') then
    atlasSaSweepCurve[0]=envTraffic.saTrafficSetAtlasSaSweepCurve(atlasSaSweepCurve[0])
  end
  atlasSaSweepSquish[0]=modes.atlasSaSweepSquish or 0
  if im.SliderFloat('SA trailing-edge squish##saSquish',atlasSaSweepSquish,0,1,'%.2f') then
    atlasSaSweepSquish[0]=envTraffic.saTrafficSetAtlasSaSweepSquish(atlasSaSweepSquish[0])
  end
  im.TextWrapped('Squish 0 retains the entire V330 sweep; squish 1 pulls the trailing capsule endpoint up to its leading endpoint. The leading reach stays fixed; the effect follows signed travel direction. In B1 physical COL always remains present, even at maximum squish. The experimental Atlas sweep can still trim its original capsule.')
  im.TextWrapped('SA COL spheres are swept relative to each native JBeam velocity using the worker SA horizon. Curve 0 retains linear motion; higher values reduce low-speed reach. Terrain and SA-to-SA contacts keep their own geometry.')
  im.Separator()
  im.TextUnformatted('Native Atlas rigid contact geometry')
  im.TextWrapped('Native boxes keep their actual dimensions. ON selects rigid boxes instead of live triangles; prediction uses pair-relative sweeps, shown yellow in Traffic Debug.')
  if im.Button(modes.atlasGhostShellEnabled and 'Native rigid boxes: ON' or 'Native rigid boxes: OFF') then
    envTraffic.saTrafficSetAtlasGhostShellEnabled(not modes.atlasGhostShellEnabled)
  end
  atlasGhostShellMarginM[0]=modes.atlasGhostShellMarginM ~= nil and modes.atlasGhostShellMarginM or 0.15
  atlasGhostShellHeightChangeM[0]=modes.atlasGhostShellHeightChangeM ~= nil and modes.atlasGhostShellHeightChangeM or 0
  atlasGhostShellVerticalOffsetM[0]=modes.atlasGhostShellVerticalOffsetM ~= nil and modes.atlasGhostShellVerticalOffsetM or 0
  atlasGhostGrowthScale[0]=modes.atlasGhostShellGrowthScale ~= nil and modes.atlasGhostShellGrowthScale or 0.22
  atlasGhostStretchCurve[0]=modes.atlasGhostStretchCurve or 0
  atlasGhostPreviewEnabled[0]=modes.atlasGhostShellPreviewEnabled==true
  atlasGhostPreviewSpeedKmh[0]=modes.atlasGhostShellPreviewSpeedKmh or 60
  pushed=controlsInputWidth()
  if im.InputFloat('Shift reference side padding (m)',atlasGhostShellMarginM,0,0,'%.3f') then
    atlasGhostShellMarginM[0]=envTraffic.saTrafficSetAtlasGhostShellMarginM(atlasGhostShellMarginM[0])
  end
  if im.InputFloat('Shift reference height change (m)',atlasGhostShellHeightChangeM,0,0,'%.3f') then
    atlasGhostShellHeightChangeM[0]=envTraffic.saTrafficSetAtlasGhostShellHeightChangeM(atlasGhostShellHeightChangeM[0])
  end
  if im.InputFloat('Passive shell vertical offset (m)',atlasGhostShellVerticalOffsetM,0,0,'%.3f') then
    atlasGhostShellVerticalOffsetM[0]=envTraffic.saTrafficSetAtlasGhostShellVerticalOffsetM(atlasGhostShellVerticalOffsetM[0])
  end
  im.TextUnformatted('Blue reference-preview stretch (visual only)')
  if im.SliderFloat('Stretch scale##ghostGrowth',atlasGhostGrowthScale,0,3,'%.3f') then
    atlasGhostGrowthScale[0]=envTraffic.saTrafficSetAtlasGhostGrowthScale(atlasGhostGrowthScale[0])
  end
  if im.SliderFloat('Low-speed reduction curve##ghostCurve',atlasGhostStretchCurve,0,3,'%.2f') then
    atlasGhostStretchCurve[0]=envTraffic.saTrafficSetAtlasGhostStretchCurve(atlasGhostStretchCurve[0])
  end
  controlsEndInputWidth(pushed)
  controlsHelp('These sliders affect only the optional blue comparison preview.',
    'Neither slider changes collisions or yellow relative predictions. Physical JBeam boxes never stretch.')
  im.Separator()
  im.TextUnformatted('Blue rigid-box stretch preview (visual only)')
  if im.Checkbox('Enable blue stretched-box preview##ghostPreview',atlasGhostPreviewEnabled) then
    envTraffic.saTrafficSetAtlasGhostPreviewEnabled(atlasGhostPreviewEnabled[0])
  end
  if atlasGhostPreviewEnabled[0] then
    pushed=controlsInputWidth()
    if im.InputFloat('Hypothetical speed (km/h)',atlasGhostPreviewSpeedKmh,0,0,'%.1f') then
      atlasGhostPreviewSpeedKmh[0]=envTraffic.saTrafficSetAtlasGhostPreviewSpeedKmh(atlasGhostPreviewSpeedKmh[0])
    end
    controlsEndInputWidth(pushed)
    local direction=modes.atlasGhostShellPreviewDirection or 0
    if im.Button('Direction: '..(modes.atlasGhostShellPreviewDirectionName or 'Live / forward at rest')..' (cycle)') then
      envTraffic.saTrafficSetAtlasGhostPreviewDirection((direction+1)%7)
    end
    im.TextUnformatted('Preview never changes worker speed or collisions.')
  end
  local info=modes.atlasGhostShellPreviewInfo or {}
  if info.bodyWidthM then
    im.TextUnformatted(string.format('Speed %.1f km/h | Body W %.2f / L %.2f / H %.2f m',
      info.displaySpeedKmh or 0,info.bodyWidthM,info.bodyLengthM,info.bodyHeightM))
    im.TextUnformatted(string.format('Right +%.2f / Left +%.2f m | Front +%.2f / Rear +%.2f m',
      info.xPlus,info.xMinus,info.yPlus,info.yMinus))
    im.TextUnformatted(string.format('Up +%.2f / Down +%.2f m | Curve %.0f%% of V328',info.zPlus,info.zMinus,(info.curveWeight or 1)*100))
  else
    im.TextUnformatted('No sampled JBeam yet. Preview enables native pose sampling.')
  end
  controlsHelp('Blue preview is independent of green boxes and yellow relative sweeps.',
    'The blue shell uses the selected preview speed and direction only. Turning it off restores the normal Traffic Debug view. It does not affect collision physics.')
end
local function renderWorldCollisionForensics(world,b)
  world=world or {}
  im.Separator()
  im.TextUnformatted('World Collision Forensics (GE + VLUA)')
  local selected=envTraffic.saTrafficGetWorldCaptureSelection()
  im.TextUnformatted(selected and ('Camera-attached VLUA traffic car: #'..tostring(selected))
    or 'No traffic car selected (attach the camera to a VLUA traffic car).')
  if world.active then
    im.Text(string.format('World trace: %s ID %s | %d rows | %d dropped',
      world.kind or '?',tostring(world.carId or 'manual'),world.rows or 0,world.dropped or 0))
    if im.Button('Stop & Save World Capture') then
      local ok,reason=envTraffic.saWorldCaptureStop()
      if not ok then worldCaptureMessage=tostring(reason);log('E','EnvTrafficUI',worldCaptureMessage)
      else worldCaptureMessage=nil end
    end
    renderCarrierCaptureControl()
  elseif world.saving then
    im.TextUnformatted('Saving world capture and final VLUA reports...')
    renderCarrierCaptureControl()
  else
    im.TextWrapped('Traffic capture follows the camera-attached VLUA traffic car. Manual capture follows the selected GELua car, helicopter, airplane, or hovercraft. Only one world capture can run at a time.')
    if im.Button('Start World Capture (Traffic)') then
      local ok,reason=envTraffic.saWorldCaptureStart(nil,'traffic')
      if not ok then
        worldCaptureMessage=tostring(reason or 'No traffic car selected')
        log('W','EnvTrafficUI',worldCaptureMessage)
      else worldCaptureMessage=nil end
    end
    im.SameLine()
    if envTraffic.saWorldCaptureHasManualTarget() and im.Button('Start World Capture (Manual)') then
      local ok,reason=envTraffic.saWorldCaptureStart(nil,'manual')
      if not ok then
        worldCaptureMessage=tostring(reason)
        log('E','EnvTrafficUI',worldCaptureMessage)
      else worldCaptureMessage=nil end
    end
    renderCarrierCaptureControl()
  end
  local carrierStatus=envTraffic.saCarrierCaptureStatus()
  if carrierStatus.active then
    im.Text(string.format('Carrier trace: GELua #%d / native #%d | %d frames | %d dropped',
      carrierStatus.geluaId,carrierStatus.carrierId,carrierStatus.rows,carrierStatus.dropped))
  end
  if carrierCaptureMessage then im.TextWrapped('Carrier capture: '..carrierCaptureMessage) end
  if carrierStatus.path then im.TextWrapped('Last carrier capture: '..carrierStatus.path) end
  if carrierStatus.error then im.TextWrapped('Carrier capture error: '..carrierStatus.error) end
  im.TextWrapped('Carrier trace records GELua physics/presentation, native soft-body axes, live position, commanded absolute/relative quaternions and pose error. Stop to save JSON in /temp/envtraffic/profiling/.')
  if worldCaptureMessage then im.TextWrapped('World capture: '..worldCaptureMessage) end
  if world.path then im.TextWrapped('Last world capture: '..tostring(world.path)) end
  if world.error then im.TextWrapped('World capture error: '..tostring(world.error)) end
end

function M.renderDffDummyDebug()
  local enabled=envTraffic.saTrafficGetDebugDummiesEnabled()
  local enabledPtr=im.BoolPtr(enabled==true)
  if im.Checkbox('Draw DFF dummy markers and names##trafficDummies',enabledPtr) then
    envTraffic.saTrafficSetDebugDummiesEnabled(enabledPtr[0])
  end
  im.TextWrapped('DFF frames from vehicle.json.dummies: magenta = invisible dummy, blue = named mesh pivot. Names are drawn at their true vehicle-local positions. This overlay is independent from traffic debug and labels only nearby vehicles.')
end

function M.renderTrafficDebug(tf,world,b,triangleStatus)
  local navDebug=envTraffic.managedNavigationDebug()
  if im.Button(navDebug and 'AI Navigation Debug: ON' or 'AI Navigation Debug: OFF') then
    envTraffic.setManagedNavigationDebug(not navDebug)
  end
  if navDebug then im.TextWrapped('Blue: road path | Yellow: waypoint | Purple: assigned target | Green/red: clear/hit probes | Orange: vehicle envelopes') end
  if im.Button(tf.debug and 'Hide traffic debug' or 'Show traffic debug') then
    tf.debug=envTraffic.saTrafficToggleDebug()
  end
  if tf.debug then
    im.Text(string.format('VLua debug: fleet %d | eligible %d | within 135m %d | labels %d | manual labels %d',
      tf.debugVluaTotal or 0,tf.debugVluaEligible or 0,
      tf.debugVluaNearby or 0,tf.debugVluaLabels or 0,tf.debugManualLabels or 0))
    local cameraFilter=envTraffic.saTrafficGetInspectorCamera()
    if cameraFilter.lineFilterCarId then
      im.Text('Attached-car route-only filter: #'..tostring(cameraFilter.lineFilterCarId))
      if im.SmallButton('Show all traffic routes##trafficDebugFilter') then
        envTraffic.saTrafficSetAttachedLineOnly(false)
      end
    end
  end
  if triangleStatus and triangleStatus.collisionEnabled then
    im.TextWrapped('LIVE TRIANGLE PHYSICS TEST: cyan native triangles are the contact surface. The green rigid Atlas boxes are legacy/fallback reference geometry, NOT the active live-triangle narrowphase.')
  end
  local vp=tf.vluaTraffic or {}
  local cc=vp.chassisContacts or {}
  im.Text(string.format('Chassis tested %d  contacts %d  impulses %d  B1 predicted %d (cumulative)',
    cc.tested or 0,cc.contacts or 0,cc.impulses or 0,cc.predicted or 0))
  local atlasInfo=(tf.nativePlayerCollision or {}).atlas or {}
  if tf.debug then
    local shift=atlasInfo.collisionShift or {}
    im.Text(string.format('Atlas collider extension vector: %.3f m | XYZ (%.3f, %.3f, %.3f) m | sim pace: %.2fx',
      shift.meters or 0,shift.x or 0,shift.y or 0,shift.z or 0,atlasInfo.simRate or 1))
    im.Text(string.format('Atlas lookahead component: %.3f m | stretch enabled: %s',
      atlasInfo.predictedMeters or 0,shift.enabled and 'YES' or 'NO'))
  end
  renderWorldCollisionForensics(world,b)
  controlsHelp('Collision legend and debug geometry',
    'Physics/render overlay: cyan collision pose, magenta render pose, yellow offset. SA COL debug follows the presentation base when enabled; swept capsule endpoint/connecting lines show motion extension. Native JBeam: BLUE original rigid boxes, GREEN stretched worker collider, bright BLUE hypothetical stretch preview; YELLOW native force point, ORANGE worker contact point. GTA chassis: cyan physical box, teal COL capsules, orange authored COL triangles (unchanged for terrain and traffic pairs).')
end

-- Opt-in read-only visualization of genuine live node-connected triangles.
function M.renderTriangleDebug(d,workers)
  d=d or {}
  if im.Checkbox('Draw live JBeam triangles##liveTriangleDebug',im.BoolPtr(d.enabled==true)) then
    envTraffic.saTriangleDebugSetEnabled(not d.enabled)
  end
  im.TextWrapped('Live JBeam topology: debug view and opt-in deforming triangle contacts. The rigid-box alternative remains at the actual native pose. Atlas force delivery is unchanged.')
  if im.Checkbox('Use live triangles for SA collisions (experimental)##liveTriangleCollision',
      im.BoolPtr(d.collisionEnabled==true)) then
    envTraffic.saTriangleCollisionSetEnabled(not d.collisionEnabled)
  end
  if d.collisionEnabled then
    im.TextWrapped('Live deforming triangles are selected only with native rigid boxes OFF. With rigid boxes ON, pair-relative sphere sweeps supply prospective contacts. The native boxes themselves never stretch.')
    im.Text(string.format('Live mesh samples %d | topology refreshes %d | last Atlas pose %s',
      d.collisionFrames or 0,d.collisionTopologyChanges or 0,tostring(d.collisionLastSerial or 0)))
    local anyWorker=false
    for carrierId,worker in pairs(workers or {}) do
      anyWorker=true
      im.Text(string.format('Worker %s: %s | %d JBeam triangles | tests %d | hits %d | box fallbacks %d',
        tostring(carrierId),worker.triangleReady and 'LIVE SURFACE ACTIVE' or 'BOX FALLBACK (waiting for fresh mesh)',
        worker.triangleCount or 0,worker.triangleTests or 0,
        worker.triangleHits or 0,worker.boxFallbacks or 0))
    end
    if not anyWorker then im.TextUnformatted('Worker: waiting for VLUA collision carrier') end
  end
  if d.enabled then
    local th=im.FloatPtr(d.thresholdM or .12)
    if im.SliderFloat('Deformation highlight threshold (m)',th,.005,1,'%.3f') then
      envTraffic.saTriangleDebugSetThreshold(th[0])
    end
    if im.Checkbox('Show undeformed Atlas reference triangles##liveReference',im.BoolPtr(d.reference==true)) then
      envTraffic.saTriangleDebugSetReference(not d.reference)
    end
    if im.Checkbox('Show live node dots##liveNodes',im.BoolPtr(d.nodes~=false)) then
      envTraffic.saTriangleDebugSetNodes(not d.nodes)
    end
    if d.nodes~=false then
      local nodeRadius=im.FloatPtr(d.nodeDotRadiusM or .055)
      if im.SliderFloat('Node dot radius (m)',nodeRadius,.002,.30,'%.3f') then
        envTraffic.saTriangleDebugSetNodeDotRadius(nodeRadius[0])
      end
    end
    if im.Checkbox('Draw node displacement vectors##liveDisplacement',im.BoolPtr(d.vectors~=false)) then
      envTraffic.saTriangleDebugSetVectors(not d.vectors)
    end
    im.TextWrapped(string.format('JBeam %s #%s | drawn triangles %d / eligible %d | live nodes %d | total topology entries %d',
      tostring(d.model or '?'),tostring(d.vehicleId or '-'),d.sampledTriangles or 0,
      d.availableTriangles or 0,d.sampledNodes or 0,d.topologyEntries or 0))
    im.Text(string.format('Displaced nodes %d | affected triangles %d | maximum %.3f m | RMS %.3f m',
      d.deformedNodes or 0,d.deformedTriangles or 0,d.maxDeltaM or 0,d.rmsDeltaM or 0))
    if d.hasLiveMesh and (d.sampledTriangles or 0)>0 then
      im.TextUnformatted(string.format('LIVE NODES SAMPLED: %d triangles, %d nodes',
          d.sampledTriangles or 0,d.sampledNodes or 0))
    else
      im.TextWrapped('NOT DRAWING LIVE TRIANGLES. No box overlay is substituted. Check the diagnostic below.')
    end
    im.TextWrapped('Cyan = live undeformed edges and node dots; amber = displaced; red = severe deformation; purple = reference; yellow = node displacement.')
    im.TextWrapped('Samples at up to 30 Hz alongside Atlas pose updates. No triangle, node-dot or displacement-vector display limits; rendering cost scales with actual JBeam topology. The undeformed reference comes from Atlas build-time calibration.')
    im.TextWrapped(string.format('Debug draw submitted: %d primitives | %s',
      d.submittedDrawPrimitives or 0,tostring(d.renderDiagnostic or 'Not rendered yet')))
    im.Text(string.format('Node dots drawn %d | displacement vectors drawn %d | render passes %d',
      d.drawnNodeDots or 0,d.drawnDisplacementVectors or 0,d.drawPasses or 0))
    if d.drawError then im.TextWrapped('RENDER FAILURE: '..tostring(d.drawError)) end
    if d.reason then im.TextWrapped('Triangle diagnostic: '..tostring(d.reason)) end
  else
    im.TextUnformatted('Triangle drawing off. Collision sampling remains active only if the experimental collision checkbox is enabled.')
  end
end

return M
