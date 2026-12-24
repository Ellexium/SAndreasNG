-- Clean, straight, full-power reference runs; not live race control.
local benchmark=require('envTraffic/physics/straightLineBenchmark')
local M={}
local function v(x,y,z) return {x=x,y=y,z=z} end
local function floor(s)
  if s.pos.z<0 then s.pos.z=0;if s.vel.z<0 then s.vel.z=0 end end
end
function M.estimate(P,source,kind)
  local pos,forward=v(0,0,0),v(0,1,0)
  local s,advance
  if kind=='heli' then
    s=P.newState(pos,forward,source.handling,source.baseHandling)
    s.nativeWind=v(0,0,0)
    s.inputs.collectiveUp=1
    advance=function(dt)
      -- Existing pilot attitude feedback, with a fixed forward race demand.
      local angle=math.atan2(s.forward.z,s.up.z)
      local rate=P.dot(s.angVel,s.right)
      s.inputs.pitch=math.max(-.95,math.min(.95,(angle+.90)*2.8+rate*.85))
      P.step(s,dt);floor(s)
    end
  elseif kind=='plane' then
    s=P.newState(pos,forward,source.baseHandling,source.handling,source.vtolPosition~=nil)
    if s.vtolPosition then s.vtolPosition=0 end -- forward flight configuration
    s.inputs.throttleUp=1
    advance=function(dt)
      -- Flat unilateral runway support: release when the solver lifts off.
      s.grounded=s.pos.z<=0 and s.vel.z<=0
      -- Benchmark pilot holds level pitch; no live controls are modified.
      local angle=math.atan2(s.forward.z,s.up.z)
      local rate=s.angVel.x*s.right.x+s.angVel.y*s.right.y+s.angVel.z*s.right.z
      s.inputs.pitch=math.max(-1,math.min(1,-angle*3-rate))
      P.step(s,dt);floor(s)
    end
  elseif kind=='hovercraft' then
    s=P.newState(pos,forward,source.baseHandling,source.handling)
    s.aeroLever=source.aeroLever
    s.inputs.throttleUp=1
    advance=function(dt) P.beginStep(s,dt);P.step(s,dt);floor(s) end
  elseif kind=='boat' then
    s=P.newState(pos,forward,source.baseHandling,source.handling,source.geometry)
    s.benchmarkWaterLevel=0
    s.inputs.throttleUp=1
    advance=function(dt) P.step(s,dt) end
  else
    return nil,'Unsupported benchmark solver'
  end
  return benchmark.run(s.handling.name,1/50,function(dt)
    advance(dt)
    return s.pos.y,s.vel.y
  end)
end
return M
