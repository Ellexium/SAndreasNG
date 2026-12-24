local M={}
local im=ui_imgui
local ffi=require('ffi')
local bodySliding=require('envTraffic/ui/bodySlidingTab')
local aircraftStructures=require('envTraffic/ui/aircraftStructuresTab')
local worldCaptureMessage,carrierCaptureMessage

local function check(match,label,value,set,aliases)
  if match(label,aliases) then
    local ptr=im.BoolPtr(value==true)
    if im.Checkbox(label,ptr) then set(ptr[0]) end
  end
end
local function slider(match,label,value,lo,hi,format,set,aliases)
  if match(label,aliases) then
    local ptr=im.FloatPtr(value)
    if im.SliderFloat(label,ptr,lo,hi,format) then set(ptr[0]) end
  end
end
local function input(match,label,value,format,set,aliases)
  if match(label,aliases) then
    local ptr=im.FloatPtr(value)
    if im.InputFloat(label,ptr,0,0,format) then set(ptr[0]) end
  end
end

local function renderJBeam(s,match)
  local modes,d=s.presentationAB,s.triangleDebug or {}
  local p,stats,c,cs=envTraffic.saTrafficGetContactResponse()
  if match('JBeam contact response','cluster acceleration crumpling') then
    im.TextUnformatted('JBeam response: cluster impact + sustained push + controlled crumpling')
  end
  slider(match,'Push stiffness',p.stiffness,5000,200000,'%.0f N/m',function(v) envTraffic.saTrafficSetContactResponse('stiffness',v) end,'compression force')
  slider(match,'Push damping ratio',p.damping,.1,2,'%.2f',function(v) envTraffic.saTrafficSetContactResponse('damping',v) end,'spring force')
  slider(match,'Push force budget',p.budget,.25,5,'%.2f g',function(v) envTraffic.saTrafficSetContactResponse('budget',v) end,'max force acceleration')
  slider(match,'JBeam depenetration share',p.depenShare,0,100,'%.0f%%',function(v) envTraffic.saTrafficSetContactResponse('depenShare',v) end,'push native correction separation cluster')
  slider(match,'Depenetration acceleration strength',p.depenGain,0,400,'%.0f 1/s^2',function(v) envTraffic.saTrafficSetContactResponse('depenGain',v) end,'push native correction gain cluster')
  slider(match,'Push penetration tolerance',p.depenSlop,.025,.25,'%.3f m',function(v) envTraffic.saTrafficSetContactResponse('depenSlop',v) end,'depenetration correction slop cluster')
  slider(match,'Maximum depenetration acceleration',p.depenMax,0,20,'%.1f m/s^2',function(v) envTraffic.saTrafficSetContactResponse('depenMax',v) end,'push native correction limit cluster')
  slider(match,'Combined sustained push strength',p.supportScale,0,2,'%.2fx',function(v) envTraffic.saTrafficSetContactResponse('supportScale',v) end,'cluster residual compression assistance')
  slider(match,'Combined heavy vehicle assistance',p.heavyAssist,0,1,'%.2f',function(v) envTraffic.saTrafficSetContactResponse('heavyAssist',v) end,'cluster mass truck weight resistance predictive push heavy pairs')
  slider(match,'Combined impact transfer strength',p.impactScale,0,2,'%.2fx',function(v) envTraffic.saTrafficSetContactResponse('impactScale',v) end,'cluster linear momentum impulse calibration')
  slider(match,'Combined angular response',p.angularScale,0,2,'%.2fx',function(v) envTraffic.saTrafficSetContactResponse('angularScale',v) end,'cluster yaw pitch roll torque spin')
  slider(match,'Combined maximum linear acceleration',p.linearMax,10,300,'%.1f m/s^2',function(v) envTraffic.saTrafficSetContactResponse('linearMax',v) end,'cluster total force limit')
  slider(match,'Combined maximum angular acceleration',p.angularMax,5,150,'%.1f rad/s^2',function(v) envTraffic.saTrafficSetContactResponse('angularMax',v) end,'cluster torque spin limit')
  check(match,'Controlled crumpling',c.crumpleEnabled>=.5,function(v) envTraffic.saTrafficSetContactResponse('crumpleEnabled',v and 1 or 0) end,'crumple damage deformation')
  slider(match,'Crumple strength',c.crumpleStrength,0,2,'%.2fx',function(v) envTraffic.saTrafficSetContactResponse('crumpleStrength',v) end,'crumple damage force')
  slider(match,'Crumple depth scale',c.crumpleDepth,0,2,'%.2fx',function(v) envTraffic.saTrafficSetContactResponse('crumpleDepth',v) end,'crumple damage compression')
  slider(match,'Crumple radius',c.crumpleRadius,.2,2,'%.2f m',function(v) envTraffic.saTrafficSetContactResponse('crumpleRadius',v) end,'crumple damage receiver')
  slider(match,'Maximum local crumple rate',c.crumpleRate,.5,8,'%.2f m/s',function(v) envTraffic.saTrafficSetContactResponse('crumpleRate',v) end,'crumple damage compression')
  slider(match,'Maximum crumple force per node',c.crumpleForce,1000,100000,'%.0f N',function(v) envTraffic.saTrafficSetContactResponse('crumpleForce',v) end,'crumple damage cap')
  slider(match,'Crumple node acceleration limit',c.crumpleMassLimit,3000,60000,'%.0f N/kg',function(v) envTraffic.saTrafficSetContactResponse('crumpleMassLimit',v) end,'crumple damage mass force cap')
  slider(match,'Crumple loading duration',c.crumpleDuration,.1,.75,'%.3f s',function(v) envTraffic.saTrafficSetContactResponse('crumpleDuration',v) end,'crumple damage pulse time')
  slider(match,'Crumple energy fraction',c.crumpleEnergy,.05,.5,'%.2f',function(v) envTraffic.saTrafficSetContactResponse('crumpleEnergy',v) end,'crumple damage energy budget')
  slider(match,'Minimum crumple closing speed',c.crumpleSpeed,5,50,'%.1f km/h',function(v) envTraffic.saTrafficSetContactResponse('crumpleSpeed',v) end,'crumple damage threshold')
  if match('Crumple request status','crumple damage diagnostics') then
    im.TextUnformatted(string.format('Crumple requests %d | no patch %d | last %.0f J / %.3f m (requested)',cs.requests,cs.noPatch,cs.lastEnergyJ,cs.lastDepthM))
  end
  if match('Cluster acceleration status','push load diagnostics force torque releases depenetration correction') then
    im.TextUnformatted(string.format('Contacts %d | invalid packets %d',stats.combinedRows,stats.rejectedPacketRows))
    im.TextUnformatted(string.format('Push components %d | impact components %d',stats.pushRows,stats.equivalentRows))
    im.TextUnformatted(string.format('Batches %d | releases %d | stale rows %d',stats.batches,stats.clears,stats.stale))
    im.TextUnformatted(string.format('Last %.0f N | %.0f Nm | peak %.0f N (requested)',stats.lastForceN,stats.lastTorqueNm,stats.peakForceN))
    im.TextUnformatted(string.format('Depen rows %d | last %.2f m/s^2 | peak %.2f m/s^2 (requested)',stats.depenRows,stats.lastDepenAccel,stats.peakDepenAccel))
  end
  im.Separator()
  check(match,'Use live triangles for SA collisions (experimental)##liveTriangleCollision',d.collisionEnabled,
    envTraffic.saTriangleCollisionSetEnabled,'live triangles experiment sa native collision')
  check(match,'Force native rigid boxes (disable for live surfaces)',modes.atlasGhostShellEnabled,
    envTraffic.saTrafficSetAtlasGhostShellEnabled,'ghost extension atlas fallback')
  check(match,'Generated chassis vs JBeam boxes',modes.atlasDetailedSurfaceEnabled~=false,
    envTraffic.saTrafficSetAtlasDetailedSurfaceEnabled,'chassis spheres generated rigid surface')
  if match('Attached component surfaces','doors bumpers panels spheres') then
    local ptr=im.BoolPtr(modes.atlasComponentSurfacesEnabled)
    if im.Checkbox('Attached component surfaces',ptr) then envTraffic.saTrafficSetAtlasComponentSurfacesEnabled(ptr[0]) end
    if im.IsItemHovered() then im.SetTooltip('V1487 FIX1 startup keeps attached component surfaces off. Enable after loading to test panel collisions.') end
  end
  check(match,'SA-to-JBeam swept collision',modes.atlasSaSweepEnabled,
    envTraffic.saTrafficSetAtlasSaSweepEnabled,'prediction tunnelling')
  check(match,'SA visual contact alignment',modes.atlasVisualAlignmentEnabled,
    envTraffic.saTrafficSetAtlasVisualAlignmentEnabled,'presentation pose')
  if match('Atlas JBeam Impact Tuner','reaction forces damage') and im.Button('Open Atlas JBeam Impact Tuner') then
    extensions.load('atlasSharedUI')
    if extensions.atlasSharedUI then extensions.atlasSharedUI.show() end
  end
  if match('Collision mode and live surface status','worker triangle tests hits fallback') then
    im.Separator()
    if modes.atlasGhostShellEnabled then
      im.TextUnformatted('Mode: forced Atlas boxes (disable to test live surfaces)')
    elseif d.collisionEnabled then
      im.TextUnformatted('Mode: experimental live triangles (boxes if mesh unavailable)')
    else
      im.TextUnformatted('Mode: Atlas boxes')
    end
    if d.collisionEnabled then
      im.Text(string.format('Live samples %d | topology refreshes %d | last pose %s',
        d.collisionFrames or 0,d.collisionTopologyChanges or 0,tostring(d.collisionLastSerial or 0)))
      local anyWorker=false
      for carrierId,worker in pairs(s.nativePlayerCollision.workers or {}) do
        anyWorker=true
        im.Text(string.format('Worker %s: %s | triangles %d | tests %d | hits %d | fallbacks %d',
          tostring(carrierId),not modes.atlasGhostShellEnabled and worker.triangleReady and 'LIVE READY' or 'BOX FALLBACK',
          worker.triangleCount or 0,worker.triangleTests or 0,worker.triangleHits or 0,worker.boxFallbacks or 0))
      end
      if not anyWorker then im.TextUnformatted('Waiting for VLUA collision carrier') end
    end
  end
