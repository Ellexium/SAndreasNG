-- Traffic Debug owns these visuals. All contact data comes from the GE wheel solver.
local M={}
local sin,cos,pi=math.sin,math.cos,math.pi
local STEPS=12
local ringCos,ringSin={},{}
for i=0,STEPS do
  local t=i*2*pi/STEPS
  ringCos[i],ringSin[i]=cos(t),sin(t)
end
local function world(p,r,f,u,x,y,z)
  return vec3(p.x+r.x*x+f.x*y+u.x*z,
    p.y+r.y*x+f.y*y+u.y*z,
    p.z+r.z*x+f.z*y+u.z*z)
end
local function point(center,r,f,u,ax,ay,fx,fy,radius,half,i,side)
  local radial=radius*ringCos[i]
  local across=ax*half*side+fx*radial
  local fore=ay*half*side+fy*radial
  local vertical=radius*ringSin[i]
  return vec3(center.x+r.x*across+f.x*fore+u.x*vertical,
    center.y+r.y*across+f.y*fore+u.y*vertical,
    center.z+r.z*across+f.z*fore+u.z*vertical)
end
local function cylinder(draw,center,r,f,u,ax,ay,fx,fy,radius,half,color,width)
  for j=0,STEPS-1 do
    local k=j+1
    draw:drawLine(point(center,r,f,u,ax,ay,fx,fy,radius,half,j,-1),
      point(center,r,f,u,ax,ay,fx,fy,radius,half,k,-1),color,width)
    draw:drawLine(point(center,r,f,u,ax,ay,fx,fy,radius,half,j,1),
      point(center,r,f,u,ax,ay,fx,fy,radius,half,k,1),color,width)
    if j%3==0 then
      draw:drawLine(point(center,r,f,u,ax,ay,fx,fy,radius,half,j,-1),
        point(center,r,f,u,ax,ay,fx,fy,radius,half,j,1),color,width)
    end
  end
end
function M.draw(car,draw,colorFixed,colorSteering,colorAmbiguous,colorSuspension,colorRay,colorContact)
  local def,s=car.vehicleDef,car.state
  local gear=def and def.aircraftGearSteering
  if not gear or #gear.wheels==0 then return end
  local yaw=math.max(-1,math.min(1,car._debugAircraftYaw))
  local lock=math.max(8,math.min(48,car._debugSteeringLock))
  -- Manual airplanes expose the *actual* solver-steering angle, after the
  -- GTA steering slew, squared response and speed limiter. The raw input
  -- remains a fallback for aircraft debug sources without a solver angle.
  local solverAngle=car._debugSolverSteerAngle
  -- Debug cylinders use the same HALF-angle as the DAE aircraft wheels.
  -- This is visual only; physics and its steering input stay unchanged.
  local theta=(solverAngle~=nil and solverAngle or yaw*lock*pi/180)*0.5
  local p,r,f,u=s.pos,s.right,s.forward,s.up
  local hasSelection=gear.reason=='nose gear' or gear.reason=='tail gear'
  local contacts=car._debugWheelContacts
  for i=1,#gear.wheels do
    local w=gear.wheels[i]
    local selected=gear.selected[i]
    local ax,ay,fx,fy=1,0,0,1
    if selected then
      local signedTheta=theta*(solverAngle~=nil and (gear.signs[w.slot] or gear.sign) or gear.sign)
      local cs,ss=cos(signedTheta),sin(signedTheta)
      ax,ay,fx,fy=cs,-ss,ss,cs
    end
    local radius=math.max(.07,math.min(2.4,w.radius))
    local half=math.max(.035,math.min(.32,radius*.34))
    local col=selected and colorSteering or (hasSelection and colorFixed or colorAmbiguous)
    local anchor=world(p,r,f,u,w.x,w.y,w.z)
    cylinder(draw,anchor,r,f,u,ax,ay,fx,fy,radius,half,col,2)
    draw:drawLine(anchor,
      world(p,r,f,u,w.x+fx*radius*1.45,w.y+fy*radius*1.45,w.z),col,3)
    local c=contacts and w.slot<=4 and contacts[w.slot]
    if c and c.start and c.finish then
      draw:drawLine(vec3(c.start.x,c.start.y,c.start.z),
        vec3(c.finish.x,c.finish.y,c.finish.z),colorRay,2)
      local center
      if c.hit and c.wheelCenter then
        center=vec3(c.wheelCenter.x,c.wheelCenter.y,c.wheelCenter.z)
      elseif c.hit then
        local n=c.normal
        center=vec3(c.point.x+n.x*radius,c.point.y+n.y*radius,c.point.z+n.z*radius)
      else
        center=vec3(c.finish.x+u.x*radius,c.finish.y+u.y*radius,c.finish.z+u.z*radius)
      end
      cylinder(draw,center,r,f,u,ax,ay,fx,fy,radius,half,colorSuspension,2)
      draw:drawLine(anchor,center,colorContact,2)
      if c.hit then
        local hit=vec3(c.point.x,c.point.y,c.point.z)
        local e=math.max(.04,radius*.25)
        draw:drawLine(vec3(hit.x-e,hit.y,hit.z),vec3(hit.x+e,hit.y,hit.z),colorContact,3)
        draw:drawLine(vec3(hit.x,hit.y-e,hit.z),vec3(hit.x,hit.y+e,hit.z),colorContact,3)
      end
      if draw.drawText then
        local text
        if c.hit then
          local n=c.normal
          local gap=(anchor.x-c.point.x)*n.x+(anchor.y-c.point.y)*n.y+
            (anchor.z-c.point.z)*n.z-radius
          local tireGap=(center.x-c.point.x)*n.x+(center.y-c.point.y)*n.y+
            (center.z-c.point.z)*n.z-radius
          text=string.format('W%d  t %.3f  spring %.3f  anchor %+.3fm  tire %+.3fm',
            w.slot,c.compression,1-c.compression,gap,tireGap)
        else
          text=string.format('W%d  NO CONTACT',w.slot)
        end
        draw:drawText(vec3(center.x,center.y,center.z+radius*.65),text,colorSuspension)
      end
    end
  end
end
return M
