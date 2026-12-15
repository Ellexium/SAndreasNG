-- Single-owner car configuration capture and ordered reconstruction.
local catalog=require('envTraffic/catalog/catalog')
local upgrades=require('envTraffic/catalog/upgrades')
local donors=require('envTraffic/catalog/bodyCosmetics')
local handlingFields=require('envTraffic/config/carHandlingFields')
local M={}
local function copy(value)
  if type(value)~='table' then return value end
  local result={}
  for k,v in pairs(value) do result[k]=copy(v) end
  return result
end
local function vec3(values,min,max)
  if type(values)~='table' or #values~=3 then return false end
  for i=1,3 do
    local n=values[i]
    if type(n)~='number' or n~=n or n<min or n>max then return false end
  end
  return true
end
local function validAdjustment(values,body)
  if type(values)~='table' then return false end
  if not vec3(values.position,-1000,1000) or not vec3(values.rotation,-3600,3600)
      or not vec3(values.scale,0.001,100) or type(values.hidden)~='boolean' then return false end
  if not body then
    if type(values.axes)~='table' or #values.axes~=3 then return false end
    for i=1,3 do if not vec3(values.axes[i],-100,100) then return false end end
  end
  return true
end
local function currentIdentity(instance)
  local status=instance.getSnapshot()
  return status.vehicleModel,status.geometryVariantId,instance.getCurrentVehiclePath()
