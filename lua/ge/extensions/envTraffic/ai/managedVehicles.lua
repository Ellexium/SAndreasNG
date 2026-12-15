-- Owns actor assignments. Public pursuit actors resolve the current player at guidance time.
local M={}
local registry=require('envTraffic/manual/geLuaRegistry')
local native=require('envTraffic/manual/nativeVehicles')
local carrier=require('envTraffic/manual/controlCarrier')
local terra=require('envTraffic/bridge/terraEnvironment')
local route=require('envTraffic/ai/managedRoute')
local debug=require('envTraffic/ai/navigationDebug')
local jobs={gelua={},native={}}
local count=0
local elapsed=0
local clock=0
local min,max,sqrt,atan2=math.min,math.max,math.sqrt,math.atan2
local function clamp(v,lo,hi) return max(lo,min(hi,v)) end
local function current()
  if carrier.isSelected() and carrier.targetType()=='gelua' then
    local e=carrier.controlledEntry(registry)
    if e then return 'gelua',e.id end
  end
  local v=be:getPlayerVehicle(0)
  if v and v:getJBeamFilename()~='unicycle' and native.find(v:getID()) then return 'native',v:getID() end
end
-- Resolve the controlled rig, never the invisible control carrier's pose.
local function playerTarget()
  if carrier.isSelected() then
    if carrier.targetType()=='gelua' then
      local e=carrier.controlledEntry(registry)
      if e then return 'gelua',e.id end
    elseif carrier.targetType()=='traffic' then
      local id=require('envTraffic/fleet/core').getManualControlId()
      if id then return 'traffic',id end
    end
    return
  end
  local v=be:getPlayerVehicle(0)
  if not v then return end
  local model=v:getJBeamFilename()
  if model=='unicycle' then return 'walking',v:getID() end
  if model~='envtrafficcontrol' and model~='envtrafficcarrier' and model~='envtrafficaudio' then return 'native',v:getID() end
end
local function motion(kind,id)
  if kind=='player' then kind,id=playerTarget() end
  if not kind then return end
  if kind=='gelua' then
    local e=registry.get(id)
    if e then return e.instance.getManagedMotion() end
  elseif kind=='traffic' then
    return require('envTraffic/fleet/core').getManualManagedMotion(id)
  else
    local v=be:getObjectByID(id)
    if v then
      local vel=v:getVelocity()
      return v:getPosition(),v:getDirectionVector(),vel.x,vel.y,vel.z
    end
  end
end
local function targetLabel(job)
  return job.targetLabel
end
local function stop(kind,id,deleted)
  local row=jobs[kind]
  local job=row[id]
  if not job then return false end
  row[id]=nil;count=count-1
  if count==0 then elapsed=0 end
  if not deleted then
    if kind=='gelua' then
      local e=registry.get(id)
      if e then
        e.instance.setManagedControl(false)
      end
    else
      local v=be:getObjectByID(id)
      if v then v:queueLuaCommand("if extensions.envTrafficManagedAI then extensions.envTrafficManagedAI.release() end") end
    end
  end
  return true
end
function M.stop(kind,id) return stop(kind,id,false) end
function M.removed(kind,id)
  stop(kind,id,true)
  for actorKind,row in pairs(jobs) do
    for actorId,job in pairs(row) do
      if job.targetKind==kind and job.targetId==id then stop(actorKind,actorId,false) end
    end
  end
end
function M.clear()
  for kind,row in pairs(jobs) do
    for id in pairs(row) do stop(kind,id,false) end
  end
end
function M.status(kind,id)
  local job=jobs[kind][id]
  if job then return job.label end
end
local function groundCorridor(job,p,fx,fy,reach)
  local obstacle=reach
  for i=-1,1 do
    local x,y=p.x+fy*job.halfWidth*i,p.y-fx*job.halfWidth*i
    local d=terra.castStaticRay(x,y,p.z+.65,fx,fy,0,reach)
    if d then obstacle=min(obstacle,d) end
    if job.trace then debug.ray(job.trace,x,y,p.z+.65,fx,fy,0,reach,d) end
  end
  return obstacle