end

local function renderSweeps(modes,match)
  check(match,'SA-to-SA predictive contacts (B1)',modes.pairPredictionEnabled~=false,
    envTraffic.saTrafficSetPairPredictionEnabled,'fleet manual gelua vlua')
  input(match,'Relative sweep horizon (ms)',modes.atlasPredictionMs,'%.3f',
    envTraffic.saTrafficSetAtlasPredictionMs,'SA-to-JBeam SA-to-SA lookahead prediction')
  slider(match,'SA sweep scale##saCapsule',modes.atlasSaSweepScale,0,3,'%.3f',envTraffic.saTrafficSetAtlasSaSweepScale)
  slider(match,'SA low-speed reduction curve##saSweepCurve',modes.atlasSaSweepCurve,0,3,'%.2f',envTraffic.saTrafficSetAtlasSaSweepCurve)
  slider(match,'SA trailing-edge squish##saSquish',modes.atlasSaSweepSquish,0,1,'%.2f',envTraffic.saTrafficSetAtlasSaSweepSquish)
end

local function renderBoxPreview(modes,match)
  check(match,'Enable blue stretched-box preview (visual only)##ghostPreview',modes.atlasGhostShellPreviewEnabled,
    envTraffic.saTrafficSetAtlasGhostPreviewEnabled,'atlas ghost')
  input(match,'Shift reference side padding (m)',modes.atlasGhostShellMarginM,'%.3f',envTraffic.saTrafficSetAtlasGhostShellMarginM)
  input(match,'Shift reference height change (m)',modes.atlasGhostShellHeightChangeM,'%.3f',envTraffic.saTrafficSetAtlasGhostShellHeightChangeM)
  input(match,'Passive shell vertical offset (m)',modes.atlasGhostShellVerticalOffsetM,'%.3f',envTraffic.saTrafficSetAtlasGhostShellVerticalOffsetM)
  slider(match,'Preview stretch scale##ghostGrowth',modes.atlasGhostShellGrowthScale,0,3,'%.3f',envTraffic.saTrafficSetAtlasGhostGrowthScale)
  slider(match,'Preview low-speed reduction curve##ghostCurve',modes.atlasGhostStretchCurve,0,3,'%.2f',envTraffic.saTrafficSetAtlasGhostStretchCurve)
  local enabled=modes.atlasGhostShellPreviewEnabled==true
  if not enabled then im.BeginDisabled() end
  input(match,'Hypothetical speed (km/h)',modes.atlasGhostShellPreviewSpeedKmh,'%.1f',envTraffic.saTrafficSetAtlasGhostPreviewSpeedKmh)
  if match('Preview direction','cycle') and im.Button('Direction: '..modes.atlasGhostShellPreviewDirectionName..'##ghostDirection') then
    envTraffic.saTrafficSetAtlasGhostPreviewDirection((modes.atlasGhostShellPreviewDirection+1)%7)
  end
  if not enabled then im.EndDisabled() end
  local info=modes.atlasGhostShellPreviewInfo or {}
  if match('Preview dimensions and offsets','speed width length height stretch') then
    if info.bodyWidthM then
      im.Text(string.format('Speed %.1f km/h | W %.2f / L %.2f / H %.2f m',
        info.displaySpeedKmh or 0,info.bodyWidthM,info.bodyLengthM,info.bodyHeightM))
      im.Text(string.format('Right +%.2f / Left +%.2f | Front +%.2f / Rear +%.2f m',
        info.xPlus,info.xMinus,info.yPlus,info.yMinus))
      im.Text(string.format('Up +%.2f / Down +%.2f m | Curve %.0f%%',info.zPlus,info.zMinus,(info.curveWeight or 1)*100))
    else
      im.TextUnformatted('No sampled JBeam body')
    end
  end
