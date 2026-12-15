local M={}
local im=ui_imgui
local ffi=require('ffi')
local catalog=require('envTraffic/catalog/catalog')
local discovery=require('envTraffic/catalog/discovery')
local imageUtils=require('/common/extensions/ui/imguiUtils')
local open=im.BoolPtr(false)
local requestedTab
local searchBuf=im.ArrayChar(128)
local plateEditBuf=im.ArrayChar(128)
local plateEditOwner,plateEditLast=nil,nil
local plateError
local plateDesignOptions
local plateDesignComboOpen=false
local function plateInputSet(text)
  text=text or ''
  ffi.fill(plateEditBuf,128)
  ffi.copy(plateEditBuf,text,math.min(#text,127))
end
local function plateClamp(text,limit)
  local pos=1
  for _=1,limit do
    if pos>#text then return text end
    pos=pos+1
    while pos<=#text do
      local b=text:byte(pos)
      if b<128 or b>=192 then break end
      pos=pos+1
    end
  end
  return text:sub(1,pos-1)
end
local classes={'Cars','Helicopters','Planes','Boats','Hovercraft'}
local activeClass='Cars'
local carCategory='All'
local page=1
local perPage=20
local cache={}
local spawnPack='vanilla'
local exclusionPack='vanilla'
local exclusionCategory='All categories'
local exclusionSearch=im.ArrayChar(128)
local packOptions={}
local spawnView={categories={},results={},search=""}
local images={}
local previewExtensions={'.jpg','.jpeg','.png','.bmp','.dds','.tga'}
local previewPaths={}
local previewTempFiles={}
local missingPreview='/art/sandreasng/vehicle_placeholder.png'
local currentCarHandlingTab=require('envTraffic/ui/currentCarHandlingTab')
local cosmeticsAdjustmentTab=require('envTraffic/ui/cosmeticsAdjustmentTab')
local SELECT_ADJUSTMENT_TAB=2 -- ImGuiTabItemFlags_SetSelected
local bodyCosmetics=require('envTraffic/catalog/bodyCosmetics')
local upgradeCatalog=require('envTraffic/catalog/upgrades')

local customizationLabels=require('envTraffic/ui/customizationLabels')
local friendlyPartName=customizationLabels.friendlyPartName

local function previewFormat(data)
  if data:sub(1,8)=='\137PNG\r\n\26\n' then return 'png' end
  if data:sub(1,3)=='\255\216\255' then return 'jpg' end
  if data:sub(1,4)=='DDS ' then return 'dds' end
  if data:sub(1,2)=='BM' then return 'bmp' end
  if #data>=18 then
    local kind=data:byte(3)
    local width=data:byte(13)+data:byte(14)*256
    local height=data:byte(15)+data:byte(16)*256
    if (kind==1 or kind==2 or kind==3 or kind==9 or kind==10 or kind==11) and
      width>0 and height>0 then return 'tga' end
  end
end

local function previewKey(path)
  local a,b=1,0
  for i=1,#path do
    a=(a+path:byte(i))%65521
    b=(b+a)%65521
  end
  return string.format('%04x%04x',b,a)
end

local function resolvePreview(path)
  local cached=previewPaths[path]
  if cached~=nil then return cached or nil end
  if not FS:fileExists(path) then previewPaths[path]=false;return nil end
  local data=readFile(path)
  local actual=type(data)=='string' and previewFormat(data)
  if not actual then previewPaths[path]=false;return nil end
  local extension=path:match('%.([^%.]+)$'):lower()
  if extension=='jpeg' then extension='jpg' end
  if actual==extension then previewPaths[path]=path;return path end
  local stem=(path:match('([^/]+)%.[^%.]+$') or 'preview'):sub(1,28):gsub('[^%w_%-]','_')
  local target='/temp/envtraffic_preview_'..previewKey(path)..'_'..stem..'.'..actual
  if writeFile(target,data)==false or readFile(target)~=data then
    previewPaths[path]=false
    return nil
  end
  previewTempFiles[target]=true
  previewPaths[path]=target
  return target
end

local function findPreview(base)
  for _,extension in ipairs(previewExtensions) do
    local path=resolvePreview(base..extension)
    if path then return path end
  end
  return missingPreview
end

local function vehiclePreview(row,legacyBase)
  local path=row.preview
  return (type(path)=='string' and path:match('^/vehicles/envtrafficcontrol/et_[%w_%-]+%.%w+$') and resolvePreview(path)) or findPreview(legacyBase)
end

function M.getPursuitPreviews()
  local rows={}
  for _,model in ipairs({'hunter','polmav','maverick'}) do
    local e=discovery.helicopter(model)
    rows[#rows+1]={model=model,available=e~=nil,preview=e and vehiclePreview(e,e.base..'preview') or missingPreview}
  end
  return rows
end

local function metadataPreview(path)
  if not path then return nil end
  if path:match('%.[^./]+$') then return resolvePreview(path) end
  local found=findPreview(path)
  return found~=missingPreview and found or nil
end

local notice=nil
local selected=nil
local selectedConfigName=nil
local paletteIndex=0
local finishFields={'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}
local finishLabels={'Metallic','Roughness','Clear coat','Clear coat roughness'}
local finishDefaults={0.72,0.24,1.0,0.04}
local finishPointers={}
for i=1,4 do finishPointers[i]=im.FloatPtr(finishDefaults[i]) end
local colorLabels={'Primary','Secondary','Tertiary','Quaternary'}
local colorDefaults={{64,128,192},{224,224,224},{255,255,255},{255,255,255}}
local customPointers={}
for slot=1,4 do customPointers[slot]=im.ArrayFloat(3) end
for i,v in ipairs(colorDefaults) do
  for channel=1,3 do customPointers[i][channel-1]=v[channel]/255 end
end
local function customColors()
  local result={{},{},{},{}}
  for slot=1,4 do
    for channel=1,3 do
      result[slot][channel]=math.floor(math.max(0,math.min(1,customPointers[slot][channel-1]))*255+0.5)
    end
  end
  return result
end
local function customFinish()
  local finish={}
  for i,field in ipairs(finishFields) do
    finish[field]=math.floor(math.max(0,math.min(1,finishPointers[i][0]))*100+0.5)/100
  end
  return finish
end
local function paintSelection()
  if #selected.paintSlots==0 then return {} end
  return {customColors=customColors(),customFinish=customFinish()}
end
local function carSelection()
  if selectedConfigName then
    local saved,reason=extensions.envTraffic.selectorGetGELuaConfig(selected.id,selectedConfigName)
    if not saved then return nil,reason end
    return {path=saved.vehicle.path,customColors=saved.paint.colors,
      customFinish=saved.paint.finish,variant=saved.vehicle.variant,
      extras=saved.extras,configData=saved}
  end
  local selection=paintSelection()
  selection.path=selected.path
  return selection
end
local function nonCarSelection()
  local selection=paintSelection()
  selection.model=selected.id
  return selection
end
local function loadPaletteColor(item,index)
  local pair=item.colors[index]
  for slot=1,4 do
    for channel=1,3 do
      customPointers[slot][channel-1]=((pair[slot] or colorDefaults[slot])[channel])/255
    end
  end
  paletteIndex=index
end
local function selectItem(item)
  selected=item
  selectedConfigName=nil
  paletteIndex=0
  for slot,color in ipairs(colorDefaults) do
    for channel=1,3 do customPointers[slot][channel-1]=color[channel]/255 end
  end
  if item.colors and #item.colors>0 then loadPaletteColor(item,1) end
end
local lastSelectionClick=-1
local secondClickWindow=0.45
local function refresh()
  local rows={}
  for _,e in ipairs(catalog.getEntryList()) do
    local def=catalog.getDefinition(e.model)
    if def then rows[#rows+1]={id=e.model,name=e.name,path=e.path,category=e.category,
      colors=def.colorChoices,paintSlots=def.paintSlots,preview=e.preview,base='/EnvTraffic_Vehicles/'..e.folder..'/',
      packId=e.packId or 'vanilla',packName=e.packName or 'Vanilla Pack'} end
  end
  local all=discovery.get()
  for _,kind in ipairs({'Helicopters','Planes','Boats','Hovercraft'}) do
    local source=all[kind=='Hovercraft' and 'hovercrafts' or kind:lower()]
    for _,e in ipairs(source) do
      rows[#rows+1]={id=e.model,name=e.descriptor.displayName or e.model,kind=kind,
        base=e.base,preview=e.preview,paintSlots=e.descriptor.paintSlots or {1,2},colors={},
        packId=e.descriptor.packId or 'vanilla',packName=e.descriptor.packName or 'Vanilla Pack'}
      local item=rows[#rows]
      for _,choice in ipairs(((e.descriptor.carcols or {}).colorChoices or {})) do
        local pair=choice.rgb
        if type(pair)=='table' and type(pair[1])=='table' and type(pair[2])=='table' then
          item.colors[#item.colors+1]=pair
        end
      end
    end
  end
  table.sort(rows,function(a,b) return a.name:lower()<b.name:lower() end)
  local discovered={}
  for _,row in ipairs(rows) do
    if row.packId~='vanilla' and row.packId~='beamng' then
      discovered[row.packId]=row.packName
    end
  end
  packOptions={{id='vanilla',name='Default'},
    {id='beamng',name='BeamNG Vehicles'}}
  local extras={}
  for id,name in pairs(discovered) do extras[#extras+1]={id=id,name=name} end
  table.sort(extras,function(a,b) return a.name:lower()<b.name:lower() end)
  for _,group in ipairs(extras) do packOptions[#packOptions+1]=group end
  local selectedPackExists=false
  for _,group in ipairs(packOptions) do
    if group.id==spawnPack then selectedPackExists=true;break end
  end
  if not selectedPackExists then spawnPack='vanilla' end
  cache=rows
  spawnView.pack=nil
  spawnView.categoryPack=nil
  images={}
  page=1
  selected=nil
  selectedConfigName=nil
  paletteIndex=0
  lastSelectionClick=-1
end
function M.open(tab)
  if not open[0] or not tab then refresh() end
  requestedTab=tab
  open[0]=true
end
function M.close()
  requestedTab=nil
  open[0]=false
  cosmeticsAdjustmentTab.onTabInactive()
end
function M.toggle(tab)
  if open[0] then M.close() else M.open(tab) end
  return open[0]
end
local function selectedSpawn()
  if not selected then return false,'Select a vehicle first' end
  local ext=extensions.envTraffic
  if selected.kind==nil then
    local selection,reason=carSelection()
    if not selection then return false,reason end
    return ext.geLuaSpawnCar(selection)
  elseif selected.kind=='Helicopters' then return ext.geLuaSpawnHelicopter(nonCarSelection())
  elseif selected.kind=='Planes' then return ext.geLuaSpawnPlane(nonCarSelection())
  elseif selected.kind=='Boats' then return ext.geLuaSpawnBoat(nonCarSelection())
  else return ext.geLuaSpawnHovercraft(nonCarSelection()) end
end
local function playerDropdown(players,selectedPlayer,label)
  local found=false
  for _,player in ipairs(players) do if player==selectedPlayer then found=true;break end end
  if not found then selectedPlayer=players[1] end
  if im.BeginCombo(label,selectedPlayer~=nil and extensions.envTraffic.selectorPlayerLabel(selectedPlayer) or 'No joined player') then
    for _,player in ipairs(players) do
      if im.Selectable1(extensions.envTraffic.selectorPlayerLabel(player)..'##'..label..player,selectedPlayer==player) then selectedPlayer=player end
    end
    im.EndCombo()
  end
  return selectedPlayer
end
local function spawn(replace)
  if not selected or settings.getValue('multiseat') then return end
  local ok,value,mode
  if replace then
    local choice,reason
    if selected.kind==nil then choice,reason=carSelection()
    else choice=nonCarSelection() end
    if not choice then ok,value=false,reason
    else
      ok,value,mode=extensions.envTraffic.selectorReplaceCurrent(
        selected.kind or 'Cars',selected.id,choice)
    end
  else
    ok,value=selectedSpawn()
  end
  notice=ok and (mode=='loaded-active' and
    ('Loaded '..selectedConfigName..' into current '..selected.name) or
    ((replace and 'Replaced with ' or 'Spawned ')..selected.name))
    or ('Vehicle operation failed: '..tostring(value))
end
local function drawPreview(item)
  if not item.previewImage then item.previewImage=vehiclePreview(item,item.base..'preview') end
  local path=item.previewImage
  local image=images[path]
  if image==nil then
    image=imageUtils.texObj(path) or false
    images[path]=image
  end
  local clicked
  if image then
    clicked=im.ImageButton('##preview_'..item.id,image.texId,im.ImVec2(140,82))
  else
    clicked=im.Button('Vehicle preview\ncoming soon##preview_'..item.id,im.ImVec2(140,82))
  end
  if clicked then
    local now=im.GetTime()
    local replace=selected==item and lastSelectionClick>=0 and now-lastSelectionClick<=secondClickWindow
    if selected~=item then selectItem(item) end
    notice=nil
    lastSelectionClick=replace and -1 or now
    if replace then spawn(true) end
  end
  if selected==item then
    im.ImDrawList_AddRect(im.GetWindowDrawList(),im.GetItemRectMin(),im.GetItemRectMax(),
      im.GetColorU322(im.ImVec4(1,0.48,0.08,1)),4,0,3)
  end
end
-- Account for the child window's existing padding when spacing the grid edges.
local function previewGridLayout(width,cardWidth)
  local columns=math.max(1,math.floor((width+15)/(cardWidth+15)))
  local padding=im.GetStyle().WindowPadding.x
  local gap=math.max(0,(width+2*padding-columns*cardWidth)/(columns+1))
  local outer=gap-padding
  if outer<0 then
    outer=0
    gap=columns>1 and math.max(0,(width-columns*cardWidth)/(columns-1)) or 0
  end
  return columns,cardWidth+gap,outer
end
local function drawCard(item)
  im.BeginGroup()
  drawPreview(item)
  local label=item.name:sub(1,22)
  im.SetCursorPosX(im.GetCursorPosX()+math.max(0,(140-im.CalcTextSize(label).x)*0.5))
  im.TextUnformatted(label)
  im.EndGroup()
end
local function drawSelection()
  im.Separator()
  if not selected then return end
  im.TextUnformatted('Selected: '..selected.name)
  if selected.kind==nil then
    im.TextUnformatted('Category: '..(selected.category or 'Uncategorized'))
    local configNames,error=extensions.envTraffic.selectorListGELuaConfigs(selected.id)
    if configNames then
      if selectedConfigName then
        local found=false
        for _,name in ipairs(configNames) do if name==selectedConfigName then found=true;break end end
        if not found then selectedConfigName=nil end
      end
      if im.BeginCombo('Config',selectedConfigName or 'Default') then
        if im.Selectable1('Default',selectedConfigName==nil) then selectedConfigName=nil end
        for _,name in ipairs(configNames) do
          if im.Selectable1(name,selectedConfigName==name) then
            local config=extensions.envTraffic.selectorGetGELuaConfig(selected.id,name)
            selectedConfigName=name
            for slot,rgb in ipairs(config.paint.colors) do
              for channel=1,3 do customPointers[slot][channel-1]=rgb[channel]/255 end
            end
            for i,field in ipairs(finishFields) do
              finishPointers[i][0]=(config.paint.finish and config.paint.finish[field]) or finishDefaults[i]
            end
          end
        end
        im.EndCombo()
      end
      if selectedConfigName then
        if im.Button('Delete '..selectedConfigName..'##delete_gelua_spawn_config') then
          local deleted=selectedConfigName
          local ok,reason=extensions.envTraffic.selectorDeleteGELuaConfig(selected.id,deleted)
          if ok then
            selectedConfigName=nil
            notice='Deleted configuration '..deleted
          else
            notice='Delete failed: '..tostring(reason)
          end
        end
      end
    else
      im.TextWrapped('Config library error: '..tostring(error))
    end
  end
  local colors=selected.colors
  if #selected.paintSlots>0 and colors and #colors>0 then
    if im.Button('Randomize') then
      selectedConfigName=nil
      loadPaletteColor(selected,paletteIndex%#colors+1)
    end
    im.SameLine()
    im.TextDisabled(string.format('%d / %d',paletteIndex,#colors))
  end
  for _,slot in ipairs(selected.paintSlots) do
    if im.ColorEdit3(colorLabels[slot]..' color##custom_'..slot,customPointers[slot]) then
      selectedConfigName=nil
    end
  end
  if #selected.paintSlots>0 then
    for i,label in ipairs(finishLabels) do
      if im.SliderFloat(label..'##custom_finish_'..i,finishPointers[i],0,1,'%.2f') then
        selectedConfigName=nil
      end
    end
  else im.TextDisabled('This model has no paintable material slots') end
  if im.Button('Spawn') then spawn(false) end
  im.SameLine()
  if im.Button('Replace Current') then spawn(true) end
end
local function renderSpawn()
    if settings.getValue('multiseat') then
      im.TextWrapped('Vehicle spawning and replacement are managed by BeamNG\'s native vehicle selector during split-screen.')
      return
    end
    local packLabel='Default'
    for _,pack in ipairs(packOptions) do
      if pack.id==spawnPack then packLabel=pack.name;break end
    end
    if im.BeginCombo('Filter##spawnPack',packLabel) then
      for _,pack in ipairs(packOptions) do
        if im.Selectable1(pack.name..'##spawn_pack_'..pack.id,spawnPack==pack.id) then
          spawnPack=pack.id
          carCategory='All'
          page=1;selected=nil;selectedConfigName=nil;paletteIndex=0;notice=nil;lastSelectionClick=-1
        end
      end
      im.EndCombo()
    end
    if im.Button('Refresh catalog') then
      envTraffic.refreshVehicleList()
      refresh()
    end
    if im.BeginTabBar('SAndreasNGVehicleTypes') then
      for _,category in ipairs(classes) do
        if im.BeginTabItem(category) then
          if activeClass~=category then activeClass=category;page=1;selected=nil;selectedConfigName=nil;paletteIndex=0;notice=nil;lastSelectionClick=-1 end
          im.EndTabItem()
        end
      end
      im.EndTabBar()
    end
    if activeClass=='Cars' then
      if spawnView.categoryPack~=spawnPack then
        local categories={}
        for _,item in ipairs(cache) do
          if not item.kind and item.packId==spawnPack then categories[item.category]=true end
        end
        local names={}
        for name in pairs(categories) do if name~='All' then names[#names+1]=name end end
        table.sort(names,function(a,b) return a:lower()<b:lower() end)
        table.insert(names,1,'All')
        spawnView.categories=names
        spawnView.categoryPack=spawnPack
      end
      local names=spawnView.categories
      if im.BeginCombo('Category',carCategory) then
        for _,name in ipairs(names) do
          if im.Selectable1(name,carCategory==name) then
            carCategory=name
            page=1
            selected=nil;paletteIndex=0;notice=nil;lastSelectionClick=-1
          end
        end
        im.EndCombo()
      end
    end
    if im.InputText('Search vehicles',searchBuf,128) then
      spawnView.search=ffi.string(searchBuf):lower()
      spawnView.pack=nil
      page=1
    end
    if spawnView.pack~=spawnPack or spawnView.class~=activeClass or spawnView.category~=carCategory then
      local results={}
      local filter=spawnView.search
      for _,item in ipairs(cache) do
        local sameClass=(activeClass=='Cars' and item.kind==nil) or item.kind==activeClass
        if sameClass and item.packId==spawnPack
          and (activeClass~='Cars' or carCategory=='All' or item.category==carCategory)
          and (filter=='' or item.name:lower():find(filter,1,true) or item.id:lower():find(filter,1,true)) then
          results[#results+1]=item
        end
      end
      spawnView.results=results
      spawnView.pack,spawnView.class,spawnView.category=spawnPack,activeClass,carCategory
    end
    local results=spawnView.results
    local total=math.max(1,math.ceil(#results/perPage))
    if page>total then page=total end
    im.TextUnformatted(string.format('%d vehicles | Page %d of %d',#results,page,total))
    im.Separator()
    if im.BeginChild1('VehiclePage',im.ImVec2(0,-310),true) then
      local from=(page-1)*perPage+1
      local last=math.min(#results,from+perPage-1)
      local cardWidth=140
      for i=from,last do
        cardWidth=math.max(cardWidth,im.CalcTextSize(results[i].name:sub(1,22)).x)
      end
      local columns,stride,gap=previewGridLayout(im.GetContentRegionAvail().x,cardWidth)
      local left=im.GetCursorPosX()+gap
      for i=from,last do
        local column=(i-from)%columns
        if column>0 then im.SameLine(0,0) end
        im.SetCursorPosX(left+column*stride)
        drawCard(results[i])
      end
    end
    im.EndChild()
    im.SetCursorPosX(im.GetCursorPosX()+math.max(0,(im.GetContentRegionAvail().x-230)*0.5))
    if im.Button('Previous page',im.ImVec2(110,0)) and page>1 then page=page-1 end
    im.SameLine(0,10)
    if im.Button('Next page',im.ImVec2(110,0)) and page<total then page=page+1 end
    drawSelection()
    if notice then im.TextUnformatted(notice) end
end

local currentPointers={}
for slot=1,4 do currentPointers[slot]=im.ArrayFloat(3) end
local currentFinish={}
for i=1,4 do currentFinish[i]=im.FloatPtr(finishDefaults[i]) end
local currentVehicleId=nil
local currentVehicleKind=nil
local currentVehicleModel=nil
local releasedAt=-1
local editPending=false
local applyingError=nil
local upgradeError=nil
local allowAllPtr=im.BoolPtr(false)
local wheelSource='Other SAndreasNG Vehicles'
local wheelCategory='Sports & Super'
local wheelView={pack='vanilla'}
local wheelSources={'Other SAndreasNG Vehicles','TransFender','Wheel Arch Angels','Loco Low Co.'}
local otherSource='Other SAndreas Vehicles'
local otherCategory='Tuners'
local otherPack='vanilla'
local otherPacks,otherPackName
local otherRevision=-1
local upgradeOptionLabels=customizationLabels.upgradeOptionLabels
local otherUpgradeCategory=nil
local otherUpgradePart=nil
local otherUpgradeCategories=nil
local otherUpgradeParts=nil
local otherVehicle=nil
local otherPart=nil
local otherCategories,otherVehicles,otherParts=nil,nil,nil
local otherError=nil
local function otherRefreshVehicles()
  otherVehicles=bodyCosmetics.vehicles(otherPack,otherCategory)
  otherVehicle=otherVehicles[1] and otherVehicles[1].id or nil
  otherParts=otherVehicle and bodyCosmetics.parts(otherVehicle) or {}
  otherPart=otherParts[1] and otherParts[1].id or nil
end
local function otherRefreshCategories()
  otherCategories=bodyCosmetics.categories(otherPack)
  local found=false
  for _,category in ipairs(otherCategories) do
    if category==otherCategory then found=true;break end
  end
  if not found then otherCategory=otherCategories[1] end
  otherRefreshVehicles()
end
local function otherRefreshPacks()
  local revision=catalog.selectionRevision()
  if otherRevision==revision then return end
  otherRevision=revision
  otherPacks=catalog.getPackList()
  local chosen
  for _,pack in ipairs(otherPacks) do
    if pack.id==otherPack then chosen=pack;break end
  end
  chosen=chosen or otherPacks[1]
  otherPack=chosen and chosen.id or nil
  otherPackName=chosen and chosen.name or 'No installed packs'
  otherRefreshCategories()
end
local function otherVehicleLabel()
  for _,row in ipairs(otherVehicles) do if row.id==otherVehicle then return row.label end end
  return 'Select vehicle'
end
local function otherPartLabel()
  for _,row in ipairs(otherParts) do if row.id==otherPart then return row.label end end
  return 'Select body part'
end
local function upgradeRefreshParts()
  otherUpgradeParts=otherUpgradeCategory and upgradeCatalog.cosmeticOptions(otherUpgradeCategory) or {}
  local labels=upgradeOptionLabels({options=otherUpgradeParts},true)
  for _,option in ipairs(otherUpgradeParts) do option.displayLabel=labels[option.id] end
  otherUpgradePart=otherUpgradeParts[1] and otherUpgradeParts[1].id or nil
end
local function upgradeRefreshCategories()
  otherUpgradeCategories=upgradeCatalog.cosmeticCategories()
  otherUpgradeCategory=otherUpgradeCategories[1]
  upgradeRefreshParts()
end
local function selectedUpgradePartLabel()
  for _,option in ipairs(otherUpgradeParts) do
    if option.id==otherUpgradePart then return option.displayLabel end
  end
  return 'Select upgrade part'
end
local function renderOtherCosmetics(ext)
  im.Separator()
  im.TextUnformatted('Other Cosmetics')
  im.TextUnformatted('Selection')
  im.SameLine(175)
  im.PushItemWidth(-1)
  if im.BeginCombo('##other_cosmetics_source',otherSource) then
    for _,source in ipairs({'Other SAndreas Vehicles','Upgrade Parts'}) do
      if im.Selectable1(source..'##other_cosmetics_source_'..source,source==otherSource) then
        otherSource=source
        if source=='Upgrade Parts' and not otherUpgradeCategories then upgradeRefreshCategories() end
      end
    end
    im.EndCombo()
  end
  im.PopItemWidth()
  if otherSource=='Upgrade Parts' then
    if not otherUpgradeCategories then upgradeRefreshCategories() end
    im.TextUnformatted('Upgrade Category')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##other_cosmetics_upgrade_category',otherUpgradeCategory and friendlyPartName(otherUpgradeCategory) or 'No available categories') then
      for _,category in ipairs(otherUpgradeCategories) do
        if im.Selectable1(friendlyPartName(category)..'##other_cosmetics_upgrade_category_'..category,
            category==otherUpgradeCategory) then
          otherUpgradeCategory=category
          upgradeRefreshParts()
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
    im.TextUnformatted('Part')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##other_cosmetics_upgrade_part',selectedUpgradePartLabel()) then
      for _,option in ipairs(otherUpgradeParts) do
        if im.Selectable1(option.displayLabel..'##other_cosmetics_upgrade_part_'..option.id,
            option.id==otherUpgradePart) then otherUpgradePart=option.id end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
    if not otherUpgradePart then im.TextDisabled('No exported upgrade parts in this category') end
  else
    otherRefreshPacks()
    if #otherPacks>1 then
      im.TextUnformatted('Vehicle Pack')
      im.SameLine(175)
      im.PushItemWidth(-1)
      if im.BeginCombo('##other_cosmetics_pack',otherPackName) then
        for _,pack in ipairs(otherPacks) do
          if im.Selectable1(pack.name..'##other_cosmetics_pack_'..pack.id,pack.id==otherPack) then
            otherPack,otherPackName=pack.id,pack.name
            otherRefreshCategories()
          end
        end
        im.EndCombo()
      end
      im.PopItemWidth()
    end
    im.TextUnformatted('Vehicle Category')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##other_cosmetics_category',otherCategory or 'No available categories') then
      for _,category in ipairs(otherCategories) do
        if im.Selectable1(category..'##other_cosmetics_category_'..category,category==otherCategory) then
          otherCategory=category
          otherRefreshVehicles()
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
    im.TextUnformatted('Vehicle')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##other_cosmetics_vehicle',otherVehicleLabel()) then
      for _,row in ipairs(otherVehicles) do
        if im.Selectable1(row.label..'##other_cosmetics_vehicle_'..row.id,row.id==otherVehicle) then
          otherVehicle=row.id
          otherParts=bodyCosmetics.parts(row.id)
          otherPart=otherParts[1] and otherParts[1].id or nil
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
    im.TextUnformatted('Part')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##other_cosmetics_part',otherPartLabel()) then
      for _,row in ipairs(otherParts) do
        if im.Selectable1(row.label..'##other_cosmetics_part_'..row.id,row.id==otherPart) then
          otherPart=row.id
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
    if not otherVehicle then im.TextDisabled('No converted vehicles in this category')
    elseif not otherPart then im.TextDisabled('This vehicle has no exported body parts') end
  end
  if im.Button('Add Custom Part##other_cosmetics_add') then
    local ok,reason
    if otherSource=='Upgrade Parts' and otherUpgradeCategory and otherUpgradePart then
      ok,reason=ext.selectorAddCurrentGELuaOtherUpgrade(otherUpgradeCategory,otherUpgradePart)
    elseif otherSource=='Other SAndreas Vehicles' and otherVehicle and otherPart then
      ok,reason=ext.selectorAddCurrentGELuaOtherCosmetic(otherVehicle,otherPart)
    end
    if ok~=nil then otherError=not ok and tostring(reason) or nil end
  end
  im.TextUnformatted('Current Custom Parts')
  local installed=ext.selectorCurrentGELuaOtherCosmetics() or {}
  if #installed==0 then im.TextDisabled('No custom cosmetic parts installed') end
  for _,row in ipairs(installed) do
    if im.SmallButton('+##other_cosmetics_copy_'..row.id) then
      local ok,reason
      if row.kind=='upgrade' then
        ok,reason=ext.selectorAddCurrentGELuaOtherUpgrade(row.category,row.part,row.id)
      else
        ok,reason=ext.selectorAddCurrentGELuaOtherCosmetic(row.model,row.part,row.id)
      end
      otherError=not ok and tostring(reason) or nil
    end
    im.SameLine()
    if im.SmallButton('Delete##other_cosmetics_remove_'..row.id) then
      local ok,reason=ext.selectorDeleteCurrentGELuaOtherCosmetic(row.id)
      otherError=not ok and tostring(reason) or nil
    end
    if row.variantCount>1 then
      im.SameLine()
      if im.SmallButton('<##other_cosmetics_previous_'..row.id) then
        local ok,reason=ext.selectorCycleCurrentGELuaOtherCosmetic(row.id,-1)
        otherError=not ok and tostring(reason) or nil
      end
      im.SameLine()
      if im.SmallButton('>##other_cosmetics_next_'..row.id) then
        local ok,reason=ext.selectorCycleCurrentGELuaOtherCosmetic(row.id,1)
        otherError=not ok and tostring(reason) or nil
      end
    end
    im.SameLine()
    if im.Selectable1(row.label..'  ['..row.id..']##other_cosmetics_focus_'..row.id,false) then
      cosmeticsAdjustmentTab.requestFocus(row.id)
    end
    if im.IsItemHovered() then im.SetTooltip('Open in Cosmetics Adjustment') end
  end
  if otherError then im.TextWrapped('Other Cosmetics: '..otherError) end
end

local function currentSelection()
  local ext=extensions.envTraffic
  return ext and ext.selectorCurrentGELuaPaint and ext.selectorCurrentGELuaPaint()
end
local function syncCurrentColorPointers(colors)
  for slot,pointer in ipairs(currentPointers) do
    for channel=1,3 do pointer[channel-1]=(colors[slot] and colors[slot][channel] or 255)/255 end
  end
end
local currentPaintColors,currentPaintFinish
local function syncCurrentPaint(e)
  currentPaintColors,currentPaintFinish=e.colors,e.finish
  syncCurrentColorPointers(e.colors)
  for i,field in ipairs(finishFields) do
    currentFinish[i][0]=(e.finish and e.finish[field]) or finishDefaults[i]
  end
  releasedAt=-1
  editPending=false
end
local function setCurrentColorMode(e)
  currentVehicleId=e.id
  currentVehicleKind=e.kind
  currentVehicleModel=e.model
  syncCurrentPaint(e)
  applyingError=nil
  upgradeError=nil
  wheelSource='Other SAndreasNG Vehicles'
  wheelCategory='Sports & Super'
end
local function editedColor()
  local colors={{},{},{},{}}
  for slot,ptr in ipairs(currentPointers) do
    for channel=1,3 do colors[slot][channel]=math.floor(math.max(0,math.min(1,ptr[channel-1]))*255+0.5) end
  end
  local finish={}
  for i,field in ipairs(finishFields) do
    finish[field]=math.floor(math.max(0,math.min(1,currentFinish[i][0]))*100+0.5)/100
  end
  return {customColors=colors,customFinish=finish}
end
local function applyCurrentPaint()
  local ok,reason=extensions.envTraffic.selectorApplyCurrentGELuaPaint(editedColor())
  applyingError=not ok and tostring(reason) or nil
end
local function refreshWheelPacks(options)
  if wheelView.options==options then return end
  local packs,byPack,labels={}, {}, customizationLabels.wheelOptionLabels(options)
  for _,option in ipairs(options) do
    if option.source=='Other SAndreasNG Vehicles' then
      local group=byPack[option.packId]
      if not group then
        group={id=option.packId,name=option.packName,categories={},categorySet={}}
        byPack[group.id]=group
        packs[#packs+1]=group
      end
      if not group.categorySet[option.category] then
        group.categorySet[option.category]=true
        group.categories[#group.categories+1]=option.category
      end
    end
  end
  for _,pack in ipairs(packs) do table.sort(pack.categories) end
  table.sort(packs,function(a,b)
    if a.name==b.name then return a.id<b.id end
    return a.name:lower()<b.name:lower()
  end)
  local chosen=byPack[wheelView.pack] or byPack.vanilla or packs[1]
  wheelView.pack=chosen and chosen.id or nil
  wheelView.options,wheelView.packs,wheelView.byPack,wheelView.labels=options,packs,byPack,labels
  wheelView.filtered=nil
end
local function refreshWheelChoices(options)
  if wheelView.filtered and wheelView.source==wheelSource and wheelView.filteredPack==wheelView.pack and wheelView.category==wheelCategory then return end
  local filtered={}
  for _,option in ipairs(options) do
    if option.source==wheelSource and (wheelSource~='Other SAndreasNG Vehicles'
        or (option.packId==wheelView.pack and (wheelCategory=='All' or option.category==wheelCategory))) then
      filtered[#filtered+1]=option
    end
  end
  wheelView.filtered,wheelView.source,wheelView.filteredPack,wheelView.category=filtered,wheelSource,wheelView.pack,wheelCategory
end
local function cycleWheel(ext,slotId,chosen,options,step)
  local current=0
  for i,option in ipairs(options) do
    if option.id==chosen then current=i;break end
  end
  local index=(current+step)%(#options+1)
  local nextWheel=index>0 and options[index].id or nil
  local ok,reason=ext.selectorApplyCurrentGELuaWheel(slotId,nextWheel)
  upgradeError=not ok and tostring(reason) or nil
end
local function renderWheelConfiguration(ext)
  im.Separator()
  im.TextUnformatted('Wheel Configuration')
  local wheels=ext.selectorCurrentGELuaWheels()
  if not wheels then return end
  im.TextUnformatted('Wheel Selection')
  im.SameLine(175)
  im.PushItemWidth(-1)
  if im.BeginCombo('##wheel_source',wheelSource) then
    for _,source in ipairs(wheelSources) do
      if im.Selectable1(source..'##wheel_source_'..source,wheelSource==source) then
        wheelSource=source
      end
    end
    im.EndCombo()
  end
  im.PopItemWidth()
  refreshWheelPacks(wheels.options)
  if wheelSource=='Other SAndreasNG Vehicles' then
    if #wheelView.packs>1 then
      im.TextUnformatted('Vehicle Pack')
      im.SameLine(175)
      im.PushItemWidth(-1)
      if im.BeginCombo('##wheel_pack',wheelView.byPack[wheelView.pack].name) then
        for _,pack in ipairs(wheelView.packs) do
          if im.Selectable1(pack.name..'##wheel_pack_'..pack.id,pack.id==wheelView.pack) then
            wheelView.pack=pack.id
          end
        end
        im.EndCombo()
      end
      im.PopItemWidth()
    end
    local group=wheelView.byPack[wheelView.pack]
    if wheelCategory~='All' and (not group or not group.categorySet[wheelCategory]) then wheelCategory='All' end
    im.TextUnformatted('Vehicle Category')
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##wheel_category',wheelCategory) then
      if im.Selectable1('All##wheel_cat_all',wheelCategory=='All') then wheelCategory='All' end
      if group then
        for _,category in ipairs(group.categories) do
          if im.Selectable1(category..'##wheel_cat_'..category,wheelCategory==category) then wheelCategory=category end
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
  end
  refreshWheelChoices(wheels.options)
  if #wheelView.filtered==0 then im.TextDisabled('No exported wheels available in this selection') end
  for _,slot in ipairs(wheels.slots) do
    local chosen=wheels.installed[slot.id]
    local label=wheelView.labels[chosen] or 'Stock'
    if #wheelView.filtered>0 then
      if im.SmallButton('<##wheel_prev_'..slot.id) then
        cycleWheel(ext,slot.id,chosen,wheelView.filtered,-1)
      end
      im.SameLine(0,4)
      if im.SmallButton('>##wheel_next_'..slot.id) then
        cycleWheel(ext,slot.id,chosen,wheelView.filtered,1)
      end
    else
      im.TextDisabled('< >')
    end
    im.SameLine(0,7)
    im.TextUnformatted(friendlyPartName(slot.label))
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##wheel_'..slot.id,label) then
      if im.Selectable1('Stock##wheel_'..slot.id,chosen==nil) then
        local ok,reason=ext.selectorApplyCurrentGELuaWheel(slot.id,nil)
        upgradeError=not ok and tostring(reason) or nil
      end
      for _,option in ipairs(wheelView.filtered) do
        if im.Selectable1(wheelView.labels[option.id]..'##wheel_'..slot.id..'_'..option.id,chosen==option.id) then
          local ok,reason=ext.selectorApplyCurrentGELuaWheel(slot.id,option.id)
          upgradeError=not ok and tostring(reason) or nil
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
  end
  if upgradeError then im.TextWrapped('Customization failed: '..upgradeError) end
end
local function cycleUpgrade(ext,group,chosen,step)
  local current=0
  for i,option in ipairs(group.options) do
    if option.id==chosen then current=i;break end
  end
  local nextIndex
  if chosen and current==0 then
    -- The installed part is filtered out: step forward to the first permitted
    -- option, backward to Stock. With no permitted options either removes it.
    nextIndex=step>0 and #group.options>0 and 1 or 0
  else
    nextIndex=(current+step)%(#group.options+1)
  end
  local nextPart=nil
  if nextIndex>0 then nextPart=group.options[nextIndex].id end
  local ok,reason=ext.selectorApplyCurrentGELuaUpgrade(group.name,nextPart)
  upgradeError=not ok and tostring(reason) or nil
end
local function renderCosmetics(e)
  im.TextUnformatted('Paint Configuration')
  local changed=false
  for _,slot in ipairs(e.paintSlots) do
    changed=im.ColorEdit3(colorLabels[slot]..' color##current_'..slot,currentPointers[slot]) or changed
  end
  if #e.paintSlots>0 then
    for i,label in ipairs(finishLabels) do
      changed=im.SliderFloat(label..'##current_finish_'..i,currentFinish[i],0,1,'%.2f') or changed
    end
  else im.TextDisabled('This model has no paintable material slots') end
  local now=im.GetTime()
  local dragging=im.IsMouseDown(0)
  if changed then editPending=true;releasedAt=-1 end
  if editPending then
    if dragging then releasedAt=-1
    else
      if releasedAt<0 then releasedAt=now end
      if now-releasedAt>=0.20 then editPending=false;applyCurrentPaint() end
    end
  end
  if applyingError then im.TextWrapped('Paint update failed: '..applyingError) end
  if e.paintJobs and #e.paintJobs>0 then
    im.Separator()
    im.TextUnformatted('Paintjob')
    im.SameLine(175)
    local current='None (Original)'
    for _,option in ipairs(e.paintJobs) do
      if option.id==e.paintJob then current=option.label;break end
    end
    im.PushItemWidth(-1)
    if im.BeginCombo('##current_paintjob',current) then
      if im.Selectable1('None (Original)##paintjob_none',e.paintJob==nil) then
        local ok,reason=extensions.envTraffic.selectorApplyCurrentGELuaPaintjob(nil)
        applyingError=not ok and tostring(reason) or nil
        if ok then
          syncCurrentColorPointers(extensions.envTraffic.selectorCurrentGELuaPaint().colors)
          editPending=false
          releasedAt=-1
        end
      end
      for _,option in ipairs(e.paintJobs) do
        if im.Selectable1(option.label..'##paintjob_'..option.id,e.paintJob==option.id) then
          local ok,reason=extensions.envTraffic.selectorApplyCurrentGELuaPaintjob(option.id)
          applyingError=not ok and tostring(reason) or nil
          if ok then
            syncCurrentColorPointers(extensions.envTraffic.selectorCurrentGELuaPaint().colors)
            editPending=false
            releasedAt=-1
          end
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
  end
  local plate=extensions.envTraffic.selectorCurrentGELuaLicensePlate()
  if plate then
    local limit=plate.maxLength or 32
    if plateEditOwner~=e.id or (plateEditLast~=plate.text and not im.IsAnyItemActive()) then
      if plateEditOwner~=e.id then plateDesignComboOpen=false end
      plateInputSet(plate.text)
      plateEditOwner=e.id
      plateEditLast=plate.text
      plateError=nil
    end
    im.Separator()
    im.TextUnformatted('License Plate')
    im.TextUnformatted('Text')
    im.SameLine(175)
    im.PushItemWidth(-75)
    if im.InputText('##current_plate_text',plateEditBuf,128) then
      local typed=plateClamp(ffi.string(plateEditBuf),limit)
      if typed~=ffi.string(plateEditBuf) then plateInputSet(typed) end
    end
    im.PopItemWidth()
    im.SameLine()
    if im.Button('Apply##current_plate') then
      local ok,why=extensions.envTraffic.selectorSetCurrentGELuaLicensePlate(ffi.string(plateEditBuf),plate.design)
      plateError=not ok and tostring(why) or nil
      if ok then plateEditLast=extensions.envTraffic.selectorCurrentGELuaLicensePlate().text end
    end
    im.TextUnformatted('Design')
    im.SameLine(175)
    im.PushItemWidth(-1)
    local currentLabel=plate.design:match('licenseplates/([^/]+)/') or plate.design
    if currentLabel=='sandreasng_text_only' then currentLabel='Plain White'
    else
      currentLabel=currentLabel:gsub('_',' ')
      local filename=plate.design:match('([^/]+)%.sktemplate%.json$')
      if filename and filename~='licensePlate-default' then
        currentLabel=currentLabel..' / '..filename
      end
    end
    local designOpen=im.BeginCombo('##current_plate_design',currentLabel)
    if designOpen then
      if not plateDesignComboOpen then
        plateDesignOptions=extensions.envTraffic.selectorGELuaLicensePlateDesigns()
      end
      for _,option in ipairs(plateDesignOptions) do
        if im.Selectable1(option.label..'##plate_design_'..option.path,
            plate.design==option.path) and option.path~=plate.design then
          local ok,why=extensions.envTraffic.selectorSetCurrentGELuaLicensePlate(
            ffi.string(plateEditBuf),option.path)
          plateError=not ok and tostring(why) or nil
          if ok then
            local updated=extensions.envTraffic.selectorCurrentGELuaLicensePlate()
            plateInputSet(updated.text)
            plateEditLast=updated.text
          end
        end
      end
      im.EndCombo()
    end
    plateDesignComboOpen=designOpen
    im.PopItemWidth()
    if plateError then im.TextWrapped('License plate: '..plateError) end
  end
  im.Separator()
  im.TextUnformatted('Configure Vehicle')
  local ext=extensions.envTraffic
  local upgrades=ext.selectorCurrentGELuaUpgrades()
  if not upgrades then
    im.TextDisabled('Visual upgrades are available for GELua cars')
    return
  end
  allowAllPtr[0]=upgrades.allowAll
  if im.Checkbox('Allow all upgrades',allowAllPtr) then
    local ok,reason=ext.selectorSetCurrentGELuaAllowAllUpgrades(allowAllPtr[0])
    upgradeError=not ok and tostring(reason) or nil
    upgrades=ext.selectorCurrentGELuaUpgrades()
  end
  if #upgrades.errors>0 then
    im.TextWrapped(string.format('%d invalid upgrade exports (reconvert with current converter).',#upgrades.errors))
  end
  if #upgrades.groups==0 then im.TextDisabled('No compatible body upgrades for this model') end
  for _,group in ipairs(upgrades.groups) do
    local names=upgradeOptionLabels(group,upgrades.allowAll)
    local chosen=upgrades.installed[group.name]
    local label=chosen and names[chosen] or 'Stock / None' 
    local categoryLabel=customizationLabels.upgradeCategoryLabel(group,upgrades.allowAll)
    if im.SmallButton('<##upg_prev_'..group.name) then
      cycleUpgrade(ext,group,chosen,-1)
    end
    im.SameLine(0,4)
    if im.SmallButton('>##upg_next_'..group.name) then
      cycleUpgrade(ext,group,chosen,1)
    end
    im.SameLine(0,7)
    if chosen then
      if im.Selectable1(categoryLabel..'##upg_focus_'..group.name,false,0,im.ImVec2(102,0)) then
        if group.adjustPart then cosmeticsAdjustmentTab.requestFocus(group.adjustPart) end
      end
      if im.IsItemHovered() then im.SetTooltip('Open in Cosmetics Adjustment') end
    else
      im.TextUnformatted(categoryLabel)
    end
    im.SameLine(175)
    im.PushItemWidth(-1)
    if im.BeginCombo('##upg_'..group.name,label) then
      if im.Selectable1('Stock / None',chosen==nil) then
        local ok,reason=ext.selectorApplyCurrentGELuaUpgrade(group.name,nil)
        upgradeError=not ok and tostring(reason) or nil
      end
      for _,option in ipairs(group.options) do
        if im.Selectable1(names[option.id]..'##'..option.id,chosen==option.id) then
          local ok,reason=ext.selectorApplyCurrentGELuaUpgrade(group.name,option.id)
          upgradeError=not ok and tostring(reason) or nil
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
  end
  if upgrades.allowAll then
    local unsupported=false
    for _,group in ipairs(upgrades.groups) do
      if group.unsupported then unsupported=true;break end
    end
    if unsupported then
      im.TextWrapped('* not natively supported. Will likely need configuration in Cosmetics Adjustment.')
    end
  end
  if upgradeError then im.TextWrapped('Upgrade update failed: '..upgradeError) end
  local extras=ext.selectorCurrentGELuaExtras()
  if extras and #extras.choices>0 then
    im.Separator()
    im.TextUnformatted('Misc')
    im.TextUnformatted('GTA Extras')
    im.SameLine(175)
    local selectedLabel=''
    for _,choice in ipairs(extras.choices) do
      if choice.key==extras.selected then selectedLabel=choice.label;break end
    end
    im.PushItemWidth(-1)
    if im.BeginCombo('##gelua_extra_setup',selectedLabel) then
      for _,choice in ipairs(extras.choices) do
        if im.Selectable1(choice.label..'##extra_'..choice.key,choice.key==extras.selected) then
          local ok,why=ext.selectorApplyCurrentGELuaExtras(choice.key)
          upgradeError=not ok and tostring(why) or nil
        end
      end
      im.EndCombo()
    end
    im.PopItemWidth()
  end
  renderOtherCosmetics(ext)
  renderWheelConfiguration(ext)
end
local configSaveName=im.ArrayChar(96)
local configSaveVehicle=nil
local configMessage=nil
local function setConfigSaveName(text)
  ffi.fill(configSaveName,96)
  ffi.copy(configSaveName,text,math.min(#text,95))
end
local function prepareCustomizeVehicle()
  local e=currentSelection()
  if not e then
    cosmeticsAdjustmentTab.onTabInactive()
    currentVehicleId=nil
    return nil
  end
  if currentVehicleId~=e.id or currentVehicleKind~=e.kind then setCurrentColorMode(e)
  elseif currentPaintColors~=e.colors or currentPaintFinish~=e.finish then syncCurrentPaint(e) end
  if configSaveVehicle~=e.id then
    configSaveVehicle=e.id
    configMessage=nil
    setConfigSaveName('')
  end
  return e
end

local function renderCustomizeHeader(e)
  im.TextUnformatted('Current Vehicle: '..e.name)
  local history=envTraffic.selectorCurrentGELuaCustomizeHistory()
  local undo=im.Button('Undo##customize_all_undo',im.ImVec2(100,0))
  im.SameLine(0,10)
  local redo=im.Button('Redo##customize_all_redo',im.ImVec2(100,0))
  if history then
    local doUndo=undo and history.canUndo
    local doRedo=redo and history.canRedo
    if doUndo or doRedo then
      cosmeticsAdjustmentTab.finishGesture()
      envTraffic.selectorEndCurrentGELuaCustomizeHistoryGesture()
      local ok,reason
      if doUndo then ok,reason=envTraffic.selectorUndoCurrentGELuaCustomization()
      else ok,reason=envTraffic.selectorRedoCurrentGELuaCustomization() end
      applyingError=not ok and tostring(reason) or nil
      editPending=false
      releasedAt=-1
      if ok then
        e=currentSelection()
        syncCurrentColorPointers(e.colors)
        for i,field in ipairs(finishFields) do
          currentFinish[i][0]=(e.finish and e.finish[field]) or finishDefaults[i]
        end
      end
    end
  end
  if history then
    history=envTraffic.selectorCurrentGELuaCustomizeHistory()
    if history.lastAction then
      im.SameLine(0,12)
      im.TextWrapped(history.lastAction)
    end
  end
  return e
end

local customizeSection='Cosmetics'
local function renderCustomizeSectionTabs()
  if im.BeginTabBar('CurrentGELuaCustomizationSections') then
    if im.BeginTabItem('Cosmetics') then
      customizeSection='Cosmetics'
      im.EndTabItem()
    end
    if im.BeginTabItem('Handling') then
      customizeSection='Handling'
      im.EndTabItem()
    end
    if im.BeginTabItem('Cosmetics Adjustment',nil,
        cosmeticsAdjustmentTab.hasPendingFocus() and SELECT_ADJUSTMENT_TAB or 0) then
      customizeSection='Cosmetics Adjustment'
      im.EndTabItem()
    end
    im.EndTabBar()
  end
end

local function renderCustomizeControls(e)
  if customizeSection=='Cosmetics' then
    renderCosmetics(e)
  elseif customizeSection=='Handling' then
    currentCarHandlingTab.render()
  else
    cosmeticsAdjustmentTab.render()
  end
  if customizeSection~='Cosmetics Adjustment' then cosmeticsAdjustmentTab.onTabInactive() end
end

local function renderCustomizeSavedConfigurations(e)
  im.TextUnformatted('Saved Vehicle Configurations')
  im.PushItemWidth(320)
  im.InputText('##gelua_config_name',configSaveName,96)
  im.PopItemWidth()
  im.SameLine(0,8)
  if im.Button('Save Config') then
    cosmeticsAdjustmentTab.finishGesture()
    envTraffic.selectorEndCurrentGELuaCustomizeHistoryGesture()
    local name=ffi.string(configSaveName)
    local ok,reason=envTraffic.selectorSaveCurrentGELuaConfig(name)
    configMessage=ok and ('Saved '..name) or ('Save failed: '..tostring(reason))
  end
  local names,reason=envTraffic.selectorListGELuaConfigs(e.model)
  if names then
    if im.BeginCombo('Load Config for Editing','Select a saved config') then
      for _,name in ipairs(names) do
        if im.Selectable1(name,false) then
          cosmeticsAdjustmentTab.finishGesture()
          envTraffic.selectorEndCurrentGELuaCustomizeHistoryGesture()
          local ok,why=envTraffic.selectorLoadCurrentGELuaConfig(name)
          configMessage=ok and ('Loaded '..name..' for editing') or
            ('Load failed: '..tostring(why))
          if ok then
            setConfigSaveName(name)
            local updated=currentSelection()
            syncCurrentColorPointers(updated.colors)
            for i,field in ipairs(finishFields) do
              currentFinish[i][0]=(updated.finish and updated.finish[field]) or finishDefaults[i]
            end
            editPending=false
            releasedAt=-1
          end
        end
      end
      im.EndCombo()
    end
  else
    im.TextWrapped('Config library error: '..tostring(reason))
  end
  if configMessage then im.TextWrapped(configMessage) end

end

local function renderCustomize()
  local players=extensions.envTraffic.selectorSplitPlayers()
  local frameHeight=im.GetFrameHeight()
  -- Header and footer are sibling child windows, never inside the scrollable editor.
  local e
  if im.BeginChild1('CurrentGELuaCustomizeHeader',im.ImVec2(0,frameHeight*(players and 4 or 3)+38),true) then
    if players then
      local customizePlayer=extensions.envTraffic.selectorGetCustomizePlayer()
      local nextPlayer=playerDropdown(players,customizePlayer,'Target Player##customize')
      if nextPlayer~=customizePlayer then cosmeticsAdjustmentTab.finishGesture() end
      extensions.envTraffic.selectorSetCustomizePlayer(nextPlayer)
    else
      extensions.envTraffic.selectorSetCustomizePlayer(nil)
    end
    e=prepareCustomizeVehicle()
    if e then
      e=renderCustomizeHeader(e)
      renderCustomizeSectionTabs()
    else im.TextUnformatted(players and 'Current Vehicle: no SAndreasNG vehicle for target player' or 'No SAndreasNG vehicle focused') end
  end
  im.EndChild()

  -- A negative height reserves space for the stationary saved-config footer.
  -- For helicopters, planes, boats and hovercraft the editor takes all available space.
  local showSaved=e and e.kind=='car'
  local footerHeight=showSaved and frameHeight*5+24 or 0
  local editorHeight=showSaved and -footerHeight-6 or 0
  if im.BeginChild1('CurrentGELuaCustomizeEditor',im.ImVec2(0,editorHeight),false) then
    if e then renderCustomizeControls(e) end
  end
  im.EndChild()

  if showSaved then
    if im.BeginChild1('CurrentGELuaSavedConfigurations',im.ImVec2(0,0),true) then
      renderCustomizeSavedConfigurations(e)
    end
    im.EndChild()
  end
end

-- Mixed spawn-order management uses the existing vehicle cycler as its sole
-- inventory. Cards, filtering and native metadata are rebuilt on changes.
local manageSearch=im.ArrayChar(128)
local manageClass='All'
local managePage=1
local manageRevision=-1
local manageRows={}
local manageByKey={}
local manageFiltered={}
local manageCounts={}
local manageSelected=nil
local manageImages={}
local nativeVehicles=require('envTraffic/manual/nativeVehicles')
local vehicleCycler=require('envTraffic/manual/vehicleCycler')
local manageConfigMeta=nil
local manageModelLookup={}
local manageDirty=true
local manageNotice=nil
local manageLastRefresh=false
local manageKinds={'All','BeamNG','Cars','Helicopters','Planes','Boats','Hovercraft'}
local manageActions={'Control','Repair','Respawn','Delete'}
local manageActionIds={'Control##managed','Repair##managed','Respawn##managed','Delete##managed'}
local manageFilterText=''
local manageColorsId=nil
local manageEditPending=false
local manageEditReleased=-1
local managePaletteIndex=0
local manageLastClick=-1

local function manageInitMetadata()
  if manageConfigMeta then return end
  local configs=core_vehicles.getConfigList()
  local entries=configs.configs or configs
  local byModelConfig={}
  -- Index once. BeamNG config entries may use full paths or separate keys.
  for key,entry in pairs(entries) do
    if type(entry)=='table' then
      local path=entry.path or entry.file or (type(key)=='string' and key:find('vehicles/',1,true) and key) or entry.key or key
      local model=entry.model or entry.model_key or entry.vehicle
      local config=entry.config
      if type(path)=='string' then
        path=path:gsub('\\','/')
        local folder,filename=path:match('vehicles/([^/]+)/([^/]+)%.pc$')
        if folder then
          model=model or folder
          config=config or filename
        end
      end
      if type(model)=='string' and type(config)=='string' then
        config=config:gsub('\\','/')
        config=config:match('([^/]+)%.pc$') or config
        byModelConfig[model..':'..config]=entry
      end
    end
  end
  manageConfigMeta=byModelConfig
end

local function manageImagePath(source,model)
  if type(source)=='table' then
    source=source.preview or source.Preview or source.previewImage or source.preview_image
      or source.previewPath or source.preview_path or source.thumbnail or source.Thumbnail
      or source.thumbnailImage or source.thumbnail_image or source.image or source.Image
      or source.defaultImage or source.default_image or source.defaultPreview or source.default_preview
  end
  if type(source)~='string' or source=='' then return nil end
  source=source:gsub('\\','/'):gsub('^%./','')
  if source:sub(1,1)=='/' then return source end
  if source:find('^vehicles/') or source:find('^art/') or source:find('^ui/') then
    return '/'..source
  end
  return '/vehicles/'..model..'/'..source
end

local function manageNativePreview(model,base,configMeta,modelMeta)
  local folder='/vehicles/'..model..'/'
  if base then
    local fromMetadata=metadataPreview(manageImagePath(configMeta,model))
    if fromMetadata then return fromMetadata end
    local configured=findPreview(folder..base)
    if configured~=missingPreview then return configured end
  end
  local fromModel=metadataPreview(manageImagePath(modelMeta,model))
  if fromModel then return fromModel end
  return findPreview(folder..'default')
end

local function manageRebuild()
  local ext=extensions.envTraffic
  local revision=ext.selectorManagedRevision()
  if revision==manageRevision then return end
  manageRevision=revision
  manageInitMetadata()
  local rows={}
  local lookup={}
  local counts={}
  if not next(manageModelLookup) then
    for _,e in ipairs(cache) do
      manageModelLookup[(e.kind or 'Cars')..':'..e.id]=e
    end
  end
  for _,entry in ipairs(ext.selectorManagedList()) do
    local id=entry.id
    local native=entry.kind=='native'
    local class,model,name,thumbnail,paintSlots,palette
    if native then
      local v=be:getObjectByID(id)
      if v then
        model=v:getJBeamFilename()
        -- Walking mode is a controllable JBeam but not a managed vehicle.
        if model~='unicycle' then
          class='BeamNG'
          local md=nativeVehicles.getModelMetadata(model)
          name=nativeVehicles.displayName(model)
          local data=core_vehicle_manager.getVehicleData(id)
          local config=data and data.config and data.config.partConfigFilename
          local base=type(config)=='string' and config:gsub('\\','/'):match('([^/]+)%.pc$')
          local info=base and manageConfigMeta[model..':'..base]
          thumbnail=manageNativePreview(model,base,info,md)
          paintSlots={1,2,3}
          palette=md.paints or md.Paints
        end
      end
    else
      class=({car='Cars',helicopter='Helicopters',plane='Planes',boat='Boats',hovercraft='Hovercraft'})[entry.vehicleClass]
      model=entry.model
      local def=manageModelLookup[class..':'..model]
      local _,displayName=catalog.getVehicleMetadata(entry.vehicleClass,model)
      name=displayName
      thumbnail=def and vehiclePreview(def,def.base..'preview') or missingPreview
      paintSlots=def and def.paintSlots or {1,2}
      palette=def and def.colors
    end
    if class then
      local key=entry.kind..':'..id
      local item={key=key,id=id,kind=entry.kind,class=class,model=model,name=name,
        image=thumbnail,paintSlots=paintSlots,palette=palette}
      rows[#rows+1]=item
      lookup[key]=item
      counts[class]=(counts[class] or 0)+1
    end
  end
  manageRows=rows
  manageByKey=lookup
  manageCounts=counts
  if manageSelected and not lookup[manageSelected] then
    manageSelected=nil;manageColorsId=nil;manageNotice=nil;manageLastClick=-1
  end
  if manageClass~='All' and not counts[manageClass] then manageClass='All' end
  manageDirty=true
end
local function manageRebuildFiltered()
  if not manageDirty then return end
  local rows={}
  for _,item in ipairs(manageRows) do
    if (manageClass=='All' or manageClass==item.class) and
      (manageFilterText=='' or item.name:lower():find(manageFilterText,1,true) or
       item.model:lower():find(manageFilterText,1,true) or tostring(item.id):find(manageFilterText,1,true)) then
      rows[#rows+1]=item
    end
  end
  manageFiltered=rows
  managePage=math.min(managePage,math.max(1,math.ceil(#rows/perPage)))
  manageDirty=false
end
local function manageLoadPaint(item)
  local colors,finish
  if item.kind=='gelua' then
    local spec=extensions.envTraffic.selectorGetGELuaPaint(item.id)
    if not spec then return false end
    colors,finish=spec.colors,spec.finish
  else
    local data=core_vehicle_manager.getVehicleData(item.id)
    local paints=data and data.config and data.config.paints or {}
    colors={}
    for slot=1,3 do
      local paint=paints[slot]
      local base=paint and paint.baseColor
      if base then
        local r=base[1] or base.x
        local g=base[2] or base.y
        local b=base[3] or base.z
        if r and g and b then
          colors[slot]={math.floor(r*255+0.5),math.floor(g*255+0.5),math.floor(b*255+0.5)}
        end
      end
    end
    local p=paints[1]
    finish=p and {metallicFactor=p.metallic,roughnessFactor=p.roughness,
      clearCoatFactor=p.clearcoat,clearCoatRoughnessFactor=p.clearcoatRoughness}
  end
  setCurrentColorMode({id=item.key,kind=item.class,model=item.model,colors=colors or {},finish=finish})
  manageColorsId=item.key
  manageEditPending=false
  managePaletteIndex=0
  return true
end
local function manageApplyPaint(item)
  local paint=editedColor()
  local ok,reason
  if item.kind=='native' then ok,reason=extensions.envTraffic.selectorNativePaint(item.id,paint)
  else ok,reason=extensions.envTraffic.selectorApplyGELuaPaint(item.id,paint) end
  manageNotice=not ok and ('Paint update failed: '..tostring(reason)) or nil
end
local function manageRandomize(item)
  local palette=item.palette
  local colors
  if item.kind=='gelua' and palette and #palette>0 then
    managePaletteIndex=managePaletteIndex%#palette+1
    colors=palette[managePaletteIndex]
  elseif item.kind=='native' and palette then
    local candidates={}
    for _,p in pairs(palette) do
      if type(p)=='table' and type(p.baseColor)=='table' then candidates[#candidates+1]=p.baseColor end
    end
    if #candidates>0 then
      colors={}
      for slot=1,3 do
        local c=candidates[math.random(#candidates)]
        colors[slot]={math.floor((c[1] or c.x)*255+0.5),
          math.floor((c[2] or c.y)*255+0.5),math.floor((c[3] or c.z)*255+0.5)}
      end
    end
  end
  if colors then
    for slot=1,math.min(item.kind=='native' and 3 or 4,#colors) do
      local c=colors[slot]
      for j=1,3 do currentPointers[slot][j-1]=c[j]/255 end
    end
  else
    for _,slot in ipairs(item.paintSlots) do
      for j=0,2 do currentPointers[slot][j]=math.random(0,255)/255 end
    end
  end
  manageApplyPaint(item)
end
local function manageAction(item,action)
  local ext=extensions.envTraffic
  local native=item.kind=='native'
  local ok,reason
  if action=='Control' then
    ok,reason=(native and ext.nativeVehicleControl or ext.geLuaSelect)(item.id)
  elseif action=='Repair' then
    ok,reason=(native and ext.nativeVehicleRepair or ext.selectorRepairGELua)(item.id)
  elseif action=='Respawn' then
    ok,reason=(native and ext.nativeVehicleReset or ext.geLuaReset)(item.id)
  else
    ok,reason=(native and ext.nativeVehicleDelete or ext.geLuaDelete)(item.id)
    if ok then manageSelected=nil;manageColorsId=nil end
  end
  manageNotice=ok and (action..' completed: '..item.name) or (action..' failed: '..tostring(reason))
end
local function manageCardLabel(item,owners)
  local player=owners[item.key]
  local name=item.name:sub(1,22)
  return player~=nil and ('(P'..(player+1)..') '..name) or name
end
local function manageCard(item,label)
  local image=manageImages[item.image]
  if image==nil then
    image=imageUtils.texObj(item.image) or false
    manageImages[item.image]=image
  end
  im.BeginGroup()
  local selectedCard=manageSelected==item.key
  local clicked
  if image then
    clicked=im.ImageButton('##manage_'..item.key,image.texId,im.ImVec2(140,82))
  else
    clicked=im.Button('No preview##manage_'..item.key,im.ImVec2(140,82))
  end
  if im.IsItemHovered() then
    if im.IsMouseClicked(1) then
      manageSelected=item.key;manageLoadPaint(item);manageLastClick=-1
      local ok,why=extensions.envTraffic.selectKeepView(item.kind,item.id)
      manageNotice=ok and ('Controlling '..item.name..(extensions.envTraffic.getRemoteViewAimLock() and ' (second-person camera)' or ' (camera retained)')) or tostring(why)
    end
    im.SetTooltip('Double-click: control and follow | Right-click: control, second-person aim')
  end
  if clicked then
    local now=im.GetTime()
    local control=selectedCard and manageLastClick>=0 and
      now-manageLastClick<=secondClickWindow
    if not selectedCard then
      manageSelected=item.key
      manageLoadPaint(item)
      manageNotice=nil
    end
    manageLastClick=control and -1 or now
    if control then manageAction(item,'Control') end
  end
  if manageSelected==item.key then
    im.ImDrawList_AddRect(im.GetWindowDrawList(),im.GetItemRectMin(),im.GetItemRectMax(),
      im.GetColorU322(im.ImVec4(1,0.48,0.08,1)),4,0,3)
  end
  im.SetCursorPosX(im.GetCursorPosX()+math.max(0,(140-im.CalcTextSize(label).x)*0.5))
  im.TextUnformatted(label)
  im.EndGroup()
end
local function renderManage()
  if not manageLastRefresh then
    extensions.envTraffic.selectorManagedReconcile()
    manageLastRefresh=true
  end
  if im.Button('Refresh Vehicles') then
    previewPaths={}
    manageImages={}
    extensions.envTraffic.selectorManagedReconcile()
    nativeVehicles.clearModelMetadata()
    manageConfigMeta=nil
    manageModelLookup={}
    manageRevision=-1
  end
  manageRebuild()
  local owners=vehicleCycler.playerOwners()
  local aimLock=extensions.envTraffic.getRemoteViewAimLock()
  if aimLock~=nil then
    if im.Button((aimLock and '[X] ' or '[ ] ')..'Aim lock: driven vehicle##remoteView') then
      extensions.envTraffic.toggleRemoteViewAimLock()
    end
  end
  if im.BeginTabBar('ManagedVehicleTypes') then
    for _,kind in ipairs(manageKinds) do
      if kind=='All' and #manageRows>0 or (manageCounts[kind] or 0)>0 then
        if im.BeginTabItem(kind) then
          if kind~=manageClass then
            manageClass=kind;managePage=1;manageDirty=true
            manageSelected=nil;manageColorsId=nil;manageNotice=nil;manageLastClick=-1
          end
          im.EndTabItem()
        end
      end
    end
    im.EndTabBar()
  end
  if im.InputText('Search vehicles##managed',manageSearch,128) then
    manageFilterText=ffi.string(manageSearch):lower()
    managePage=1
    manageDirty=true
  end
  manageRebuildFiltered()
  local total=math.max(1,math.ceil(#manageFiltered/perPage))
  im.TextUnformatted(string.format('%d vehicles | Page %d of %d',#manageFiltered,managePage,total))
  im.Separator()
  if im.BeginChild1('ManagedVehiclePage',im.ImVec2(0,-410),true) then
    local first=(managePage-1)*perPage+1
    local last=math.min(#manageFiltered,first+perPage-1)
    local cardWidth=140
    for i=first,last do
      cardWidth=math.max(cardWidth,im.CalcTextSize(manageCardLabel(manageFiltered[i],owners)).x)
    end
    local columns,stride,gap=previewGridLayout(im.GetContentRegionAvail().x,cardWidth)
    local left=im.GetCursorPosX()+gap
    for i=first,last do
      local column=(i-first)%columns
      if column>0 then im.SameLine(0,0) end
      im.SetCursorPosX(left+column*stride)
      local row=manageFiltered[i]
      manageCard(row,manageCardLabel(row,owners))
    end
  end
  im.EndChild()
  im.SetCursorPosX(im.GetCursorPosX()+math.max(0,(im.GetContentRegionAvail().x-230)*0.5))
  if im.Button('Previous page##managed',im.ImVec2(110,0)) and managePage>1 then managePage=managePage-1 end
  im.SameLine(0,10)
  if im.Button('Next page##managed',im.ImVec2(110,0)) and managePage<total then managePage=managePage+1 end
  local item=manageSelected and manageByKey[manageSelected]
  if item then
    if manageColorsId~=item.key then manageLoadPaint(item) end
    im.Separator()
    local player=owners[item.key]
    im.TextUnformatted('Selected: '..item.name..'  |  '..item.class..'  |  # '..item.id..
      (player~=nil and ('  |  Player '..(player+1)) or ''))
    if #item.paintSlots>0 then
      if im.Button('Randomize##managed') then manageRandomize(item) end
      local changed=false
      for _,slot in ipairs(item.paintSlots) do
        changed=im.ColorEdit3(colorLabels[slot]..' color##managed_'..slot,currentPointers[slot]) or changed
      end
      for i,label in ipairs(finishLabels) do
        changed=im.SliderFloat(label..'##managed_finish_'..i,currentFinish[i],0,1,'%.2f') or changed
      end
      if changed then manageEditPending=true;manageEditReleased=-1 end
      if manageEditPending then
        if im.IsMouseDown(0) then manageEditReleased=-1
        else
          local now=im.GetTime()
          if manageEditReleased<0 then manageEditReleased=now end
          if now-manageEditReleased>=0.20 then
            manageEditPending=false
            manageApplyPaint(item)
          end
        end
      end
    else
      im.TextDisabled('This model has no paintable material slots')
    end
    im.Separator()
    for i,action in ipairs(manageActions) do
      if im.Button(manageActionIds[i]) then manageAction(item,action) end
      if i~=4 then im.SameLine() end
    end
    if item.class=='Cars' or item.class=='BeamNG' or item.class=='Helicopters' then
      local ext=extensions.envTraffic
      local heli=item.class=='Helicopters'
      local first=heli and 'Hover Over Current' or 'Follow Current'
      local function command(label,mode)
        if im.Button(label..'##managedAI') then
          local ok,why=ext.managedVehicleCommand(item.kind,item.id,mode)
          manageNotice=ok and (label..': '..why) or (label..' failed: '..tostring(why))
        end
      end
      command(first,heli and 'hover' or 'follow')
      im.SameLine()
      command('Pursue Current','pursue')
      im.SameLine()
      if im.Button('Stop AI##managedAI') then
        ext.managedVehicleStop(item.kind,item.id)
        manageNotice='AI stopped: '..item.name
      end
      local status=ext.managedVehicleAIStatus(item.kind,item.id)
      if status then im.TextUnformatted(status) end
    end
  else
    im.TextDisabled('Select a spawned vehicle to manage it')
  end
  if manageNotice then im.TextWrapped(manageNotice) end
end

local ambientPool=im.IntPtr(30)
local ambientActiveTarget=im.IntPtr(30)
local parkedBudget=im.IntPtr(30)
local ambientRange=im.IntPtr(500)
local function trafficPackOptions(packs)
  local vanilla={id='vanilla',name='Default Vanilla',enabled=true,count=0}
  local rows={}
  for _,pack in ipairs(packs) do
    if pack.id=='vanilla' then vanilla=pack;vanilla.name='Default Vanilla'
    else rows[#rows+1]=pack end
  end
  table.sort(rows,function(a,b) return a.name:lower()<b.name:lower() end)
  table.insert(rows,1,vanilla)
  return rows
end
local trafficView={revision=-1,search="",filtered={}}
local trafficChecked=im.BoolPtr(false)
local trafficThumbSize=im.ImVec2(140,82)
local trafficGridSize=im.ImVec2(0,260)
local trafficGridEnd=im.ImVec2(1,0)
local function refreshTrafficView()
  local revision=catalog.selectionRevision()
  if trafficView.revision==revision then return end
  trafficView.revision=revision
  trafficView.packs=trafficPackOptions(catalog.getPackList())
  trafficView.entries=catalog.getEntryList()
  trafficView.pack=nil
  trafficView.categoryPack=nil
end
local function renderTrafficMix(packs)
  im.Separator()
  im.TextUnformatted('Traffic Mix:')
  if im.BeginChild1('TrafficMixPacks',im.ImVec2(0,math.min(170,88+#packs*25)),true) then
    local vanilla=packs[1]
    if vanilla.count>0 then
      local enabled=trafficChecked
      enabled[0]=vanilla.enabled
      if im.Checkbox('Default Vanilla ('..vanilla.count..')##trafficMix_vanilla',enabled) then
        local ok,reason=envTraffic.setVehiclePackEnabled('vanilla',enabled[0])
        if not ok then notice='Pack selection failed: '..tostring(reason) end
      end
    else im.TextDisabled('[ ] Default Vanilla (no vehicles)') end
    for i=2,#packs do
      local pack=packs[i]
      if pack.count==0 then
        im.TextDisabled('[ ] '..pack.name..' (empty)')
      else
        local enabled=trafficChecked
        enabled[0]=pack.enabled
        if im.Checkbox(pack.name..' ('..pack.count..')##trafficMix_'..pack.id,enabled) then
          local ok,reason=envTraffic.setVehiclePackEnabled(pack.id,enabled[0])
          if not ok then notice='Pack selection failed: '..tostring(reason) end
        end
      end
    end
  end
  im.EndChild()
end
local function renderTrafficExclusions(packs)
  im.Separator()
  im.TextUnformatted('Traffic Vehicle Exclusion List')
  local packName
  for _,pack in ipairs(packs) do
    if pack.id==exclusionPack then packName=pack.name;break end
  end
  if not packName then exclusionPack='vanilla';exclusionCategory='All categories';packName='Default Vanilla' end
  if im.BeginCombo('Pack Selection',packName) then
    for _,pack in ipairs(packs) do
      if im.Selectable1(pack.name..'##trafficExcludePack_'..pack.id,exclusionPack==pack.id) then
        exclusionPack=pack.id
        exclusionCategory='All categories'
        ffi.fill(exclusionSearch,128)
        trafficView.search=""
        trafficView.pack=nil
      end
    end
    im.EndCombo()
  end
  local list=trafficView.entries
  if trafficView.categoryPack~=exclusionPack then
    local categories,categorySet={},{}
    for _,entry in ipairs(list) do
      if entry.packId==exclusionPack then
        local category=entry.category
        if not categorySet[category] then
          categories[#categories+1]=category
          categorySet[category]=true
        end
      end
    end
    table.sort(categories)
    if exclusionCategory~='All categories' and not categorySet[exclusionCategory] then
      exclusionCategory='All categories'
    end
    trafficView.categories=categories
    trafficView.categoryPack=exclusionPack
  end
  local categories=trafficView.categories
  if im.BeginCombo('Category##trafficExclude',exclusionCategory) then
    if im.Selectable1('All categories',exclusionCategory=='All categories') then
      exclusionCategory='All categories'
    end
    for _,category in ipairs(categories) do
      if im.Selectable1(category,exclusionCategory==category) then exclusionCategory=category end
    end
    im.EndCombo()
  end
  if im.InputText('Search##trafficExclude',exclusionSearch,128) then
    trafficView.search=ffi.string(exclusionSearch):lower()
    trafficView.pack=nil
  end
  if trafficView.pack~=exclusionPack or trafficView.category~=exclusionCategory then
    local filtered={}
    local cardWidth=140
    local needle=trafficView.search
    for _,entry in ipairs(list) do
      if entry.packId==exclusionPack
        and (exclusionCategory=='All categories' or entry.category==exclusionCategory)
        and (needle=='' or entry.model:lower():find(needle,1,true)
          or entry.name:lower():find(needle,1,true)) then
        entry.previewBase='/EnvTraffic_Vehicles/'..entry.folder..'/preview'
        entry.thumbId='##trafficExcludeThumb_'..entry.model
        entry.checkboxId='##trafficExclude_'..entry.model
        entry.noPreviewId='No preview'..entry.thumbId
        entry.shortName=entry.name:sub(1,18)
        cardWidth=math.max(cardWidth,im.CalcTextSize(entry.shortName).x+im.GetFrameHeight()+im.GetStyle().ItemSpacing.x)
        filtered[#filtered+1]=entry
      end
    end
    trafficView.filtered=filtered
    trafficView.cardWidth=cardWidth
    trafficView.pack,trafficView.category=exclusionPack,exclusionCategory
    trafficView.label=string.format('%d vehicles  |  Check to include in traffic',#filtered)
  end
  local filtered=trafficView.filtered
  im.TextUnformatted(trafficView.label)
  if im.BeginChild1('TrafficExclusionGrid',trafficGridSize,true) then
    local columns,horizontalStride,gap=previewGridLayout(im.GetContentRegionAvail().x,trafficView.cardWidth)
    local left=im.GetCursorPosX()+gap
    local startY=im.GetCursorPosY()
    local rowStride=82+2*im.GetFrameHeight()+8
    local totalRows=math.ceil(#filtered/columns)
    local scroll=im.GetScrollY()
    if trafficView.scrollPack~=exclusionPack or trafficView.scrollCategory~=exclusionCategory or trafficView.scrollSearch~=trafficView.search then
      trafficView.scrollPack,trafficView.scrollCategory,trafficView.scrollSearch=exclusionPack,exclusionCategory,trafficView.search
      im.SetScrollY(0)
      scroll=0
    end
    local first=math.min(math.max(0,totalRows-1),math.max(0,math.floor((scroll-startY)/rowStride)-1))
    local last=math.min(totalRows-1,math.ceil((scroll+im.GetWindowHeight()-startY)/rowStride)+1)
    for row=first,last do
      im.SetCursorPosY(startY+row*rowStride)
      im.SetCursorPosX(left)
      local rowLast=math.min((row+1)*columns,#filtered)
      for i=row*columns+1,rowLast do
        local entry=filtered[i]
        im.BeginGroup()
        if not entry.previewImage then entry.previewImage=vehiclePreview(entry,entry.previewBase) end
        local path=entry.previewImage
        local image=images[path]
        if image==nil then
          image=imageUtils.texObj(path) or false
          images[path]=image
        end
        local checked=trafficChecked
        checked[0]=entry.enabled
        if image then
          if im.ImageButton(entry.thumbId,image.texId,trafficThumbSize) then
            local ok,reason=envTraffic.setVehicleEnabled(entry.path,not checked[0])
            if not ok then notice='Exclusion failed: '..tostring(reason) end
          end
        else
          if im.Button(entry.noPreviewId,trafficThumbSize) then
            local ok,reason=envTraffic.setVehicleEnabled(entry.path,not checked[0])
            if not ok then notice='Exclusion failed: '..tostring(reason) end
          end
        end
        if im.Checkbox(entry.checkboxId,checked) then
          local ok,reason=envTraffic.setVehicleEnabled(entry.path,checked[0])
          if not ok then notice='Exclusion failed: '..tostring(reason) end
        end
        im.SameLine()
        im.TextUnformatted(entry.shortName)
        im.EndGroup()
        if i<rowLast then
          im.SameLine(0,0)
          im.SetCursorPosX(left+(i-row*columns)*horizontalStride)
        end
      end
    end
    if totalRows==0 then im.TextDisabled('No vehicles in this selection.')
    else
      im.SetCursorPosY(startY+totalRows*rowStride)
      im.Dummy(trafficGridEnd)
    end
  end
  im.EndChild()
  local error=envTraffic.getVehicleExclusionError()
  if error then im.TextWrapped('Exclusion settings: '..tostring(error)) end
end
local function renderTraffic()
  local running,pool,activeTarget,range,allocated,parkedTarget,parkedActive,parkedDisturbed,status,parkedPool=envTraffic.saTrafficGetAmbientControls()
  if not running then
    ambientPool[0]=pool
    if im.SliderInt('Total pool capacity (Active + Reserved)',ambientPool,10,200) then
      envTraffic.saTrafficSetAmbientSetting('pool',ambientPool[0])
    end
    im.SameLine()
    im.TextDisabled('(next start)')
  else
    ambientPool[0]=allocated
    im.TextUnformatted('Total pool capacity: '..tostring(ambientPool[0]))
    im.SameLine()
    im.TextDisabled('(locked while running)')
  end
  ambientActiveTarget[0]=math.min(activeTarget,ambientPool[0])
  if im.SliderInt('Active cars target',ambientActiveTarget,0,ambientPool[0]) then
    envTraffic.saTrafficSetAmbientSetting('activeTarget',ambientActiveTarget[0])
  end
  im.SameLine()
  im.TextDisabled('(live)')
  if not running then
    parkedBudget[0]=parkedTarget
    if im.SliderInt('Parked cars pool (next start)',parkedBudget,0,300) then
      envTraffic.saTrafficSetAmbientSetting('parkedBudget',parkedBudget[0])
    end
  end
  im.Text(string.format('Parked: %d placed | %d disturbed | %d reserve | %d allocated',parkedActive,parkedDisturbed,parkedPool-parkedActive,parkedPool))
  if status then im.TextWrapped(status) end
  ambientRange[0]=range
  if im.SliderInt('Population radius (metres)',ambientRange,150,600) then
    envTraffic.saTrafficSetAmbientSetting('range',ambientRange[0])
  end
  refreshTrafficView()
  local packs=trafficView.packs
  if not running then renderTrafficMix(packs) end
  if im.Button(running and 'Restart Traffic' or 'Start Traffic') then
    local ok,why=envTraffic.saTrafficQueueAmbient(ambientPool[0])
    if not ok then log('E','EnvTrafficVehicleManager','ambient traffic start failed: '..tostring(why)) end
  end
  if running then
    im.SameLine()
    if im.Button('Stop Ambient') then envTraffic.saTrafficDelete() end
  end
  renderTrafficExclusions(packs)
  if notice then im.TextWrapped(notice) end
end

function M.render(isolating)
  if not open[0] then cosmeticsAdjustmentTab.onTabInactive();return end
  im.SetNextWindowSize(im.ImVec2(950,700),im.Cond_FirstUseEver)
  if im.Begin('SAndreasNG Vehicle Manager',open) then
    if isolating then im.BeginDisabled() end
    if im.BeginTabBar('SAndreasNGManagerTabs') then
      if im.BeginTabItem('Spawn Vehicles',nil,requestedTab=='Spawn Vehicles' and SELECT_ADJUSTMENT_TAB or 0) then
        if requestedTab=='Spawn Vehicles' then requestedTab=nil end
        renderSpawn()
        im.EndTabItem()
      end
      if im.BeginTabItem('Manage Vehicles') then
        renderManage()
        im.EndTabItem()
      end
      if im.BeginTabItem('Customize Current') then
        renderCustomize()
        im.EndTabItem()
      else
        cosmeticsAdjustmentTab.onTabInactive()
      end
      if im.BeginTabItem('Traffic Manager',nil,requestedTab=='Traffic Manager' and SELECT_ADJUSTMENT_TAB or 0) then
        if requestedTab=='Traffic Manager' then requestedTab=nil end
        if im.BeginChild1('VehicleManagerTraffic',im.ImVec2(0,0),false) then
          renderTraffic()
        end
        im.EndChild()
        im.EndTabItem()
      end
      im.EndTabBar()
    end
    if isolating then im.EndDisabled() end
  else
    cosmeticsAdjustmentTab.onTabInactive()
  end
  im.End()
  if not open[0] then requestedTab=nil;cosmeticsAdjustmentTab.onTabInactive() end
end
function M.cleanup()
  cosmeticsAdjustmentTab.onTabInactive()
  for path in pairs(previewTempFiles) do FS:removeFile(path) end
  previewTempFiles={}
  previewPaths={}
end
return M
