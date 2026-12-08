-- Contact-supported sleep for GELua bodies. Ground solvers may inject
-- vertical/rotational jitter while the chassis barely changes pose.
local M={}
local sqrt,abs,exp,min=math.sqrt,math.abs,math.exp,math.min
function M.wake(s)
  s._envStableRestAge=0
  s._envStableRestAsleep=false
  s._envStableRestWaterClock=0
  s._envStableRestMissing=0
  s._envStableRestAnchor=nil
end
function M.keep(s,active,waterAt,dt)
  if not s._envStableRestAsleep then return false end
  if active then M.wake(s);return false end
  if waterAt then
    local elapsed=(s._envStableRestWaterClock or 0)+(dt or 0)
    if elapsed>=.25 then
      elapsed=0
      local p=s.pos
      if waterAt(p.x,p.y,p.z-1) then
        M.wake(s)
        return false
      end
    end
    s._envStableRestWaterClock=elapsed
  end
  return true
end
function M.step(s,dt,supported,scale,active)
  if active then M.wake(s);return false end
  if not supported then
    local missing=(s._envStableRestMissing or 0)+dt
    s._envStableRestMissing=missing
    -- Two missing 30 Hz contacts do not erase an otherwise stable footprint.
    if missing>.1 then M.wake(s) end
    return false
  end
  s._envStableRestMissing=0
  local v=s.vel or s.moveSpeed
  local w=s.angVel or s.turnSpeed
  local x,y,z=v.x*scale,v.y*scale,v.z*scale
  local wx,wy,wz=w.x*scale,w.y*scale,w.z*scale
  local planar=x*x+y*y
  local angular=wx*wx+wy*wy+wz*wz
  -- Reject independent travel/rotation, but not bounded contact-solver bounce.
  if planar>.28*.28 or abs(z)>.9 or angular>.7*.7 then
    M.wake(s);return false
  end
  local p,f,u=s.pos,s.forward,s.up
  local anchor=s._envStableRestAnchor
  if not anchor then
    anchor={x=p.x,y=p.y,z=p.z,
      fx=f.x,fy=f.y,fz=f.z,ux=u.x,uy=u.y,uz=u.z}
    s._envStableRestAnchor=anchor
  end
  local dx,dy,dz=p.x-anchor.x,p.y-anchor.y,p.z-anchor.z
  local dfx,dfy,dfz=f.x-anchor.fx,f.y-anchor.fy,f.z-anchor.fz
  local dux,duy,duz=u.x-anchor.ux,u.y-anchor.uy,u.z-anchor.uz
  if dx*dx+dy*dy>.07*.07 or abs(dz)>.11
      or dfx*dfx+dfy*dfy+dfz*dfz>.12*.12
      or dux*dux+duy*duy+duz*duz>.12*.12 then
    M.wake(s);return false
  end
  local age=(s._envStableRestAge or 0)+dt
  s._envStableRestAge=age
  if age>.45 then
    local rate=2+11*min(1,(age-.45)/.85)
    local lv,av=exp(-rate*dt),exp(-rate*1.3*dt)
    v.x=v.x*lv;v.y=v.y*lv;v.z=v.z*lv
    w.x=w.x*av;w.y=w.y*av;w.z=w.z*av
  end
  if age>1.5 and planar<.12*.12 and angular<.45*.45 then
    v.x,v.y,v.z=0,0,0
    w.x,w.y,w.z=0,0,0
    s._envStableRestAsleep=true
    return true
  end
  return false
end
return M
