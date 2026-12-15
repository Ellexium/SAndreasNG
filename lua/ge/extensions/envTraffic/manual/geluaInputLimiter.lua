-- GT4's four-control limiter, applied once after GELua input-source merging.
local M={}
local accelLimit,brakeLimit=1,1
local steerInRate,steerReturnRate=math.huge,math.huge
local active=false
local function clamp(value,lo,hi)
  return math.max(lo,math.min(hi,value))
end
local function rate(setting)
  if setting>=0.999 then return math.huge end
  return 0.25+11.75*setting*setting
end
local function towards(current,target,step)
  local delta=target-current
  if math.abs(delta)<=step then return target end
  return current+(delta>0 and step or -step)
end
function M.configure(accel,brake,steerIn,steerReturn)
  accelLimit,brakeLimit=clamp(accel,0,1),clamp(brake,0,1)
  steerInRate,steerReturnRate=rate(clamp(steerIn,0,1)),rate(clamp(steerReturn,0,1))
  active=true
end
local function new()
  local I={}
  local lastSteer=0
  function I.reset()
    lastSteer=0
  end
  function I.apply(dt,throttle,reverse,steer)
    if not active then return throttle,reverse,steer end
    throttle=math.min(throttle,accelLimit)
    reverse=math.min(reverse,brakeLimit)
    steer=clamp(steer,-1,1)
    if dt<=0 then return throttle,reverse,lastSteer end
    if steer==0 then
      lastSteer=towards(lastSteer,0,steerReturnRate*dt)
    elseif lastSteer~=0 and steer*lastSteer<0 then
      local timeToCentre=math.abs(lastSteer)/steerReturnRate
      if timeToCentre>=dt then
        lastSteer=towards(lastSteer,0,steerReturnRate*dt)
      else
        lastSteer=towards(0,steer,steerInRate*(dt-timeToCentre))
      end
    else
      local rateNow=math.abs(steer)>math.abs(lastSteer) and steerInRate or steerReturnRate
      lastSteer=towards(lastSteer,steer,rateNow*dt)
    end
    return throttle,reverse,lastSteer
  end
  I.active=function() return active end
  return I
end
M.new=new
function M.active() return active end
return M
