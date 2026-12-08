-- Airplane keyboard is independent from the helicopter and car action maps.
-- W is a momentary full-power pedal, with partial power available via setInput.
-- S is wheel braking, not a persistent throttle-down/increment control.
local M={}
local names={'throttleUp','throttleDown','yawLeft','yawRight',
             'rollLeft','rollRight','pitchForward','pitchBack'}
local known={}
for _,name in ipairs(names) do known[name]=true end
function M.new()
  local k={}
  for _,name in ipairs(names) do k[name]=false end
  return k
end
function M.set(k,name,down)
  if not known[name] then return false end
  k[name]=down==true or (tonumber(down) or 0)>0.5
  return true
end
local function axis(k,positive,negative)
  return (k[positive] and 1 or 0)-(k[negative] and 1 or 0)
end
function M.apply(k,state)
  if not state then return false end
  local inputs=state.inputs
  inputs.throttleUp=k.throttleUp and 1 or 0
  inputs.throttleDown=k.throttleDown and 1 or 0
  inputs.pitch=axis(k,'pitchBack','pitchForward')
  inputs.roll=axis(k,'rollRight','rollLeft')
  inputs.yaw=axis(k,'yawRight','yawLeft')
  return true
end
function M.clear(k,state)
  for _,name in ipairs(names) do k[name]=false end
  return M.apply(k,state)
end
return M
