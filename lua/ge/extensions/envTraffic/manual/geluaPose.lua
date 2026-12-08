local M={}
local function xyz(v) return {x=v.x,y=v.y,z=v.z} end
function M.capture(state)
  if not state then return nil end
  return {pos=xyz(state.pos),forward=xyz(state.forward),up=xyz(state.up)}
end
function M.copy(p)
  return {pos=xyz(p.pos),forward=xyz(p.forward),up=xyz(p.up)}
end
function M.apply(P,state,p)
  local f=P.unit(P.v(p.forward.x,p.forward.y,p.forward.z))
  local u=P.unit(P.v(p.up.x,p.up.y,p.up.z))
  local r=P.unit(P.v(f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x))
  u=P.unit(P.v(r.y*f.z-r.z*f.y,r.z*f.x-r.x*f.z,r.x*f.y-r.y*f.x))
  state.pos=P.v(p.pos.x,p.pos.y,p.pos.z)
  state.prevPos=P.v(p.pos.x,p.pos.y,p.pos.z)
  state.forward=f;state.right=r;state.up=u
end
return M