end

local function renderCrashCapture(match)
  if not match('Crash snapshot','start stop save capture native impulses reactions') then return end
  local snap=envTraffic.saCrashSnapshotStatus()
  if snap.active then
    if im.Button(snap.saving and 'Saving Crash Snapshot...' or 'Stop Crash Snapshot##nativeCrash') and not snap.saving then
      local ok,why=envTraffic.saCrashSnapshotStop()
      if not ok then log('E','EnvTrafficUI','Crash snapshot: '..tostring(why)) end
    end
    im.Text(string.format('Recording: %.1fs | frames %d | worker impulses %d | Atlas reactions %d | native batches %d',
      snap.elapsedS or 0,snap.frames or 0,snap.workerImpulses or 0,snap.atlasReactions or 0,snap.nativePackets or 0))
  else
    if im.Button('Start Crash Snapshot##nativeCrash') then
      local ok,why=envTraffic.saCrashSnapshotStart()
      if not ok then log('E','EnvTrafficUI','Crash snapshot: '..tostring(why)) end
    end
    if snap.path then im.TextWrapped('Last crash JSON: '..snap.path) end
    if snap.error then im.TextWrapped('Crash snapshot error: '..tostring(snap.error)) end
  end
end

local function renderWorldCapture(world,match)
  if not match('World capture','start stop save world collision forensics traffic manual gelua vlua trace') then return end
  local selected=envTraffic.saTrafficGetWorldCaptureSelection()
  im.Separator()
  im.TextUnformatted(selected and ('Camera-attached VLUA car: #'..tostring(selected)) or 'No camera-attached VLUA car')
  if world.active then
    im.Text(string.format('World trace: %s ID %s | %d rows | %d dropped',
      world.kind or '?',tostring(world.carId or 'manual'),world.rows or 0,world.dropped or 0))
    if im.Button('Stop & Save World Capture') then
      local ok,reason=envTraffic.saWorldCaptureStop()
      worldCaptureMessage=not ok and tostring(reason) or nil
      if not ok then log('E','EnvTrafficUI',worldCaptureMessage) end
    end
  elseif world.saving then
    im.TextUnformatted('Saving world capture...')
  else
    if im.Button('Start World Capture (Traffic)') then
      local ok,reason=envTraffic.saWorldCaptureStart(nil,'traffic')
      worldCaptureMessage=not ok and tostring(reason or 'No traffic car selected') or nil
      if not ok then log('W','EnvTrafficUI',worldCaptureMessage) end
    end
    if envTraffic.saWorldCaptureHasManualTarget() and im.Button('Start World Capture (Manual)') then
      local ok,reason=envTraffic.saWorldCaptureStart(nil,'manual')
      worldCaptureMessage=not ok and tostring(reason) or nil
      if not ok then log('E','EnvTrafficUI',worldCaptureMessage) end
    end
  end
  if worldCaptureMessage then im.TextWrapped('World capture: '..worldCaptureMessage) end
  if world.path then im.TextWrapped('Last world capture: '..tostring(world.path)) end
  if world.error then im.TextWrapped('World capture error: '..tostring(world.error)) end
