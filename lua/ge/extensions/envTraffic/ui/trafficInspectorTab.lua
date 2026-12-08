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
function M.render()
  local settings=envTraffic.saTrafficGetIntelligenceSettings()
  local mode=settings.mode or 'camera'
  if im.BeginCombo('Intelligence focus',mode=='camera' and 'Camera' or 'Player vehicle') then
    if im.Selectable1('Camera',mode=='camera') then envTraffic.saTrafficSetIntelligenceFocusMode('camera') end
    if im.Selectable1('Player vehicle',mode=='player') then envTraffic.saTrafficSetIntelligenceFocusMode('player') end
    im.EndCombo()
  end
  intelligenceRadius[0]=math.floor((settings.radiusMeters or 75)+0.5)
  if im.SliderInt('Intelligence radius (m)',intelligenceRadius,1,1000) then
    envTraffic.saTrafficSetIntelligenceRadius(intelligenceRadius[0])
  end
  im.TextWrapped('V200: simple chassis shapes with physical car-to-car contact in one shared VLUA worker; no native player-vehicle collision yet.')
  section('AI traffic inspector')
  im.TextWrapped('Control drives one car at a time. Respawn repairs the car and returns it to the position where control was first taken. Recycle repositions and repairs its existing worker/body without creating another car. Pause freezes individual cars.')
  local rows=envTraffic.saTrafficGetInspectorRows()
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
  im.TextUnformatted('Bright blue = the 10 currently closest cars to the camera (live distance ranking).')
  if cam.carId and im.Button('Detach Ellexium') then envTraffic.saTrafficDetachCamera() end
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
  im.TextUnformatted('Green line/target circle removed (redundant AI steering marker); small green wheel dots indicate valid ground samples.')
  im.TextWrapped('Blue lines show road routes and lane guidance. V200 resolves simple chassis contacts between VLUA fleet cars only.')
  if #rows==0 then im.TextUnformatted('Spawn traffic from Controls to populate this table.');return end
  local tableAvailable=type(im.BeginTable)=='function' and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
  local opened=tableAvailable and im.BeginTable('envtc_traffic_inspector',12,im.TableFlags_ScrollX or 0) or false
  if opened and type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
    for _,label in ipairs({'Car','Model','Speed','Worker state','Signal','Allowed km/h','Recovery wait','Blocker','Camera','Control','Pause / Interaction / Time','Recycle / Respawn'}) do
      im.TableSetupColumn(label)
    end
    im.TableHeadersRow()
  end
  for _,r in ipairs(rows) do
    if filter=='' or tostring(r.id):find(filter,1,true) or (r.model or ''):lower():find(filter,1,true) then
    if opened then
      im.TableNextRow()
      if r.cameraTopTen and type(im.TableSetBgColor)=='function' then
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
    if r.cameraTopTen and type(im.TextColored)=='function' then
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
    if im.SmallButton((cam.carId==r.id and 'Attached' or 'Attach')..'##v099_cam_'..r.id) then
      inspectorState.selectedId=r.id
      envTraffic.saTrafficAttachCamera(r.id)
    end
    if opened then im.TableSetColumnIndex(9) else im.SameLine() end
    if im.SmallButton((controlledId==r.id and 'Release' or 'Control')..'##v125_control_'..r.id) then
      inspectorState.selectedId=r.id
      envTraffic.saTrafficSetManualControl(r.id,controlledId~=r.id)
    end
    if opened then im.TableSetColumnIndex(10) else im.SameLine() end
    if r.dormant then
      im.TextUnformatted('Reserve') -- Population manager owns wake-up.
    else
      if im.SmallButton((r.paused and 'Resume' or 'Pause')..'##v126_pause_'..r.id) then
        inspectorState.selectedId=r.id
        envTraffic.saTrafficSetPaused(r.id,not r.paused)
      end
      im.SameLine()
      if im.SmallButton('Interact 5s##v482_force_interaction_'..r.id) then
        inspectorState.selectedId=r.id
        envTraffic.saTrafficForcePlayerInteracted(r.id)
      end
      im.SameLine()
      if im.SmallButton((r.playerInteractedPermanent and 'Permanent: ON' or 'Permanent: OFF')..'##v482_permanent_interaction_'..r.id) then
        inspectorState.selectedId=r.id
        envTraffic.saTrafficSetPermanentPlayerInteracted(r.id,not r.playerInteractedPermanent)
      end
      im.SameLine()
      im.TextUnformatted(string.format('%s / %s',r.playerInteracted and 'TRUE' or 'FALSE',
        r.playerInteractedPermanent and 'PERMANENT' or string.format('%.1fs',r.playerInteractedSeconds or 0)))
    end
    if opened then im.TableSetColumnIndex(11) else im.SameLine() end
    if im.SmallButton('Recycle##ai_inspector_recycle_'..r.id) then
      inspectorState.selectedId=r.id
      local ok,why=envTraffic.saTrafficRecycleInspectorCar(r.id)
      inspectorState.recoveryError=ok and nil or ('Recycle #'..r.id..': '..tostring(why))
    end
    im.SameLine()
    if im.SmallButton('Respawn##ai_inspector_respawn_'..r.id) then
      inspectorState.selectedId=r.id
      local ok,why=envTraffic.saTrafficRespawnInspectorCar(r.id)
      inspectorState.recoveryError=ok and nil or ('Respawn #'..r.id..': '..tostring(why))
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
        im.TextUnformatted('Manual status. Catalog Traffic cars remain manual and idle when not selected; normal traffic retains AI.')
      else
        im.TextUnformatted('AI steering active. Traffic motion forecasts use constant velocity.')
      end
      if im.Button(cam.carId==r.id and 'Detach camera##v099_selected' or 'Attach Ellexium to selected##v099_selected') then
        if cam.carId==r.id then envTraffic.saTrafficDetachCamera() else envTraffic.saTrafficAttachCamera(r.id) end
      end
      break
    end
  end
end

return M
