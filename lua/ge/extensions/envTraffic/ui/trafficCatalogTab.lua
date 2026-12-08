local M={}
local im=ui_imgui
local ffi=require('ffi')
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

local vehicleSearch = im.ArrayChar(128)
local catalogProbeInput = im.ArrayChar(90)
local catalogExcludeInput = im.ArrayChar(90)
local catalogExclusionsExpanded = false
local catalogProbeResult=nil
local catalogActionErrors={} -- keyed by model/path, updated only on UI actions
local catalogActionError=nil
local catalogErrorsExpanded=false
local vehicleCategory = 'All categories'
local expandedGroups = {}
-- Always discover categories from accepted vehicle.json descriptors. A fixed
-- category list silently hid models such as coach (IDE: normal) and dft30
-- (IDE: worker) even though the catalog had accepted them.
local function catalogGroups(list)
  local found,groups={},{}
  for _,entry in ipairs(list) do
    local category=entry.category or 'Uncategorized'
    if not found[category] then
      found[category]=true
      groups[#groups+1]=category
    end
  end
  table.sort(groups,function(a,b)
    if a=='Uncategorized' then return false end
    if b=='Uncategorized' then return true end
    return a:lower()<b:lower()
  end)
  return groups
end
local discovery=require('envTraffic/catalog/discovery')
local spawnPackAudio=im.BoolPtr(true)
local packResult=nil
local packFailures={}
local packCatalog,packRows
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
local function renderPackSpawns(cars)
  local all=discovery.get()
  if all~=packCatalog then
    packRows=collectPackSpawns(cars,all)
    packCatalog=all
  end
  section('Spawn entire vehicle pack')
  im.Checkbox('Spawn audio carriers##packSpawnAudio',spawnPackAudio)
  im.TextWrapped('Spawns one GELua instance per model in a line along the camera heading. Includes all vehicle types regardless of traffic exclusions or list filters.')
  for _,pack in ipairs(packRows) do
    if im.Button(pack.label) then
      local ok,count,failures=envTraffic.spawnLabVehiclePack(pack.rows,spawnPackAudio[0])
      packResult=ok and string.format('%s: spawned %d / %d vehicles',pack.name,count,#pack.rows)
        or ('Pack spawn failed: '..tostring(count))
      packFailures=failures or {}
    end
  end
  if #packRows==0 then im.TextUnformatted('No installed vehicle packs found.') end
  if packResult then im.TextWrapped(packResult) end
  for _,reason in ipairs(packFailures) do im.TextWrapped('! '..reason) end
end

function M.render(tf,snapshot,trafficCount)
  local list=envTraffic.getVehicleList()
  renderPackSpawns(list)
  section('GTA San Andreas vehicle catalog')
  im.TextWrapped('Source: /EnvTraffic_Vehicles/<model>/vehicle.json (BeamNG VFS, no manifest). Cars use converter DAE, GTA handling, IDE metadata and carcols. No JB3D mods required.')
  im.Text(string.format('Available: %d    Enabled: %d    Categories below',
    tf.catalogFound or 0,tf.catalogEnabled or 0))
  if im.Button('Refresh catalog') then
    local ok,result=pcall(envTraffic.refreshVehicleList)
    if ok then
      list=envTraffic.getVehicleList()
      catalogActionErrors={}
      catalogActionError=nil
      catalogProbeResult=nil
    else
      catalogActionError='Refresh catalog: '..tostring(result)
    end
  end
  im.SameLine()
  if im.Button('Enable all non-excluded') then envTraffic.selectAllVehicles(true) end
  im.SameLine()
  if im.Button('Exclude all installed') then
    local ok,reason=envTraffic.selectAllVehicles(false)
    if not ok then catalogActionError=tostring(reason) end
  end
  if im.Button('Respawn traffic with selection') then
    local ok,reason=envTraffic.saTrafficSpawnVLua(trafficCount)
    if ok==false then catalogActionError='Respawn traffic: '..tostring(reason)
    else catalogActionError=nil end
  end
  im.TextWrapped('Exclusions are permanent by GTA model ID, including when vehicle folders are missing. Refresh and Enable all non-excluded never clear them. IDE ignore-class and STEER_REARWHEELS vehicles are automatically excluded. Explicitly ticking one or clicking Remove saves an inclusion override; unchecking it removes the override. Other exclusions are cleared normally.')
  local exclusionError=envTraffic.getVehicleExclusionError()
  if exclusionError then im.TextWrapped('! Exclusion settings: '..tostring(exclusionError)) end
  local exclusions=envTraffic.getVehicleExclusions()
  if im.Button((catalogExclusionsExpanded and '[-] ' or '[+] ')..'Saved traffic exclusions ('..#exclusions..')##catalogExclusions') then
    catalogExclusionsExpanded=not catalogExclusionsExpanded
  end
  if catalogExclusionsExpanded then
    im.InputText('GTA model ID to exclude##catalogExclude',catalogExcludeInput,90)
    im.SameLine()
    if im.SmallButton('Add exclusion##catalogExclude') then
      local ok,reason=envTraffic.addVehicleExclusion(ffi.string(catalogExcludeInput))
      if not ok then catalogActionError=tostring(reason)
      else catalogActionError=nil;ffi.copy(catalogExcludeInput,'') end
    end
    if #exclusions==0 then im.TextUnformatted('No saved exclusions.') end
    for _,item in ipairs(exclusions) do
      im.TextUnformatted(item.model..(item.installed and ' (in catalog)' or ' (not installed)'))
      im.SameLine()
      if im.SmallButton('Remove##exclude_'..item.model) then
        local ok,reason=envTraffic.removeVehicleExclusion(item.model)
        if not ok then catalogActionError=tostring(reason) else catalogActionError=nil end
      end
    end
  end
  im.TextWrapped("Traffic uses each model's own handling.cfg values, source wheel geometry, and randomly selected authored carcols combinations.")
  -- Show failures NEXT TO the catalog controls instead of burying them after
  -- the complete list of vehicles. These lists come from validation at scan
  -- and asset preparation, not invented reasons based on missing rows.
  local rejected=(tf.catalogRejected or {})
  local prepareFailures=(tf.catalogErrors or {})
  local errors={}
  for id,reason in pairs(rejected) do
    errors[#errors+1]={id=tostring(id),reason=tostring(reason),kind='Rejected'}
  end
  for id,reason in pairs(prepareFailures) do
    errors[#errors+1]={id=tostring(id),reason=tostring(reason),kind='Load failed'}
  end
  table.sort(errors,function(a,b)
    if a.id==b.id then return a.kind<b.kind end
    return a.id<b.id
  end)
  if #errors>0 then
    im.TextWrapped('CATALOG ERRORS: '..#errors..' rejected / failed vehicle entry(s).')
    im.SameLine()
    if im.SmallButton((catalogErrorsExpanded and 'Hide details' or 'Show details')..'##catalogErrors') then
      catalogErrorsExpanded=not catalogErrorsExpanded
    end
    -- Always show the first few failures immediately, including model ID.
    for i=1,(catalogErrorsExpanded and #errors or math.min(#errors,3)) do
      local item=errors[i]
      im.TextWrapped('! '..item.kind..' '..item.id..': '..item.reason)
    end
  end
  if catalogActionError then im.TextWrapped('! '..catalogActionError) end
  im.InputText('Check missing model ID##catalogProbe',catalogProbeInput,90)
  im.SameLine()
  if im.SmallButton('Diagnose##catalogProbe') then
    catalogProbeResult=envTraffic.probeCatalogModel(ffi.string(catalogProbeInput))
  end
  if catalogProbeResult then im.TextWrapped(tostring(catalogProbeResult)) end
  im.InputText('Search',vehicleSearch,128)
  local needle=ffi.string(vehicleSearch):lower()
  local vehicleGroups=catalogGroups(list)
  -- A category removed by a refresh must not leave the entire list hidden.
  if vehicleCategory~='All categories' then
    local stillPresent=false
    for _,category in ipairs(vehicleGroups) do
      if category==vehicleCategory then stillPresent=true;break end
    end
    if not stillPresent then vehicleCategory='All categories' end
  end
  if im.BeginCombo('Category',vehicleCategory) then
    if im.Selectable1('All categories',vehicleCategory=='All categories') then vehicleCategory='All categories' end
    for _,category in ipairs(vehicleGroups) do
      if im.Selectable1(category,vehicleCategory==category) then vehicleCategory=category end
    end
    im.EndCombo()
  end
  local catalogManualCounts=(snapshot and snapshot.catalogManualCounts) or {}
  local missingClass,bigClass=0,0
  for _,entry in ipairs(list) do
    if entry.classificationMissing then missingClass=missingClass+1 end
    if entry.classificationBig then bigClass=bigClass+1 end
  end
  im.Text(string.format('JSON classification audit: %d BIG | %d UNCLASSIFIED | %d other',
    bigClass,missingClass,#list-bigClass-missingClass))
  if missingClass>0 then
    im.TextWrapped(string.format('NOTICE: %d model(s) have no authored size classification in vehicle.json. Only explicit BIG values receive heavy-vehicle road restrictions. Check referenceDimensions.size (or classification.size) in the converter JSON.',missingClass))
  end
  if #list==0 then
    im.TextWrapped(tostring(tf.catalogError or 'No usable vehicle.json descriptors found under /EnvTraffic_Vehicles/.'))
  end
  local sections={}
  for _,entry in ipairs(list) do
    local group=entry.category or 'Other Vehicles'
    if (vehicleCategory=='All categories' or vehicleCategory==group)
      and (needle=='' or (entry.name or ''):lower():find(needle,1,true)
           or entry.model:lower():find(needle,1,true)
           or (entry.ideClass or ''):lower():find(needle,1,true)) then
      local rows=sections[group]
      if not rows then rows={};sections[group]=rows end
      rows[#rows+1]=entry
    end
  end
  for _,category in ipairs(vehicleGroups) do
    local rows=sections[category]
    if rows and #rows>0 then
      im.Separator()
      -- The generic im.CollapsingHeader does NOT exist in the BeamNG binding.
      -- Use an ordinary button for persistent category expansion so the
      -- section works even on engine builds without CollapsingHeader1.
      local expanded=expandedGroups[category]~=false
      local toggle=(expanded and '[-] ' or '[+] ')..category..' ('..#rows..')##envtc_'..category
      if im.Button(toggle) then
        expanded=not expanded
        expandedGroups[category]=expanded
      end
      if expanded then
        local tableOK=type(im.BeginTable)=='function' and type(im.EndTable)=='function'
          and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
        local opened=tableOK and im.BeginTable('envtc_catalog_'..category,8) or false
        if opened then
          if type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
            for _,label in ipairs({'On','Vehicle','Model ID','JSON size','IDE class','Handling','Freq.','Spawn / Traffic'}) do
              im.TableSetupColumn(label)
            end
            im.TableHeadersRow()
          end
        end
        for _,entry in ipairs(rows) do
          if opened then im.TableNextRow(); im.TableSetColumnIndex(0) end
          local checked=im.BoolPtr(entry.enabled)
          if im.Checkbox('##cat_'..entry.model,checked) then
            local ok,reason=envTraffic.setVehicleEnabled(entry.path,checked[0])
            if not ok then catalogActionError=tostring(reason) end
          end
          if opened then im.TableSetColumnIndex(1) else im.SameLine() end
          im.TextUnformatted(entry.name)
          if opened then im.TableSetColumnIndex(2) else im.SameLine() end
          im.TextUnformatted(entry.model)
          if opened then im.TableSetColumnIndex(3) else im.SameLine() end
          im.TextUnformatted(entry.classificationMissing and 'UNCLASSIFIED' or (entry.classificationBig and 'BIG' or string.upper(entry.classificationSize or '')))
          if opened then im.TableSetColumnIndex(4) else im.SameLine() end
          im.TextUnformatted(tostring(entry.ideClass or '-'))
          if opened then im.TableSetColumnIndex(5) else im.SameLine() end
          im.TextUnformatted(tostring(entry.handlingId or '-'))
          if opened then im.TableSetColumnIndex(6) else im.SameLine() end
          im.TextUnformatted(tostring(entry.frequency or 0))
          if opened then im.TableSetColumnIndex(7) else im.SameLine() end
          if im.SmallButton('Spawn##cat_'..entry.model) then
            local ok,reason=envTraffic.useManualTestVehicle(entry.path)
            if not ok then
              catalogActionErrors[entry.path]='Spawn failed: '..tostring(reason)
              log('E','EnvTrafficUI',entry.model..' manual spawn failed: '..tostring(reason))
            else catalogActionErrors[entry.path]=nil end
          end
          im.SameLine()
          if im.SmallButton('Traffic##cat_traffic_'..entry.model) then
            local ok,reason,cameraReason=envTraffic.saTrafficSpawnCatalogManual(entry.path)
            if not ok then
              catalogActionErrors[entry.path]='Traffic failed: '..tostring(reason)
              log('E','EnvTrafficUI',entry.model..' catalog traffic spawn failed: '..tostring(reason))
            else catalogActionErrors[entry.path]=cameraReason and ('Traffic spawned; camera: '..tostring(cameraReason)) or nil end
          end
          local spawned=catalogManualCounts[entry.path] or 0
          if spawned>0 then
            im.SameLine()
            if im.SmallButton('Delete ('..spawned..')##cat_traffic_del_'..entry.model) then
              local ok,reason=envTraffic.saTrafficDeleteCatalogManualByPath(entry.path)
              if not ok then
                catalogActionErrors[entry.path]='Delete failed: '..tostring(reason)
                log('E','EnvTrafficUI',entry.model..' catalog traffic delete failed: '..tostring(reason))
              else catalogActionErrors[entry.path]=nil end
            end
          end
          local rowFailure=catalogActionErrors[entry.path] or prepareFailures[entry.path]
          if rowFailure then
            -- Inline error just below this vehicle's action buttons. The
            -- table still belongs to the same category and model row.
            if opened then
              im.TableNextRow()
              im.TableSetColumnIndex(1)
            end
            im.TextWrapped('! '..entry.model..': '..tostring(rowFailure))
          end
        end
        if opened then im.EndTable() end
      end
    end
  end
  section('Current traffic mixture')
  local mix=tf.vehicleMix or {}
  local models={}
  for model in pairs(mix) do models[#models+1]=model end
  table.sort(models)
  if #models==0 then im.TextUnformatted('No active cars.') end
  for _,model in ipairs(models) do im.Text(string.format('%s: %d',model,mix[model])) end
  if tf.catalogError then im.TextWrapped('Catalog: '..tostring(tf.catalogError)) end
  if #errors>0 then
    im.TextUnformatted('Catalog failures: '..#errors..' (details next to Refresh catalog above).')
  end
  if tf.lastError then im.TextWrapped('Last fleet error: '..tostring(tf.lastError)) end
end

return M
