-- An independent, single-degree-of-freedom plate pendulum.
-- Motion belongs to the existing 30 Hz manual-car physics tick. Only the
-- renderer consumes angle; lights consume the separate rigid plate transform.
local tuning=require('envTraffic/config/licensePlateSwingSettings')
local M={}
local sin,cos,abs,sqrt=math.sin,math.cos,math.abs,math.sqrt
local min,max=math.min,math.max
local AIR_DENSITY=1.225
local RAD=math.pi/180
local SUBSTEPS=4

local function rigidBasis(record,frame)
  local r=record.cosmeticRigidTransform
  if not r then return frame.x,frame.y,frame.z end
  local x,y,z=frame.x,frame.y,frame.z
  local axes=record.pendulumAxes
  if not axes then
    axes={{},{},{}}
    record.pendulumAxes=axes
  end
  for i=1,3 do
    local a=i==1 and r.x or (i==2 and r.y or r.z)
    local out=axes[i]
    out.x=x.x*a[1]+y.x*a[2]+z.x*a[3]
    out.y=x.y*a[1]+y.y*a[2]+z.y*a[3]
    out.z=x.z*a[1]+y.z*a[2]+z.z*a[3]
  end
  return axes[1],axes[2],axes[3]
end

local function anchor(record,frame,rx,ry,rz)
  local top=record.localPlateTop
  local s=record.adjustment.scale
  local t=record.cosmeticRigidTransform
  local bias=t and t.bias
  local fx,fy,fz=frame.x,frame.y,frame.z
  local ox=frame.origin.x+(bias and fx.x*bias[1]+fy.x*bias[2]+fz.x*bias[3] or 0)
  local oy=frame.origin.y+(bias and fx.y*bias[1]+fy.y*bias[2]+fz.y*bias[3] or 0)
  local oz=frame.origin.z+(bias and fx.z*bias[1]+fy.z*bias[2]+fz.z*bias[3] or 0)
  local hx,hy,hz=top[1]*s[1],top[2]*s[2],top[3]*s[3]
  return ox+rx.x*hx+ry.x*hy+rz.x*hz,
    oy+rx.y*hx+ry.y*hy+rz.y*hz,
    oz+rx.z*hx+ry.z*hy+rz.z*hz
end

local function stepPlate(record,state,dt,cfg)
  local frame=record.attachmentFrame
  if not frame then return end
  local rx,ry,rz=rigidBasis(record,frame)
  local px,py,pz=anchor(record,frame,rx,ry,rz)
  local p=record.pendulum
  if not p then
    p={angle=0,omega=0}
    record.pendulum=p
  end
  local v=state.moveSpeed
  local w=state.turnSpeed
  local vx,vy,vz=v.x*50,v.y*50,v.z*50
  local wx,wy,wz=w.x*50,w.y*50,w.z*50
  local dx,dy,dz=px-state.pos.x,py-state.pos.y,pz-state.pos.z
  vx=vx+wy*dz-wz*dy
  vy=vy+wz*dx-wx*dz
  vz=vz+wx*dy-wy*dx

  if p.revision~=record.plateRigidRevision or not p.vx or
     (p.px and ((px-p.px)^2+(py-p.py)^2+(pz-p.pz)^2)>9) then
    p.vx,p.vy,p.vz=vx,vy,vz
    p.revision=record.plateRigidRevision
  end
  local accelX=(vx-p.vx)/dt*cfg.pivotAcceleration
  local accelY=(vy-p.vy)/dt*cfg.pivotAcceleration
  local accelZ=(vz-p.vz)/dt*cfg.pivotAcceleration
  p.vx,p.vy,p.vz=vx,vy,vz
  p.px,p.py,p.pz=px,py,pz
  local mag=sqrt(accelX*accelX+accelY*accelY+accelZ*accelZ)
  if mag>50 then
    local k=50/mag
    accelX,accelY,accelZ=accelX*k,accelY*k,accelZ*k
  end
  local sideY= -9.81*ry.z-(ry.x*accelX+ry.y*accelY+ry.z*accelZ)
  local sideZ= -9.81*rz.z-(rz.x*accelX+rz.y*accelY+rz.z*accelZ)
  local length=record.plateHeight*record.adjustment.scale[3]
  if length<=0.005 then return end
  local arm=length*0.5
  local mass=cfg.mass
  local inertia=(mass*length*length/3)*cfg.inertia
  local dragHalf=0.5*AIR_DENSITY*cfg.aerodynamicDrag*cfg.windExposure*
    record.plateWidth*record.adjustment.scale[1]*length
  local h=dt/SUBSTEPS
  local angle,omega=p.angle,p.omega
  local limit=cfg.maxAngle*RAD
  for _=1,SUBSTEPS do
    local sn,cs=sin(angle),cos(angle)
    local airNormal=-(vx*(ry.x*cs+rz.x*sn)+
      vy*(ry.y*cs+rz.y*sn)+vz*(ry.z*cs+rz.z*sn)+omega*arm)
    local windTorque=dragHalf*airNormal*abs(airNormal)*arm
    local gravTorque=mass*arm*(sn*sideZ+cs*sideY)
    local hingeTorque= -cfg.damping*omega
    local applied=gravTorque+windTorque+hingeTorque
    if abs(omega)>0.002 then
      applied=applied-cfg.friction*(omega>0 and 1 or -1)
    elseif abs(applied)<=cfg.friction then
      applied=0
      omega=0
    end
    omega=max(-cfg.maxSpeed,min(cfg.maxSpeed,omega+applied/inertia*h))
    angle=angle+omega*h
    if angle>limit then angle=limit;omega=min(0,omega)*0.18
    elseif angle< -limit then angle=-limit;omega=max(0,omega)*0.18 end
  end
  if abs(angle)<0.008 and abs(omega)<0.02 and
    abs(vx)+abs(vy)+abs(vz)<0.3 then
    angle,omega=0,0
  end
  p.angle,p.omega=angle,omega
end

function M.step(car,state,dt)
  if not car then return end
  local all=car._nativePlateShapes
  if not all then return end
  local settings=tuning.get()
  for _,record in ipairs(all) do
    local a=record.adjustment
    if a and a.swing and not a.hidden and not record.detached then
      stepPlate(record,state,dt,settings[record.side])
    elseif record.pendulum then
      record.pendulum=nil
    end
  end
end
function M.needsAdvance(car)
  local all=car and car._nativePlateShapes
  if not all then return false end
  for _,record in ipairs(all) do
    local p=record.pendulum
    local a=record.adjustment
    if a and a.swing and not a.hidden and not record.detached and record.attachmentFrame and
      (not p or abs(p.angle)>0.008 or abs(p.omega)>0.02) then return true end
  end
  return false
end
return M
