-- Owns eight independent aircraft control actions and their combined axes.
local M={}
local names={'throttleUp','throttleDown','yawLeft','yawRight',
             'rollLeft','rollRight','pitchForward','pitchBack'}
local known={}
for _,name in ipairs(names) do known[name]=true end
function M.new()
  local k={}
  for _,name in ipairs(names) do k[name]=0 end
  return k
end
function M.set(k,name,amount)
  if not known[name] then return false end
  k[name]=math.max(0,math.min(1,amount))
  return true
end
function M.apply(k,state)
  if not state then return false end
  local inputs=state.inputs
  inputs.throttleUp=k.throttleUp
  inputs.throttleDown=k.throttleDown
  inputs.pitch=k.pitchBack-k.pitchForward
  inputs.roll=k.rollRight-k.rollLeft
  inputs.yaw=k.yawRight-k.yawLeft
  return true
end
function M.clear(k,state)
  for _,name in ipairs(names) do k[name]=0 end
  return M.apply(k,state)
end
return M
