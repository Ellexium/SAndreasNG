return function(core)
local M={}
local V=core.V
local sqrt,min,max=math.sqrt,math.min,math.max
local pointScratch,velocityScratch,impulseScratch={},{},{}
local function dot(x,y,z,a,b,c) return x*a+y*b+z*c end
local function cross(x,y,z,a,b,c) return y*c-z*b,z*a-x*c,x*b-y*a end
local function length(x,y,z) return sqrt(x*x+y*y+z*z) end
local function norm(x,y,z)
  local l=length(x,y,z)
  if l<1e-12 then return 0,0,0,0 end
  return x/l,y/l,z/l,l
end
local function offset(s,x,y,z)
  local r,f,u=s.right,s.forward,s.up
  return r.x*x+f.x*y+u.x*z,r.y*x+f.y*y+u.y*z,r.z*x+f.z*y+u.z*z
end
function M.point(s,p)
  local x,y,z=offset(s,p[1],p[2],p[3])
  local pos=s.pos
  return V.new(pos.x+x,pos.y+y,pos.z+z)
end

-- Recovered native nodegrab curve. Both endpoints use the same elastic law.
function M.nativeParameters(strength)
  if strength==0 then return 0,0,0 end
  local scaled=strength*strength*9.99
  return scaled+100,5000,157955696/sqrt(scaled)
end
local function progressive(k,distance)
  local blend=max(0,1-distance/10)
  return k*(1+2.7*blend*blend)
end
local function geometry(s,g)
  local p,c=g.sphere,s.centreOfMass
  local wx,wy,wz=offset(s,p[1],p[2],p[3])
  local cx,cy,cz=offset(s,c.x,c.y,c.z)
  return wx,wy,wz,wx-cx,wy-cy,wz-cz
end
local function velocity(s,kind,wx,wy,wz,rx,ry,rz,h)
  local x,y,z
  if kind=='car' then
    pointScratch.x,pointScratch.y,pointScratch.z=wx,wy,wz
    local v=core.getSpeedAt(s,pointScratch,velocityScratch)
    x,y,z=v.x*50,v.y*50,v.z*50
  else
    local v,w,scale
    if kind=='fragment' then v,w,scale=s.moveSpeed,s.turnSpeed,50
    else v,w,scale=s.vel,s.angVel,1 end
    local tx,ty,tz=cross(w.x,w.y,w.z,rx,ry,rz)
    x,y,z=(v.x+tx)*scale,(v.y+ty)*scale,(v.z+tz)*scale
  end
  if h and h.active then
    local a,p=h.axis,h.pivot
    local tx,ty,tz=cross(a.x,a.y,a.z,wx-p.x,wy-p.y,wz-p.z)
    local omega=h.part.omega
    x,y,z=x+tx*omega,y+ty*omega,z+tz*omega
  end
  return x,y,z
end
local function axialForce(k,damping,limit,nx,ny,nz,distance,vx,vy,vz,inverse,dt)
  local c=min(damping,2*sqrt(k/inverse))
  local load=(k*distance+c*dot(vx,vy,vz,nx,ny,nz))/(1+inverse*dt*(c+k*dt))
  load=max(-limit,min(limit,load))
  return nx*load,ny*load,nz*load
