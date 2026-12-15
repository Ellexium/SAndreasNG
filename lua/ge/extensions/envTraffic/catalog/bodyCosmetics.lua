-- Browse donor body geometry already exported by the converter.
local catalog=require('envTraffic/catalog/catalog')
local M={}
local tuners={elegy=true,jester=true,sultan=true,flash=true,uranus=true,stratum=true}
local priority={'chassis','door_lf','door_rf','door_lr','door_rr','windscreen','windshield',
  'bonnet','boot','bump_front','bump_rear','wing_lf','wing_rf','wing_lr','wing_rr'}
local rank={}
for i,name in ipairs(priority) do rank[name]=i end
local names={chassis='Chassis',
  door_lf='Front Left Door',door_rf='Front Right Door',
  door_lr='Rear Left Door',door_rr='Rear Right Door',
  windscreen='Windscreen',windshield='Windscreen',
  bonnet='Hood',boot='Trunk',bump_front='Front Bumper',bump_rear='Rear Bumper',
  wing_lf='Front Left Fender',wing_rf='Front Right Fender',
  wing_lr='Rear Left Fender',wing_rr='Rear Right Fender',
}
local function friendly(id)
  return names[id] or id:gsub('_',' '):gsub('(%l)(%u)','%1 %2'):gsub('^%l',string.upper)
end
local function isTuner(e)
  return tuners[e.sourceModel] or e.category=='Tuners'
end
function M.categories(packId)
  local result,seen={},{}
  for _,e in ipairs(catalog.getEntryList()) do
    if e.packId==packId and catalog.getDefinition(e.model).hybrid then
      if isTuner(e) then seen.Tuners=true end
      seen[e.category]=true
    end
  end
  for category in pairs(seen) do result[#result+1]=category end
  table.sort(result,function(a,b)
    if a=='Tuners' then return b~='Tuners' end
    if b=='Tuners' then return false end
    return a<b
  end)
  return result
end
function M.vehicles(packId,category)
  local list={}
  for _,e in ipairs(catalog.getEntryList()) do
    if (not packId or e.packId==packId) and catalog.getDefinition(e.model).hybrid and
      (not category or (category=='Tuners' and isTuner(e)) or (category~='Tuners' and e.category==category)) then
      local row={id=e.model,label=e.name}
      if not packId then
        row.packId,row.packName,row.category,row.tuner=e.packId,e.packName,e.category,isTuner(e)
      end
      list[#list+1]=row
    end
  end
  table.sort(list,function(a,b) return a.label==b.label and a.id<b.id or a.label<b.label end)
  return list
end
local function partRecord(h,id)
  if id=='chassis' then
    for _,name in ipairs(h.distanceShellMeshes or {}) do
      if name=='lod50_chassis' then return {okObjects={name}} end
    end
    return nil
  end
  return h.damageParts and h.damageParts[id]
end
function M.parts(model)
  local def=catalog.getDefinition(model)
  if not def or not def.hybrid then return {} end
  local list={}
  if partRecord(def.hybrid,'chassis') then
    list[#list+1]={id='chassis',label='Chassis'}
  end
  for id,rec in pairs(def.hybrid.damageParts or {}) do
    if type(rec)=='table' and type(rec.okObjects)=='table' and #rec.okObjects>0 then
      list[#list+1]={id=id,label=friendly(id)}
    end
  end
  table.sort(list,function(a,b)
    local ra,rb=rank[a.id] or 1000,rank[b.id] or 1000
    if ra~=rb then return ra<rb end
    return a.label<b.label
  end)
  return list
end
local function variantsFor(h,part,rec)
  local rows={{key='body',label='Body',meshes=rec.okObjects}}
  local sourceObjects={}
  for _,name in ipairs(rec.okObjects) do sourceObjects[name]=true end
  for _,lamp in ipairs(h.lamps or {}) do
    local onPart=lamp.damagePart==part and lamp.damageVariant=='ok'
    local direct=part=='chassis' and lamp.sourceObject=='chassis' and not lamp.damagePart or
      (sourceObjects[lamp.sourceObject] and lamp.damagePart~=part)
    if (onPart or direct) and lamp.states and lamp.states.off then
      rows[#rows+1]={key='light:'..lamp.name,
        label=lamp.role:gsub('_',' '):gsub('^%l',string.upper),
        meshes={lamp.states.off},light=lamp}
    end
  end
  table.sort(rows,function(a,b)
    if a.key=='body' then return true end
    if b.key=='body' then return false end
    return a.label==b.label and a.key<b.key or a.label<b.label
  end)
  return rows
end
function M.variants(model,id)
  local def=catalog.getDefinition(model)
  local h=def and def.hybrid
  local rec=h and partRecord(h,id)
  if not rec or not rec.okObjects or #rec.okObjects==0 then return {} end
  return variantsFor(h,id,rec)
end
function M.source(model,id,variantKey)
  local def=catalog.getDefinition(model)
  local h=def and def.hybrid
  local rec=h and partRecord(h,id)
  if not rec or not rec.okObjects or #rec.okObjects==0 then return nil end
  local variants=variantsFor(h,id,rec)
  local requested=variantKey or 'body'
  local selected
  for i,variant in ipairs(variants) do
    if variant.key==requested then selected=variant;selected.index=i;break end
  end
  if not selected then return nil end
  return {model=model,part=id,label=friendly(id),vehicle=def.name or model,
    meshes=selected.meshes,dae=h.nativeDae,materials=h.nativeMaterials,
    paintTargets=h.nativePaintTargets,variant=selected.key,variantLabel=selected.label,
    variantIndex=selected.index,variantCount=#variants,light=selected.light}
end
-- Side labels come from exported part IDs and lamp roles, not mesh symmetry.
local function oppositeSide(name)
  if not name then return nil end
  local patterns={
    {'left','right'},{'right','left'},
    {'_lf','_rf'},{'_rf','_lf'},
    {'_lr','_rr'},{'_rr','_lr'},
    {'_l_','_r_'},{'_r_','_l_'},
    {'_l','_r'},{'_r','_l'},
  }
  for _,pair in ipairs(patterns) do
    if name:find(pair[1],1,true) then
      return (name:gsub(pair[1],pair[2],1))
    end
  end
end
function M.counterpart(model,part,variant)
  local source=M.source(model,part,variant)
  if not source then return nil end
  if source.light then
    local matchingRole=oppositeSide(source.light.role)
    if not matchingRole then
      -- A same-panel pair may share an unsided role (e.g. two reverse lamps).
      -- Only accept an unambiguous two-lamp group, never an arbitrary match.
      local pair={}
      for _,candidate in ipairs(M.variants(model,part)) do
        if candidate.light and candidate.light.role==source.light.role then
          pair[#pair+1]=candidate
        end
      end
      if #pair==2 then
        local other=pair[1].key==source.variant and pair[2] or pair[1]
        return other.key~=source.variant and M.source(model,part,other.key) or nil
      end
      return nil
    end
    -- Prefer the same physical panel. Some conversions put the opposite
    -- half on the chassis, so search that owner only if the panel lacks it.
    local ids=part=='chassis' and {'chassis'} or {part,'chassis'}
    for _,id in ipairs(ids) do
      for _,candidate in ipairs(M.variants(model,id)) do
        if candidate.light and candidate.light.role==matchingRole then
          return M.source(model,id,candidate.key)
        end
      end
    end
    return nil
  end
  if variant and variant~='body' then return nil end
  local other=oppositeSide(part)
  return other and M.source(model,other,'body') or nil
end
return M