end
local function drive(job,actor,p,f,vx,vy,target,tf,tx,ty,waypoint,nextPoint)
  local speed=sqrt(vx*vx+vy*vy)
  local targetSpeed=sqrt(tx*tx+ty*ty)
  local gap=job.mode=='follow' and 12+targetSpeed*0.65 or 7+targetSpeed*0.22
  local hx,hy=tf.x,tf.y
  if targetSpeed>2 then hx,hy=tx/targetSpeed,ty/targetSpeed end
  local h=sqrt(hx*hx+hy*hy)
  if h>0.01 then hx,hy=hx/h,hy/h else hx,hy=0,0 end
  local dx,dy=target.x-p.x,target.y-p.y
  local distance=sqrt(dx*dx+dy*dy)
  local gx,gy=dx-hx*gap+tx*0.65,dy-hy*gap+ty*0.65
  if waypoint then gx,gy=waypoint.x-p.x,waypoint.y-p.y end
  local gd=sqrt(gx*gx+gy*gy)
  if debug.enabled then job.goal={x=p.x+gx,y=p.y+gy,z=waypoint and waypoint.z+.5 or p.z+.5};job.trace={} end
  local fl=sqrt(f.x*f.x+f.y*f.y)
  local steer,throttle,brake,parking,reverseBrake=0,0,0,0,false
  if fl>0.01 then
    local fx,fy=f.x/fl,f.y/fl
    local ahead=gx*fx+gy*fy
    local right=gx*fy-gy*fx
    local angle=atan2(right,ahead)
    steer=clamp(angle*1.35,-1,1)
    local limit=job.mode=='pursue' and 48 or 32
    local desired=clamp(targetSpeed+(distance-gap)*0.65,0,limit)
    desired=min(desired,targetSpeed+4+gd*0.7)
    desired=min(desired,limit/(1+4*math.abs(angle)))
    if gd<3 and targetSpeed<1 then desired=0 end
    if waypoint then
      desired=limit/(1+4*math.abs(angle))
      if nextPoint and gd>0.1 then
        local ax,ay=nextPoint.x-waypoint.x,nextPoint.y-waypoint.y
        local al=sqrt(ax*ax+ay*ay)
        if al>.1 then
          local turn=clamp((gx*ax+gy*ay)/(gd*al),-1,1)
          if turn<.98 then desired=min(desired,sqrt(16+max(0,gd-3)*8)+12*max(0,turn)) end
        end
      end
    elseif distance<gap*0.65 then desired=0 end
    local forwardSpeed=vx*fx+vy*fy
    local reach=max(job.frontExtent+6,min(45,speed*0.7+speed*speed/12))
    local obstacle=groundCorridor(job,p,fx,fy,reach)
    local clearance=max(0,obstacle-job.frontExtent-1)
    if obstacle<reach then desired=min(desired,sqrt(clearance*8)) end
    -- Keep a short reversing manoeuvre committed until it has actually moved
    -- the car, rather than alternating gears every guidance update.
    if job.reverseX then
      local moved=(p.x-job.reverseX)^2+(p.y-job.reverseY)^2
      if moved>(job.reverseProgress or 0)+.25 then job.reverseProgress=moved;job.reverseStall=0
      else job.reverseStall=job.reverseStall+.1 end
      if moved>=job.reverseDistance^2 or (moved>4 and ahead>3 and clearance>5) or job.reverseStall>=4 then
        job.reverseX=nil;job.stuck=0;job.reverseCooldown=1
      end
    end
    job.reverseCooldown=max(0,(job.reverseCooldown or 0)-.1)
    if not job.reverseX then
      local wantsMove=gd>4 and (waypoint or distance>=gap*.65)
      if wantsMove and speed<.8 and (clearance<1.5 or ahead<0) then job.stuck=(job.stuck or 0)+.1 else job.stuck=0 end
      if job.reverseCooldown==0 and wantsMove and speed<1.5 and (ahead< -3 or job.stuck>=.8) then
        local rear=groundCorridor(job,p,-fx,-fy,14)
        if rear>job.rearExtent+2 then
          job.reverseX,job.reverseY=p.x,p.y
          job.reverseDistance=min(9,rear-job.rearExtent-1);job.reverseProgress=0;job.reverseStall=0
          job.reverseSteer=ahead<0 and clamp(atan2(right,-ahead)*1.35,-1,1) or (right>=0 and -1 or 1)
        end
      end
    end
    if job.reverseX then
      local rear=groundCorridor(job,p,-fx,-fy,max(14,speed*1.1+speed*speed/8))
      local rearClear=max(0,rear-job.rearExtent-1)
      desired=-min(5,sqrt(rearClear*6))
      steer=job.reverseSteer
      if rearClear<.5 then job.reverseX=nil;job.reverseCooldown=1;desired=0 end
    end
    local direction=desired<0 and -1 or 1
    reverseBrake=forwardSpeed<-.15
    local along=forwardSpeed*direction
    local error=math.abs(desired)-along
    if math.abs(desired)<.5 and speed<.7 then parking=1
    elseif along<-.7 or math.abs(desired)<.5 then brake=clamp(math.abs(forwardSpeed)*.35,0,1)
    elseif error>0 then throttle=direction*clamp(error*.20,0,1)
    else brake=clamp(-error*.26,0,1) end
  else parking=1 end
  if job.actorClass=='car' then
    local rig=actor.instance
    rig.applyManagedInputs(throttle,brake,steer,parking)
  else
    actor:queueLuaCommand(string.format('extensions.envTrafficManagedAI.apply(%.4f,%.4f,%.4f,%d,%s)',throttle,brake,steer,parking,tostring(reverseBrake)))
  end
