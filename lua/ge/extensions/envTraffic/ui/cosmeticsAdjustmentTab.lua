-- Installed GELua upgrade presentation controls, owned by each car's upgrade renderer.
local M={}
local im=ui_imgui
local gizmo=require('envTraffic/ui/cosmeticsGizmo')
local selectedId=nil
local selectedPartName=nil
local requestedPart=nil
local vehicleId=nil
local errorMessage=nil
local gestureRevision=0
local tabActive=false
local gizmoEligible=false
local gizmoEnabledByVehicle={}
local gizmoShortcutMapActive=false
local gizmoShortcutMapMissing=false
local GIZMO_ACTION_MAP='EnvTrafficCosmeticsGizmoActionMap'
local imguiShortcutActive=false
local vueShortcutActive=false
local vueKeyboardBlocked=false
local function updateGizmoShortcutMap(active)
  if gizmoShortcutMapActive==active then return end
  local map=scenetree.findObject(GIZMO_ACTION_MAP)
  if not map then
    if active and not gizmoShortcutMapMissing then
      log('E','EnvTraffic.CosmeticsAdjustment',GIZMO_ACTION_MAP..' missing; restart BeamNG after installing V1018')
      gizmoShortcutMapMissing=true
    end
    gizmoShortcutMapActive=false
    return
  end
  gizmoShortcutMapMissing=false
  if active then map:push() else map:pop() end
  gizmoShortcutMapActive=active
end
local function refreshShortcutMap()
  updateGizmoShortcutMap((vueShortcutActive and not vueKeyboardBlocked) or (not vueShortcutActive and imguiShortcutActive))
end
local function setGizmoShortcutMap(active)
  imguiShortcutActive=active
  refreshShortcutMap()
end
function M.setVueShortcutActive(active)
  vueShortcutActive=active
  if not active then vueKeyboardBlocked=false end
  refreshShortcutMap()
end
function M.setVueKeyboardBlocked(blocked)
  vueKeyboardBlocked=blocked
  refreshShortcutMap()
