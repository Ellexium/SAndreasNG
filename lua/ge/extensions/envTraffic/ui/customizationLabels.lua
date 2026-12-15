-- Shared display labels for the existing ImGui and Vue customization catalogs.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local function friendlyPartName(name)
  return (name:gsub('(%u)(%u%l)','%1 %2'):gsub('(%l)(%u)','%1 %2'):gsub('_',' '))
end

M.friendlyPartName=friendlyPartName
local upgradeVehicleNames, namesRevision
local function upgradeNameMap()
  local revision=catalog.selectionRevision()
  if namesRevision~=revision then
    namesRevision=revision
    upgradeVehicleNames={}
    for _,entry in ipairs(catalog.getEntryList()) do
      upgradeVehicleNames[entry.model]=entry.name
    end
  end
  return upgradeVehicleNames
end
function M.upgradeOptionLabels(group,showSources)
  local counts,occurrences,labels={},{},{}
  for _,option in ipairs(group.options) do
    local label=friendlyPartName(option.label or option.id)
    counts[label]=(counts[label] or 0)+1
  end
  local names=showSources and upgradeNameMap() or nil
  for _,option in ipairs(group.options) do
    local label=friendlyPartName(option.label or option.id)
    if showSources and counts[label]>1 then
      occurrences[label]=(occurrences[label] or 0)+1
      label=label..' '..occurrences[label]
      local vehicles={}
      for model,compatible in pairs(option.compatible or {}) do
        if compatible then vehicles[#vehicles+1]=names[model] or friendlyPartName(model) end
      end
      table.sort(vehicles)
      if #vehicles>0 then label=label..' ('..table.concat(vehicles,', ')..')' end
    end
    labels[option.id]=label
  end
  -- Keep the installed-only label identical to the unrestricted catalog label
  -- (including duplicate numbering and donor names), without exposing its peers.
  local selected=group.installedOption
  if selected and not labels[selected.id] then
    local fullLabels=group.labelOptions and M.upgradeOptionLabels({options=group.labelOptions},true)
    labels[selected.id]=fullLabels and fullLabels[selected.id] or friendlyPartName(selected.label or selected.id)
  end
  return labels
end
local attachmentNames={
  boot='Trunk',bonnet='Hood',bump_front='Front Bumper',bump_rear='Rear Bumper',
  door_lf='Front Left Door',door_rf='Front Right Door',
  door_lr='Rear Left Door',door_rr='Rear Right Door',
}
function M.adjustmentLabel(name)
  if attachmentNames[name] then return attachmentNames[name] end
  return (name:gsub('(%u)(%u%l)','%1 %2'):gsub('(%l)(%u)','%1 %2'):gsub('_',' '))
end
function M.adjustmentPartLabel(part,isBody)
  local label=M.adjustmentLabel(part.label)
  if not isBody then label=label..' ('..M.adjustmentLabel(part.category)..')' end
  return label
end
function M.upgradeCategoryLabel(group,allowAll)
  return friendlyPartName(group.name)..(allowAll and group.unsupported and '*' or '')
end
-- Pack suffixes only for ambiguous donor names. The pack itself comes from the catalog.
function M.wheelOptionLabels(options)
  local counts,labels={},{}
  for _,option in ipairs(options) do
    if option.packId then
      local name=friendlyPartName(option.label or option.id)
      counts[name]=(counts[name] or 0)+1
    end
  end
  for _,option in ipairs(options) do
    local name=friendlyPartName(option.label or option.id)
    if option.packId and counts[name]>1 then name=name..' ('..option.packName..')' end
    labels[option.id]=name
  end
  return labels
end
return M
