-- Port of GTA SA CBouncingPanel::ProcessPanel's recovered integration.
-- Original: gta-reversed/source/game_sa/BouncingPanel.cpp / BouncingPanel.h.
-- Frame axis 0 is used for transverse front/rear bumper wobble.
-- The RenderWare matrix edit is represented by two small rotations of the
-- existing dummy-pivoted ProceduralMesh; native damage/detachment remain owners.
local M={}
local abs,min,max,sqrt,pow=math.abs,math.min,math.max,math.sqrt,math.pow
local function clamp(v,a,b) return max(a,min(b,v)) end
local BOUNCE_VEL_CHANGE_LIMIT=0.1
local BOUNCE_SPRING_RETURN_MULT=0.1
local BOUNCE_SPRING_DAMP_MULT=0.95
local BOUNCE_HANGING_RETURN_MULT=0.02
local BOUNCE_HANGING_DAMP_MULT=0.98
local function bumper(id)
  local n=tostring(id or ''):lower()
  return n:find('bump_front',1,true)==1 or n:find('bump_rear',1,true)==1
    or n:find('bumper',1,true)~=nil
end
local function xyz(v)
  if type(v)~='table' then return 0,0,0 end
  return v.x or v[1] or 0,v.y or v[2] or 0,v.z or v[3] or 0
end
local function dot(v,a)
  local x,y,z=xyz(v)
  return x*(a.x or 0)+y*(a.y or 0)+z*(a.z or 0)
end
function M.prepare(renderer)
  local prepared={}
  for id,part in pairs(renderer.parts) do
    if bumper(id) then
      prepared[id]={id=id,axis='z',bounceAxis=0,direction=1,angle=0,omega=0,tilt=0,
        rotation={x=0,y=0,z=0},velocity={x=0,y=0,z=0},
        angleLimit=.105,limit=.105,minAngle=-.105,pivot=part.pivot,
        lastX=0,lastY=0,lastZ=0,hasPrevious=false}
    end
  end
  renderer.preparedBounce=prepared
end
local function start(renderer,car,id,impulse,forced)
  if not renderer or not car or not bumper(id) or not renderer.parts[id]
      or (renderer.detached or {})[id] then return false end
  if renderer.bouncing[id] then return forced==true end
  local p=renderer.preparedBounce and renderer.preparedBounce[id]
  if not p then return false end
  -- Exactly one 50:50 decision for naturally damaged bumpers. Test button
  -- forces an active spring, without another random draw or mesh creation.
  if not forced and math.random()>=0.5 then return false end
  local amount=clamp((tonumber(impulse) or 450)/1100,0.3,2.0)
  local sign=id:lower():find('rear',1,true) and -1 or 1
  local kick=amount*0.018*sign
  p.angle,p.omega,p.tilt=0,0,0
  p.rotation.x,p.rotation.y,p.rotation.z=0,0,0
  p.velocity.x,p.velocity.y,p.velocity.z=0,kick*.65,kick
  p.hasPrevious=false
  renderer.bouncing[id]=p
  return true
end
M.start=start
function M.force(renderer,car,id,impulse)
  return start(renderer,car,id,impulse,true)
end
-- GTA ProcessPanel operates on 50 fps time units, not seconds. The
-- point-velocity term is built from the available EnvTraffic chassis pose;
-- Rockstar's moveForce/turnForce integrator values are unavailable here, so
-- the previous point velocity is subtracted to isolate changes in movement.
local function motionAtPivot(p,state)
  local v,t=state.moveSpeed,state.turnSpeed
  local x,y,z=xyz(p.pivot)
  local vx,vy,vz=-dot(v,state.right),-dot(v,state.forward),dot(v,state.up)
  local wx,wy,wz=-dot(t,state.right),-dot(t,state.forward),dot(t,state.up)
  return vx+wy*z-wz*y,vy+wz*x-wx*z,vz+wx*y-wy*x
