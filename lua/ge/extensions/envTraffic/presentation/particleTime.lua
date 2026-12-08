-- ParticleEmitterNodeData advances on real time; scale it to GE simulation time.
-- Each effect owner remains responsible for setActive and resource lifetime.
local M={}
local data={}
local speed=1
local running=true
function M.track(nodeData)
  data[nodeData]=true
  nodeData:setField('timeMultiple',0,tostring(speed))
end
function M.untrack(nodeData)
  data[nodeData]=nil
end
function M.update(realDt,simDt)
  local paused=simDt<=0
  local rate=not paused and realDt>0 and simDt/realDt or (paused and 0.01 or 1)
  rate=math.min(100,math.max(0.01,math.floor(rate*1000+0.5)/1000))
  running=not paused
  if math.abs(rate-speed)<0.02 then return end
  speed=rate
  for nodeData in pairs(data) do
    nodeData:setField('timeMultiple',0,tostring(rate))
  end
end
function M.running() return running end
return M