end
local movementSpeed=im.FloatPtr(1)
local positionPtrs={im.FloatPtr(0),im.FloatPtr(0),im.FloatPtr(0)}
local rotationPtrs={im.FloatPtr(0),im.FloatPtr(0),im.FloatPtr(0)}
local scalePtrs={im.FloatPtr(1),im.FloatPtr(1),im.FloatPtr(1)}
local customPaint=im.BoolPtr(false)
local paintJob=im.BoolPtr(true)
local mirrored=im.BoolPtr(false)
local smartMirror=im.BoolPtr(true)
local colors={im.ArrayFloat(3),im.ArrayFloat(3),im.ArrayFloat(3),im.ArrayFloat(3)}
local glassDarkness=im.FloatPtr(0)
local draggingGlassDarkness=false
local finishFields={'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}
local finishLabels={'Metallic','Roughness','Clear coat','Clear coat roughness'}
local finishPtrs={im.FloatPtr(0),im.FloatPtr(0),im.FloatPtr(0),im.FloatPtr(0)}
local coords={'X','Y','Z'}
local labels=require('envTraffic/ui/customizationLabels')
local friendly=labels.adjustmentLabel
local function finishGesture()
  gestureRevision=gestureRevision+1
  if not gizmo.isViewOwned() then envTraffic.selectorEndCurrentGELuaCosmeticAdjustmentGesture() end
end
local function choosePart(id,part)
  if selectedId==id then return end
  finishGesture()
  selectedId=id
  selectedPartName=friendly(part.label)
  errorMessage=nil
  draggingGlassDarkness=false
  gizmo.disable('imgui')
end
function M.requestFocus(id)
  requestedPart=id
end
function M.hasPendingFocus()
  return requestedPart~=nil
end
local function apply(field,value,gesture)
  local ok,reason=envTraffic.selectorSetCurrentGELuaCosmeticAdjustment(selectedId,field,value,gesture,selectedPartName)
  errorMessage=not ok and tostring(reason) or nil
end
function M.finishGesture() finishGesture() end
function M.gizmoShortcut(mode)
  if envTraffic.selectorSplitActive() then return end
  if vueShortcutActive then
    if not vueKeyboardBlocked and gizmo.isViewOwned() then
      gizmo.setMode(mode,'vue')
      guihooks.trigger('EnvTrafficCarConfigGizmoMode',mode)
    end
    return
  end
  local io=im.GetIO()
  if not tabActive or not gizmoEligible or io.WantTextInput or io.KeyCtrl or io.KeyAlt or io.KeyShift then return end
  gizmoEnabledByVehicle[vehicleId]=true
  if not gizmo.isActive(vehicleId,selectedId,'imgui') then gizmo.enable(vehicleId,selectedId,'imgui') end
  gizmo.setMode(mode,'imgui')
end
function M.onTabInactive()
  setGizmoShortcutMap(false)
  gizmoEligible=false
  if tabActive then
    gizmo.disable('imgui')
    finishGesture()
    tabActive=false
  end
end
local function renderGizmoFooter(id,locked)
  im.Separator()
  if gizmo.isPoseUnavailable() then
    im.TextDisabled('Gizmo: selected part has no visible world-space pose.')
  end
  local modes={'Off','Move','Rotate','Scale'}
  local width=72
  local gap=8
  local label='3D Gizmo'
  local total=70+gap+4*width+3*gap
  im.SetCursorPosX(im.GetCursorPosX()+math.max(0,(im.GetContentRegionAvail().x-total)*0.5))
  im.TextUnformatted(label)
  im.SameLine(0,gap)
  local active=gizmo.isActive(vehicleId,id,'imgui')
  for i,mode in ipairs(modes) do
    if i>1 then im.SameLine() end
    local selected=mode=='Off' and not active or active and gizmo.getMode()==mode
    if locked and mode~='Off' then im.BeginDisabled() end
    if im.Button((selected and '['..mode..']' or mode)..'##cosmetic_gizmo_'..mode,im.ImVec2(width,0)) then
      if mode=='Off' then
        gizmoEnabledByVehicle[vehicleId]=false
        gizmo.disable('imgui')
        active=false
      else
        gizmoEnabledByVehicle[vehicleId]=true
        if not active then gizmo.enable(vehicleId,id,'imgui');active=true end
        gizmo.setMode(mode,'imgui')
      end
    end
    if locked and mode~='Off' then im.EndDisabled() end
  end
end
function M.render()
  tabActive=true
  gizmoEligible=false
  local io=im.GetIO()
  local info=envTraffic.selectorCurrentGELuaCosmeticAdjustments()
  if not info then
    setGizmoShortcutMap(false)
    gizmo.disable('imgui')
    im.TextUnformatted('Select a spawned GELua car to adjust cosmetic parts.')
    return
  end
  if vehicleId~=info.id then
    finishGesture()
    vehicleId=info.id
    selectedId=nil
    selectedPartName=nil
    errorMessage=nil
    draggingGlassDarkness=false
    gizmo.disable('imgui')
  end
  local bodyParts=info.bodyParts or {}
  if gizmoEnabledByVehicle[info.id]==nil then
    gizmoEnabledByVehicle[info.id]=true
    gizmo.setMode('Move','imgui')
  end
  if requestedPart then
    for _,part in ipairs(info.parts) do
      if part.id==requestedPart then choosePart(requestedPart,part);break end
    end
    if requestedPart:sub(1,5)=='body:' then
      for _,part in ipairs(bodyParts) do
        if 'body:'..part.id==requestedPart then choosePart(requestedPart,part);break end
      end
    end
    requestedPart=nil
  end
  if #info.parts==0 and #bodyParts==0 then
    setGizmoShortcutMap(false)
    selectedId=nil
    selectedPartName=nil
    gizmo.disable('imgui')
    im.TextDisabled('No modeled cosmetic or body components are available.')
    return
  end
  local current
  local isBody=selectedId and selectedId:sub(1,5)=='body:'
  for _,part in ipairs(isBody and bodyParts or info.parts) do
    if selectedId==(isBody and 'body:'..part.id or part.id) then current=part;break end
  end
  if not current then
    gizmo.disable('imgui')
    if #info.parts>0 then
      current=info.parts[1]
      selectedId=current.id
      selectedPartName=friendly(current.label)
      isBody=false
    else
      current=bodyParts[1]
      selectedId='body:'..current.id
      selectedPartName=friendly(current.label)
      isBody=true
    end
  end
  local state=envTraffic.selectorCurrentGELuaCosmeticAdjustment(selectedId)
  if not state then setGizmoShortcutMap(false);gizmo.disable('imgui');return end
  im.TextUnformatted('Selected')
  im.SameLine(175)
  im.PushItemWidth(-1)
  if im.BeginCombo('##cosmetic_adjust_selected',isBody and 'Body Parts' or 'Custom Parts') then
    if #bodyParts>0 and im.Selectable1('Body Parts##cosmetic_adjust_source_body',isBody) and not isBody then
      choosePart('body:'..bodyParts[1].id,bodyParts[1])
      current=bodyParts[1]
      isBody=true
    end
    if #info.parts>0 and im.Selectable1('Custom Parts##cosmetic_adjust_source_custom',not isBody) and isBody then
      choosePart(info.parts[1].id,info.parts[1])
      current=info.parts[1]
      isBody=false
    end
    im.EndCombo()
  end
  im.PopItemWidth()
  im.TextUnformatted('Part')
  im.SameLine(175)
  im.PushItemWidth(-1)
  if im.BeginCombo('##cosmetic_adjust_part',friendly(current.label)) then
    for _,part in ipairs(isBody and bodyParts or info.parts) do
      local id=isBody and 'body:'..part.id or part.id
      local label=labels.adjustmentPartLabel(part,isBody)
      if im.Selectable1(label..'##cosmetic_adjust_part_'..id,id==selectedId) then
        choosePart(id,part)
        current=part
      end
    end
    im.EndCombo()
  end
  im.PopItemWidth()
  state=envTraffic.selectorCurrentGELuaCosmeticAdjustment(selectedId)
  if not state then setGizmoShortcutMap(false);gizmo.disable('imgui');return end
  if not selectedPartName then selectedPartName=friendly(current.label) end
  if state.detached then
    setGizmoShortcutMap(false)
    gizmo.disable('imgui')
    im.TextDisabled('Repair this detached part before changing its attachment or appearance.')
    return
  end
  local locked=envTraffic.selectorSplitActive()
  gizmoEligible=not state.glassTint and not locked and not gizmo.isViewOwned()
  setGizmoShortcutMap(gizmoEligible and not io.WantTextInput and not io.KeyCtrl and not io.KeyAlt and not io.KeyShift)
  if not gizmoEligible then
    if locked then gizmoEnabledByVehicle[info.id]=false end
    gizmo.disable('imgui')
  else
    if gizmoEnabledByVehicle[info.id] then
      if not gizmo.isActive(info.id,selectedId,'imgui') then gizmo.enable(info.id,selectedId,'imgui') end
    elseif gizmo.isActive(info.id,selectedId,'imgui') then
      gizmo.disable('imgui')
    end
  end
  im.BeginChild1('CosmeticsAdjustmentScroll',im.ImVec2(0,(gizmoEligible or locked) and (gizmo.isPoseUnavailable() and -72 or -52) or 0),false)
  if state.glassTint then
    local ptr=colors[1]
    for i=1,3 do ptr[i-1]=state.color[i]/255 end
    if im.ColorEdit3('Glass Tint##cosmetic_adjust_glass_tint',ptr) then
      apply('glassColor',{
        math.floor(math.max(0,math.min(1,ptr[0]))*255+0.5),
        math.floor(math.max(0,math.min(1,ptr[1]))*255+0.5),
        math.floor(math.max(0,math.min(1,ptr[2]))*255+0.5)},
        selectedId..':glass:'..gestureRevision)
    end
    if im.IsItemDeactivatedAfterEdit() then finishGesture() end
    if not draggingGlassDarkness then glassDarkness[0]=state.darkness*100 end
    im.SliderFloat('Tint darkness##cosmetic_adjust_glass_darkness',glassDarkness,0,100,'%.0f%%')
    if im.IsItemActive() then draggingGlassDarkness=true end
    if im.IsItemDeactivatedAfterEdit() then
      draggingGlassDarkness=false
      apply('glassDarkness',math.floor(glassDarkness[0]+0.5)/100,
        selectedId..':darkness:'..gestureRevision)
      finishGesture()
    elseif not im.IsItemActive() then
      draggingGlassDarkness=false
    end
    if im.Button('Reset selected part to original##cosmetic_adjust_glass_reset') then
      finishGesture()
      draggingGlassDarkness=false
      apply('reset',true)
    end
    if errorMessage then im.TextWrapped('Cosmetic adjustment: '..errorMessage) end
    im.EndChild()
    return
  end
  im.TextUnformatted('Visibility')
  im.SameLine(175)
  im.PushItemWidth(-1)
  if im.BeginCombo('##cosmetic_adjust_visibility',state.hidden and 'Hidden' or 'Shown') then
    if im.Selectable1('Shown##cosmetic_adjust_shown',not state.hidden) then
      apply('hidden',false)
    end
    if im.Selectable1('Hidden##cosmetic_adjust_hidden',state.hidden) then
      apply('hidden',true)
    end
    im.EndCombo()
  end
  im.PopItemWidth()
  im.Separator()
  if not state.bodyPart or state.licensePlate then
  im.TextUnformatted('Attached to')
  im.SameLine(175)
  im.PushItemWidth(-1)
  local parentLabel=friendly(state.attachment)
  for _,choice in ipairs(state.attachments) do
    if choice.id==state.attachment then parentLabel=friendly(choice.label);break end
  end
  if im.BeginCombo('##cosmetic_adjust_parent',parentLabel) then
    for _,choice in ipairs(state.attachments) do
      if im.Selectable1(friendly(choice.label)..'##parent_'..choice.id,
          choice.id==state.attachment) then
        apply('attachment',choice.id)
      end
    end
    im.EndCombo()
  end
  im.PopItemWidth()
  if im.IsItemHovered() then
    im.SetTooltip('Changing attachment keeps the part in place and preserves its orientation.')
  end
  end
  if state.licensePlate then
    im.TextUnformatted('Hinge physics')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##cosmetic_plate_swing',state.swing and 'Swing under gravity' or 'Rigid') then
      if im.Selectable1('Rigid##plate_swing_off',not state.swing) then apply('swing',false) end
      if im.Selectable1('Swing under gravity##plate_swing_on',state.swing) then apply('swing',true) end
      im.EndCombo()
    end
    im.PopItemWidth()
    if im.IsItemHovered() then im.SetTooltip('Reserved setting. Swing animation is currently disabled.') end
  end
  im.Separator()
  im.TextUnformatted('Movement Speed')
  im.SameLine(175)
  im.PushItemWidth(-1)
  im.SliderFloat('##cosmetic_adjust_step',movementSpeed,0.1,10,'%.1fx')
  im.PopItemWidth()
  im.TextUnformatted(state.bodyPart and 'Position offset (m)' or 'Position relative to attachment (m)')
  for i,axis in ipairs(coords) do
    positionPtrs[i][0]=state.position[i]
    im.PushItemWidth(math.max(110,im.GetContentRegionAvail().x-115))
    if im.InputFloat(axis..'##cosmetic_pos_'..i,positionPtrs[i],0.01*movementSpeed[0],0.1*movementSpeed[0],'%.3f') then
      apply('position',{axis=i,value=positionPtrs[i][0]},selectedId..':position:'..i..':'..gestureRevision)
    end
    if im.IsItemDeactivatedAfterEdit() then finishGesture() end
    im.PopItemWidth()
    im.SameLine()
    if i==1 then
      if im.Button('Restore##cosmetic_restore_position_1') then
        finishGesture()
        apply('position',{axis=1,value=state.defaults.position[1]})
      end
    elseif im.Button('Restore##cosmetic_restore_position_'..i) then
      finishGesture()
      apply('position',{axis=i,value=state.defaults.position[i]})
    end
  end
  if im.Button('Restore All##cosmetic_restore_position') then
    finishGesture()
    local gesture=selectedId..':restore_position:'..gestureRevision
    for i=1,3 do
      apply('position',{axis=i,value=state.defaults.position[i]},gesture)
    end
    finishGesture()
  end
  im.TextUnformatted(state.bodyPart and 'Rotation offset (degrees)' or 'Rotation relative to attachment (degrees)')
  for i,axis in ipairs(coords) do
    rotationPtrs[i][0]=state.rotation[i]
    im.PushItemWidth(math.max(110,im.GetContentRegionAvail().x-115))
    if im.InputFloat(axis..'##cosmetic_rot_'..i,rotationPtrs[i],movementSpeed[0],15*movementSpeed[0],'%.1f') then
      apply('rotation',{axis=i,value=rotationPtrs[i][0]},selectedId..':rotation:'..i..':'..gestureRevision)
    end
    if im.IsItemDeactivatedAfterEdit() then finishGesture() end
    im.PopItemWidth()
    im.SameLine()
    if im.Button('Snap 30°##cosmetic_snap_rotation_'..i) then
      local rounded=math.floor(state.rotation[i]/30+0.5)*30
      apply('rotation',{axis=i,value=rounded})
    end
  end
  if im.Button('Restore All##cosmetic_restore_rotation') then
    finishGesture()
    local gesture=selectedId..':restore_rotation:'..gestureRevision
    for i=1,3 do
      apply('rotation',{axis=i,value=state.defaults.rotation[i]},gesture)
    end
    finishGesture()
  end
  im.TextUnformatted('Scale')
  for i,axis in ipairs(coords) do
    scalePtrs[i][0]=state.scale[i]
    im.PushItemWidth(math.max(110,im.GetContentRegionAvail().x-115))
    if im.InputFloat(axis..'##cosmetic_scale_'..i,scalePtrs[i],0.05*movementSpeed[0],0.25*movementSpeed[0],'%.3f') then
      apply('scale',{axis=i,value=scalePtrs[i][0]},selectedId..':scale:'..i..':'..gestureRevision)
    end
    if im.IsItemDeactivatedAfterEdit() then finishGesture() end
    im.PopItemWidth()
    im.SameLine()
    if im.Button('Restore##cosmetic_restore_scale_'..i) then
      finishGesture()
      apply('scale',{axis=i,value=state.defaults.scale[i]})
    end
  end
  if im.Button('Restore All##cosmetic_restore_scale') then
    finishGesture()
    local gesture=selectedId..':restore_scale:'..gestureRevision
    for i=1,3 do
      apply('scale',{axis=i,value=state.defaults.scale[i]},gesture)
    end
    finishGesture()
  end
  if not state.bodyPart and state.mirrorSupported then
    mirrored[0]=state.mirrored
    if im.Checkbox('Mirrored counterpart##cosmetic_adjust_mirror',mirrored) then
      apply('mirror',mirrored[0])
    end
    if state.mirrored and state.smartMirrorSupported then
      smartMirror[0]=state.smartMirror
      if im.Checkbox('Smart Mirroring##cosmetic_adjust_smart_mirror',smartMirror) then
        apply('smartMirror',smartMirror[0])
      end
    end
  end
  if #state.paintSlots>0 then
    im.Separator()
    customPaint[0]=state.customPaint
    if im.Checkbox('Paint this part differently##cosmetic_adjust_paint',customPaint) then
      apply('customPaint',customPaint[0])
    end
    if state.customPaint then
      for _,slot in ipairs(state.paintSlots) do
        local ptr=colors[slot]
        for c=1,3 do ptr[c-1]=state.colors[slot][c]/255 end
        if im.ColorEdit3(({'Primary','Secondary','Tertiary','Quaternary'})[slot]..
            '##cosmetic_adjust_color_'..slot,ptr) then
          apply('color',{slot=slot,rgb={
            math.floor(math.max(0,math.min(1,ptr[0]))*255+0.5),
            math.floor(math.max(0,math.min(1,ptr[1]))*255+0.5),
            math.floor(math.max(0,math.min(1,ptr[2]))*255+0.5)}},selectedId..':color:'..slot..':'..gestureRevision)
        end
        if im.IsItemDeactivatedAfterEdit() then finishGesture() end
      end
      for i,field in ipairs(finishFields) do
        finishPtrs[i][0]=state.finish[field] or 0
        if im.SliderFloat(finishLabels[i]..'##cosmetic_adjust_finish_'..field,
            finishPtrs[i],0,1,'%.2f') then
          apply('finish',{field=field,value=finishPtrs[i][0]},selectedId..':finish:'..field..':'..gestureRevision)
        end
        if im.IsItemDeactivatedAfterEdit() then finishGesture() end
      end
    end
  end
  if state.paintJobSupported then
    im.Separator()
    paintJob[0]=state.paintJobEnabled
    if im.Checkbox('Affected by paintjobs##cosmetic_adjust_paintjob',paintJob) then
      apply('paintJob',paintJob[0])
    end
  end
  im.Separator()
  if im.Button('Reset selected part to original##cosmetic_adjust_reset') then
    finishGesture()
    apply('reset',true)
  end
  if im.IsItemHovered() then
    im.SetTooltip('Restores the initial attachment, position, rotation, scale, visibility, paint, paintjob and mirror settings.')
  end
  if errorMessage then im.TextWrapped('Cosmetic adjustment: '..errorMessage) end
  im.EndChild()
  if gizmoEligible or locked then renderGizmoFooter(selectedId,locked) end
end
return M
