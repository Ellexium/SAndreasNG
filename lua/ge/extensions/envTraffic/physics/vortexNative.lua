-- R13 audit kernel, ordinary Vortex path. Native units, no engine dependencies.
-- Caller owns state, contact scheduling, flags and integration eligibility.
local M={}
local abs,min,max,sqrt,asin=math.abs,math.min,math.max,math.sqrt,math.asin
local function clamp(x,a,b) return min(b,max(a,x)) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function addScaled(a,b,k) a.x=a.x+b.x*k; a.y=a.y+b.y*k; a.z=a.z+b.z*k end
local function scale(a,k) a.x=a.x*k; a.y=a.y*k; a.z=a.z*k end
-- Point is relative to COM, in world axes. Angular-only impulses do not alter v.
local function torque(s,x,y,z,dx,dy,dz,k)
  local w=s.omega
  k=k/s.turnMass
  w.x=w.x+(y*dz-z*dy)*k; w.y=w.y+(z*dx-x*dz)*k; w.z=w.z+(x*dy-y*dx)*k
end
-- Ordinary native point velocity, with caller-owned friction accumulators.
local function pointProjection(s,x,y,z,d)
  local w,v,fw,fv=s.omega,s.velocity,s.frictionOmega,s.frictionVelocity
  local wx,wy,wz=w.x+fw.x,w.y+fw.y,w.z+fw.z
  return (v.x+fv.x+wy*z-wz*y)*d.x+(v.y+fv.y+wz*x-wx*z)*d.y+(v.z+fv.z+wx*y-wy*x)*d.z
end
local function impulse(s,x,y,z,d,k)
  addScaled(s.velocity,d,k/s.mass)
  torque(s,x,y,z,d.x,d.y,d.z,k)
end
-- R02: caller passes previous stored state, including prior amplification.
function M.steer(previous,raw,T,amplified)
  local c=clamp(previous+.2*T*(raw/128-previous),-1,1)
  return amplified and c*1.5 or c
end
-- R08/R09 ordinary gravity and inherited drag; one call per eligible pass.
function M.gravityDrag(s,T,k)
  local v=s.velocity
  v.z=v.z-.008*T
  scale(v,(1-k*sqrt(dot(v,v)))^T)
  scale(s.omega,.99)
end
-- R06/R09: actual forward speed is distinct from relative airflow.
function M.propulsion(h,u,forward,airForward)
  if u>0 then
    local p=u*h.thrust
    if airForward>0 then
      local f=h.thrustFallOff
      if f>=0 and f<1 then p=p*max(0,1-.65*(airForward-f)^2)
      elseif f<0 then p=p*max(0,1-3*(airForward+f)^2) end
    end
    return p
  elseif u<0 and forward<.02 then
    return h.thrust*min(0,u-7.76*airForward)
  end
  return 0
end
-- R04/R05: raw line fraction and physical spring fraction are distinct.
function M.normalizeFraction(raw,travel,length)
  local ratio=travel/length
  return (raw-(1-ratio))/ratio
end
-- Contact points relative to world COM, fraction already normalized.
-- All springs precede damping; caller supplies pre-damping relative projection
-- from the native-equivalent contact velocity stage (including moving surface).
function M.springs(s,contacts,T,stiffness,bias,u)
  local k=2*.008*s.mass*stiffness*(1+.25*abs(u))*min(T,3)
  for i=1,4 do
    local c=contacts[i]
    local j=0
    if c.fraction<1 and not c.waterSupport then
      j=k*(i%2==0 and bias or 1-bias)*(1-c.fraction)
      impulse(s,c.x,c.y,c.z,s.up,j)
    end
    c.springImpulse=j
  end
end
function M.damping(s,c,T,k,relativeProjection,doubleRate)
  if c.waterSupport or c.fraction>=.99999 then return end
  local d=c.normal.z>.35 and c.normal or s.up
  -- d here is positive up/normal, native direction is its negative.
  local x,y,z=c.x,c.y,c.z
  local current=-pointProjection(s,x,y,z,d)
  local a=-relativeProjection*clamp(k*min(T,3)*(doubleRate and 2 or 1),-.25,.25)
  if a>0 and current+a>0 then a=max(-current,0)
  elseif a<0 and current+a<0 then a=min(-current,0) end
  local cx=y*d.z-z*d.y; local cy=z*d.x-x*d.z; local cz=x*d.y-y*d.x
  local effective=1/(1/s.mass+(cx*cx+cy*cy+cz*cz)/s.turnMass)
  impulse(s,x,y,z,d,-min(a*effective,.999*abs(c.springImpulse)))
end
-- Host flotation adaptation: four spherical-cap supports, half immersion
-- balances native gravity. Critical heave damping from the cap slope.
function M.waterSupport(s,c,T,damping)
  local f=c.immersion
  -- Gravity has already been applied this tick. Remove that discrete
  -- increment from the damping sample so static flotation balances weight.
  local vertical=(c.V.z+.008*T)*50
  local accel=max(0,40*f-damping*vertical*min(1,2*f))
  impulse(s,c.x,c.y,c.z,c.normal,s.mass*accel*T/10000)