end
local function force(s,g,wx,wy,wz,rx,ry,rz,vx,vy,vz,dt)
  if g.sharedForce then
    local j=g.sharedImpulse
    g.sharedImpulse=nil
    if not j then return 0,0,0 end
    local scale=1/dt
    return j.x*scale,j.y*scale,j.z*scale
  end
  local k,damping,limit=M.nativeParameters(g.strength)
  if k==0 then return 0,0,0 end
  local p,t=s.pos,g.target
  local ex,ey,ez=t.x-(p.x+wx),t.y-(p.y+wy),t.z-(p.z+wz)
  local inverseMass=1/s.mass
  if g.nativeReaction then
    -- Moving endpoints damp relative axial motion, not world-space velocity.
    local nx,ny,nz,distance=norm(ex,ey,ez)
    if distance==0 then return 0,0,0 end
    local lx,ly,lz=cross(rx,ry,rz,nx,ny,nz)
    local inverse=inverseMass+dot(lx,ly,lz,lx,ly,lz)/s.turnMass
    local v=g.nativeVelocity
    return axialForce(k,damping,limit,nx,ny,nz,distance,v.x-vx,v.y-vy,v.z-vz,inverse,dt)
  end
  -- Close-range authority fades into the recovered native curve at 10 m.
  k=progressive(k,length(ex,ey,ez))
  local r2=dot(rx,ry,rz,rx,ry,rz)
  local transverse=inverseMass+r2/s.turnMass
  local c=min(damping,2*sqrt(k/transverse))
  local scale=1/(1+transverse*dt*(c+k*dt))
  local x,y,z=(ex*k-vx*c)*scale,(ey*k-vy*c)*scale,(ez*k-vz*c)*scale
  if r2>1e-8 then
    local cp=min(damping,2*sqrt(k/inverseMass))
    local dp=1+inverseMass*dt*(cp+k*dt)
    local parallel=(k*dot(ex,ey,ez,rx,ry,rz)-cp*dot(vx,vy,vz,rx,ry,rz))/dp
    local adjust=(parallel-dot(x,y,z,rx,ry,rz))/r2
    x,y,z=x+rx*adjust,y+ry*adjust,z+rz*adjust
  end
  local l=length(x,y,z)
  if l>limit then local q=limit/l;return x*q,y*q,z*q end
  return x,y,z
end
local function freeDirection(h,projected)
  if not h.active then return false end
  local p=h.part
  if h.rotary then
    return not ((p.omega<=-p.maxSpeed and projected<0) or (p.omega>=p.maxSpeed and projected>0))
  end
  return not ((p.angle<=p.minAngle and p.omega<=0 and projected<0)
    or (p.angle>=p.limit and p.omega>=0 and projected>0))
end
local function hingeTerms(s,g,wx,wy,wz,rx,ry,rz,nx,ny,nz)
  local h=g.hinge
  if not h or not h.active then return end
  local a,p,c=h.axis,h.pivot,h.center
  local tx,ty,tz=cross(a.x,a.y,a.z,wx-p.x,wy-p.y,wz-p.z)
  if not freeDirection(h,dot(tx,ty,tz,nx,ny,nz)) then return end
  local cx,cy,cz=c.x-(wx-rx),c.y-(wy-ry),c.z-(wz-rz)
  local hx,hy,hz=cross(a.x,a.y,a.z,c.x-p.x,c.y-p.y,c.z-p.z)
  -- Handling customization can make the total car lighter than a prepared panel.
  local mass=min(h.mass,s.mass*.35)
  local inertia=h.inertia*mass/h.mass
  local lx,ly,lz=hx*mass,hy*mass,hz*mass
  local ax,ay,az=cross(cx,cy,cz,lx,ly,lz)
  ax,ay,az=ax+a.x*inertia,ay+a.y*inertia,az+a.z*inertia
  local jointI=inertia+mass*dot(hx,hy,hz,hx,hy,hz)
  local schur=max(jointI*.15,jointI-dot(lx,ly,lz,lx,ly,lz)/s.mass-dot(ax,ay,az,ax,ay,az)/s.turnMass)
  local im,it=1/s.mass,1/s.turnMass
  local dx,dy,dz=cross(ax*it,ay*it,az*it,rx,ry,rz)
  return tx-lx*im-dx,ty-ly*im-dy,tz-lz*im-dz,schur,lx,ly,lz,ax,ay,az
end
local function mobility(s,g,wx,wy,wz,rx,ry,rz,nx,ny,nz)
  local x,y,z=cross(rx,ry,rz,nx,ny,nz)
  local inv=1/s.mass+dot(x,y,z,x,y,z)/s.turnMass
  local a,b,c,schur=hingeTerms(s,g,wx,wy,wz,rx,ry,rz,nx,ny,nz)
  if a then inv=inv+dot(a,b,c,nx,ny,nz)^2/schur end
  return inv
