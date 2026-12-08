-- V320: authoritative GE-side angular motion for JBeam contact handling.
-- Derived from consecutive real Atlas body orientations, in world rad/s.
-- Shared by the VLua collision worker pose and the GE contact validator.
-- No GE angular-velocity API lookup or second estimate.
local M={}
local sqrt,abs,atan2=math.sqrt,math.abs,math.atan2
local function finite(x)
  return type(x)=='number' and x==x and abs(x)<1e8
end
function M.valid(v)
  return v and finite(v.x) and finite(v.y) and finite(v.z)
end
function M.sample(s,q,now)
  if not q or not (finite(q.x) and finite(q.y) and finite(q.z) and finite(q.w) and finite(now)) then
    return nil
  end
  local len=sqrt(q.x*q.x+q.y*q.y+q.z*q.z+q.w*q.w)
  if len<1e-9 then return nil end
  local x,y,z,w=q.x/len,q.y/len,q.z/len,q.w/len
  s=s or {}
  local p=s.lastQ
  local dt=p and s.lastT and now-s.lastT or 0
  if p and dt>=0.005 and dt<=0.2 then
    -- CURRENT orientation times conjugate(PREVIOUS) gives WORLD angular velocity.
    -- Negate delta when needed so quaternion sign changes cannot create spins.
    local dx=w*(-p.x)+x*p.w+y*(-p.z)-z*(-p.y)
    local dy=w*(-p.y)-x*(-p.z)+y*p.w+z*(-p.x)
    local dz=w*(-p.z)+x*(-p.y)-y*(-p.x)+z*p.w
    local dw=w*p.w+x*p.x+y*p.y+z*p.z
    if dw<0 then dx,dy,dz,dw=-dx,-dy,-dz,-dw end
    local sn=sqrt(dx*dx+dy*dy+dz*dz)
    local angle=2*atan2(sn,math.max(0,dw))
    if angle<math.pi then
      local factor=sn>1e-9 and angle/(sn*dt) or 0
      local omega=s.omega or {}
      omega.x,omega.y,omega.z=dx*factor,dy*factor,dz*factor
      local speed=sqrt(omega.x*omega.x+omega.y*omega.y+omega.z*omega.z)
      -- Discontinuous vehicle replacement/teleport is not a velocity sample.
      if speed<=90 and M.valid(omega) then
        s.omega=omega;s.omegaT=now;s.samples=(s.samples or 0)+1
      else s.omegaT=nil end
    else s.omegaT=nil end
  elseif p and dt>0.2 then
    s.omegaT=nil
  end
  p=p or {};p.x,p.y,p.z,p.w=x,y,z,w
  s.lastQ=p;s.lastT=now
  return s
end
function M.read(s,now,maxAge)
  if s and M.valid(s.omega) and finite(now) and s.omegaT and
    now>=s.omegaT and now-s.omegaT<=(maxAge or 0.12) then
    return s.omega
  end
  return nil
end
return M
