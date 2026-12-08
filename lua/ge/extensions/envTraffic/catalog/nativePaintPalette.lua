-- The native closure skins are a finite converter-authored palette.
-- Normalize one time at catalog load. Never choose a paint pair whose
-- corresponding StaticShape skin was not exported.
local M={}
local function byte(rgb,i)
  local v=rgb and tonumber(rgb[i])
  if not v or v~=v or v<0 or v>255 then return nil end
  return math.floor(v+0.5)
end
function M.key(colors,count)
  if type(colors)~='table' then return nil end
  local out={}
  for slot=1,count or 2 do
    local rgb=colors[slot]
    if type(rgb)~='table' then return nil end
    local r,g,b=byte(rgb,1),byte(rgb,2),byte(rgb,3)
    if not (r and g and b) then return nil end
    out[#out+1]=string.format('%02x%02x%02x',r,g,b)
  end
  return table.concat(out,'_')
end
local function fromKey(key)
  local colors={}
  for hex in key:gmatch('[^_]+') do
    colors[#colors+1]={tonumber(hex:sub(1,2),16),tonumber(hex:sub(3,4),16),tonumber(hex:sub(5,6),16)}
  end
  return colors
end
function M.reconcile(choices,variants,model,count)
  if type(variants)~='table' then return choices,nil end
  local selected={}
  for i=1,#choices do
    local choice=choices[i]
    local key=M.key(choice,count)
    if key and variants[key] then selected[#selected+1]=choice end
  end
  if #selected>0 then
    if #selected==#choices then return selected,nil end
    return selected,string.format('%s: %d/%d carcols pairs lack exported native skins; selecting only matched pairs',
      model,#choices-#selected,#choices)
  end
  -- The native skin manifest remains authoritative if the converter's GTA
  -- carcols list is stale or contains only incompatible paint combinations.
  local keys={}
  for key in pairs(variants) do keys[#keys+1]=key end
  table.sort(keys)
  if #keys==0 then return nil,model..': native palette manifest contains no usable skins' end
  for i=1,#keys do selected[i]=fromKey(keys[i]) end
  return selected,string.format('%s: none of %d carcols pairs have native skins; using %d explicitly exported skin colors',
    model,#choices,#keys)
end
return M