end
local function updateJob(kind,id,job)
  local actor
  if kind=='gelua' then
    actor=registry.get(id)
    if not actor then return false end
    if actor.disabled or actor.instance.isWaterDisabled() then return true end
  else
    actor=be:getObjectByID(id)
    if not actor then return false end
  end
  local p,f,vx,vy=motion(kind,id)
  local targetKind,targetId=job.targetKind,job.targetId
  if targetKind=='player' then
    targetKind,targetId=playerTarget()
    if not targetKind or (kind==targetKind and id==targetId) then return true end
    if job.resolvedKind~=targetKind or job.resolvedId~=targetId then
      job.resolvedKind,job.resolvedId=targetKind,targetId
      job.airProbe=0
      local e=targetKind=='gelua' and registry.get(targetId)
      job.aircraftTarget=e and (e.kind=='plane' or e.kind=='helicopter') or false
    end
  end
  local tp,tf,tx,ty,tz=motion(targetKind,targetId)
  if not p or not tp then return true end
  if not debug.enabled then job.goal=nil;job.trace=nil end
  local speed=sqrt(vx*vx+vy*vy)
  if job.actorClass=='helicopter' then
    if targetKind=='native' then
      job.airProbe=max(0,(job.airProbe or 0)-.1)
      if job.airProbe==0 then
        job.airProbe=1
        local ground=terra.getSurfaceHeightBelow(tp.x,tp.y,tp.z)
        job.aircraftTarget=ground and tp.z-ground>(job.aircraftTarget and 15 or 35) or false
      end
    end
    local x,y=tp.x,tp.y
    local height=job.mode=='hover' and 30 or 20
    if job.mode~='hover' then
      local targetSpeed=sqrt(tx*tx+ty*ty)
      local hx,hy=tf.x,tf.y
      local h=sqrt(hx*hx+hy*hy)
      if h<.01 then hx,hy,h=tx,ty,targetSpeed end
      if h>=.01 then
        local gap=job.mode=='follow' and (18+min(10,targetSpeed*.35)) or (10+min(5,max(0,targetSpeed-13.8889)*0.12))
        x=x-hx/h*gap;y=y-hy/h*gap
      end
    end
    local z=tp.z+height
    local ground=not job.aircraftTarget and terra.getSurfaceHeightBelow(x,y,tp.z+3)
    if ground then z=max(z,ground+height) end
    if debug.enabled then job.goal={x=x,y=y,z=z} end
    local rig=actor.instance
    local tracked=rig.trackManagedTarget(job.mode,x,y,z,tx,ty,tz,job.aircraftTarget,tp)
    if tracked and job.mode=='pursue' then
      local probeRockets=job.rocketProbeAt and clock>=job.rocketProbeAt
      if probeRockets then job.rocketProbeAt=clock+.3 end
      rig.tryManagedWeapons(tp,probeRockets)
    end
    return tracked
  end
  local waypoint,nextPoint=route.waypoint(job,p,tp,speed,job.halfWidth)
  drive(job,actor,p,f,vx,vy,tp,tf,tx,ty,waypoint,nextPoint)
  return true
end
M.current=current
M.playerTarget=playerTarget
M.motion=motion
function M.assignment(kind,id)
  local job=jobs[kind][id]
  if job then return job.mode,job.targetKind,job.targetId end
