-- Dedicated boat controls. W/S propulsion, A/D water rudder.
local M={}
local names={'throttleUp','throttleDown','yawLeft','yawRight'}
local accepted={}
for _,name in ipairs(names) do accepted[name]=true end
function M.new()
  return {throttleUp=false,throttleDown=false,yawLeft=false,yawRight=false}
end
function M.set(keys,name,down)
  if not accepted[name] then return false end
  keys[name]=down==true or (tonumber(down) or 0)>.5
  return true
end
function M.apply(keys,state)
  if not state then return false end
  state.inputs.throttleUp=keys.throttleUp and 1 or 0
  state.inputs.throttleDown=keys.throttleDown and 1 or 0
  state.inputs.yaw=(keys.yawRight and 1 or 0)-(keys.yawLeft and 1 or 0)
  return true
end
function M.clear(keys,state)
  for _,name in ipairs(names) do keys[name]=false end
  return M.apply(keys,state)
end
return M