end

local function renderCarrierCapture(match)
  if not match('Carrier capture','start stop save manual gelua native pose trace') then return end
  im.Separator()
  local status=envTraffic.saCarrierCaptureStatus()
  if im.Button(status.active and 'Stop & Save Carrier Capture##carrier' or 'Start Carrier Capture (Manual)##carrier') then
    local ok,why
    if status.active then ok,why=envTraffic.saCarrierCaptureStop()
    else ok,why=envTraffic.saCarrierCaptureStart() end
    carrierCaptureMessage=not ok and tostring(why) or nil
    if not ok then log('W','EnvTrafficUI',carrierCaptureMessage) end
  end
  if status.active then
    im.Text(string.format('Carrier trace: GELua #%d / native #%d | %d frames | %d dropped',
      status.geluaId,status.carrierId,status.rows,status.dropped))
  end
  if carrierCaptureMessage then im.TextWrapped('Carrier capture: '..carrierCaptureMessage) end
  if status.path then im.TextWrapped('Last carrier capture: '..status.path) end
  if status.error then im.TextWrapped('Carrier capture error: '..status.error) end
end

function M.renderDffDummyDebug()
  local label='Draw DFF dummy markers and names##trafficDummies'
  local enabled=envTraffic.saTrafficGetDebugDummiesEnabled()
  local ptr=im.BoolPtr(enabled==true)
  if im.Checkbox(label,ptr) then envTraffic.saTrafficSetDebugDummiesEnabled(ptr[0]) end