end
-- R04: caller supplies queried water height and existing contact height.
-- Writes only accepted candidates. Query's own upper bound retained here.
function M.waterContact(out,A,B,H,previousZ,upZ,disabled)
  if disabled or upZ<.3 or H> B.z+3 or H<=previousZ or H<=B.z-1 then return false end
  local r
  if H<=B.z then r=.99999 elseif H>A.z then r=0 else r=(A.z-H)/(A.z-B.z) end
  out.fraction=r; out.x=A.x+(B.x-A.x)*r; out.y=A.y+(B.y-A.y)*r; out.z=H
  return true
end
-- R06/R07/R08/R10: ordinary aero subset. Airflow sampled once by caller.
-- Resolved control arguments and transformed COM supplied by caller.
function M.aero(s,h,T,u,steer,roll,pitch,air,lever,comWorld)
  local R,F,U=s.right,s.forward,s.up
  local forward=dot(air,F)
  local p=M.propulsion(h,u,dot(s.velocity,F),forward)
  addScaled(s.velocity,F,.008*T*p)
  local lateral=dot(air,R)
  addScaled(s.velocity,R,-T*h.sideSlip*lateral*abs(lateral))
  local x,y,z=F.x*lever-comWorld.x,F.y*lever-comWorld.y,F.z*lever-comWorld.z
  local pointRight=pointProjection(s,x,y,z,R)
  local q=forward>0 and max(forward,p) or min(forward,p)
  torque(s,F.x*lever,F.y*lever,F.z*lever,R.x,R.y,R.z,s.turnMass*T*(h.yaw*steer*q-h.yawStab*pointRight*abs(pointRight)))
  torque(s,U.x,U.y,U.z,R.x,R.y,R.z,s.turnMass*T*h.roll*forward*roll)
  -- 16DC5C..16DE1C: cross(F, world up), not normalized.
  local sign=R.z>0 and -1 or 1
  local horizonDot=R.x*F.y-R.y*F.x
  if U.z<=0 then horizonDot=-horizonDot end
  torque(s,U.x,U.y,U.z,R.x,R.y,R.z,.5*s.turnMass*T*h.rollStab*(1-horizonDot)*(1-abs(F.z))*sign)
  local pointUp=pointProjection(s,x,y,z,U)
  torque(s,F.x*lever,F.y*lever,F.z*lever,U.x,U.y,U.z,s.turnMass*T*(h.pitch*pitch*forward-h.pitchStab*pointUp*abs(pointUp)))
  local alpha=-asin(clamp(dot(air,U)/max(.01,sqrt(dot(air,air))),-1,1))
  local lift=T*forward^2*(h.formLift+h.attackLift*alpha)
  if lift>.008*T and s.position.z>800 then lift=.008*T*max(0,1-(s.position.z-800)/50) end
  addScaled(s.velocity,U,lift)
  return p,lift,alpha
end
-- 16FA34..170024, ordinary orthonormal basis. Positive nonlinear
-- branches use unit lever angular impulses; equivalent local-axis delta.
local function resistanceAxis(w,base,k,T,speedFactor)
  local retention=base^T
  if k<=0 then return w*retention^speedFactor end
  return w+w*((retention/(1+k*w*w))^T-1)*speedFactor
end
function M.angularResistance(s,h,T)
  local R,F,U,w=s.right,s.forward,s.up,s.omega
  local f=2*sqrt(dot(s.velocity,s.velocity))
  local x=resistanceAxis(dot(w,R),h.turnResX,h.speedResX,T,f)
  local y=resistanceAxis(dot(w,F),h.turnResY,h.speedResY,T,f)
  local z=resistanceAxis(dot(w,U),h.turnResZ,h.speedResZ,T,f)
  w.x=R.x*x+F.x*y+U.x*z; w.y=R.y*x+F.y*y+U.y*z; w.z=R.z*x+F.z*y+U.z*z
end
-- R07 cap tail; caller invokes after unresolved angular resistance stage.
function M.cap(s)
  local v,w=s.velocity,s.omega
  local vv,ww=dot(v,v),dot(w,w)
  if vv>2.25 then scale(v,1.5/sqrt(vv)) end
  if ww>.04 then scale(w,.2/sqrt(ww)) end
end
local function rotate(b,x,y,z)
  local bx,by,bz=b.x,b.y,b.z
  b.x=bx+y*bz-z*by; b.y=by+z*bx-x*bz; b.z=bz+x*by-y*bx
