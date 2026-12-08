-- V522: brief directional momentum retention during car water entry.
-- V481: shared car buoyancy response. Both GE and VLua use this exact solver.
local M={}
local min,max=math.min,math.max
local function clamp(v,a,b) return max(a,min(b,v)) end
local function finite(v) return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge end
local points={{-1,-1,1},{1,-1,1},{-1,1,1},{1,1,1},{0,0,2}}
function M.apply(state,vehicle,gtaDt,querySurface,forces)
  if not (state and vehicle and state.pos and state.right and state.forward and state.up and state.handling) then return end
  local halfWidth=tonumber(vehicle.halfWidth)
  local front=tonumber(vehicle.frontExtent)
  local rear=tonumber(vehicle.rearExtent)
  local bottom=tonumber(vehicle.chassisBottomExtent or vehicle.halfHeight)
  local top=tonumber(vehicle.chassisTopExtent or vehicle.halfHeight)
  if not (halfWidth and front and rear and bottom and top) or halfWidth<=0 or front<=0 or rear<=0 or bottom<0 or top<=0 then return end
  local height=bottom+top
  if height<=0.05 then return end
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local weightSum,submergedSum,xSum,ySum,zSum=0,0,0,0,0
  local n=0
  for i=1,#points do
    local sample=points[i]
    local lx=sample[1]*halfWidth*0.85
    local ly=sample[2]<0 and -rear*0.85 or front*0.85
    if sample[2]==0 then ly=0 end
    local lz=-bottom
    local wx=p.x+r.x*lx+f.x*ly+u.x*lz
    local wy=p.y+r.y*lx+f.y*ly+u.y*lz
    local wz=p.z+r.z*lx+f.z*ly+u.z*lz
    local roofX,roofY,roofZ=wx+u.x*height,wy+u.y*height,wz+u.z*height
    -- Terra reports submerged evidence at the query location. Always probe
    -- the *world-lowest* end, including when the car has rolled onto its roof.
    -- The old code only probed the authored underside, dropping/adding lift
    -- discontinuously whenever that side was above the waterline.
    local lowX,lowY,lowZ,highZ
    if wz<=roofZ then
      lowX,lowY,lowZ,highZ=wx,wy,wz,roofZ
    else
      lowX,lowY,lowZ,highZ=roofX,roofY,roofZ,wz
    end
    local surface=querySurface and querySurface(lowX,lowY,lowZ,i)
    if surface then
      -- A near-horizontal column has almost zero world height. A finite
      -- vertical extent avoids division spikes as the car rolls through 90deg.
      local fraction=clamp((surface-lowZ)/max(highZ-lowZ,0.15),0,1)
      if fraction>0 then
        local w=sample[3]*fraction
        local submergedCenterZ=lowZ+fraction*(highZ-lowZ)*0.5
        weightSum=weightSum+w
        -- Each column's submerged centroid is half its wet segment.
        -- Inversion must not keep the authored underside as the lift point.
        xSum=xSum+lowX*w
        ySum=ySum+lowY*w
        zSum=zSum+submergedCenterZ*w
      end
    end
    n=n+sample[3]
  end
  local immersed=weightSum/max(n,1)
  local previousImmersion=state._envWaterImmersion or 0
  state._envWaterImmersion=immersed
  local dt=clamp(tonumber(gtaDt) or 50/30,0,3)
  local elapsed=dt/50
  if immersed<=0 then
    state._envWaterEntryAge=0
  elseif previousImmersion<=.015 then
    state._envWaterEntryAge=0
  else
    state._envWaterEntryAge=min(10,(state._envWaterEntryAge or 0)+elapsed)
  end
  -- Convert SA ticks (50 per second) to seconds. Passenger cars lose their
  -- effective flotation after sustained water exposure. This is an explicit
  -- approximation of flooding, NOT a recovered stock GTA SA flood timer.
  -- Accumulate only when substantially immersed, avoiding rain/shallow fords.
  local wetSeconds=state._envWaterFloodSeconds or 0
  if immersed>=0.35 then
    wetSeconds=min(30,wetSeconds+dt/50)
  elseif immersed<=0.15 then
    wetSeconds=max(0,wetSeconds-dt/100)
  end
  state._envWaterFloodSeconds=wetSeconds
  local flooding=clamp((wetSeconds-2.5)/4.5,0,1)
  state._envWaterFloodFraction=flooding
  if weightSum<=0 then return end
  local h=state.handling
  -- Handling data conversion already records mass*0.8/percentSubmerged.
  -- 125 * buoyancyConstant / mass == 100 / percentSubmerged.
  local coefficient=125*(h.buoyancyConstant or 0)/max(state.mass,1)
  coefficient=clamp(coefficient,0,10)
  if coefficient<=0 then return end
  -- Once flooded, cap maximum full-immersion lift to 55% of gravity.
  -- Therefore even a high-buoyancy car eventually descends rather than
  -- reaching a permanent upside-down floating equilibrium.
  local floodedCoefficient=min(coefficient,0.55)
  local effectiveCoefficient=coefficient+(floodedCoefficient-coefficient)*flooding
  state._envWaterEffectiveBuoyancy=effectiveCoefficient
  -- The existing land solver uses 0.008 gravity per GTA time-step.
  local lift=state.mass*0.008*dt*immersed*effectiveCoefficient
  local force={x=0,y=0,z=lift}
  -- Smoothly apply the resultant at the weighted submerged center.
  local point={x=xSum/weightSum-p.x,y=ySum/weightSum-p.y,z=zSum/weightSum-p.z}
  forces.applyMoveForce(state,force)
  -- Clamp only the angular *increment* from buoyancy, not existing impacts
  -- or authored controls. Five discrete cells otherwise generate sharp
  -- torque jumps as submerged coverage shifts between cells.
  local t=state.turnSpeed
  local oldX,oldY,oldZ=t.x,t.y,t.z
  forces.applyTurnForce(state,force,point)
  local dx,dy,dz=t.x-oldX,t.y-oldY,t.z-oldZ
  local deltaLength=math.sqrt(dx*dx+dy*dy+dz*dz)
  local maxDelta=0.00035*dt
  if deltaLength>maxDelta then
    local ratio=maxDelta/deltaLength
    t.x,t.y,t.z=oldX+dx*ratio,oldY+dy*ratio,oldZ+dz*ratio
  end
  -- Water damps rotation more heavily than translation, suppressing the
  -- flip/twitch cycle without affecting dry-road dynamics.
  local v=state.moveSpeed
  -- Respect the direction of entry: horizontal motion initially pushes water
  -- aside instead of instantly disappearing. Deeper/longer immersion returns
  -- to the existing damping, and no kinetic energy is added.
  local horizontalSpeed=math.sqrt(v.x*v.x+v.y*v.y)
  local horizontalShare=horizontalSpeed/(horizontalSpeed+math.abs(v.z)+0.001)
  local entryEnvelope=clamp(1-(state._envWaterEntryAge or 0)/.75,0,1)*horizontalShare
  local horizontal=math.exp(-0.10*immersed*dt*(1-.80*entryEnvelope))
  local vertical=math.exp(-0.10*immersed*dt)
  local angular=math.exp(-0.34*immersed*dt)
  v.x,v.y,v.z=v.x*horizontal,v.y*horizontal,v.z*vertical
  t.x,t.y,t.z=t.x*angular,t.y*angular,t.z*angular
