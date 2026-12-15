local M={}
local im=ui_imgui
local ffi=require('ffi')
local catalog=require('envTraffic/catalog/catalog')
local discovery=require('envTraffic/catalog/discovery')
local resources=require('envTraffic/fleet/vehicleResources')
local fleet=require('envTraffic/fleet/core')
local vehicleSearch=im.ArrayChar(128)
local catalogProbeInput=im.ArrayChar(90)
local catalogExcludeInput=im.ArrayChar(90)
local spawnPackAudio=im.BoolPtr(true)
local checked=im.BoolPtr(false)
local catalogExclusionsExpanded=false
local catalogErrorsExpanded=false
local catalogProbeResult,catalogActionError,packResult
local catalogActionErrors,packFailures={},{}
local vehicleCategory,needle='All categories',''
local expandedGroups={}
local columns={'On','Vehicle','Model ID','JSON size','IDE class','Handling','Freq.','Spawn / Traffic'}
-- The lab supports BeamNG bindings with and without ImGui tables.
local tableAvailable=type(im.BeginTable)=='function' and type(im.EndTable)=='function'
  and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
local tableHeaders=type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function'
local view={revision=-1,mix={},mixCounts={},mixScratch={},mixAt=-math.huge}
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end
local function collectPackSpawns(cars,all)
  local packs,byId={},{}
  local function add(id,name,kind,model,path,descriptor)
    local pack=byId[id]
    if not pack then
      pack={id=id,name=name,rows={}}
      byId[id]=pack
      packs[#packs+1]=pack
    end
    pack.rows[#pack.rows+1]={kind=kind,model=model,path=path,descriptor=descriptor}
  end
  for _,entry in ipairs(cars) do
    add(entry.packId,entry.packName,'car',entry.model,entry.path)
  end
  for _,source in ipairs({{'helicopter',all.helicopters},{'plane',all.planes},
      {'boat',all.boats},{'hovercraft',all.hovercrafts}}) do
    for _,entry in ipairs(source[2]) do
      local desc=entry.descriptor
      add(desc.packId or 'vanilla',desc.packName or 'Vanilla Pack',source[1],entry.model,entry.path,desc)
    end
  end
  table.sort(packs,function(a,b)
    if a.name==b.name then return a.id<b.id end
    return a.name:lower()<b.name:lower()
  end)
  for _,pack in ipairs(packs) do
    pack.label=string.format("Spawn all: %s (%d)##packSpawn_%s",pack.name,#pack.rows,pack.id)
    table.sort(pack.rows,function(a,b)
      if a.kind==b.kind then return a.model<b.model end
      return a.kind<b.kind
    end)
  end
  return packs
end
local function rebuildFilter()
  local filtered={}
  for _,group in ipairs(view.groups) do
    if vehicleCategory=='All categories' or vehicleCategory==group.category then
      local rows={}
      for _,row in ipairs(group.rows) do
        if needle=='' or row.nameKey:find(needle,1,true) or row.modelKey:find(needle,1,true)
          or row.classKey:find(needle,1,true) then rows[#rows+1]=row end
      end
      if #rows>0 then
        local label=group.category..' ('..#rows..')##envtc_'..group.category
        filtered[#filtered+1]={category=group.category,rows=rows,tableId=group.tableId,
          openLabel='[-] '..label,closedLabel='[+] '..label}
      end
    end
  end
  view.filtered=filtered
end

local function refreshView()
  local revision=catalog.selectionRevision()
  if view.revision==revision then return end
  local list=catalog.getEntryList()
  local status=catalog.getStatus()
  local groups,byCategory={},{}
  local missing,big=0,0
  for _,row in ipairs(list) do
    local category=row.category
    local group=byCategory[category]
    if not group then
      group={category=category,rows={},tableId='envtc_catalog_'..category}
      byCategory[category]=group
      groups[#groups+1]=group
    end
    local model=row.model
    row.nameKey=row.name:lower()
    row.modelKey=model:lower()
    row.ideClass=tostring(row.ideClass)
    row.handlingId=tostring(row.handlingId)
    row.classKey=row.ideClass:lower()
    row.sizeLabel=row.classificationMissing and 'UNCLASSIFIED' or (row.classificationBig and 'BIG' or row.classificationSize:upper())
    row.frequencyLabel=tostring(row.frequency)
    row.checkboxId='##cat_'..model
    row.spawnId='Spawn##cat_'..model
    row.trafficId='Traffic##cat_traffic_'..model
    group.rows[#group.rows+1]=row
    if row.classificationMissing then missing=missing+1 end
    if row.classificationBig then big=big+1 end
  end
  -- The catalogue already sorts categories (Uncategorized last) and names.
  if vehicleCategory~='All categories' and not byCategory[vehicleCategory] then vehicleCategory='All categories' end
  view.rows,view.groups=list,groups
  view.countLabel=string.format('Available: %d    Enabled: %d    Categories below',status.found,status.enabled)
  view.classLabel=string.format('JSON classification audit: %d BIG | %d UNCLASSIFIED | %d other',big,missing,#list-big-missing)
  view.classNotice=missing>0 and string.format('NOTICE: %d model(s) have no authored size classification in vehicle.json. Only explicit BIG values receive heavy-vehicle road restrictions. Check referenceDimensions.size (or classification.size) in the converter JSON.',missing) or nil
  view.catalogError=status.error and ('Catalog: '..status.error) or nil
  view.emptyLabel=#list==0 and (status.error or 'No usable vehicle.json descriptors found under /EnvTraffic_Vehicles/.') or nil
  view.rejected=status.failures
  local exclusions=catalog.getExcludedModels()
  for _,item in ipairs(exclusions) do
    item.label=item.model..(item.installed and ' (in catalog)' or ' (not installed)')
    item.removeId='Remove##exclude_'..item.model
  end
  local label='Saved traffic exclusions ('..#exclusions..')##catalogExclusions'
  view.exclusions,view.exclusionsOpen,view.exclusionsClosed=exclusions,'[-] '..label,'[+] '..label
  view.revision=revision
  rebuildFilter()
end

local function refreshErrors()
  local failures,revision=resources.loadErrors()
  if view.errorRevision==revision and view.errorRejected==view.rejected then return end
  local errors,inline={},{}
  for id,reason in pairs(view.rejected) do
    reason=tostring(reason)
    errors[#errors+1]={id=id,kind='Rejected',label='! Rejected '..id..': '..reason}
  end
  for id,reason in pairs(failures) do
    reason=tostring(reason)
    errors[#errors+1]={id=id,kind='Load failed',label='! Load failed '..id..': '..reason}
  end
  table.sort(errors,function(a,b)
    if a.id==b.id then return a.kind<b.kind end
    return a.id<b.id
  end)
  for _,row in ipairs(view.rows) do
    local reason=failures[row.path] or failures[row.model]
    if reason then inline[row.path]='! '..row.model..': '..reason end
  end
  view.errors,view.inlineErrors=errors,inline
  view.errorCountLabel='CATALOG ERRORS: '..#errors..' rejected / failed vehicle entry(s).'
  view.errorSummary='Catalog failures: '..#errors..' (details next to Refresh catalog above).'
  view.errorRevision,view.errorRejected=revision,view.rejected
end

local function refreshMix(clock)
  if clock-view.mixAt<0.20 then return end
  view.mixAt=clock
  local counts,scratch=view.mixCounts,view.mixScratch
  local lastError=fleet.getVehicleMix(scratch)
  if view.fleetError~=lastError then
    view.fleetError=lastError
    view.fleetErrorLabel=lastError and ('Last fleet error: '..lastError) or nil
  end
  local changed=false
  for model,count in pairs(scratch) do if counts[model]~=count then changed=true;break end end
  if not changed then
    for model in pairs(counts) do if scratch[model]==nil then changed=true;break end end
  end
  if not changed then return end
  view.mixCounts,view.mixScratch=scratch,counts
  local rows=view.mix
  for i=#rows,1,-1 do rows[i]=nil end
  for model in pairs(scratch) do rows[#rows+1]=model end
  table.sort(rows)
  for i,model in ipairs(rows) do rows[i]=model..': '..scratch[model] end
end

local function renderPackSpawns()
  local all=discovery.get()
  if view.packDiscovery~=all then
    view.packs=collectPackSpawns(view.rows,all)
    view.packDiscovery=all
  end
  section('Spawn entire vehicle pack')
  im.Checkbox('Spawn audio carriers##packSpawnAudio',spawnPackAudio)
  im.TextWrapped('Spawns one GELua instance per model in a line along the camera heading. Includes all vehicle types regardless of traffic exclusions or list filters.')
  for _,pack in ipairs(view.packs) do
    if im.Button(pack.label) then
      local ok,count,failures=envTraffic.spawnLabVehiclePack(pack.rows,spawnPackAudio[0])
      packResult=ok and string.format('%s: spawned %d / %d vehicles',pack.name,count,#pack.rows)
        or ('Pack spawn failed: '..tostring(count))
      packFailures=failures or {}
      for i,reason in ipairs(packFailures) do packFailures[i]='! '..reason end
    end
  end
  if #view.packs==0 then im.TextUnformatted('No installed vehicle packs found.') end
  if packResult then im.TextWrapped(packResult) end
  for _,reason in ipairs(packFailures) do im.TextWrapped(reason) end
end

local function actionResult(ok,reason)
  catalogActionError=not ok and ('! '..tostring(reason)) or nil
  if ok then refreshView() end
end

local function renderControls()
  section('GTA San Andreas vehicle catalog')
  im.TextWrapped('Source: /EnvTraffic_Vehicles/<model>/vehicle.json (BeamNG VFS, no manifest). Cars use converter DAE, GTA handling, IDE metadata and carcols. No JB3D mods required.')
  im.TextUnformatted(view.countLabel)
  if im.Button('Refresh catalog') then
    -- Asset refresh crosses the VFS and converter data boundary.
    local ok,result=pcall(envTraffic.refreshVehicleList)
    if ok then
      refreshView()
      catalogActionErrors={}
      catalogActionError,catalogProbeResult=nil,nil
    else
      catalogActionError='! Refresh catalog: '..tostring(result)
    end
  end
  im.SameLine()
  if im.Button('Enable all non-excluded') then actionResult(envTraffic.selectAllVehicles(true)) end
  im.SameLine()
  if im.Button('Exclude all installed') then actionResult(envTraffic.selectAllVehicles(false)) end
  if im.Button('Replace fleet: disabled ambient (enabled models)') then
    local _,pool=envTraffic.saTrafficGetAmbientControls()
    actionResult(envTraffic.saTrafficQueueAmbient(pool,nil,true))
  end
  local startupState,startupError=envTraffic.saTrafficGetStartupState()
  if startupState=='starting' then im.TextUnformatted('Ambient traffic startup queued') end
  if view.startupError~=startupError then
    view.startupError=startupError
    view.startupErrorLabel=startupError and ('Ambient startup: '..startupError) or nil
  end
  if startupState=='failed' and view.startupErrorLabel then im.TextWrapped(view.startupErrorLabel) end
  im.TextWrapped('Row Traffic adds one persistent, disabled vehicle ahead of you without a road route. Drive or delete it in AI Inspector. Existing traffic is retained; the shared worker restarts. The separate Replace fleet button is the ambient comparison test.')
  im.TextWrapped('Exclusions are permanent by GTA model ID, including missing folders. Refresh and Enable all non-excluded never clear them. IDE ignore-class and STEER_REARWHEELS vehicles are automatically excluded. Explicitly ticking one or clicking Remove saves an inclusion override; unchecking it removes the override. Other exclusions are cleared normally.')
  local exclusionError=catalog.getExclusionSettingsError()
  if view.exclusionError~=exclusionError then
    view.exclusionError=exclusionError
    view.exclusionErrorLabel=exclusionError and ('! Exclusion settings: '..exclusionError) or nil
  end
  if view.exclusionErrorLabel then im.TextWrapped(view.exclusionErrorLabel) end
  if im.Button(catalogExclusionsExpanded and view.exclusionsOpen or view.exclusionsClosed) then
    catalogExclusionsExpanded=not catalogExclusionsExpanded
  end
  if catalogExclusionsExpanded then
    im.InputText('GTA model ID to exclude##catalogExclude',catalogExcludeInput,90)
    im.SameLine()
    if im.SmallButton('Add exclusion##catalogExclude') then
      local ok,reason=envTraffic.addVehicleExclusion(ffi.string(catalogExcludeInput))
      actionResult(ok,reason)
      if ok then ffi.copy(catalogExcludeInput,'') end
    end
    if #view.exclusions==0 then im.TextUnformatted('No saved exclusions.') end
    for _,item in ipairs(view.exclusions) do
      im.TextUnformatted(item.label)
      im.SameLine()
      if im.SmallButton(item.removeId) then actionResult(envTraffic.removeVehicleExclusion(item.model)) end
    end
  end
  im.TextWrapped("Traffic uses each model's own handling.cfg values, source wheel geometry, and randomly selected authored carcols combinations.")
  refreshErrors()
  if #view.errors>0 then
    im.TextWrapped(view.errorCountLabel)
    im.SameLine()
    if im.SmallButton(catalogErrorsExpanded and 'Hide details##catalogErrors' or 'Show details##catalogErrors') then
      catalogErrorsExpanded=not catalogErrorsExpanded
    end
    for i=1,(catalogErrorsExpanded and #view.errors or math.min(#view.errors,3)) do im.TextWrapped(view.errors[i].label) end
  end
  if catalogActionError then im.TextWrapped(catalogActionError) end
  im.InputText('Check missing model ID##catalogProbe',catalogProbeInput,90)
  im.SameLine()
  if im.SmallButton('Diagnose##catalogProbe') then catalogProbeResult=envTraffic.probeCatalogModel(ffi.string(catalogProbeInput)) end
  if catalogProbeResult then im.TextWrapped(catalogProbeResult) end
end

local function renderFilter()
  local changed=im.InputText('Search',vehicleSearch,128)
  if changed then needle=ffi.string(vehicleSearch):lower() end
  if im.BeginCombo('Category',vehicleCategory) then
    if im.Selectable1('All categories',vehicleCategory=='All categories') and vehicleCategory~='All categories' then
      vehicleCategory,changed='All categories',true
    end
    for _,group in ipairs(view.groups) do
      local category=group.category
      if im.Selectable1(category,vehicleCategory==category) and vehicleCategory~=category then
        vehicleCategory,changed=category,true
      end
    end
    im.EndCombo()
  end
  if changed then rebuildFilter() end
  im.TextUnformatted(view.classLabel)
  if view.classNotice then im.TextWrapped(view.classNotice) end
  if view.emptyLabel then im.TextWrapped(view.emptyLabel) end
end

local function spawnResult(row,action,ok,reason)
  if ok then catalogActionErrors[row.path]=nil;return end
  local message=action..' failed: '..tostring(reason)
  catalogActionErrors[row.path]='! '..row.model..': '..message
  log('E','EnvTrafficUI',row.model..' '..message)
end
local function renderRows()
  for _,group in ipairs(view.filtered) do
    im.Separator()
    local category=group.category
    local expanded=expandedGroups[category]~=false
    if im.Button(expanded and group.openLabel or group.closedLabel) then
      expanded=not expanded
      expandedGroups[category]=expanded
    end
    if expanded then
      local opened=tableAvailable and im.BeginTable(group.tableId,8)
      if opened and tableHeaders then
        for _,label in ipairs(columns) do im.TableSetupColumn(label) end
        im.TableHeadersRow()
      end
      for _,row in ipairs(group.rows) do
        if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
        checked[0]=row.enabled
        if im.Checkbox(row.checkboxId,checked) then
          local ok,reason=envTraffic.setVehicleEnabled(row.path,checked[0])
          if ok then row.enabled=checked[0] else catalogActionError='! '..tostring(reason) end
        end
        if opened then im.TableSetColumnIndex(1) else im.SameLine() end
        im.TextUnformatted(row.name)
        if opened then im.TableSetColumnIndex(2) else im.SameLine() end
        im.TextUnformatted(row.model)
        if opened then im.TableSetColumnIndex(3) else im.SameLine() end
        im.TextUnformatted(row.sizeLabel)
        if opened then im.TableSetColumnIndex(4) else im.SameLine() end
        im.TextUnformatted(row.ideClass)
        if opened then im.TableSetColumnIndex(5) else im.SameLine() end
        im.TextUnformatted(row.handlingId)
        if opened then im.TableSetColumnIndex(6) else im.SameLine() end
        im.TextUnformatted(row.frequencyLabel)
        if opened then im.TableSetColumnIndex(7) else im.SameLine() end
        if im.SmallButton(row.spawnId) then spawnResult(row,'Spawn',envTraffic.useManualTestVehicle(row.path)) end
        im.SameLine()
        if im.SmallButton(row.trafficId) then spawnResult(row,'Traffic',envTraffic.saTrafficQueueAmbient(nil,row.path,true)) end
        local failure=catalogActionErrors[row.path] or view.inlineErrors[row.path]
        if failure then
          if opened then im.TableNextRow();im.TableSetColumnIndex(1) end
          im.TextWrapped(failure)
        end
      end
      if opened then im.EndTable() end
    end
  end
end

function M.render(clock)
  refreshView()
  renderPackSpawns()
  renderControls()
  renderFilter()
  renderRows()
  refreshMix(clock)
  section('Current traffic mixture')
  if #view.mix==0 then im.TextUnformatted('No active cars.') end
  for _,label in ipairs(view.mix) do im.TextUnformatted(label) end
  if view.catalogError then im.TextWrapped(view.catalogError) end
  if #view.errors>0 then im.TextUnformatted(view.errorSummary) end
  if view.fleetErrorLabel then im.TextWrapped(view.fleetErrorLabel) end
end

return M