end
-- R10 first-order integration only; host owns subsequent orthogonalization.
function M.integrate(s,T,com)
  addScaled(s.position,s.velocity,T)
  local x,y,z=s.omega.x*T,s.omega.y*T,s.omega.z*T
  rotate(s.right,x,y,z); rotate(s.forward,x,y,z); rotate(s.up,x,y,z)
  local R,F,U=s.right,s.forward,s.up
  local cx=-(R.x*com.x+F.x*com.y+U.x*com.z)
  local cy=-(R.y*com.x+F.y*com.y+U.y*com.z)
  local cz=-(R.z*com.x+F.z*com.y+U.z*com.z)
  s.position.x=s.position.x+y*cz-z*cy
  s.position.y=s.position.y+z*cx-x*cz
  s.position.z=s.position.z+x*cy-y*cx
end
-- R04: local support height, not world water elevation. Caller resolves snap gate.
function M.supportHeight(old,raw,travel,length,nodeZ,upper,snapDown)
  local target=nodeZ+upper-max(M.normalizeFraction(raw,travel,length),0)*travel
  if snapDown and target<=old then return target end
  return old+.75*(target-old)
end
-- R03/R04: persistent visual matrix coefficients, no geometry allocation.
function M.skirt(out,T,lateral,forward,A,B,C,D,width,length,modelZ,height)
  local w=.9^T
  out.upX=clamp(2*lateral,-.3,.3); out.upY=clamp(2*forward,-.3,.3)
  out.forwardZ=w*out.forwardZ+(1-w)*clamp(((A-B)+(C-D))/(2*length),-.1,.1)
  out.rightZ=w*out.rightZ+(1-w)*clamp(((C-A)+(D-B))/(2*width),-.1,.1)
  out.upZ=w*out.upZ+(1-w)*min(1.3,1-((A+B+C+D)/4-modelZ)/(.5*height))
end
function M.vane(steer) return .6981317400932312*steer end
-- R14-R16: ordinary type-4 contact response, mode byte zero.
-- Caller supplies resolved grip before T, sampled relative velocity, origin
-- lever P, transformed COM, native status gate and explicit scratch owner.
function M.contactTimers(contacts,T)
  local n=0
  for i=1,4 do
    local c=contacts[i]
    c.timer=c.fraction<1 and 4 or max(0,c.timer-T)
    if c.timer>0 then n=n+1 end
  end
  return n
end
function M.resetContactStates(contacts)
  for i=1,4 do contacts[i].responseState=0 end
end
-- Status-zero surface grip branch only; base and finalScale are resolved
-- caller f29/f20, not invented defaults. Surface module supplied explicitly.
function M.contactGrip(surface,id,wetness,base,finalScale,fraction,stiffness,pairBias,categoryMultiplier)
  return base*surface.adhesion(60,id)*surface.wetFactor(id,wetness)*min(2,4*(1-fraction)*stiffness*pairBias)*categoryMultiplier*finalScale
end
function M.contactResponse(s,c,T,N,index,F,R,V,P,com,drive,brake,grip,loss,antiDive,control,statusGate,scratch)
  local vf=dot(F,V)
  local braking=brake~=0
  local driving=not braking and drive~=0
  local G=grip*T
  local modifier=statusGate and (1-.2*abs(control)) or 1
  if c.responseState~=0 then
    scratch.priorState=true
    G=G*loss
    if c.responseState==1 then G=G*modifier end
  end
  c.responseState=0
  local r=-dot(R,V)/N
  local f=0
  if driving then
    f=drive; r=clamp(r,-G,G)
  elseif vf~=0 then
    f=-vf/N
    -- Ordinary type 4 coast replacement is zero; brake already zero.
    if brake<=G then f=clamp(f,-brake,brake)
    elseif abs(vf)>.005 then c.responseState=3 end
  end
  local length2=f*f+r*r
  if length2>G*G then
    if c.responseState~=3 then
      local threshold=.3
      if vf>.15 and (index==1 or index==3) then threshold=threshold*2 end
      c.responseState=driving and abs(f)>threshold*G and 1 or 2
    end
    local k=1
    if not scratch.priorState then
      k=loss
      if c.responseState==1 then k=k*modifier end
    end
    k=k*G/sqrt(length2); f=f*k; r=r*k
  end
  if f==0 and r==0 then return end
  local lx,ly,lz=f*F.x+r*R.x,f*F.y+r*R.y,f*F.z+r*R.z
  local v=s.velocity
  v.x=v.x+lx; v.y=v.y+ly; v.z=v.z+lz
  local af=f
  if antiDive>0 then
    if braking then af=f*(1-antiDive)
    elseif driving then af=f*(1-.5*antiDive) end
  end
  local ax,ay,az=af*F.x+r*R.x,af*F.y+r*R.y,af*F.z+r*R.z
  local a2=ax*ax+ay*ay+az*az
  if a2==0 then return end -- zero angular correction has zero impulse
  local cx,cy,cz=P.y*az-P.z*ay,P.z*ax-P.x*az,P.x*ay-P.y*ax
  local effective=1/(1/s.mass+(cx*cx+cy*cy+cz*cz)/(a2*s.turnMass))
  torque(s,P.x-com.x,P.y-com.y,P.z-com.z,ax,ay,az,effective)
end
return M
