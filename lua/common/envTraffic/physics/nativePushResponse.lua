local M={}
local max,min,sqrt=math.max,math.min,math.sqrt

-- Retain the passenger-car calibration; assist either a heavier target or
-- a heavy pair whose original mass ratio hid its absolute inertia.
function M.heavyBlend(config,massA,massB)
  return config.heavyAssist*max(0,(massB-massA)/(massB+massA),1-1500/min(massA,massB))
end

-- Scale compression stiffness and the predictive budget for heavy pairs.
function M.heavyPairScale(config,massA,massB)
  return 1+config.heavyAssist*(min(8,max(1,min(massA,massB)/1500))-1)
end

-- Distribute partial stopping across identical contact normals.
function M.calibratedImpact(config,proxyInverse,actualInverse,closing,restitution,count,blend)
  local gain=min(1,config.impactScale*(min(1,actualInverse/proxyInverse)*(1-blend)+blend))
  local fraction=gain*(1+restitution)
  if count>1 and fraction<1 then fraction=1-(1-fraction)^(1/count) end
  return closing*fraction/actualInverse
end

-- Implicit spring/damper over one SA step. Normal inverse effective mass
-- includes both translations and rotational moment arms. Return GTA impulse.
local function normalLoad(config,depth,vn,inverseMass,dt,count,budgetMass,stiffnessScale)
  if inverseMass<=1e-9 then return 0 end
  local d=max(0,depth-.025)
  local k=config.stiffness*stiffnessScale
  local c=2*config.damping*sqrt(k/inverseMass)
  local q=c+k*dt
  local force=max(0,(k*d-q*vn)/(1+dt*inverseMass*q))
  force=min(force,config.budget*9.81*budgetMass) / count
  return force*dt/50
end

-- Residual normal load after impact transfer. Use physical masses and the
-- bounded heavy-target budget; subtract the impact already accounted for.
function M.residual(config,depth,vn,inverseMass,dt,count,massA,massB,impact,blend)
  local budgetMass=min(massA,massB)*(1+blend)
  local desired=normalLoad(config,depth,vn,inverseMass,dt,count,budgetMass,M.heavyPairScale(config,massA,massB))*config.supportScale
  return max(0,min(desired,config.budget*9.81*budgetMass*dt/(50*count))-impact)
end

-- Split positional recovery between SA translation and a bounded native acceleration bias.
function M.depenetration(config,correction,vn,count,depth)
  local share=config.depenShare*.01
  -- Combined response never delegates all deep-overlap recovery to an
  -- acceleration actuator: it may be blocked by brakes or a wall.
  share=min(share,1-.5*min(1,max(0,depth-.10)/.10))
  local gain=config.depenGain
  local accel=min(config.depenMax,max(0,correction*count*share*gain-max(0,vn)*sqrt(gain)))/count
  return correction*(1-share),accel
end

return M
