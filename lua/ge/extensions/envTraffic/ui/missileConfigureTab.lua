-- Per-aircraft missile appearance editor. Live edits update the existing preview PM.
local M={}
local im=ui_imgui
local selected=nil
local draft=nil
local message=nil
local ptrs={}
local fields={
  {'rearLength','Length',.05,3},
  {'rearRadius','Rear radius',.03,1.5},
  {'rearFrontRadius','Front radius',0,1.5},
  {'rearX','X position',-3,3},{'rearY','Y position',-3,3},{'rearZ','Z position',-3,3},
  {'bodyLength','Length',.1,5},
  {'bodyRadius','Radius',.03,1.5},
  {'bodyX','X position',-3,3},{'bodyY','Y position',-3,3},{'bodyZ','Z position',-3,3},
  {'noseLength','Length',.05,3},
  {'noseBaseRadius','Rear radius',.03,1.5},
  {'tipRadius','Front radius',0,1.5},
  {'noseX','X position',-3,3},{'noseY','Y position',-3,3},{'noseZ','Z position',-3,3},
}
local parts={{'rear','Rear cone'},{'body','Cylinder'},{'nose','Front cone'}}
local colorChannels={'R','G','B'}
local function refreshSample()
  if selected then envTraffic.saMissileAppearanceUpdatePreview(selected,draft) end
end
local function choose(model)
  if selected and selected~=model then envTraffic.saMissileAppearanceHidePreview(selected) end
  selected=model
  draft=envTraffic.saMissileAppearanceGet(model)
  message=nil
  for key,value in pairs(draft) do
    if not ptrs[key] then ptrs[key]=im.FloatPtr(value) end
    ptrs[key][0]=value
  end
end
function M.render()
  im.TextWrapped('Edit the three missile sections independently. Sliders update the currently shown camera sample immediately; Apply saves the appearance for this aircraft model. No missile meshes are created during firing.')
  local rows=envTraffic.saMissileAppearanceModels()
  if #rows==0 then im.TextUnformatted('No aircraft with missile dummy origins found in vehicle.json.');return end
  local valid=false
  for _,row in ipairs(rows) do
    if row.model==selected then valid=true;break end
  end
  if not valid then choose(rows[1].model) end
  local currentLabel=selected
  for _,row in ipairs(rows) do
    if row.model==selected then currentLabel=tostring(row.label)..' ('..row.model..')';break end
  end
  if im.BeginCombo('Aircraft model##missileAppearanceModel',currentLabel) then
    for _,row in ipairs(rows) do
      if im.Selectable1(tostring(row.label)..' ('..row.model..')##missileModel'..row.model,selected==row.model) then
        choose(row.model)
      end
    end
    im.EndCombo()
  end
  if not draft then return end
  im.Separator()
  im.TextUnformatted('Configure Missile: '..selected)
  local changed=false
  local i=1
  for _,row in ipairs(parts) do
    local prefix,label=row[1],row[2]
    im.Separator()
    im.TextUnformatted(label)
    while i<=#fields and (fields[i][1]:sub(1,#prefix)==prefix or (prefix=='nose' and fields[i][1]=='tipRadius')) do
      local spec=fields[i]
      local key,title,lo,hi=spec[1],spec[2],spec[3],spec[4]
      if im.SliderFloat(title..'##appearance_'..key,ptrs[key],lo,hi,'%.3f m') then
        draft[key]=ptrs[key][0]
        changed=true
      end
      i=i+1
    end
    im.TextUnformatted('Color (RGB)')
    for _,channel in ipairs(colorChannels) do
      local key=prefix..channel
      if im.SliderFloat(channel..'##appearance_'..key,ptrs[key],0,1,'%.3f') then
        draft[key]=ptrs[key][0]
        changed=true
      end
    end
  end
  if changed then refreshSample() end
  if im.Button('Show / update sample at camera##missileSample') then
    local ok,err=envTraffic.saMissileAppearancePreview(selected,draft)
    message=ok and 'Sample displayed 6 m in front of camera. Sliders now update this same sample.' or tostring(err)
  end
  im.SameLine()
  if im.Button('Hide sample##missileSampleHide') then envTraffic.saMissileAppearanceHidePreview(selected) end
  if im.Button('Apply missile settings##missileSampleSave') then
    local ok,err=envTraffic.saMissileAppearanceApply(selected,draft)
    message=ok and 'Saved per-model missile appearance; active aircraft pools queued for replacement.' or tostring(err)
  end
  im.SameLine()
  if im.Button('Restore defaults##missileAppearanceReset') then
    draft=envTraffic.saMissileAppearanceDefaults(selected)
    for key,value in pairs(draft) do ptrs[key][0]=value end
    refreshSample()
    message='Defaults are visible in the sample. Click Apply to save.'
  end
  if message then im.TextWrapped(message) end
end
return M