end
local function releaseLatch(g,wx,wy,wz,fx,fy,fz)
  local h=g.hinge
  if not h or h.active or h.rotary then return false end
  local a,p,c=h.axis,h.pivot,h.center
  local tx,ty,tz=cross(a.x,a.y,a.z,wx-p.x,wy-p.y,wz-p.z)
  local lever=length(cross(a.x,a.y,a.z,c.x-p.x,c.y-p.y,c.z-p.z))
  local threshold=max(250,6*h.mass*9.81*lever)
  local torque=dot(tx,ty,tz,fx,fy,fz)
  -- A held-open panel may release in either direction, a shut latch only opens.
  if torque>threshold or (h.held and math.abs(torque)>threshold) then
    if h.release(h.part.id) then h.active=true;return true end
  end
  return false
end
-- Pair outputs are retained as authoritative force and target records by GE.
function M.pairForce(a,ga,kindA,b,gb,kindB,dt)
  local awx,awy,awz,arx,ary,arz=geometry(a,ga)
  local bwx,bwy,bwz,brx,bry,brz=geometry(b,gb)
  local ap,bp=a.pos,b.pos
  local pax,pay,paz=ap.x+awx,ap.y+awy,ap.z+awz
  local pbx,pby,pbz=bp.x+bwx,bp.y+bwy,bp.z+bwz
  local pa,pb=V.new(pax,pay,paz),V.new(pbx,pby,pbz)
  local k,damping,limit=M.nativeParameters(ga.strength)
  if k==0 then return V.new(),pa,pb end
  local avx,avy,avz=velocity(a,kindA,awx,awy,awz,arx,ary,arz,ga.hinge)
  local bvx,bvy,bvz=velocity(b,kindB,bwx,bwy,bwz,brx,bry,brz,gb.hinge)
  local vx,vy,vz=bvx-avx,bvy-avy,bvz-avz
  local nx,ny,nz,distance=norm(pbx-pax,pby-pay,pbz-paz)
  if distance==0 then nx,ny,nz=norm(vx,vy,vz) end
  k=progressive(k,distance)
  local inverse=mobility(a,ga,awx,awy,awz,arx,ary,arz,nx,ny,nz)+mobility(b,gb,bwx,bwy,bwz,brx,bry,brz,-nx,-ny,-nz)
  local x,y,z=axialForce(k,damping,limit,nx,ny,nz,distance,vx,vy,vz,inverse,dt)
  local openedA=releaseLatch(ga,awx,awy,awz,x,y,z)
  local openedB=releaseLatch(gb,bwx,bwy,bwz,-x,-y,-z)
  if openedA or openedB then
    inverse=mobility(a,ga,awx,awy,awz,arx,ary,arz,nx,ny,nz)+mobility(b,gb,bwx,bwy,bwz,brx,bry,brz,-nx,-ny,-nz)
    x,y,z=axialForce(k,damping,limit,nx,ny,nz,distance,vx,vy,vz,inverse,dt)
  end
  return V.new(x,y,z),pa,pb
end
local function accumulate(j,x,y,z)
  if not j then return V.new(x,y,z) end
  j.x,j.y,j.z=j.x+x,j.y+y,j.z+z
  return j
end
function M.queuePairImpulse(g,f,dt)
  g.sharedForce=f
  if g.strength==0 then g.sharedImpulse=nil;return end
  g.sharedImpulse=accumulate(g.sharedImpulse,f.x*dt,f.y*dt,f.z*dt)
end
-- The hinge owner queues the corrected parent wrench once; the joint receives
-- only its accepted relative impulse.
local function queueHinge(s,g,fx,fy,fz,dt,wx,wy,wz,rx,ry,rz)
  local jx,jy,jz=fx*dt,fy*dt,fz*dt
  local tx,ty,tz=cross(rx,ry,rz,jx,jy,jz)
  local nx,ny,nz=norm(fx,fy,fz)
  local x,y,z,schur,lx,ly,lz,ax,ay,az=hingeTerms(s,g,wx,wy,wz,rx,ry,rz,nx,ny,nz)
  if x then
    local h=g.hinge
    local delta=h.apply(h.part,dot(x,y,z,jx,jy,jz)/schur)
    jx,jy,jz=jx-lx*delta,jy-ly*delta,jz-lz*delta
    tx,ty,tz=tx-ax*delta,ty-ay*delta,tz-az*delta
  end
  g.articulatedImpulse=accumulate(g.articulatedImpulse,jx,jy,jz)
  g.articulatedTorque=accumulate(g.articulatedTorque,tx,ty,tz)
