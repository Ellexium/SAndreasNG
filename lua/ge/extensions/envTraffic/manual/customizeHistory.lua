local M={}
local sessions={}
local function session(id)
  local s=sessions[id]
  if not s then s={entries={},index=0};sessions[id]=s end
  return s
end
local function equal(a,b)
  if type(a)~='table' or type(b)~='table' then return a==b end
  for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
  for k in pairs(b) do if a[k]==nil then return false end end
  return true
end
local axisNames={'X','Y','Z'}
local paintNames={'Primary','Secondary','Tertiary','Quaternary'}
local function readable(id)
  local name=tostring(id):gsub('^body:',''):gsub('_',' '):gsub('(%l)(%u)','%1 %2')
  return (name:gsub('^%l',string.upper))
end
local function number(value,format)
  return string.format(format or '%.3f',value)
end
local function valueLabel(value)
  if value==nil or value=='' then return 'None' end
  if type(value)=='boolean' then return value and 'On' or 'Off' end
  if type(value)=='number' then return number(value) end
  return readable(value)
end
local function rgb(values)
  return string.format('RGB %d, %d, %d',values[1],values[2],values[3])
end
local function describe(entry,values)
  local kind=entry.kind
  if kind=='adjust' then
    local part=entry.partName or readable(entry.target)
    local field=entry.field
    if field=='position' or field=='rotation' or field=='scale' then
      local before=entry.before[field]
      local after=entry.after[field]
      local result=values[field]
      local changed={}
      for i=1,3 do
        if before[i]~=after[i] then changed[#changed+1]=i end
      end
      local unit=field=='rotation' and '°' or field=='position' and ' m' or ''
      local fmt=field=='rotation' and '%.1f' or '%.3f'
      if #changed==1 then
        local i=changed[1]
        return string.format('Set %s %s %s to %s%s',part,field,axisNames[i],number(result[i],fmt),unit)
      end
      return string.format('Set %s %s to (%s, %s, %s)%s',part,field,
        number(result[1],fmt),number(result[2],fmt),number(result[3],fmt),unit)
    elseif field=='hidden' then
      return (values.hidden and 'Hide ' or 'Show ')..part
    elseif field=='mirror' then
      return (values.mirrored and 'Enable' or 'Disable')..' mirror for '..part
    elseif field=='smartMirror' then
      return (values.smartMirror and 'Enable' or 'Disable')..' smart mirroring for '..part
    elseif field=='attachment' then
      return 'Attach '..part..' to '..valueLabel(values.parent)
    elseif field=='glassColor' then
      return 'Set glass tint to '..rgb(values.color)
    elseif field=='glassDarkness' then
      return 'Set glass tint darkness to '..string.format('%.0f%%',values.darkness*100)
    elseif field=='color' then
      local slot=entry.slot
      if slot and values.customColors and values.customColors[slot] then
        return 'Set '..part..' '..(paintNames[slot] or ('paint '..slot))..' to '..rgb(values.customColors[slot])
      end
    elseif field=='finish' then
      local finish=entry.finishField
      if finish and values.customFinish then
        return 'Set '..part..' '..readable(finish)..' to '..valueLabel(values.customFinish[finish])
      end
    elseif field=='customPaint' then
      return (values.customPaint and 'Enable' or 'Disable')..' individual paint for '..part
    elseif field=='paintJob' then
      return (values.paintJobEnabled and 'Enable' or 'Disable')..' paintjobs for '..part
    elseif field=='reset' then
      return 'Restore '..part..' customization state'
    end
    return 'Adjust '..part
  elseif kind=='handling' then
    if entry.target=='reset' then return 'Restore handling values' end
    local name=readable(entry.target)
    local val=values.values and values.values[entry.target]
    if val==nil and values.flags then val=values.flags[entry.target] end
    if val==nil then val=values[entry.target] end
    if val~=nil then return 'Set handling '..name..' to '..valueLabel(val) end
    return 'Adjust handling '..name
  elseif kind=='otherCosmetic' then
    local part=entry.partName or readable(entry.target)
    if entry.variantChange and values then
      return 'Set '..part..' surface to '..values.variantLabel
    end
    return (values and 'Add ' or 'Remove ')..part..' custom part'
  elseif kind=='wheel' then
    return 'Set '..readable(entry.target)..' wheel to '..valueLabel(values)
  elseif kind=='upgrade' then
    return 'Set '..readable(entry.target)..' to '..valueLabel(values and values.part)
  elseif kind=='allowAll' then
    return values and 'Enable all upgrades' or 'Disable all upgrades'
  elseif kind=='configSave' then
    return values and ('Save config '..entry.target) or ('Undo saved config '..entry.target)
  elseif kind=='configLoad' then
    return 'Load config '..entry.target..' for editing'
  elseif kind=='extras' then
    return values=='' and 'Select no GTA extras' or 'Select GTA extras '..tostring(values)
  elseif kind=='licensePlate' then
    return 'Set license plate text to '..tostring(values.text)
  elseif kind=='paintjob' then
    return 'Set paintjob to '..valueLabel(values.id)
  elseif kind=='paint' then
    local before,after=entry.before,entry.after
    for slot=1,4 do
      local b=before.colors and before.colors[slot]
      local a=after.colors and after.colors[slot]
      if b and a and not equal(b,a) then
        local only=true
        for other=1,4 do
          if other~=slot and not equal(before.colors[other],after.colors[other]) then only=false;break end
        end
        if only and equal(before.finish,after.finish) then
          return 'Set '..(paintNames[slot] or ('paint '..slot))..' body paint to '..rgb(values.colors[slot])
        end
        break
      end
    end
    return 'Update body paint and finish'
  end
  return 'Change '..readable(entry.target)
end
function M.record(id,entry,gesture)
  if equal(entry.before,entry.after) then return end
  local s=session(id)
  local prev=s.entries[s.index]
  if gesture and s.gesture==gesture and s.index==#s.entries and prev and
      prev.kind==entry.kind and prev.target==entry.target then
    prev.after=entry.after
    if prev.field~=entry.field then prev.field=nil end
    if prev.slot~=entry.slot then prev.slot=nil end
    if prev.finishField~=entry.finishField then prev.finishField=nil end
    s.lastAction=nil
    return true
  end
  for i=#s.entries,s.index+1,-1 do s.entries[i]=nil end
  s.entries[#s.entries+1]=entry
  if #s.entries>128 then table.remove(s.entries,1) end
  s.index=#s.entries
  s.gesture=gesture
  s.lastAction=nil
  return true
end
function M.finish(id)
  if id and sessions[id] then sessions[id].gesture=nil end
end
function M.status(id)
  local s=sessions[id]
  return {canUndo=s and s.index>0 or false,
    canRedo=s and s.index<#s.entries or false,
    lastAction=s and s.lastAction or nil}
end
function M.step(id,undo,apply)
  local s=sessions[id]
  if not s then return false,'No customization history' end
  s.gesture=nil
  local index=undo and s.index or s.index+1
  local entry=s.entries[index]
  if not entry then return false,'No history in that direction' end
  local values
  if undo then values=entry.before else values=entry.after end
  local ok,reason=apply(entry,values)
  if ok then
    s.index=undo and index-1 or index
    s.lastAction=(undo and 'Undo: ' or 'Redo: ')..describe(entry,values)
  end
  return ok,reason
end
function M.clear(id) sessions[id]=nil end
return M
