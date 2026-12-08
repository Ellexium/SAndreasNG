local M={}
local im=ui_imgui
local selected
local draft
local message
local pointers={}
local fields={
  {'sparkCount','Number of sparks',0,60,true},
  {'sparkSize','Spark size',.02,3,false},
  {'smokeCount','Amount of smoke',0,60,true},
  {'smokeSize','Smoke size',.02,4,false},
}
local function choose(model)
  selected=model
  draft=envTraffic.saGunImpactEffectsGet(model)
  message=nil
  for _,field in ipairs(fields) do
    local key=field[1]
    if not pointers[key] then pointers[key]=im.FloatPtr(draft[key]) end
    pointers[key][0]=draft[key]
  end
end
function M.render()
  local rows=envTraffic.saGunAppearanceModels()
  if #rows==0 then
    im.TextUnformatted('No aircraft with machine-gun origins found in vehicle.json.')
    return
  end
  local found=false
  for _,row in ipairs(rows) do if row.model==selected then found=true;break end end
  if not found then choose(rows[1].model) end
  local label=selected
  for _,row in ipairs(rows) do
    if row.model==selected then label=tostring(row.label)..' ('..row.model..')';break end
  end
  if im.BeginCombo('Aircraft model##gunImpactModel',label) then
    for _,row in ipairs(rows) do
      if im.Selectable1(tostring(row.label)..' ('..row.model..')##gunImpact_'..row.model,selected==row.model) then
        choose(row.model)
      end
    end
    im.EndCombo()
  end
  im.TextUnformatted('Configure Gun Projectile Effects: '..selected)
  im.TextWrapped('Smoke and sparks are emitted at physical projectile contacts. Counts control the length of each short particle emission; sizes control the particle scale. Settings are saved per aircraft model.')
  for _,field in ipairs(fields) do
    local key,title,lo,hi,integer=field[1],field[2],field[3],field[4],field[5]
    if integer then
      if im.SliderFloat(title..'##gunImpact_'..key,pointers[key],lo,hi,'%.0f') then
        draft[key]=math.floor(pointers[key][0]+.5)
      end
    else
      if im.SliderFloat(title..'##gunImpact_'..key,pointers[key],lo,hi,'%.2f') then
        draft[key]=pointers[key][0]
      end
    end
  end
  if im.Button('Apply gun impact effects##gunImpactSave') then
    local ok,err=envTraffic.saGunImpactEffectsApply(selected,draft)
    message=ok and 'Saved impact effects for this aircraft.' or tostring(err)
  end
  im.SameLine()
  if im.Button('Restore defaults##gunImpactReset') then
    draft=envTraffic.saGunImpactEffectsDefaults()
    for _,field in ipairs(fields) do pointers[field[1]][0]=draft[field[1]] end
    message='Defaults loaded. Apply to save.'
  end
  if message then im.TextWrapped(message) end
end
return M
