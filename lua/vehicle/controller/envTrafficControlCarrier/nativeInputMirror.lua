-- Send GELua's final limited controls to the native carrier input pipeline.
-- The original local controls remain readable via input.lastInputs['local'].
local M={}
local names={'throttle','brake','steering','parkingbrake'}
local desired={0,0,0,0}
local valid={false,false,false,false}
local active=false
local SOURCE='EnvTrafficControlCarrierMirror'
local EPS=0.0001
local function clamp(v,lo,hi)
  v=tonumber(v)
  assert(v and v==v,'Non-numeric carrier driving input')
  return math.max(lo,math.min(hi,v))
end
function M.init()
  assert(input and type(input.event)=='function' and
    type(input.setAllowedInputSource)=='function' and type(input.lastInputs)=='table',
    'EnvTraffic control carrier requires native input.event, source filtering and input.lastInputs')
  assert(FILTER_DIRECT~=nil,'EnvTraffic carrier requires native FILTER_DIRECT')
end
local function clear()
  for i=1,4 do
    desired[i]=0
    valid[i]=false
  end
end
local function start()
  if active then return end
  for i=1,4 do
    local name=names[i]
    -- BeamNG records local hardware events in input.lastInputs['local'] even
    -- when a different source owns the actual vehicle input.state value.
    input.setAllowedInputSource(name,'local',false)
    input.setAllowedInputSource(name,SOURCE,true)
  end
  active=true
end
local function applyAxis(i,value)
  if valid[i] and math.abs(value-desired[i])<=EPS then return end
  local initial=not valid[i]
  desired[i]=value
  valid[i]=true
  local name=names[i]
  input.event(name,value,FILTER_DIRECT,nil,nil,nil,SOURCE)
  if initial then
    local state=input.state[name]
    assert(state and state.source==SOURCE and math.abs((tonumber(state.val) or -2)-value)<=EPS,
      'EnvTraffic native carrier refused initial mirrored '..name..' input event')
  end
end
function M.apply(throttle,brake,steering,parking)
  start()
  applyAxis(1,throttle)
  applyAxis(2,brake)
  applyAxis(3,steering)
  applyAxis(4,parking)
end
function M.readPhysical()
  local a=input.lastInputs['local']
  if not a then return 0,0,0,0 end
  return clamp(a.throttle or 0,0,1),clamp(a.brake or 0,0,1),
    clamp(a.steering or 0,-1,1),clamp(a.parkingbrake or 0,0,1)
end
function M.release()
  if active then
    for i=1,4 do
      local name=names[i]
      input.event(name,0,FILTER_DIRECT,nil,nil,nil,SOURCE)
      input.setAllowedInputSource(name,SOURCE,false)
      input.setAllowedInputSource(name,'local',true)
    end
  end
  active=false
  clear()
end
return M