end
function M.command(kind,id,mode,targetKind,targetId)
  local actorClass
  if kind=='gelua' then
    local e=registry.get(id)
    if not e then return false,'Vehicle no longer exists' end
    local _,owner=carrier.ownerOfActor(id)
    if owner and owner~=carrier then return false,'Vehicle is controlled by another local player' end
    actorClass=e.kind
    if e.disabled or e.instance.isWaterDisabled() then return false,'Vehicle is disabled' end
  elseif kind=='native' then
    local v,why=native.find(id)
    if not v then return false,why end
    actorClass='native'
  else return false,'Unsupported actor' end
  if not ((actorClass=='helicopter' and (mode=='hover' or mode=='follow' or mode=='pursue')) or
      ((actorClass=='car' or actorClass=='native') and (mode=='follow' or mode=='pursue'))) then
    return false,'Unsupported AI mode for this vehicle'
  end
  if not targetKind then targetKind,targetId=current() end
  if targetKind=='player' and actorClass~='helicopter' then return false,'Player targeting requires a helicopter' end
  if not targetId then return false,'No controlled GELua or BeamNG vehicle' end
  if kind==targetKind and id==targetId then return false,'A vehicle cannot target itself' end
  if not motion(targetKind,targetId) then return false,'Target has no active pose' end
  local existing=jobs[kind][id]
  local name,model
  if targetKind=='player' then name='Player'
  elseif targetKind=='gelua' then name=registry.get(targetId).instance.getManagerStatus().model
  else
    model=be:getObjectByID(targetId):getJBeamFilename()
    name=native.displayName(model)
  end
  if targetKind~='player' then name=name..' #'..targetId end
  local job={actorClass=actorClass,mode=mode,targetKind=targetKind,targetId=targetId,
    targetLabel=name,label=string.upper(mode)..' '..name}
  if not existing then
    if kind=='native' then
      be:getObjectByID(id):queueLuaCommand("extensions.load('envTrafficManagedAI'); extensions.envTrafficManagedAI.start()")
    end
    count=count+1
  end
  if targetKind=='gelua' then
    local targetClass=registry.get(targetId).kind
    job.aircraftTarget=targetClass=='plane' or targetClass=='helicopter'
  end
  if actorClass=='helicopter' and mode=='pursue' and registry.get(id).instance.hasMissileWeapon() then
    job.rocketProbeAt=0
  end
  if actorClass=='car' then job.halfWidth,job.frontExtent,job.rearExtent=registry.get(id).instance.getManagedHalfWidth()
  elseif actorClass=='native' then
    local ext=be:getObjectByID(id):getSpawnWorldOOBB():getHalfExtents()
    job.halfWidth=min(ext.x,ext.y);job.frontExtent=max(ext.x,ext.y);job.rearExtent=job.frontExtent
  end
  jobs[kind][id]=job
  if kind=='gelua' then registry.get(id).instance.setManagedControl(true) end
  route.beginTick()
  if not updateJob(kind,id,job) then stop(kind,id,false);return false,'AI actor unavailable' end
  return true,targetLabel(job)
end
function M.update(dt,suspendPlayerTarget)
  if count==0 or dt<=0 then return end
  clock=clock+dt
  elapsed=elapsed+dt
  if elapsed<0.1 then return end
  elapsed=elapsed%0.1
  route.beginTick()
  for kind,row in pairs(jobs) do
    for id,job in pairs(row) do
      if not (suspendPlayerTarget and (job.targetKind=='player' or
          (kind=='gelua' and registry.isDormant(id)) or
          (job.targetKind=='gelua' and registry.isDormant(job.targetId)))) then
        if not updateJob(kind,id,job) then stop(kind,id,false) end
      end
    end
  end
end
function M.setDebug(value) debug.set(value) end
function M.isDebug() return debug.enabled end
local function nearby(p,centers)
  for _,q in ipairs(centers) do
    if (p.x-q.x)^2+(p.y-q.y)^2+(p.z-q.z)^2<80^2 then return true end
  end
end
local function drawNative(v,centers)
  if nearby(v:getPosition(),centers) then
    local bb=v:getSpawnWorldOOBB();local e=bb:getHalfExtents()
    debug.box(bb:getCenter(),bb:getAxis(0),bb:getAxis(1),bb:getAxis(2),e.x,e.y,e.z)
  end
end
local function drawCarBounds(c,centers)
  local s=c.state
  local p=s.pos
  if not nearby(p,centers) then return end
  local h=c.halfHeight or (c.vehicleDef and c.vehicleDef.halfHeight)
  if not h then return end
  local f,r,u=s.forward,s.right,s.up
  if not (f and r and u) then return end
  local offset=(c.frontExtent-c.rearExtent)*.5
  local center=vec3(p.x+f.x*offset,p.y+f.y*offset,p.z+f.z*offset)
  debug.box(center,r,f,u,c.halfWidth,(c.frontExtent+c.rearExtent)*.5,h)
end
local function drawGelua(e,centers)
  local p=e.instance.getManagedMotion()
  if not p or not nearby(p,centers) then return end
  local c=e.instance.getTrafficDebugCar()
  if c then drawCarBounds(c,centers) end
end
function M.drawDebug(eachFleetCar)
  if not debug.enabled or count==0 then return end
  local centers={}
  for kind,row in pairs(jobs) do
    for id,job in pairs(row) do
      local p=motion(kind,id)
      if p then
        centers[#centers+1]=p
        debug.drawJob(job,p,motion(job.targetKind,job.targetId))
        if job.actorClass=='helicopter' then registry.get(id).instance.drawManagedNavigation() end
      end
    end
  end
  if #centers==0 then return end
  registry.each(drawGelua,centers)
  eachFleetCar(drawCarBounds,centers)
  for _,v in ipairs(native.list()) do drawNative(be:getObjectByID(v.id),centers) end
end
return M