end

local function renderDebug(s,match)
  local tf,d=s.saFleet,s.triangleDebug or {}
  local grabber=require('envTraffic/ui/vehicleGrabber')
  if match('Draw generated rigid surfaces','sphere chassis attached detached collision nodes') then
    local show,counts=grabber.surfaceDebug()
    local ptr=im.BoolPtr(show==true)
    if im.Checkbox('Draw generated rigid surfaces',ptr) then show=grabber.surfaceDebug(ptr[0]) end
    if show then
      im.Text(string.format('Chassis %d | attached %d | detached %d | total %d',
        counts.chassis,counts.attached,counts.detached,counts.chassis+counts.attached+counts.detached))
    end
  end
  if match('Traffic debug','ctrl comma atlas boxes col') then
    local ptr=im.BoolPtr(tf.debug==true)
    if im.Checkbox('Traffic debug (Ctrl + ,)',ptr) then tf.debug=envTraffic.saTrafficToggleDebug() end
    if tf.debug then
      im.Text(string.format('VLua fleet %d | eligible %d | nearby %d | labels %d | manual %d',
        tf.debugVluaTotal or 0,tf.debugVluaEligible or 0,tf.debugVluaNearby or 0,tf.debugVluaLabels or 0,tf.debugManualLabels or 0))
    end
  end
  if tf.debug and match('Show all traffic routes','attached car route filter') then
    local cameraFilter=envTraffic.saTrafficGetInspectorCamera()
    if cameraFilter.lineFilterCarId then
      im.Text('Attached-car route filter: #'..tostring(cameraFilter.lineFilterCarId))
      if im.SmallButton('Show all traffic routes##trafficDebugFilter') then envTraffic.saTrafficSetAttachedLineOnly(false) end
    else
      im.TextUnformatted('All traffic routes visible')
    end
  end
  if match('AI Navigation Debug','road path waypoints probes') then
    local ptr=im.BoolPtr(envTraffic.managedNavigationDebug()==true)
    if im.Checkbox('AI navigation debug',ptr) then envTraffic.setManagedNavigationDebug(ptr[0]) end
  end
  if match('Draw DFF dummy markers and names','mesh pivots') then M.renderDffDummyDebug() end
  check(match,'Draw live JBeam triangles##liveTriangleDebug',d.enabled,envTraffic.saTriangleDebugSetEnabled,'native surfaces')
  if not d.enabled then im.BeginDisabled() end
  slider(match,'Deformation highlight threshold (m)',d.thresholdM or .12,.005,1,'%.3f',envTraffic.saTriangleDebugSetThreshold)
  check(match,'Show undeformed Atlas reference triangles##liveReference',d.reference,envTraffic.saTriangleDebugSetReference)
  check(match,'Show live node dots##liveNodes',d.nodes~=false,envTraffic.saTriangleDebugSetNodes)
  if d.nodes==false then im.BeginDisabled() end
  slider(match,'Node dot radius (m)',d.nodeDotRadiusM or .055,.002,.30,'%.3f',envTraffic.saTriangleDebugSetNodeDotRadius)
  if d.nodes==false then im.EndDisabled() end
  check(match,'Draw node displacement vectors##liveDisplacement',d.vectors~=false,envTraffic.saTriangleDebugSetVectors)
  if not d.enabled then im.EndDisabled() end
  if d.enabled and match('Live triangle draw status','deformation displacement render diagnostic') then
    im.Text(string.format('JBeam %s #%s | triangles %d / %d | nodes %d | topology %d',
      tostring(d.model or '?'),tostring(d.vehicleId or '-'),d.sampledTriangles or 0,d.availableTriangles or 0,d.sampledNodes or 0,d.topologyEntries or 0))
    im.Text(string.format('Displaced nodes %d | affected triangles %d | max %.3f m | RMS %.3f m',
      d.deformedNodes or 0,d.deformedTriangles or 0,d.maxDeltaM or 0,d.rmsDeltaM or 0))
    if not d.hasLiveMesh or (d.sampledTriangles or 0)==0 then im.TextUnformatted('No live triangles drawn') end
    im.Text(string.format('Draw primitives %d | node dots %d | vectors %d | passes %d',
      d.submittedDrawPrimitives or 0,d.drawnNodeDots or 0,d.drawnDisplacementVectors or 0,d.drawPasses or 0))
    if d.renderDiagnostic then im.TextWrapped(tostring(d.renderDiagnostic)) end
    if d.drawError then im.TextWrapped('Render error: '..tostring(d.drawError)) end
    if d.reason then im.TextWrapped('Triangle diagnostic: '..tostring(d.reason)) end
  end
  if match('Chassis contact statistics','tested contacts impulses predicted cumulative') then
    local cc=(tf.vluaTraffic or {}).chassisContacts or {}
    im.Text(string.format('Chassis tested %d | contacts %d | impulses %d | predicted %d',
      cc.tested or 0,cc.contacts or 0,cc.impulses or 0,cc.predicted or 0))
  end
  if tf.debug and match('Atlas prediction statistics','extension vector lookahead stretch') then
    local atlasInfo=(tf.nativePlayerCollision or {}).atlas or {}
    local shift=atlasInfo.collisionShift or {}
    im.Text(string.format('Atlas extension %.3f m | XYZ %.3f, %.3f, %.3f m | pace %.2fx',
      shift.meters or 0,shift.x or 0,shift.y or 0,shift.z or 0,atlasInfo.simRate or 1))
    im.Text(string.format('Atlas lookahead %.3f m | stretch %s',atlasInfo.predictedMeters or 0,shift.enabled and 'ON' or 'OFF'))
  end
  if match('Collision legend','colors overlays') then
    im.TextUnformatted('Overlay legend [?]')
    if im.IsItemHovered() then
      im.SetTooltip('Generated spheres: blue chassis, green attached, orange detached.\nLive triangles: cyan live, amber displaced, red severe, purple reference.\nTraffic: green Atlas boxes, yellow prediction, orange worker contact.')
    end
  end
