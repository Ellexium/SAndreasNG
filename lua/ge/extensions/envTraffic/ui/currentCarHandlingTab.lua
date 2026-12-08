local M={}
local im=ui_imgui
local spec=require('envTraffic/config/carHandlingFields')
local floats={}
local integers={}
local flagPointers={}
for _,flag in ipairs(spec.flags) do flagPointers[flag.id]=im.BoolPtr(false) end
for _,f in ipairs(spec.fields) do
  if f.integer then integers[f.id]=im.IntPtr(0)
  else floats[f.id]=im.FloatPtr(0) end
end
local expanded={Body=true,Transmission=true,Grip=true,Brakes=true,Steering=true,Suspension=true}
local errorMessage=nil
local gestureRevision=0
local function change(id,value,gesture)
  local ok,reason=envTraffic.selectorSetCurrentGELuaHandling(id,value,gesture)
  errorMessage=not ok and reason or nil
end
function M.render()
  local state=envTraffic.selectorCurrentGELuaHandling()
  if not state then
    im.TextUnformatted('Handling controls apply only to a selected, spawned GELua car.')
    return
  end
  if im.BeginChild1('CurrentGELuaHandlingScroll',im.ImVec2(0,errorMessage and -86 or -52),false) then
    for _,group in ipairs(spec.groups) do
      if group~='Handling flags' then
      local open=expanded[group]==true
      if im.Button((open and '[-] ' or '[+] ')..group..'##curHandlingGroup_'..group) then
        open=not open
        expanded[group]=open
      end
      if open then
        if group=='Transmission' then
          local label='Rear wheel drive'
          for _,item in ipairs(spec.drives) do
            if state.driveType==item.id then label=item.label;break end
          end
          local comboOpen=im.BeginCombo('Drivetrain##curHandlingDrive',label)
          if im.IsItemHovered() then im.SetTooltip(spec.drivetrainTooltip) end
          if comboOpen then
            for _,item in ipairs(spec.drives) do
              if im.Selectable1(item.label..'##curHandling_'..item.id,state.driveType==item.id) then
                change('driveType',item.id)
              end
            end
            im.EndCombo()
          end
        end
        for _,field in ipairs(spec.fields) do
          if field.group==group then
            local value=state.values[field.id]
            local id='##curHandling_'..field.id
            if field.integer then
              local ptr=integers[field.id]
              ptr[0]=value
              if im.SliderInt(field.label..id,ptr,field.min,field.max) then
                change(field.id,ptr[0],field.id..':handling:'..gestureRevision)
              end
              if im.IsItemDeactivatedAfterEdit() then
                gestureRevision=gestureRevision+1
                envTraffic.selectorEndCurrentGELuaCustomizeHistoryGesture()
              end
            else
              local ptr=floats[field.id]
              ptr[0]=value
              if im.SliderFloat(field.label..id,ptr,field.min,field.max,'%.'..field.decimals..'f') then
                change(field.id,ptr[0],field.id..':handling:'..gestureRevision)
              end
              if im.IsItemDeactivatedAfterEdit() then
                gestureRevision=gestureRevision+1
                envTraffic.selectorEndCurrentGELuaCustomizeHistoryGesture()
              end
            end
            if im.IsItemHovered and im.IsItemHovered() and im.SetTooltip then
              im.SetTooltip(field.tooltip)
            end
          end
        end
      end
      im.Separator()
      end
    end
  end
  im.EndChild()
  im.Separator()
  if im.Button('Restore original handling##currentGELuaHandlingReset') then
    local ok,reason=envTraffic.selectorResetCurrentGELuaHandling()
    errorMessage=not ok and reason or nil
  end
  if errorMessage then im.TextWrapped('Handling: '..errorMessage) end
end
-- The same per-vehicle handling flags are edited in the Lab's Controls debug
-- section, not duplicated in the normal Customize Current handling editor.
function M.renderDebugFlags()
  local state=envTraffic.selectorCurrentGELuaHandling()
  if not state then
    im.TextUnformatted('Select and spawn a GELua car to edit its handling flags.')
    return
  end
  for _,flag in ipairs(spec.flags) do
    local ptr=flagPointers[flag.id]
    ptr[0]=state.flags[flag.id]
    if im.Checkbox(flag.label..'##labHandlingFlag_'..flag.id,ptr) then
      change(flag.id,ptr[0])
    end
    if flag.tooltip and im.IsItemHovered() then im.SetTooltip(flag.tooltip) end
  end
  if errorMessage then im.TextWrapped('Handling: '..errorMessage) end
end
return M
