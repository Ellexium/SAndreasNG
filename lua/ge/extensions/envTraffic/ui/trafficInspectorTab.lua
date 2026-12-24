local M={}
local im=ui_imgui
local ffi=require('ffi')
local intelligenceRadius=im.IntPtr(75)
local inspectorSearch=im.ArrayChar(128)
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

local inspectorState={selectedId=nil,recoveryError=nil}
local rows,nextSample,lastFrame={},0,nil
local headings={'Car','Model','Speed','Worker state','Signal','Allowed km/h','Recovery wait','Blocker',
  'LOD (visual / physics)','Collision admission','Nearest player','Frustum',
  'Camera','Control','Pause / Interaction / Time','Recycle / Respawn'}
function M.render(now,frame)
  local settings=envTraffic.saTrafficGetIntelligenceSettings()
  local mode=settings.mode or 'camera'
  if im.BeginCombo('Intelligence focus',mode=='camera' and 'All cameras' or 'All player vehicles') then
    if im.Selectable1('All cameras',mode=='camera') then envTraffic.saTrafficSetIntelligenceFocusMode('camera') end
    if im.Selectable1('All player vehicles',mode=='player') then envTraffic.saTrafficSetIntelligenceFocusMode('player') end
    im.EndCombo()
  end
  intelligenceRadius[0]=math.floor((settings.radiusMeters or 75)+0.5)
  if im.SliderInt('Intelligence radius (m)',intelligenceRadius,1,1000) then
    envTraffic.saTrafficSetIntelligenceRadius(intelligenceRadius[0])
  end
  section('AI traffic inspector')
  im.TextWrapped('Control drives one car at a time. Respawn repairs the car and returns it to the position where control was first taken. Recycle repositions and repairs its existing worker/body without creating another car. Pause freezes individual cars.')
  if not lastFrame or frame~=lastFrame+1 or now>=nextSample then
    rows=envTraffic.saTrafficGetInspectorRows()
    nextSample=now+.20
  end
  lastFrame=frame
  im.InputText('Find inspector car (ID or model)',inspectorSearch,128)
  local filter=ffi.string(inspectorSearch):lower()
  local cam=envTraffic.saTrafficGetInspectorCamera()
  local controlledId=envTraffic.saTrafficGetManualControlId()
  if not inspectorState.selectedId and #rows>0 then inspectorState.selectedId=rows[1].id end
  local selectedValid=false
  for _,r in ipairs(rows) do if r.id==inspectorState.selectedId then selectedValid=true end end
  if not selectedValid then inspectorState.selectedId=rows[1] and rows[1].id end
  im.Text(string.format('Live traffic vehicles: %d   |   Camera target: %s',#rows,cam.carId and ('#'..cam.carId) or 'none'))
  if inspectorState.recoveryError then im.TextWrapped('Inspector recovery: '..inspectorState.recoveryError) end
  im.TextUnformatted('Red = catalogue vehicles. Blue = the 10 closest ordinary traffic vehicles.')
  if cam.carId and im.Button('Detach SAndreas Orbit') then envTraffic.saTrafficDetachCamera() end
  if im.Button(cam.lineOnlyAttached and 'Show All Proposed Lines' or 'Show Attached Line Only') then
    local ok,err=envTraffic.saTrafficSetAttachedLineOnly(not cam.lineOnlyAttached)
    if not ok then im.TextWrapped(tostring(err)) end
  end
  if cam.lineOnlyAttached then
    im.SameLine()
    im.TextUnformatted(cam.lineFilterCarId and ('Only vehicle #'..cam.lineFilterCarId..' paths') or 'No camera attached: showing all paths')
  elseif not cam.carId then
    im.SameLine()
    im.TextUnformatted('Attach a traffic car to isolate its lines')
  end
  if cam.error then im.TextWrapped('Camera: '..tostring(cam.error)) end
  im.TextUnformatted('Control uses your native BeamNG vehicle bindings through the control carrier (including controllers). Pause is independent of Attach and Control.')
  im.TextWrapped('LOD: presentation / physics target. Collision: last queued worker admission (not contact hits). Frustum: chassis bounds in active views, not occlusion. Unknown or ? indicates incomplete references.')
  if #rows==0 then im.TextUnformatted('Spawn traffic from Controls to populate this table.');return end
  local tableAvailable=type(im.BeginTable)=='function' and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
  local opened=tableAvailable and im.BeginTable('envtc_traffic_inspector',16,im.TableFlags_ScrollX or 0) or false
  if opened and type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
    for _,label in ipairs(headings) do
      im.TableSetupColumn(label)
    end
    im.TableHeadersRow()
  end
  for _,r in ipairs(rows) do
    if filter=='' or tostring(r.id):find(filter,1,true) or (r.model or ''):lower():find(filter,1,true) then
    if opened then
      im.TableNextRow()
      if r.catalogueOwned and type(im.TableSetBgColor)=='function' then
        im.TableSetBgColor(im.TableBgTarget_RowBg0 or 1,0x550000ff)
      elseif r.cameraTopTen and type(im.TableSetBgColor)=='function' then
        -- Packed ABGR: vivid blue, partially translucent. If the binding is
        -- unavailable the nearby rank text is still highlighted below.
        im.TableSetBgColor(im.TableBgTarget_RowBg0 or 1,0x55ff9200)
      end
      im.TableSetColumnIndex(0)
    end
    local label=(inspectorState.selectedId==r.id and '[#' or '#')..tostring(r.id)..(inspectorState.selectedId==r.id and ']' or '')..'##v099_select_'..r.id
    if im.SmallButton(label) then inspectorState.selectedId=r.id end
    if r.cameraTopTen and type(im.TextColored)=='function' then
      im.SameLine()
      im.TextColored(im.ImVec4(0.05,0.68,1.0,1.0),string.format('%d',r.cameraRank))
    end
    if opened then im.TableSetColumnIndex(1) else im.SameLine() end
    if r.catalogueOwned and type(im.TextColored)=='function' then
      im.TextColored(im.ImVec4(1,0.24,0.24,1),tostring(r.folder or r.model))
    elseif r.cameraTopTen and type(im.TextColored)=='function' then
      im.TextColored(im.ImVec4(0.05,0.68,1.0,1.0),tostring(r.folder or r.model))
    else
      im.TextUnformatted(tostring(r.folder or r.model))
    end
    if opened then im.TableSetColumnIndex(2) else im.SameLine() end
    im.Text(string.format('%.0f km/h',r.speedKmh or 0))
    if opened then im.TableSetColumnIndex(3) else im.SameLine() end
    im.TextUnformatted(tostring(r.workerStatus))
    if opened then im.TableSetColumnIndex(4) else im.SameLine() end
    im.TextUnformatted(tostring(r.signalState or "-"))
    if opened then im.TableSetColumnIndex(5) else im.SameLine() end
    im.TextUnformatted(string.format("%.1f",r.allowedMps*3.6))
    if opened then im.TableSetColumnIndex(6) else im.SameLine() end
    im.TextUnformatted(string.format('%.1fs',r.workerWait))
    if opened then im.TableSetColumnIndex(7) else im.SameLine() end
    im.TextUnformatted(r.workerBlocker and r.workerBlocker>=0 and tostring(r.workerBlocker) or '--')
    if opened then im.TableSetColumnIndex(8) else im.SameLine() end
    im.TextUnformatted(r.lodStatus)
    if opened then im.TableSetColumnIndex(9) else im.SameLine() end
    im.TextUnformatted(r.collisionStatus)
    if opened then im.TableSetColumnIndex(10) else im.SameLine() end
    im.TextUnformatted(r.nearestPlayer)
    if opened then im.TableSetColumnIndex(11) else im.SameLine() end
    im.TextUnformatted(r.frustum)
    if opened then im.TableSetColumnIndex(12) else im.SameLine() end
    if im.SmallButton((cam.carId==r.id and 'Attached' or 'Attach')..'##v099_cam_'..r.id) then
      inspectorState.selectedId=r.id
      envTraffic.saTrafficAttachCamera(r.id)
    end
    if opened then im.TableSetColumnIndex(13) else im.SameLine() end
    if im.SmallButton((controlledId==r.id and 'Release' or 'Control')..'##v125_control_'..r.id) then
      inspectorState.selectedId=r.id
      local take=controlledId~=r.id
      local ok,why=envTraffic.saTrafficSetManualControl(r.id,take);nextSample=0
      if ok and take and not r.catalogueOwned and r.manualDisabled and not r.disableLocked then
        ok,why=envTraffic.setVehicleDisabled('vlua',r.id,false)
      end
      inspectorState.recoveryError=not ok and ('Control #'..r.id..': '..tostring(why)) or nil
    end
    if opened then im.TableSetColumnIndex(14) else im.SameLine() end
    if r.dormant then
      im.TextUnformatted('Reserve') -- Population manager owns wake-up.
    else
      if im.SmallButton((r.paused and 'Resume' or 'Pause')..'##v126_pause_'..r.id) then
        inspectorState.selectedId=r.id
        envTraffic.saTrafficSetPaused(r.id,not r.paused);nextSample=0
      end
      im.SameLine()
      if im.SmallButton('Interact 5s##v482_force_interaction_'..r.id) then
        inspectorState.selectedId=r.id
        envTraffic.saTrafficForcePlayerInteracted(r.id);nextSample=0
      end
      im.SameLine()
      if im.SmallButton((r.playerInteractedPermanent and 'Permanent: ON' or 'Permanent: OFF')..'##v482_permanent_interaction_'..r.id) then
        inspectorState.selectedId=r.id
        envTraffic.saTrafficSetPermanentPlayerInteracted(r.id,not r.playerInteractedPermanent);nextSample=0
      end
      im.SameLine()
      im.TextUnformatted(string.format('%s / %s',r.playerInteracted and 'TRUE' or 'FALSE',
        r.playerInteractedPermanent and 'PERMANENT' or string.format('%.1fs',r.playerInteractedSeconds or 0)))
    end
    if opened then im.TableSetColumnIndex(15) else im.SameLine() end
    if im.SmallButton('Recycle##ai_inspector_recycle_'..r.id) then
      inspectorState.selectedId=r.id
      local ok,why=envTraffic.saTrafficRecycleInspectorCar(r.id);nextSample=0
      if ok then inspectorState.recoveryError=nil else inspectorState.recoveryError=('Recycle #'..r.id..': '..tostring(why)) end
    end
    im.SameLine()
    if im.SmallButton('Respawn##ai_inspector_respawn_'..r.id) then
      inspectorState.selectedId=r.id
      local ok,why=envTraffic.saTrafficRespawnInspectorCar(r.id);nextSample=0
      inspectorState.recoveryError=not ok and ('Respawn #'..r.id..': '..tostring(why)) or nil
    end
    if r.catalogueOwned then
      im.SameLine()
      if im.SmallButton('Delete##ai_inspector_delete_'..r.id) then
        local ok,why=envTraffic.saTrafficDeleteCatalogueVehicle(r.id);nextSample=0
        inspectorState.recoveryError=not ok and ('Delete #'..r.id..': '..tostring(why)) or nil
        if ok and inspectorState.selectedId==r.id then inspectorState.selectedId=nil end
      end
    end
    end -- inspector text filter
  end
  if opened then im.EndTable() end
  for _,r in ipairs(rows) do
    if r.id==inspectorState.selectedId then
      section(string.format('Vehicle #%d — %s',r.id,r.model))
      im.Text(string.format('Classification (vehicle.json): %s [%s] | BIG road restriction: %s',
        (r.classificationSize and r.classificationSize~='') and r.classificationSize or 'UNCLASSIFIED',
        r.classificationSizeSource or 'not found',
        r.classificationBig and 'ENABLED, min drivability 1.0' or 'not enabled'))
      im.Text(string.format('Worker: %s (decision %d) | allowed %.1f km/h | parked %s | disabled %s',r.workerStatus,r.decisionCode,r.allowedMps*3.6,r.parked and 'YES' or 'no',r.disabled and 'YES' or 'no'))
      im.Text(string.format('Player interacted: %s | time left: %s',
        r.playerInteracted and 'TRUE' or 'FALSE',
        r.playerInteractedPermanent and 'PERMANENT' or string.format('%.1fs',r.playerInteractedSeconds or 0)))
      im.Text(string.format('Recovery wait: %.1fs | obstacle: %s',
        r.workerWait or 0,tostring((r.workerBlocker or -1)>=0 and r.workerBlocker or '--')))
      im.Text('Immediate threat: '..tostring(r.threatId or '--'))
      local f=r.replayDecision
      if f then
        section('Latest forensic decision')
        im.Text(string.format('t %.2fs | %s -> %s | blocker %s',f.simTime,tostring(f.normalReason),tostring(f.finalLimiter),tostring(f.finalBlocker)))
        im.Text(string.format('Prepared %.2f / desired %.2f / raw %.2f / final %.2f m/s',f.preparedSpeed,f.desiredSpeed,f.rawAllowed,f.finalAllowed))
        im.Text(string.format('Drive %+.2f | brake %.2f | steer %+.2f',f.drive,f.brake,f.steer))
      end
      if r.manualControlled then
        im.TextUnformatted('Manual control active.')
      elseif r.disabled then
        im.TextUnformatted('AI disabled.')
      else
        im.TextUnformatted('AI steering available.')
      end
      if im.Button(cam.carId==r.id and 'Detach camera##v099_selected' or 'Attach SAndreas Orbit to selected##v099_selected') then
        if cam.carId==r.id then envTraffic.saTrafficDetachCamera() else envTraffic.saTrafficAttachCamera(r.id) end
      end
      break
    end
  end
end

return M
