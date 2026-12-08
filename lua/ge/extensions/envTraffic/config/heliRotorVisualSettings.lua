-- Independent, persistent selection of helicopter rotor mesh presentation.
-- Does not alter rotor RPM, thrust, sounds, or water wash.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_heli_rotor_visual.json'
local cfg
function M.get()
  if not cfg then
    local saved=storage.readSetting(FILE)
    local mode=type(saved)=='table' and saved.mode
    cfg={mode=(mode=='static' and 'static' or 'original')}
  end
  return cfg
end
function M.set(mode)
  if mode~='original' and mode~='static' then return false,'Unknown rotor visual mode' end
  local c=M.get()
  local previous=c.mode
  c.mode=mode
  local ok,err=storage.writeSetting(FILE,{version=1,mode=mode})
  if not ok then c.mode=previous end
  return ok,err
end
return M