end
-- Shared axis-0 panel integration, with native point velocity and timestep.
function M.integrate(p,x,y,z,step)
  local dy,dz=0,0
  if p.hasPrevious then dy,dz=y-p.lastY,z-p.lastZ end
  p.lastX,p.lastY,p.lastZ,p.hasPrevious=x,y,z,true
  local rot,vel=p.rotation,p.velocity
  -- CBouncingPanel axis 0: m_vecPos.y += GetAngleChange(v.z);
  -- m_vecPos.z += GetAngleChange(v.y).
  vel.y=vel.y+clamp(dz,-BOUNCE_VEL_CHANGE_LIMIT,BOUNCE_VEL_CHANGE_LIMIT)*p.angleLimit
  vel.z=vel.z+clamp(dy,-BOUNCE_VEL_CHANGE_LIMIT,BOUNCE_VEL_CHANGE_LIMIT)*p.angleLimit
  local rtn=BOUNCE_SPRING_RETURN_MULT
  local damp=BOUNCE_SPRING_DAMP_MULT
  -- Original recovered order: restore velocity, damp by pow(mult,step),
  -- integrate m_vecRotation by timestep. No custom spring acceleration.
  vel.y=(vel.y-rtn*rot.y*step)*pow(damp,step)
  vel.z=(vel.z-rtn*rot.z*step)*pow(damp,step)
  rot.y=rot.y+vel.y*step
  rot.z=rot.z+vel.z*step
  -- GTA writes these two rotation components into the frame's right axis.
  -- Small rigid rotations preserve an orthogonal ProceduralMesh transform.
  p.angle=rot.z
  p.tilt=rot.y
  p.omega=vel.z*50
end
function M.newPanel(pivot,angleLimit)
  return {pivot=pivot,angle=0,omega=0,tilt=0,angleLimit=angleLimit,
    rotation={x=0,y=0,z=0},velocity={x=0,y=0,z=0},
    lastX=0,lastY=0,lastZ=0,hasPrevious=false}
end
function M.resetPanel(p)
  p.angle,p.omega,p.tilt=0,0,0
  p.rotation.x,p.rotation.y,p.rotation.z=0,0,0
  p.velocity.x,p.velocity.y,p.velocity.z=0,0,0
  p.hasPrevious=false
end
local function project(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
function M.stepPanel(p,state,dt)
  local v,w=state.vel,state.angVel
  local r,f,u=state.right,state.forward,state.up
  local vx,vy,vz=-project(v,r),-project(v,f),project(v,u)
  local wx,wy,wz=-project(w,r),-project(w,f),project(w,u)
  local x,y,z=p.pivot.x,p.pivot.y,p.pivot.z
  local px=(vx+wy*z-wz*y)*.02
  local step=dt*50
  local dx=p.hasPrevious and px-p.lastX or 0
  -- Lateral acceleration excites the existing roll spring, without a second oscillator.
  p.velocity.y=p.velocity.y+clamp(dx,-BOUNCE_VEL_CHANGE_LIMIT,BOUNCE_VEL_CHANGE_LIMIT)*p.angleLimit
  M.integrate(p,px,(vy+wz*x-wx*z)*.02,(vz+wx*y-wy*x)*.02,step)
end
function M.step(renderer,state,dt)
  if not renderer or not renderer.bouncing or not next(renderer.bouncing) or not state then return end
  local step=clamp(tonumber(dt) or 0,0,0.05)*50
  if step<=0 then return end
  for id,p in pairs(renderer.bouncing) do
    if not renderer.parts[id] or (renderer.detached or {})[id] then
      renderer.bouncing[id]=nil
    else
      local x,y,z=motionAtPivot(p,state)
      M.integrate(p,x,y,z,step)
    end
  end
end
function M.stop(renderer,id)
  if renderer and renderer.bouncing then renderer.bouncing[id]=nil end
end
function M.clear(renderer)
  if renderer then for id in pairs(renderer.bouncing) do renderer.bouncing[id]=nil end end
end
return M
