-- V180: keyed helicopter controls. Independent of BeamNG input and flight
-- physics so multiple simultaneous keys and opposite-key releases are safe.
local M={}
local names={'liftUp','liftDown','yawLeft','yawRight',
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
  k[name]=(down==true or (tonumber(down) or 0)>0.5)
  return true
end
local function axis(k,positive,negative)
  return (k[positive] and 1 or 0)-(k[negative] and 1 or 0)
end
function M.apply(k,state)
  if not state or not state.inputs then return false end
  local i=state.inputs
  i.collectiveUp=k.liftUp and 1 or 0
  i.collectiveDown=k.liftDown and 1 or 0
  i.yaw=axis(k,'yawRight','yawLeft')
  i.roll=axis(k,'rollRight','rollLeft')
  i.pitch=axis(k,'pitchForward','pitchBack')
  return true
end
function M.clear(k,state)
  for _,name in ipairs(names) do k[name]=false end
  M.apply(k,state)
end
return M