end

local tabs={
  {'JBeam',function(snapshot,scopes,match) renderJBeam(snapshot(scopes.collision),match) end},
  {'Sweeps',function(snapshot,scopes,match) local s=snapshot(scopes.presentation);renderSweeps(s.presentationAB,match) end},
  {'Body sliding',function(_,_,match) bodySliding.render(im,envTraffic,match) end},
  {'Aircraft',function(_,_,match,searching) aircraftStructures.render(match,searching) end},
  {'Debug',function(snapshot,scopes,match) renderDebug(snapshot(scopes.collisionDebug),match) end},
  {'Captures',function(snapshot,scopes,match) renderCrashCapture(match);renderWorldCapture(snapshot(scopes.collisionCapture).worldCapture,match);renderCarrierCapture(match) end},
  {'Box preview',function(snapshot,scopes,match) local s=snapshot(scopes.presentation);renderBoxPreview(s.presentationAB,match) end},
}
local searchBuffers={}
for i=1,#tabs do searchBuffers[i]=im.ArrayChar(128) end

function M.render(snapshot,scopes)
  if not im.BeginTabBar('CollisionPurposeTabs') then return end
  for i,tab in ipairs(tabs) do
    if im.BeginTabItem(tab[1]) then
      local buf=searchBuffers[i]
      im.PushItemWidth(260)
      im.InputText('Search##collisionSearch_'..i,buf,128)
      im.PopItemWidth()
      im.SameLine()
      if im.SmallButton('Clear##collisionSearch_'..i) then buf[0]=0 end
      local words={}
      for word in ffi.string(buf):lower():gmatch('%S+') do words[#words+1]=word end
      local count=0
      local function match(label,aliases)
        if #words>0 then
          local text=(label:match('^[^#]*')..' '..(aliases or '')):lower()
          for _,word in ipairs(words) do if not text:find(word,1,true) then return false end end
        end
        count=count+1
        return true
      end
      im.Separator()
      im.PushItemWidth(240)
      tab[2](snapshot,scopes,match,#words>0)
      im.PopItemWidth()
      if count==0 then im.TextUnformatted('No matching controls.') end
      im.EndTabItem()
    end
  end
  im.EndTabBar()
end

return M