end
function M.queueHingeImpulse(s,g,f,dt)
  g.articulatedForce=f
  if g.strength==0 or g.nativeReaction==false then
    g.articulatedImpulse,g.articulatedTorque=nil,nil
    return
  end
  if V.lenSq(f)==0 then return end
  queueHinge(s,g,f.x,f.y,f.z,dt,geometry(s,g))
end
function M.hingePull(s,g,dt,kind)
  local k,damping,limit=M.nativeParameters(g.strength)
  if k==0 or g.nativeReaction==false then
    local f=g.articulatedForce
    f.x,f.y,f.z=0,0,0
    g.articulatedImpulse,g.articulatedTorque=nil,nil
    return
  end
  local wx,wy,wz,rx,ry,rz=geometry(s,g)
  local vx,vy,vz=velocity(s,kind,wx,wy,wz,rx,ry,rz,g.hinge)
  local t,p=g.target,s.pos
  local nx,ny,nz,distance=norm(t.x-(p.x+wx),t.y-(p.y+wy),t.z-(p.z+wz))
  if g.nativeReaction then local v=g.nativeVelocity;vx,vy,vz=v.x-vx,v.y-vy,v.z-vz
  else vx,vy,vz=-vx,-vy,-vz;k=progressive(k,distance) end
  if distance==0 then nx,ny,nz=norm(vx,vy,vz) end
  local x,y,z=axialForce(k,damping,limit,nx,ny,nz,distance,vx,vy,vz,mobility(s,g,wx,wy,wz,rx,ry,rz,nx,ny,nz),dt)
  if releaseLatch(g,wx,wy,wz,x,y,z) then
    x,y,z=axialForce(k,damping,limit,nx,ny,nz,distance,vx,vy,vz,mobility(s,g,wx,wy,wz,rx,ry,rz,nx,ny,nz),dt)
  end
  local f=g.articulatedForce
  f.x,f.y,f.z=x,y,z
  if dot(x,y,z,x,y,z)~=0 then queueHinge(s,g,x,y,z,dt,wx,wy,wz,rx,ry,rz) end
end
-- Existing centrally evaluated forces need no velocity or COM sample here.
function M.mountLoad(s,g,kind,dt)
  if g.strength==0 or g.nativeReaction==false then return 0,0,0,0,0,0 end
  local f=g.articulatedForce or g.sharedForce
  local wx,wy,wz,x,y,z
  local h=g.hinge
  if f then
    x,y,z=f.x,f.y,f.z
    if not h then return x,y,z,0,0,0 end
    local p=g.sphere
    wx,wy,wz=offset(s,p[1],p[2],p[3])
  else
    local rx,ry,rz
    wx,wy,wz,rx,ry,rz=geometry(s,g)
    local vx,vy,vz=velocity(s,kind,wx,wy,wz,rx,ry,rz,h)
    x,y,z=force(s,g,wx,wy,wz,rx,ry,rz,vx,vy,vz,dt)
    if not h then return x,y,z,0,0,0 end
  end
  local a,p=h.axis,h.pivot
  local lx,ly,lz=wx-p.x,wy-p.y,wz-p.z
  local tx,ty,tz=cross(a.x,a.y,a.z,lx,ly,lz)
  local projected=dot(x,y,z,tx,ty,tz)
  local t2=dot(tx,ty,tz,tx,ty,tz)
  -- A free swing consumes tangential work; only constrained load tears the mount.
  if freeDirection(h,projected) and t2>1e-8 then
    local scale=projected/t2
    x,y,z=x-tx*scale,y-ty*scale,z-tz*scale
  end
  return x,y,z,cross(lx,ly,lz,x,y,z)
end
local function bodyForce(s,g,dt,kind)
  local wx,wy,wz,rx,ry,rz=geometry(s,g)
  local vx,vy,vz
  if not g.sharedForce and g.strength~=0 then vx,vy,vz=velocity(s,kind,wx,wy,wz,rx,ry,rz) end
  local x,y,z=force(s,g,wx,wy,wz,rx,ry,rz,vx,vy,vz,dt)
  return x,y,z,wx,wy,wz,rx,ry,rz
