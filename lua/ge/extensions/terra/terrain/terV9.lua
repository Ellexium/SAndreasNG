-- Terra V004: pure BeamNG TerrainFile v8/v9 layer-map decoder.
-- File: u8 version, LE u32 grid edge, u16[size*size] heights,
--       u8[size*size] material layer indices (255 means a terrain hole).
-- V8 additionally stores four more bytes per cell after this layer map,
-- followed by a material-name table. These do not change the layer offset.
local M = {}
local byte,sub = string.byte,string.sub
function M.decode(data)
  if type(data)~='string' or #data<5 then return nil,'empty_or_unreadable_ter' end
  local version=byte(data,1)
  if version~=8 and version~=9 then return nil,'unsupported_ter_version_'..tostring(version) end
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
  local layer=sub(data,start,start+cells-1)
  local holes,counts=0,{}
  for i=1,cells do
    local id=byte(layer,i)
    if id==255 then holes=holes+1 else counts[id]=(counts[id] or 0)+1 end
  end
  return {version=version,size=size,layers=layer,holes=holes,counts=counts},nil
end
return M