end
function M.capture(instance,name)
  local model,variant,path=currentIdentity(instance)
  local paint=instance.getPaintSelection()
  local all=instance.captureAllCosmeticAdjustments()
  local body,installedAdjustments={},{}
  for id,values in pairs(all) do
    if id:sub(1,5)=='body:' then body[id]=copy(values)
    elseif id:sub(1,6)~='other:' then installedAdjustments[id]=copy(values) end
  end
  local custom={}
  for _,part in ipairs(instance.getOtherCosmetics()) do
    custom[#custom+1]={id=part.id,spec=copy(instance.captureOtherCosmetic(part.id))}
  end
  local _,_,wheelInstalled=instance.getWheelChoices()
  local wheels={}
  for slot,option in pairs(wheelInstalled) do
    if option then wheels[#wheels+1]={slot=slot,part=option} end
  end
  table.sort(wheels,function(a,b) return a.slot<b.slot end)
  local handling=instance.getHandlingEditSnapshot()
  local plate=instance.getLicensePlate()
  local installed=instance.getInstalledUpgrades()
  local installModes={}
  for category in pairs(installed) do installModes[category]=instance.getUpgradeInstallMode(category) end
  return {format='EnvTrafficGELuaCarConfig',version=1,name=name,
    vehicle={model=model,path=path,variant=variant},
    paint={colors=copy(paint.colors),finish=copy(paint.finish),paintjob=paint.paintJob},
    extras=instance.getExtraChoices().selected,
    licensePlate=plate and {text=plate.text,design=plate.design} or nil,
    allowAllUpgrades=instance.getAllowAllUpgrades(),
    installedUpgrades=copy(installed),upgradeInstallModes=installModes,wheelOverrides=wheels,
    customParts=custom,bodyAdjustments=body,upgradeAdjustments=installedAdjustments,
    handling=handling and {handlingId=handling.handlingId,values=copy(handling.values),
      driveType=handling.driveType,handlingFlags=handling.handlingFlags} or nil}
end
function M.validate(data,model)
  if type(data)~='table' or data.format~='EnvTrafficGELuaCarConfig' or data.version~=1 then
    return false,'Unsupported or damaged car configuration format'
  end
  local v=data.vehicle
  if type(v)~='table' or type(v.model)~='string' or type(v.path)~='string'
    or (model and model~=v.model) then return false,'Configuration vehicle does not match the selected car' end
  local def=catalog.getDefinition(v.model)
  if not def or def.path~=v.path then return false,'Base car conversion is missing or has moved' end
  if v.variant~=nil then
    local found=false
    for _,variant in ipairs(def.daeVariants or {}) do
      if variant.id==v.variant then found=true;break end
    end
    if not found and (#(def.daeVariants or {})>0 or v.variant~=1) then
      return false,'Saved geometry variant is no longer available'
    end
  end
  if type(data.paint)~='table' or type(data.paint.colors)~='table'
    or type(data.installedUpgrades)~='table' or type(data.wheelOverrides)~='table'
    or type(data.customParts)~='table' or type(data.bodyAdjustments)~='table'
    or type(data.upgradeAdjustments)~='table' or type(data.handling)~='table' then
    return false,'Configuration is missing required customization fields'
  end
  if #data.paint.colors<2 or #data.paint.colors>4 then return false,'Invalid paint slots' end
  for _,color in ipairs(data.paint.colors) do
    if not vec3(color,0,255) then return false,'Invalid saved paint color' end
  end
  if data.paint.finish~=nil then
    if type(data.paint.finish)~='table' then return false,'Invalid paint finish' end
    for _,field in ipairs({'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}) do
      local n=data.paint.finish[field]
      if n~=nil and (type(n)~='number' or n~=n or n<0 or n>1) then
        return false,'Out-of-range saved paint finish'
      end
    end
  end
  for category,part in pairs(data.installedUpgrades) do
    if type(category)~='string' or type(part)~='string' then
      return false,'Invalid installed upgrade identity'
    end
  end
  if data.upgradeInstallModes~=nil then
    if type(data.upgradeInstallModes)~='table' then return false,'Invalid saved upgrade installation modes' end
    for category,mode in pairs(data.upgradeInstallModes) do
      if not data.installedUpgrades[category] or type(mode)~='boolean' then return false,'Invalid saved upgrade installation mode' end
    end
  end
  if data.paint.paintjob~=nil then
    local present=false
    for _,job in ipairs(def.paintJobs and def.paintJobs.options or {}) do
      if job.id==data.paint.paintjob then present=true;break end
    end
    if not present then return false,'Saved paintjob texture is no longer available' end
  end
  if next(data.installedUpgrades) then
    local groups=upgrades.forModel(def.model,(def.ide or {}).wheel_upgrade_class,true)
    local known={}
    for _,group in ipairs(groups) do
      local ids={}
      for _,option in ipairs(group.options) do ids[option.id]=true end
      known[group.name]=ids
    end
    for category,part in pairs(data.installedUpgrades) do
      if not (known[category] and known[category][part]) then
        return false,'Saved '..category..' upgrade is missing: '..part
      end
    end
  end
  for id,values in pairs(data.bodyAdjustments) do
    if type(id)~='string' or id:sub(1,5)~='body:' then
      return false,'Invalid body adjustment identity'
    end
    if id=='body:glass_tint' then
      if not vec3(values.color,0,255) or type(values.darkness)~='number' or
        values.darkness<0 or values.darkness>1 then return false,'Invalid glass tint' end
    elseif not validAdjustment(values,true) then
      return false,'Invalid body adjustment '..id
    end
  end
  for id,values in pairs(data.upgradeAdjustments) do
    if type(id)~='string' or id:sub(1,5)=='body:' or id:sub(1,6)=='other:' or
      not validAdjustment(values,false) then
      return false,'Invalid installed upgrade adjustment '..tostring(id)
    end
  end
  if data.extras~=nil then
    local choices=catalog.extraChoices(def)
    local valid=#choices==0 and data.extras==''
    for _,choice in ipairs(choices) do if choice.key==data.extras then valid=true;break end end
    if not valid then return false,'Saved GTA extras setup is unavailable' end
  end
  if data.licensePlate and (type(data.licensePlate.text)~='string' or
      type(data.licensePlate.design)~='string') then
    return false,'Saved license plate is invalid'
  end
  if type(data.handling.values)~='table' or
      (data.handling.driveType~='F' and data.handling.driveType~='R' and data.handling.driveType~='4') or
      type(data.handling.handlingFlags)~='number' then return false,'Invalid saved handling data' end
  for _,field in ipairs(handlingFields.fields) do
    local value=data.handling.values[field.id]
    if value==nil or type(value)~='number' or value~=value or
       value<field.min or value>field.max or (field.integer and value~=math.floor(value)) then
      return false,'Invalid saved handling field '..field.id
    end
  end
  if data.handling.values.suspensionUpperLimit<=data.handling.values.suspensionLowerLimit then
    return false,'Invalid saved suspension travel range'
  end
  if #data.customParts>64 then return false,'Configuration exceeds the 64 custom-part limit' end
  local ids={}
  for _,item in ipairs(data.customParts) do
    if type(item)~='table' or type(item.id)~='string' or
      not item.id:match('^other:%d+$') or ids[item.id] or type(item.spec)~='table' or
      type(item.spec.adjustment)~='table' then return false,'Invalid custom part record or ID' end
    ids[item.id]=true
    local spec=item.spec
    local available=spec.source=='vehicle' and donors.source(spec.model,spec.part,spec.variant)
      or spec.source=='upgrade' and upgrades.cosmeticAsset(spec.category,spec.part)
    if not available then return false,'Custom part asset missing: '..item.id end
    if not validAdjustment(spec.adjustment,false) then return false,'Invalid custom part adjustment '..item.id end
  end
  for _,item in ipairs(data.wheelOverrides) do
    if type(item)~='table' or type(item.slot)~='number' or item.slot<1 or
      item.slot~=math.floor(item.slot) or type(item.part)~='string' then
      return false,'Invalid wheel override'
    end
  end
  return true
end
-- Apply only through existing component owners. No cached TSStatic / PM references.
-- Caller captures an initial snapshot and handles rollback on failure.
local function restore(instance,data,variant,path,fresh)
  if path~=data.vehicle.path or variant~=data.vehicle.variant then
    local oldPose=instance.getResetPose()
    local wasCameraAttached=instance.isCameraAttached()
    local ok,reason=instance.useVehicle(data.vehicle.path,nil,data.paint.colors,
      data.paint.finish,data.vehicle.variant,data.extras)
    if not ok then return false,'Reconstruct base geometry: '..tostring(reason) end
    if oldPose then
      ok,reason=instance.resetPhysics(oldPose)
      if not ok then return false,'Restore vehicle pose: '..tostring(reason) end
    end
    if wasCameraAttached then
      ok,reason=instance.setCameraEnabled(true)
      if not ok then return false,'Restore vehicle camera: '..tostring(reason) end
    end
  end
  local function step(ok,reason,label)
    if not ok then return false,label..': '..tostring(reason) end
    return true
  end
  local handling=instance.getHandlingEditSnapshot()
  if not handling or handling.handlingId~=data.handling.handlingId then
    return false,'Saved handling source is incompatible with this conversion'
  end
  -- Remove dependent meshes before replacing their source upgrade slots.
  for _,part in ipairs(instance.getOtherCosmetics()) do
    local ok,reason=instance.removeOtherCosmetic(part.id)
    if not ok then return step(ok,reason,'Remove previous custom part') end
  end
  local previousCategories={}
  for category in pairs(instance.getInstalledUpgrades()) do previousCategories[#previousCategories+1]=category end
  for _,category in ipairs(previousCategories) do
    local ok,reason=instance.setUpgrade(category,nil)
    if not ok then return step(ok,reason,'Clear previous upgrade') end
  end
  local slots,_,wheelInstalled=instance.getWheelChoices()
  for _,slot in ipairs(slots) do
    if wheelInstalled[slot.id] then
      local ok,reason=instance.setWheelUpgrade(slot.id,nil)
      if not ok then return step(ok,reason,'Restore original wheel') end
    end
  end
  instance.setAllowAllUpgrades(data.allowAllUpgrades)
  local ok,reason=instance.applyPaintJobSelection(data.paint.paintjob)
  if not ok then return step(ok,reason,'Apply paintjob') end
  -- Fresh copies have already spawned with the requested palette and finish.
  -- A paintjob can replace the colors, so only then repeat the paint operation.
  if not fresh or data.paint.paintjob~=nil then
    ok,reason=instance.applyPaintSelection(data.paint.colors,data.paint.finish)
    if not ok then return step(ok,reason,'Apply paint') end
  end
  local options=instance.getExtraChoices()
  if #options.choices>0 and options.selected~=data.extras then
    ok,reason=instance.setExtraChoice(data.extras)
    if not ok then return step(ok,reason,'Set GTA extras') end
  end
  local plate=instance.getLicensePlate()
  if data.licensePlate and not plate then return false,'Saved license plate is unavailable' end
  if data.licensePlate and plate then
    if plate.text~=data.licensePlate.text or plate.design~=data.licensePlate.design then
      ok,reason=instance.setLicensePlateText(data.licensePlate.text,data.licensePlate.design)
      if not ok then return step(ok,reason,'Set license plate text') end
    end
  end
  local categories={}
  for category in pairs(data.installedUpgrades) do categories[#categories+1]=category end
  table.sort(categories)
  for _,category in ipairs(categories) do
    local mode=data.upgradeInstallModes and data.upgradeInstallModes[category]
    ok,reason=instance.setUpgrade(category,data.installedUpgrades[category],mode)
    if not ok then return step(ok,reason,'Install '..category) end
  end
  for _,wheel in ipairs(data.wheelOverrides) do
    ok,reason=instance.setWheelUpgrade(wheel.slot,wheel.part)
    if not ok then return step(ok,reason,'Install wheel '..wheel.slot) end
  end
  for _,part in ipairs(data.customParts) do
    ok,reason=instance.restoreOtherCosmetic(part.id,part.spec)
    if not ok then return step(ok,reason,'Create '..part.id) end
  end
  for id,adjustment in pairs(data.upgradeAdjustments) do
    if not instance.captureCosmeticAdjustment(id) then return false,'Missing upgrade adjustment '..id end
    ok,reason=instance.restoreCosmeticAdjustment(id,adjustment)
    if not ok then return step(ok,reason,'Restore '..id) end
  end
  local bodyIds={}
  for id in pairs(data.bodyAdjustments) do bodyIds[#bodyIds+1]=id end
  table.sort(bodyIds,function(a,b)
    if a=='body:glass_tint' then return false end
    if b=='body:glass_tint' then return true end
    return a<b
  end)
  for _,id in ipairs(bodyIds) do
    if not instance.captureCosmeticAdjustment(id) then return false,'Missing body adjustment '..id end
    ok,reason=instance.restoreCosmeticAdjustment(id,data.bodyAdjustments[id])
    if not ok then return step(ok,reason,'Restore '..id) end
  end
  ok,reason=instance.restoreHandlingEditSnapshot(data.handling)
  if not ok then return step(ok,reason,'Restore handling') end
  return true
end
function M.apply(instance,data)
  local model,variant,path=currentIdentity(instance)
  local valid,why=M.validate(data,model)
  if not valid then return false,why end
  return restore(instance,data,variant,path,false)
end
-- The clone was constructed directly from a live actor's capture, not loaded
-- from disk. Keep imported handling values and avoid reapplying base paint.
function M.applyToFresh(instance,data)
  local model,variant,path=currentIdentity(instance)
  if model~=data.vehicle.model or path~=data.vehicle.path or variant~=data.vehicle.variant then
    return false,'Fresh copy does not match captured vehicle geometry'
  end
  return restore(instance,data,variant,path,true)
end
return M
