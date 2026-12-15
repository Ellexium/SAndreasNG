-- Native Mods page: presentation-only projection of the existing customization owner.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local handling=require('envTraffic/config/carHandlingFields')
local body=require('envTraffic/catalog/bodyCosmetics')
local upgrades=require('envTraffic/catalog/upgrades')
local labels=require('envTraffic/ui/customizationLabels')
local finishKeys={'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}
local defaultFinish={metallicFactor=.72,roughnessFactor=.24,clearCoatFactor=1,clearCoatRoughnessFactor=.04}
local function finish(values)
  local result={}
  for _,key in ipairs(finishKeys) do result[key]=values and values[key] or defaultFinish[key] end
  return result
end
local function colorRows(colors)
  local rows={}
  for i=1,4 do rows[i]=colors[i] or {255,255,255} end
  return rows
end
local function options(rows,displayLabels)
  local result={}
  for _,row in ipairs(rows) do result[#result+1]={id=row.id,label=displayLabels and displayLabels[row.id] or row.label or row.id} end
  return result
end
local function specialColors(colors)
  local rows={}
  colors=colors or {}
  for i=1,4 do rows[i]=colors[i] or colors[1] or {255,255,255} end
  return rows
end
function M.read(ext,e,section,part)
  if not e then return {available=false} end
  local model=e.instance.getModel()
  local def,name=catalog.getVehicleMetadata(e.kind,model)
  local result={available=true,actor=e.id,model=model,name=name,section=section,history=ext.selectorCurrentGELuaCustomizeHistory()}
  if e.kind~='car' then
    local rig=e.instance
    local slots=rig.getEditablePaintSlots and rig.getEditablePaintSlots() or {}
    result.sections={color=true,paint=true}
    if section~='' and not result.sections[section] then
      section='color'
    end
    result.section=section
    if section=='color' then
      local paint=rig.getPaintSelection()
      result.paint={paintSlots=slots,colors=specialColors(paint.colors),originalColors=specialColors(rig.originalPaintColors or paint.colors)}
    end
    if section=='paint' then
      local paint=rig.getPaintSelection()
      local original=rig.getOriginalPaintFinish and rig.getOriginalPaintFinish() or {}
      local current={}
      for _,key in ipairs(finishKeys) do current[key]=(paint.finish and paint.finish[key]) or original[key] or defaultFinish[key] end
      result.paint={paintSlots=slots,finish=current,originalFinish=finish(original),paintJobs={}}
    end
    return result
  end
  result.sections={color=true,paint=true,cosmetics=true,handling=true,wheels=true,other=true,adjustment=true,saved=true}
  if section=='handling' then
    local fields={}
    for _,f in ipairs(handling.fields) do
      if f.group~='Water' then fields[#fields+1]=f end
    end
    result.handling=ext.selectorCurrentGELuaHandling()
    result.fields=fields
    result.groups={}
    for _,group in ipairs(handling.groups) do
      if group~="Handling flags" then result.groups[#result.groups+1]=group end
    end
    result.drives=handling.drives
    result.drivetrainTooltip=handling.drivetrainTooltip
    result.handling.flags=nil
    result.handling.handlingFlags=nil
  elseif section=='color' then
    local paint=ext.selectorCurrentGELuaPaint()
    -- The original palette is the actual spawn palette, not a random catalog choice.
    result.paint={paintSlots=paint.paintSlots,colors=colorRows(paint.colors),originalColors=colorRows(e.instance.originalPaintColors)}
  elseif section=='paint' then
    local paint=ext.selectorCurrentGELuaPaint()
    paint.finish=finish(paint.finish)
    paint.originalFinish=finish(def.hybrid and def.hybrid.nativePaintFinish)
    paint.paintJobs=options(paint.paintJobs or {})
    paint.colors=nil
    result.paint=paint
  elseif section=='cosmetics' then
    local u=ext.selectorCurrentGELuaUpgrades()
    local groups={}
    for _,group in ipairs(u.groups) do
      local chosen=u.installed[group.name]
      local names=labels.upgradeOptionLabels(group,u.allowAll)
      groups[#groups+1]={name=group.name,label=labels.upgradeCategoryLabel(group,u.allowAll),
        options=options(group.options,names),unsupported=group.unsupported,
        selectedLabel=chosen and names[chosen],adjustPart=group.adjustPart}
    end
    result.upgrades={groups=groups,installed=u.installed,allowAll=u.allowAll}
    result.extras=ext.selectorCurrentGELuaExtras()
    result.plate=ext.selectorCurrentGELuaLicensePlate()
  elseif section=='wheels' then
    local w=ext.selectorCurrentGELuaWheels()
    local wheels,slots={},{}
    local wheelLabels=labels.wheelOptionLabels(w.options)
    for _,row in ipairs(w.options) do
      wheels[#wheels+1]={id=row.id,label=wheelLabels[row.id],source=row.source,packId=row.packId,packName=row.packName,category=row.category}
    end
    for _,row in ipairs(w.slots) do slots[#slots+1]={id=row.id,label=labels.friendlyPartName(row.label),selected=w.installed[row.id] or ''} end
    result.wheels={slots=slots,options=wheels}
  elseif section=='other' then
    result.other=ext.selectorCurrentGELuaOtherCosmetics()
  elseif section=='adjustment' then
    local choices=ext.selectorCurrentGELuaCosmeticAdjustments()
    local list={}
    for _,row in ipairs(choices.parts) do list[#list+1]={id=row.id,label=labels.adjustmentPartLabel(row,false),group='Custom Parts'} end
    for _,row in ipairs(choices.bodyParts) do list[#list+1]={id='body:'..row.id,label=labels.adjustmentPartLabel(row,true),group='Body Parts'} end
    result.parts=list
    local selected
    for _,row in ipairs(list) do if row.id==part then selected=row;break end end
    selected=selected or list[1]
    if selected then
      result.part=selected.id
      result.adjustment=ext.selectorCurrentGELuaCosmeticAdjustment(selected.id)
      if result.adjustment then
        local a=result.adjustment
        if a.attachments then a.attachments=options(a.attachments);for _,row in ipairs(a.attachments) do row.label=labels.adjustmentLabel(row.label) end end
        if a.finish then a.finish=finish(a.finish) end
        if a.customPaint then
          local paint=e.instance.getPaintSelection()
          a.inheritedFinish=finish(paint.finish)
          a.colors=colorRows(a.colors)
          a.inheritedColors=colorRows(paint.colors)
        end
      end
    end
  elseif section=='saved' then
    result.configs,result.configError=ext.selectorListGELuaConfigs(model)
  end
  return result
end
-- Browse large catalogs only on explicit request; never serialize engine/mesh records.
function M.choices(ext,kind,key)
  if kind=='plates' then return ext.selectorGELuaLicensePlateDesigns() end
  if kind=='upgradeCategories' then
    local result={}
    for _,id in ipairs(upgrades.cosmeticCategories()) do result[#result+1]={id=id,label=labels.friendlyPartName(id)} end
    return result
  end
  if kind=='upgradeParts' and type(key)=='string' then
    local rows=upgrades.cosmeticOptions(key)
    return options(rows,labels.upgradeOptionLabels({options=rows},true))
  end
  if kind=='donorParts' and type(key)=='string' then return body.parts(key) end
  if kind=='donors' then
    local rows=body.vehicles()
    local counts={}
    for _,row in ipairs(rows) do counts[row.label]=(counts[row.label] or 0)+1 end
    for _,row in ipairs(rows) do
      if counts[row.label]>1 then row.label=row.label..' ('..row.packName..')' end
    end
    local packs={}
    for _,pack in ipairs(catalog.getPackList()) do packs[#packs+1]={id=pack.id,name=pack.name} end
    return {vehicles=rows,packs=packs}
  end
end
local function finite(v) return type(v)=='number' and v==v and math.abs(v)<math.huge end
local function unit(v) return finite(v) and v>=0 and v<=1 end
local function rgb(v)
  if type(v)~='table' or #v~=3 then return false end
  for i=1,3 do if not finite(v[i]) or v[i]<0 or v[i]>255 or v[i]%1~=0 then return false end end
  return true
end
local function text(v) return type(v)=='string' and #v<=256 end
local function finishKey(v)
  for _,key in ipairs(finishKeys) do if key==v then return true end end
  return false
end
local function chosen(v) return v=='' or text(v) end
local function none(v) if v~='' then return v end end
local function apply(ext,e,action,p)
  local rig=e.instance
  if e.kind~='car' then
    if action=='paintColor' then
      local valid=false
      for _,slot in ipairs(rig.getEditablePaintSlots and rig.getEditablePaintSlots() or {}) do if slot==p.slot then valid=true end end
      if not valid or not rgb(p.value) then return false,'Invalid paint slot or color' end
      local paint=rig.getPaintSelection()
      local colors=specialColors(paint.colors)
      colors[p.slot]=p.value
      return ext.selectorApplyCurrentGELuaPaint({customColors=colors,customFinish=paint.finish})
    elseif action=='paintFinish' or action=='resetPaintFinish' then
      if not rig.getEditablePaintSlots or #rig.getEditablePaintSlots()==0 or not finishKey(p.id) then return false,'Paint finish unavailable' end
      if action=='paintFinish' and not unit(p.value) then return false,'Invalid paint finish' end
      local paint=rig.getPaintSelection()
      local values={}
      for _,key in ipairs(finishKeys) do values[key]=paint.finish and paint.finish[key] end
      if action=='resetPaintFinish' then values[p.id]=nil else values[p.id]=p.value end
      return ext.selectorApplyCurrentGELuaPaint({customColors=specialColors(paint.colors),customFinish=next(values) and values or nil})
    elseif action=='undo' then return ext.selectorUndoCurrentGELuaCustomization()
    elseif action=='redo' then return ext.selectorRedoCurrentGELuaCustomization() end
    return false,'Customization unavailable for this vehicle'
  end
  if action=='handling' or action=='resetHandlingField' then
    local f=handling.fieldById[p.id]
    if f and f.group=='Water' then return false,'Water handling is not exposed here' end
    if action=='resetHandlingField' then
      if f then return ext.selectorResetCurrentGELuaHandlingField(p.id) end
    elseif f and finite(p.value) or p.id=='driveType' and text(p.value) then
      return ext.selectorSetCurrentGELuaHandling(p.id,p.value)
    end
  elseif action=='resetHandling' then return ext.selectorResetCurrentGELuaHandling()
  elseif action=='paintColor' or action=='paintFinish' or action=='resetPaintFinish' then
    -- Merge exactly one edited field into the live paint state, never replace a stale browser snapshot.
    local paint=ext.selectorCurrentGELuaPaint()
    local colors={}
    for i=1,4 do
      local c=paint.colors[i]
      colors[i]=c and {c[1],c[2],c[3]} or {255,255,255}
    end
    local values=finish(paint.finish)
    if action=='paintColor' then
      local valid=false
      for _,slot in ipairs(paint.paintSlots) do if slot==p.slot then valid=true end end
      if not valid or not rgb(p.value) then return false,'Invalid paint slot or color' end
      colors[p.slot]=p.value
    elseif finishKey(p.id) then
      if action=='resetPaintFinish' then
        local def=catalog.getDefinition(rig.getModel())
        values[p.id]=finish(def.hybrid and def.hybrid.nativePaintFinish)[p.id]
      elseif unit(p.value) then values[p.id]=p.value
      else return false,'Invalid paint finish' end
    else return false,'Unknown paint field' end
    return ext.selectorApplyCurrentGELuaPaint({customColors=colors,customFinish=values})
  elseif action=='paintjob' then
    if p.value=='' then return ext.selectorApplyCurrentGELuaPaintjob(nil) end
    for _,row in ipairs(ext.selectorCurrentGELuaPaint().paintJobs or {}) do
      if p.value==row.id then return ext.selectorApplyCurrentGELuaPaintjob(row.id) end
    end
    return false,'Selected paintjob is not available for this vehicle'
  elseif action=='plate' and text(p.value) then
    local plate=ext.selectorCurrentGELuaLicensePlate()
    if not plate then return false,'License plate unavailable' end
    if p.id=='text' then return ext.selectorSetCurrentGELuaLicensePlate(p.value,plate.design) end
    if p.id=='design' then return ext.selectorSetCurrentGELuaLicensePlate(plate.text,p.value) end
  elseif action=='extras' and text(p.value) then return ext.selectorApplyCurrentGELuaExtras(p.value)
  elseif action=='allowAll' and type(p.value)=='boolean' then return ext.selectorSetCurrentGELuaAllowAllUpgrades(p.value)
  elseif action=='upgrade' and text(p.id) and chosen(p.value) then
    local u=ext.selectorCurrentGELuaUpgrades()
    for _,group in ipairs(u.groups) do
      if group.name==p.id then return ext.selectorApplyCurrentGELuaUpgrade(p.id,none(p.value)) end
    end
    if p.value=='' and u.installed[p.id] then return ext.selectorApplyCurrentGELuaUpgrade(p.id,nil) end
  elseif action=='wheel' and finite(p.id) and p.id%1==0 and chosen(p.value) then return ext.selectorApplyCurrentGELuaWheel(p.id,none(p.value))
  elseif action=='addDonor' and text(p.id) and text(p.value) then return ext.selectorAddCurrentGELuaOtherCosmetic(p.id,p.value)
  elseif action=='addUpgrade' and text(p.id) and text(p.value) then return ext.selectorAddCurrentGELuaOtherUpgrade(p.id,p.value)
  elseif action=='deleteOther' and text(p.id) then return ext.selectorDeleteCurrentGELuaOtherCosmetic(p.id)
  elseif action=='cycleOther' and text(p.id) and (p.value==1 or p.value==-1) then return ext.selectorCycleCurrentGELuaOtherCosmetic(p.id,p.value)
  elseif action=='duplicateOther' and text(p.id) then
    for _,row in ipairs(ext.selectorCurrentGELuaOtherCosmetics()) do
      if row.id==p.id then
        if row.kind=='upgrade' then return ext.selectorAddCurrentGELuaOtherUpgrade(row.category,row.part,row.id) end
        return ext.selectorAddCurrentGELuaOtherCosmetic(row.model,row.part,row.id)
      end
    end
  elseif (action=='adjust' or action=='resetAdjustmentField') and text(p.part) and text(p.id) then
    local state=ext.selectorCurrentGELuaCosmeticAdjustment(p.part)
    if not state or state.detached then return false,'Part unavailable or detached' end
    local field,v=p.id,p.value
    if field=='position' or field=='rotation' or field=='scale' then
      if not state.defaults or not state.defaults[field] or not finite(p.axis) or p.axis%1~=0 or p.axis<1 or p.axis>3 then return false,'Invalid transform axis' end
      v=action=='resetAdjustmentField' and state.defaults[field][p.axis] or v
      if not finite(v) then return false,'Invalid transform value' end
      v={axis=p.axis,value=v}
    elseif field=='finish' then
      if not finishKey(p.key) or not state.customPaint then return false,'Invalid individual finish field' end
      v=action=='resetAdjustmentField' and finish(rig.getPaintSelection().finish)[p.key] or v
      if not unit(v) then return false,'Invalid individual finish value' end
      v={field=p.key,value=v}
    elseif field=='glassDarkness' then
      if not state.glassTint then return false,'Glass tint unavailable' end
      if action=='resetAdjustmentField' then v=0 end
      if not unit(v) then return false,'Invalid glass darkness' end
    elseif action=='resetAdjustmentField' then return false,'Unknown reset field'
    elseif field=='color' then
      local valid=false
      for _,slot in ipairs(state.paintSlots) do if slot==p.slot then valid=true end end
      if not valid or not rgb(v) or not state.customPaint then return false,'Invalid individual paint slot' end
      v={slot=p.slot,rgb=v}
    elseif field=='glassColor' then if not state.glassTint or not rgb(v) then return false,'Invalid glass color' end
    elseif field=='attachment' then
      local valid=false
      for _,row in ipairs(state.attachments or {}) do if row.id==v then valid=true end end
      if not valid then return false,'Invalid attachment' end
    elseif field=='hidden' or field=='mirror' or field=='smartMirror' or field=='customPaint' or field=='paintJob' or field=='swing' then
      if type(v)~='boolean' then return false,'Invalid adjustment setting' end
    elseif field=='reset' then v=true
    else return false,'Unknown adjustment field' end
    return ext.selectorSetCurrentGELuaCosmeticAdjustment(p.part,field,v)
  elseif action=='save' and text(p.value) then return ext.selectorSaveCurrentGELuaConfig(p.value)
  elseif action=='load' and text(p.value) then return ext.selectorLoadCurrentGELuaConfig(p.value)
  elseif action=='deleteConfig' and text(p.value) then return ext.selectorDeleteGELuaConfig(rig.getModel(),p.value)
  elseif action=='gizmoMode' and text(p.part) and (p.value=='Move' or p.value=='Rotate' or p.value=='Scale') then
    return ext.setCarConfigGizmoMode(e.id,p.part,p.value)
  elseif action=='undo' then return ext.selectorUndoCurrentGELuaCustomization()
  elseif action=='redo' then return ext.selectorRedoCurrentGELuaCustomization() end
  return false,'Invalid customization request'
end
function M.action(ext,e,actor,action,payload)
  if not e or e.id~=actor then return {ok=false,reason='Current vehicle changed'} end
  if type(payload)~='table' then return {ok=false,reason='Invalid request'} end
  -- This is a cross-VM/user-input boundary. Do not let a rejected or exceptional
  -- request escape into the native UI; never retry a possibly applied action.
  local success,ok,reason=xpcall(function() return apply(ext,e,action,payload) end,debug.traceback)
  if not success then log('E','EnvTraffic.CarConfig',ok);return {ok=false,reason='Customization failed; current state refreshed'} end
  return {ok=ok==true,reason=not ok and reason or nil}
end
return M
