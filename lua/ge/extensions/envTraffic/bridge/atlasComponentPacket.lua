local M={}
local fragments
local geometryExpr=setmetatable({},{__mode='k'})
local function encodeRow(row)
  local out={}
  for i=1,#row do out[i]=string.format('%.7g',row[i]) end
  return '{'..table.concat(out,',')..'}'
end
local function encodeGeometry(geometry)
  local cached=geometryExpr[geometry]
  if cached then return cached end
  local parts={}
  for i,variants in ipairs(geometry) do
    local rows={}
    for j,spheres in ipairs(variants) do
      local encoded={}
      for k,sp in ipairs(spheres) do encoded[k]=encodeRow(sp) end
      rows[j]='{'..table.concat(encoded,',')..'}'
    end
    parts[i]='{'..table.concat(rows,',')..'}'
  end
  cached='{'..table.concat(parts,',')..'}'
  geometryExpr[geometry]=cached
  return cached
end
function M.encode(owner,offset,previous)
  if not owner then
    if previous then return '{{},{}}',false end
    return 'false',previous
  end
  if not fragments then fragments=require('envTraffic/physics/generalFragmentManager') end
  local geometry,frames=fragments.getAtlasComponentSurface(owner,offset)
  if not geometry or #geometry==0 then
    if previous then return '{{},{}}',false end
    return 'false',previous
  end
  local full=not previous or previous.geometry~=geometry
  local changed
  for i,row in ipairs(frames) do
    if full or previous[i]~=row then
      if not changed then changed={} end
      changed[#changed+1]=encodeRow(row)
    end
  end
  if not changed then return 'false',previous end
  local next={geometry=geometry}
  for i,row in ipairs(frames) do next[i]=row end
  return '{'..(full and encodeGeometry(geometry) or 'false')..',{'..table.concat(changed,',')..'}}',next
end
return M
