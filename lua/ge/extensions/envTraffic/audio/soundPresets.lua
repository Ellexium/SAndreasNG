-- Sound preset identities, sample names and friendly names belong to the
-- authoritative audio-carrier JBeam. This module only projects that resource
-- into a UI/lookup list; it contains no duplicate preset definitions.
local M={list={}}
local byId={}
local loaded=false
local SOURCE='/vehicles/envtrafficaudio/envtrafficaudio_sound_presets.jbeam'
function M.refresh()
  local ok,records=pcall(function() return jsonReadFile(SOURCE) end)
  if not ok or type(records)~='table' then return false end
  for i=#M.list,1,-1 do M.list[i]=nil end
  for k in pairs(byId) do byId[k]=nil end
  for name,row in pairs(records) do
    local id=type(name)=='string' and name:match('^envtrafficaudio_engine_([%w_]+)$')
    if id and type(row)=='table' and type(row.soundConfig)=='table' then
      local engine=row.soundConfig.sampleName
      local exhaust=type(row.soundConfigExhaust)=='table' and row.soundConfigExhaust.sampleName
      local label=(type(row.information)=='table' and row.information.name) or id
      if type(engine)=='string' and engine~='' then
        local preset={id=id,label=label,engine=engine,exhaust=exhaust,
          config='vehicles/envtrafficaudio/'..id..'.pc'}
        M.list[#M.list+1]=preset
        byId[id]=preset
      end
    end
  end
  table.sort(M.list,function(a,b) return a.id<b.id end)
  loaded=true
  return #M.list>0
end
function M.get(id)
  if not loaded then M.refresh() end
  return byId[id]
end
-- Warm up the stable list when the BeamNG VFS is initialized. Missing JBeam
-- leaves no pretend presets and can be retried on the first lookup.
M.refresh()
return M
