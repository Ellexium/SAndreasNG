-- SR18: a car entirely behind a same-heading chassis is not a FORWARD
-- driving blocker. Physical collisions, native signals and actual head-on
-- conflicts remain authoritative. Only scalar current poses; no allocations.
local M={}
local abs=math.abs
function M.isTrailing(ego,other)
  if not ego or not other or ego==other then return false end
  local a,b=ego.state,other.state
  if not a or not b or not a.pos or not b.pos or not a.forward or not b.forward then return false end
  local ax,ay=a.forward.x or 0,a.forward.y or 0
  local bx,by=b.forward.x or 0,b.forward.y or 0
  local aa=ax*ax+ay*ay
  local bb=bx*bx+by*by
  -- Both cars must have reliable headings AND point in essentially the
  -- same direction. Head-on, crossing, and sharply angled cars never qualify.
  if aa<0.81 or bb<0.81 then return false end
  local alignment=(ax*bx+ay*by)/math.sqrt(aa*bb)
  if alignment<0.85 then return false end
  local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
  if abs((b.pos.z or 0)-(a.pos.z or 0))>3.0 then return false end
  local inv=1/math.sqrt(aa)
  local longitudinal=(dx*ax+dy*ay)*inv
  local side=abs(dx*ay-dy*ax)*inv
  -- Restrict this exclusion to a *follower on the same road corridor*.
  -- It never excludes sideways vehicles at a junction or adjacent street.
  local width=(ego.halfWidth or 1.05)+(other.halfWidth or 1.05)+0.65
  if side>width then return false end
  -- The other vehicle's frontmost oriented extremity must remain behind
  -- ego's rear bumper (within a small contact tolerance). This also allows
  -- genuine close rear-end contact, owned by the physical collision solver.
  local otherFront=(other.frontExtent or 2.2)*alignment
    +(other.halfWidth or 1.05)*math.sqrt(math.max(0,1-alignment*alignment))
  return longitudinal+otherFront <= -(ego.rearExtent or 2.2)+0.6
end
return M
