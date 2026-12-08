local M={}
-- Both the opposing-load allowance and propulsion reserve scale with tuning.
function M.acceleration(s,axis,base,multiplier)
  local load=s._envTowLoad
  if not load or base==0 then return base end
  local sign=base>0 and 1 or -1
  local projection=-(load.x*axis.x+load.y*axis.y+load.z*axis.z)*sign
  local axisSq=axis.x*axis.x+axis.y*axis.y+axis.z*axis.z
  if projection<=0 or axisSq==0 then return base end
  local scale=load.tuning[multiplier]
  if scale==0 then scale=1.5 end -- Automatic non-land propulsion baseline.
  local extra=math.min(scale*projection/(s.mass*axisSq),math.abs(base)*(scale-1))
  return base+sign*extra
end
return M
