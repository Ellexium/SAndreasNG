-- V617 shared, live GE-side aircraft damage tuning. Values are intentionally
-- approximations; the stock GTA handling files do not define break forces.
local M={}
local defaults={
  impactEnabled=true, gearEnabled=true, cascadeEnabled=true,
  impactSpeed=9.0, impactImpulse=900, impactMassFactor=.24,
  impactRadius=3.0, impactCooldown=.35,
  gearBreakSpeed=11.5, skidBreakSpeed=10.5,
  asymmetryBuildSeconds=1.8, asymmetryTorque=2.2,
  tailPitchBuildSeconds=1.5,tailPitchImbalanceStrength=1.8,
  tailPitchStabilityRemaining=.10,
  aileronSingleAuthority=.48, rudderRollCoupling=.25,
}
local values={}
for k,v in pairs(defaults) do values[k]=v end
function M.get() return values end
function M.set(key,value)
  if defaults[key]==nil then return false end
  if type(defaults[key])=='boolean' then
    if type(value)~='boolean' then return false end
  else
    value=tonumber(value)
    if not value or value~=value or value==math.huge or value==-math.huge then return false end
    value=math.max(0,math.min(100000,value))
  end
  values[key]=value
  return true
end
function M.defaults() return defaults end
function M.reset() for k,v in pairs(defaults) do values[k]=v end end
return M