end
-- Query only: no flooding, impulses or physics. Caller decides eligibility.
function M.sample(state,vehicle,querySurface)
  if not (state and vehicle and state.pos and state.right and state.forward and state.up and querySurface) then return nil end
  local halfWidth=tonumber(vehicle.halfWidth)
  local front=tonumber(vehicle.frontExtent)
  local rear=tonumber(vehicle.rearExtent)
  local bottom=tonumber(vehicle.chassisBottomExtent or vehicle.halfHeight)
  local top=tonumber(vehicle.chassisTopExtent or vehicle.halfHeight)
  if not (halfWidth and front and rear and bottom and top) or halfWidth<=0 or front<=0 or rear<=0 or bottom<0 or top<=0 then return nil end
  local height=bottom+top
  if height<=0.05 then return nil end
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local surfaces={}
  for i=1,#points do
    local sample=points[i]
    local lx=sample[1]*halfWidth*0.85
    local ly=sample[2]<0 and -rear*0.85 or front*0.85
    if sample[2]==0 then ly=0 end
    local lz=-bottom
    local wx=p.x+r.x*lx+f.x*ly+u.x*lz
    local wy=p.y+r.y*lx+f.y*ly+u.y*lz
    local wz=p.z+r.z*lx+f.z*ly+u.z*lz
    local roofX,roofY,roofZ=wx+u.x*height,wy+u.y*height,wz+u.z*height
    local lowX,lowY,lowZ
    if wz<=roofZ then lowX,lowY,lowZ=wx,wy,wz
    else lowX,lowY,lowZ=roofX,roofY,roofZ end
    surfaces[i]=querySurface(lowX,lowY,lowZ,i) or false
  end
  return surfaces
end
return M
