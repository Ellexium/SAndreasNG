-- Standalone VTOL reconstruction, HYDRA-001 R23 experimental integration.
-- TODO: generalize VTOL into an airplane type rather than Hydra-specific routing.
-- Hunter-derived flight coefficients are embedded, not loaded from another vehicle.
-- SI boundary; native calculations use the recovered 50 Hz convention.
local M = {}
local abs, sqrt, sin, cos = math.abs, math.sqrt, math.sin, math.cos
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
local POSITION_MAX, ANGLE_PER_POSITION = 5000, 1.5707963705062866/5000
local NATIVE_HZ, PROPULSION_SCALE = 50, 0.00800000037997961
local H = {thrust=0.55, falloff=0.5, yaw=-0.0005, yawStab=0.005,
    sideSlip=0.01, roll=0.001, pitch=0.001, formLift=0.5, attackLift=0.001,
    moveRes=0.9985, turnResX=0.992, turnResY=0.992,
    turnResZ=0.992, speedResX=2, speedResY=2, speedResZ=7}
-- Input is normalized to [-128,128] by the host; fractional position avoids high-rate truncation.
function M.advance(position,input,dt)
    if abs(input)<=10 then return position end
    return clamp(position+input*25*NATIVE_HZ*dt/128,0,POSITION_MAX)
end
function M.angle(position) return position*ANGLE_PER_POSITION end
function M.direction(position,f,u)
    local a=M.angle(position)
    local c,n=cos(a),sin(a)
    return f.x*c+u.x*n,f.y*c+u.y*n,f.z*c+u.z*n
end
-- Host uses its own engine lifecycle; the recovered vector threshold selects flight law.
function M.isVertical(position) return position>=3000 end
function M.initialPosition() return POSITION_MAX end
-- R16-R22: gravity and shared resistance precede flight impulses.
-- Returns complete SI increments; host owns pose integration.
-- Nominal 50 Hz resistance adapted to the host timestep, not exact variable-T parity.
local function correction(value,ret,res,T,speedScale)
    return value*((ret/(1+res*value*value))^T-1)*speedScale
end
function M.step(s,position,dt,pitch,roll,yaw,throttle,power,out)
    local T=dt*NATIVE_HZ
    local r,f,u=s.right,s.forward,s.up
    local v=s.vel
    local x,y,z=v.x/NATIVE_HZ,v.y/NATIVE_HZ,v.z/NATIVE_HZ-PROPULSION_SCALE*T
    -- R19: Hydra general drag, not the substituted Hunter flying record.
    local shared=math.max(0,1-0.01*sqrt(x*x+y*y+z*z))^T
    x,y,z=x*shared,y*shared,z*shared
    local retention=H.moveRes^T
    x,y,z=x*retention,y*retention,z*retention
    local dx,dy,dz=M.direction(position,f,u)
    local q=x*dx+y*dy+z*dz
    if q>0 then q=q*2 end
    local p=(0.45+H.thrust*throttle-H.falloff*q)*PROPULSION_SCALE*T*power
    local side=-(x*r.x+y*r.y+z*r.z)
    local l=H.sideSlip*side*abs(side)*T
    x,y,z=x+dx*p+r.x*l,y+dy*p+r.y*l,z+dz*p+r.z*l+(0.5-z)*PROPULSION_SCALE*T*power
    local speed=sqrt(x*x+y*y+z*z)
    local speedScale=1+speed
    if speed>1.5 then
        local k=1.5/speed
        x,y,z=x*k,y*k,z*k
    end
    out.dvx=x*NATIVE_HZ-v.x
    out.dvy=y*NATIVE_HZ-v.y
    out.dvz=z*NATIVE_HZ-v.z
    local ar=pitch*H.pitch*T
    local af=-roll*H.roll*T
    local au=(2*yaw*H.yaw+H.yawStab*side*abs(side))*T
    -- R15: signed correction remains active past 90 degrees.
    local rz,fz
    if u.z>0 then
        rz,fz=clamp(r.z,-H.formLift,H.formLift),clamp(f.z,-H.formLift,H.formLift)
    else
        rz=r.z<0 and -H.formLift or H.formLift
        fz=f.z<0 and -H.formLift or H.formLift
    end
    ar=ar-H.attackLift*T*fz
    af=af+H.attackLift*T*rz
    local omega=s.angVel
    local angularRetention=0.99^T/NATIVE_HZ
    -- R20: sample after control and attitude impulses.
    local wr=dot(omega,r)*angularRetention+ar
    local wf=dot(omega,f)*angularRetention+af
    local wu=dot(omega,u)*angularRetention+au
    wr=wr+correction(wr,H.turnResX,H.speedResX,T,speedScale)
    wf=wf+correction(wf,H.turnResY,H.speedResY,T,speedScale)
    wu=wu+correction(wu,H.turnResZ,H.speedResZ,T,speedScale)
    local angularSpeed=sqrt(wr*wr+wf*wf+wu*wu)
    if angularSpeed>0.2 then
        local k=0.2/angularSpeed
        wr,wf,wu=wr*k,wf*k,wu*k
    end
    out.dwx=(r.x*wr+f.x*wf+u.x*wu)*NATIVE_HZ-omega.x
    out.dwy=(r.y*wr+f.y*wf+u.y*wu)*NATIVE_HZ-omega.y
    out.dwz=(r.z*wr+f.z*wf+u.z*wu)*NATIVE_HZ-omega.z
    return out
end
return M
