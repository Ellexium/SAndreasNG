-- Source-owned upgrade inventory. One metadata scan per explicit refresh.
local M={}
local ROOT='/EnvTraffic_Vehicles/EnvTraffic_Upgrades/'
local categories={'Bonnets','Vents','Spoilers','SideSkirts','FrontBullbars','RearBullbars',
  'Headlights','Roofs','Nitrous','Wheels','Exhausts','FrontBumpers','RearBumpers','Misc'}
local byName={}
local ordered={}
local scanned=false
local byVehicle={}
local revision=0
local errors={}
local wheelCatalog

function M.refresh()
  byName,ordered,errors,byVehicle={},{},{},{}
  revision=revision+1
  scanned=true
  wheelCatalog=nil
  local ok,paths=pcall(FS.findFiles,FS,ROOT,'upgrade.json',4,true,false)
  if not ok or type(paths)~='table' then
    errors[1]='Upgrade asset scan failed: '..tostring(paths)
    return 0
  end
  table.sort(paths)
  for _,path in ipairs(paths) do
    path=path:gsub('\\','/')
    local category,name=path:match('^'..ROOT..'([^/]+)/([^/]+)/upgrade%.json$')
    if category and name then
      local valid=false
      for _,item in ipairs(categories) do if item==category then valid=true;break end end
      if valid and name:match('^[%w_%-]+$') and not byName[name] then
        local readOk,data=pcall(jsonReadFile,path)
        if readOk and type(data)=='table' and data.schemaVersion==8 and data.name==name and
           data.category==category and
           data.attachmentMode=='component' and
           data.coordinateSpace=='beamng_component_local_meters' and
           type(data.compatibleVehicles)=='table' and type(data.dae)=='string' and
           type(data.materials)=='string' and data.dae==name..'.dae' and
           (data.damagedDae==nil or data.damagedDae==name..'_dam.dae') and
           (data.mirroredDae==nil or data.mirroredDae==name..'_mirror.dae') and
           (data.plateDae==nil or data.plateDae==name..'_plates.dae') and
           (data.damagedPlateDae==nil or (data.plateDae and data.damagedDae and
              data.damagedPlateDae==name..'_dam_plates.dae')) and
           data.materials=='main.materials.json' then
          local base=ROOT..category..'/'..name..'/'
          local dae,materials=base..data.dae,base..data.materials
          local damagedDae=data.damagedDae and base..data.damagedDae
          local mirroredDae=data.mirroredDae and base..data.mirroredDae
          local plateDae=data.plateDae and base..data.plateDae
          local damagedPlateDae=data.damagedPlateDae and base..data.damagedPlateDae
          if FS:fileExists(dae) and FS:fileExists(materials) and
             (not damagedDae or FS:fileExists(damagedDae)) and
             (not mirroredDae or FS:fileExists(mirroredDae)) and
             (not plateDae or FS:fileExists(plateDae)) and
             (not damagedPlateDae or FS:fileExists(damagedPlateDae)) then
            local compatible,wheelGroups={},{}
            for _,vehicle in ipairs(data.compatibleVehicles) do compatible[vehicle]=true end
            for _,group in ipairs(data.wheelGroups or {}) do wheelGroups[tostring(group)]=true end
            local item={name=name,displayName=data.displayName,category=category,modelId=data.modelId,
              linked=data.linkedUpgrade,compatible=compatible,wheelGroups=wheelGroups,
              dae=dae,damagedDae=damagedDae,mirroredDae=mirroredDae,
              plateDae=plateDae,damagedPlateDae=damagedPlateDae,damageParent=data.damageParent,
              materials=materials,base=base,paintSlots=data.paintSlots or {},lighting=data.lighting}
            byName[name]=item
            ordered[#ordered+1]=item
          else errors[#errors+1]=name..': missing DAE or material file' end
        else errors[#errors+1]=name..': invalid upgrade.json' end
      end
    end
  end
  return #ordered
end

function M.forModel(model,wheelClass,allowAll)
  if not scanned then M.refresh() end
  local cacheKey=model..':'..tostring(wheelClass)..':'..tostring(allowAll==true)
  local cached=byVehicle[cacheKey]
  if cached then return cached.groups,cached.count,#ordered,errors end
  local groups={}
  local count=0
  for _,category in ipairs(categories) do
    local options,native={},false
    for _,item in ipairs(ordered) do
      if category==item.category and category~='Wheels' then
        local compatible=item.compatible[model]
        if compatible then native=true end
        if (compatible or allowAll) and
            not (item.linked and byName[item.linked] and item.name>item.linked) then
          local parts={item}
          if item.linked then
            local partner=byName[item.linked]
            if partner and (partner.compatible[model] or allowAll) then parts[#parts+1]=partner end
          end
          options[#options+1]={id=item.name,label=item.displayName,parts=parts,compatible=item.compatible}
        end
      end
    end
    if #options>0 then
      table.sort(options,function(a,b) return a.id<b.id end)
      groups[#groups+1]={name=category,options=options,unsupported=not native}
      count=count+#options
    end
  end
  byVehicle[cacheKey]={groups=groups,count=count}
  return groups,count,#ordered,errors
end

-- The SA wheel IDs are shop-owned, not vehicle-compatibility groups.
-- This catalog is built only when upgrade assets are refreshed.
local shopForModelId={
  [1025]='TransFender',
  [1073]='Wheel Arch Angels',[1074]='Wheel Arch Angels',[1075]='Wheel Arch Angels',
  [1076]='Loco Low Co.',[1077]='Loco Low Co.',[1078]='Loco Low Co.',
  [1079]='Wheel Arch Angels',[1080]='Wheel Arch Angels',[1081]='Wheel Arch Angels',
  [1082]='TransFender',[1083]='Loco Low Co.',[1084]='Loco Low Co.',
  [1085]='TransFender',[1096]='TransFender',[1097]='TransFender',[1098]='TransFender',
}
function M.generation() return revision end
function M.allWheelOptions()
  if not scanned then M.refresh() end
  if wheelCatalog then return wheelCatalog end
  local result={}
  for _,item in ipairs(ordered) do
    if item.category=='Wheels' then
      local source=shopForModelId[tonumber(item.modelId)]
      if not source then
        local name=item.name:lower()
        if name:find('wheel_gn%d') or name:find('wheel_or%d') then source='TransFender'
        elseif name:find('wheel_sr%d') then source='Wheel Arch Angels'
        elseif name:find('wheel_lr%d') then source='Loco Low Co.' end
      end
      if source then
        result[#result+1]={id=item.name,label=item.displayName or item.name,part=item,source=source}
      end
    end
  end
  table.sort(result,function(a,b)
    if a.label~=b.label then return a.label<b.label end
    return a.id<b.id
  end)
  wheelCatalog=result
  return result
end
-- Complete donor upgrade catalog for independent Other Cosmetics instances.
-- Assets remain distinct even when normal installation links two upgrades.
function M.cosmeticCategories()
  if not scanned then M.refresh() end
  local result={}
  for _,category in ipairs(categories) do
    if category~='Wheels' then
      for _,item in ipairs(ordered) do
        if item.category==category then
          result[#result+1]=category
          break
        end
      end
    end
  end
  return result
end
function M.cosmeticOptions(category)
  if not scanned then M.refresh() end
  local result={}
  if category=='Wheels' then return result end
  for _,item in ipairs(ordered) do
    if item.category==category then
      result[#result+1]={id=item.name,label=item.displayName or item.name,compatible=item.compatible}
    end
  end
  table.sort(result,function(a,b)
    if a.label==b.label then return a.id<b.id end
    return a.label<b.label
  end)
  return result
end
function M.cosmeticAsset(category,name)
  if not scanned then M.refresh() end
  local item=byName[name]
  return item and item.category==category and category~='Wheels' and item or nil
end
function M.wheelAsset(name)
  if not scanned then M.refresh() end
  local item=byName[name]
  return item and item.category=='Wheels' and item or nil
end
local function oppositeUpgradeName(name)
  local swaps={{'bntl','bntr'},{'bntr','bntl'},{'wg_l','wg_r'},{'wg_r','wg_l'},
    {'_left','_right'},{'_right','_left'},
    {'left_','right_'},{'right_','left_'},
    {'_l_','_r_'},{'_r_','_l_'},
    {'_l','_r'},{'_r','_l'}}
  for _,pair in ipairs(swaps) do
    local i,j=name:find(pair[1],1,true)
    if i and (i==1 or pair[1]:sub(1,1)=='_') then
      return name:sub(1,i-1)..pair[2]..name:sub(j+1)
    end
  end
end
function M.cosmeticCounterpart(part)
  if not scanned then M.refresh() end
  local opposite=oppositeUpgradeName(part.name)
  local candidate=opposite and byName[opposite]
  if candidate and candidate.category==part.category and not candidate.plateDae then return candidate end
  local linked=part.linked and byName[part.linked]
  if linked and linked.category==part.category and not linked.plateDae and
      oppositeUpgradeName(linked.name)==part.name then return linked end
  return nil
end
return M