end
function M.carForceMagnitude(s,g)
  local f=g.articulatedForce or g.sharedForce
  if f then return V.len(f) end
  if g.strength==0 then return 0 end
  local x,y,z=bodyForce(s,g,0,'car')
  return length(x,y,z)
end
local function applyLand(s,g,dt,x,y,z,wx,wy,wz)
  g.force,g.mass=g.sharedForce and V.len(g.sharedForce) or length(x,y,z),s.mass
  local scale=dt/50
  impulseScratch.x,impulseScratch.y,impulseScratch.z=x*scale,y*scale,z*scale
  pointScratch.x,pointScratch.y,pointScratch.z=wx,wy,wz
  core.applyForce(s,impulseScratch,pointScratch,true)
end
local function car(s,g,dt)
  local f=g.articulatedForce
  if f then
    local j,t=g.articulatedImpulse,g.articulatedTorque
    g.articulatedImpulse,g.articulatedTorque=nil,nil
    if j then
      impulseScratch.x,impulseScratch.y,impulseScratch.z=j.x*(1/50),j.y*(1/50),j.z*(1/50)
      core.applyMoveForce(s,impulseScratch)
      local w=s.turnSpeed
      local scale=1/(50*s.turnMass)
      w.x=w.x+t.x*scale;w.y=w.y+t.y*scale;w.z=w.z+t.z*scale
    end
    g.force,g.mass=V.len(f),s.mass
    return f.x,f.y,f.z
  end
  if g.nativeReaction==false then return end
  local x,y,z,wx,wy,wz=bodyForce(s,g,dt,'car')
  applyLand(s,g,dt,x,y,z,wx,wy,wz)
  return x,y,z
end
function M.fragmentGroup(s,group,dt)
  -- Debris has no separate wheel-friction velocity accumulators.
  for _,g in pairs(group.points) do
    if g.nativeReaction~=false then
      local x,y,z,wx,wy,wz=bodyForce(s,g,dt,'fragment')
      applyLand(s,g,dt,x,y,z,wx,wy,wz)
    end
  end
end
local function si(s,g,dt)
  local f=g.articulatedForce
  if f then
    local j,t=g.articulatedImpulse,g.articulatedTorque
    g.articulatedImpulse,g.articulatedTorque=nil,nil
    if j then
      local v,w=s.vel,s.angVel
      v.x=v.x+j.x/s.mass;v.y=v.y+j.y/s.mass;v.z=v.z+j.z/s.mass
      w.x=w.x+t.x/s.turnMass;w.y=w.y+t.y/s.turnMass;w.z=w.z+t.z/s.turnMass
    end
    g.force,g.mass=V.len(f),s.mass
    return f.x,f.y,f.z
  end
  if g.nativeReaction==false then return end
  local x,y,z,_,_,_,rx,ry,rz=bodyForce(s,g,dt,'si')
  g.force,g.mass=g.sharedForce and V.len(g.sharedForce) or length(x,y,z),s.mass
  local jx,jy,jz=x*dt,y*dt,z*dt
  local tx,ty,tz=cross(rx,ry,rz,jx,jy,jz)
  local v,w=s.vel,s.angVel
  local im,it=1/s.mass,1/s.turnMass
  v.x=v.x+jx*im;v.y=v.y+jy*im;v.z=v.z+jz*im
  w.x=w.x+tx*it;w.y=w.y+ty*it;w.z=w.z+tz*it
  return x,y,z
end
-- One net load budget per powered body, consumed by its next physics step.
local function applyGroup(s,group,dt,apply)
  local x,y,z=0,0,0
  for _,g in pairs(group.points) do
    local fx,fy,fz=apply(s,g,dt)
    local f=g.sharedForce
    if f then x=x+f.x;y=y+f.y;z=z+f.z
    elseif g.nativeReaction and fx then x=x+fx;y=y+fy;z=z+fz end
  end
  if x~=0 or y~=0 or z~=0 then
    local load=group.towLoad
    if not load then load={};group.towLoad=load end
    load.x,load.y,load.z,load.tuning=x,y,z,group.tow
    s._envTowLoad=load
  end
end
function M.carGroup(s,group,dt) applyGroup(s,group,dt,car) end
function M.siGroup(s,group,dt) applyGroup(s,group,dt,si) end
return M
end
