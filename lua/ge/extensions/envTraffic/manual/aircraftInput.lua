local M={}
local directions={'pitchForward','pitchBack','rollLeft','rollRight','yawLeft','yawRight',
  'powerUpAxis','powerDownAxis','yawLeftAxis','yawRightAxis'}
local axes={'pitchAxis','rollAxis','yawAxis'}
local power={heli={'liftUp','liftDown'},plane={'throttleUp','throttleDown'}}
local max,min=math.max,math.min
function M.new(kind)
  local k={}
  for _,name in ipairs(directions) do k[name]=0 end
  for _,name in ipairs(axes) do k[name]=0 end
  k[power[kind][1]]=0;k[power[kind][2]]=0
  if kind=='plane' then k.vectorForward=0;k.vectorVertical=0 end
  return k
end
function M.set(k,name,amount)
  if k[name]==nil then return false end
  local centered=name=='pitchAxis' or name=='rollAxis' or name=='yawAxis'
  k[name]=max(centered and -1 or 0,min(1,amount))
  return true
end
-- Use the strongest input in each direction. Opposing inputs cancel;
-- recentering a stick never clears an independently held directional action.
local function combine(positive,negative,axis)
  return max(positive,axis)-max(negative,-axis)
end
function M.apply(k,state,kind)
  if not state then return false end
  local i=state.inputs
  local pitch=combine(k.pitchForward,k.pitchBack,k.pitchAxis)
  i.pitch=kind=='heli' and pitch or -pitch
  i.roll=combine(k.rollRight,k.rollLeft,k.rollAxis)
  i.yaw=combine(max(k.yawRight,k.yawRightAxis),max(k.yawLeft,k.yawLeftAxis),k.yawAxis)
  if kind=='heli' then
    i.collectiveUp=max(k.liftUp,k.powerUpAxis)
    i.collectiveDown=max(k.liftDown,k.powerDownAxis)
  else
    if state.vtolPosition then i.vector=k.vectorVertical-k.vectorForward end
    i.throttleUp=max(k.throttleUp,k.powerUpAxis)
    i.throttleDown=max(k.throttleDown,k.powerDownAxis)
  end
  return true
end
function M.clear(k,state,kind)
  for name in pairs(k) do k[name]=0 end
  return M.apply(k,state,kind)
end
return M
