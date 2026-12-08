-- Shared game-world nighttime state. The authoritative source is the map's
-- environment lighting when exposed, with BeamNG TimeOfDay as a fallback.
-- Called once per frame, not individually by every traffic car/material.
local M={night=false,valid=false,time=nil,source='unavailable'}

local function inWindow(t,startTime,endTime)
  if startTime==endTime then return false end
  if startTime<endTime then return t>=startTime and t<endTime end
  return t>=startTime or t<endTime
end
M.inWindow=inWindow

function M.update()
  local env=core_environment
  local night=nil
  local t=nil
  local source='unavailable'
  if env and type(env.getLightState)=='function' then
    local ok,state=pcall(env.getLightState)
    if ok and type(state)=='table' then
      -- Different game versions have exposed this flag with different names.
      local flag=state.nightLightsActive
      if type(flag)~='boolean' then flag=state.isNight end
      if type(flag)~='boolean' then flag=state.night end
      if type(flag)~='boolean' then flag=state.active end
      if type(flag)=='boolean' then night=flag;source='environment' end
      t=tonumber(state.time)
      if night==nil and t then
        local first=tonumber(state.nightStart or state.nightLightsNightStart) or 0.25
        local last=tonumber(state.nightEnd or state.nightLightsNightEnd) or 0.75
        night=inWindow(t%1,first%1,last%1)
        source='environment-window'
      end
    end
  end
  if night==nil and env and type(env.getTimeOfDay)=='function' then
    local ok,tod=pcall(env.getTimeOfDay)
    if ok and type(tod)=='table' then t=tonumber(tod.time) end
    if t then
      -- BeamNG time: 0=noon, .25=18:00, .5=midnight, .75=06:00.
      -- Use the environment's night window above whenever available.
      night=inWindow(t%1,0.25,0.75)
      source='time-of-day'
    end
  end
  M.valid=night~=nil
  M.night=night==true
  M.time=t
  M.source=source
  return M.night
end
return M
