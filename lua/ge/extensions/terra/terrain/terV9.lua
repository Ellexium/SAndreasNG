-- Terra V021: pure BeamNG TerrainFile v7/v8/v9 layer-map decoder.
-- File: u8 version, LE u32 grid edge, u16[size*size] heights,
--       u8[size*size] material layer indices (255 means a terrain hole).
-- V7 legacy files store a u32 material count and length-prefixed names
-- immediately after the layer map (verified with Liberty City terrain_helper.ter).
-- V8 additionally stores four more bytes per cell after this layer map,
-- followed by a material-name table. These do not change the layer offset.
local M = {}
local byte,sub = string.byte,string.sub
function M.decode(data)
  if type(data)~='string' or #data<5 then return nil,'empty_or_unreadable_ter' end
  local version=byte(data,1)
  if version~=7 and version~=8 and version~=9 then return nil,'unsupported_ter_version_'..tostring(version) end
  local a,b,c,d=byte(data,2,5)
  local size=a+b*256+c*65536+d*16777216
  if size<128 or size>8192 or size%1~=0 then return nil,'invalid_grid_size' end
  -- Power-of-two sizes up to 8192, including real large V9 maps.
  -- Fast integer power-of-two verification, no floating-log rounding issues.
  local n=size
  while n>1 and n%2==0 do n=n/2 end
  if n~=1 then return nil,'invalid_grid_size' end
  local cells=size*size
  local start=6+cells*2
  if #data<start+cells-1 then return nil,'truncated_layer_map' end
  -- V8 carries an additional four bytes per cell after the layer map.
  -- Reject truncated V8 files rather than indexing incomplete terrain data.
  if version==8 and #data<5+cells*7 then return nil,'truncated_v8_terrain_data' end
  -- Validate the observed V7 material table before trusting the layer map.
  -- Do not accept a truncated V9 payload merely relabelled as V7.
  local legacyMaterialCount
  if version==7 then
    local pos=start+cells
    if #data<pos+3 then return nil,'truncated_v7_material_table' end
    local ma,mb,mc,md=byte(data,pos,pos+3)
    legacyMaterialCount=ma+mb*256+mc*65536+md*16777216
    if legacyMaterialCount>255 then return nil,'invalid_v7_material_count' end
    pos=pos+4
    for i=1,legacyMaterialCount do
      local len=byte(data,pos)
      if not len or #data<pos+len then return nil,'truncated_v7_material_table' end
      if len==0 then return nil,'invalid_v7_material_name' end
      pos=pos+1+len
    end
    if pos~=#data+1 then return nil,'unexpected_v7_material_data' end
  end
  local layer=sub(data,start,start+cells-1)
  local holes,counts=0,{}
  for i=1,cells do
    local id=byte(layer,i)
    if id==255 then holes=holes+1
    else
      if legacyMaterialCount and id>=legacyMaterialCount then return nil,'invalid_v7_layer_index' end
      counts[id]=(counts[id] or 0)+1
    end
  end
  return {version=version,size=size,layers=layer,holes=holes,counts=counts},nil
end
return M
