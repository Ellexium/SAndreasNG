local M={}
local pushes,impulses={},{}
local linear,angular
local propSpeed,propUpSpeed=0,0
local propLimit=require("atlasShared/propResponse").limit
local stats={steps=0,dvx=0,dvy=0,dvz=0,dwx=0,dwy=0,dwz=0,linearClipped=0,angularClipped=0,peakLinear=0,peakAngular=0}
local min=math.min
function M.set(source,push,impulse,duration,hasPush,hasImpulse,linearMax,angularMax,speed,up)
  propSpeed,propUpSpeed=speed or 0,up or 0
  pushes[source]=hasPush and {a=push,ttl=duration,linearMax=linearMax,angularMax=angularMax} or nil
  if hasImpulse then impulses[#impulses+1]={a=impulse,ttl=duration,linearMax=linearMax,angularMax=angularMax} end
end
function M.clear()
  pushes={};impulses={};propSpeed,propUpSpeed=0,0
end
function M.reset()
  M.clear()
  stats={steps=0,dvx=0,dvy=0,dvz=0,dwx=0,dwy=0,dwz=0,linearClipped=0,angularClipped=0,peakLinear=0,peakAngular=0}
end
function M.status()
  local active=0
  for _ in pairs(pushes) do active=active+1 end
  return {lastTargetNode=stats.lastTargetNode,currentTargetCluster=stats.lastTargetNode and obj:getNodeCluster(stats.lastTargetNode),
    steps=stats.steps,pushSources=active,impulses=#impulses,linearClipped=stats.linearClipped,angularClipped=stats.angularClipped,peakLinear=stats.peakLinear,peakAngular=stats.peakAngular,
    submittedDeltaV={stats.dvx,stats.dvy,stats.dvz},submittedDeltaOmega={stats.dwx,stats.dwy,stats.dwz}}
end
function M.profileState()
  return (next(pushes)~=nil or #impulses>0) and "clusterActive" or "clusterIdle"
end
function M.step(dt)
  if dt<=0 or (next(pushes)==nil and #impulses==0) then return end
  local x,y,z,ax,ay,az=0,0,0,0,0,0
  local linearMax,angularMax=math.huge,math.huge
  for id,p in pairs(pushes) do
    if p.linearMax and p.linearMax>0 then linearMax=min(linearMax,p.linearMax);angularMax=min(angularMax,p.angularMax) end
    local scale=min(1,p.ttl/dt)
    local a=p.a
    x,y,z=x+a[1]*scale,y+a[2]*scale,z+a[3]*scale
    ax,ay,az=ax+a[4]*scale,ay+a[5]*scale,az+a[6]*scale
    p.ttl=p.ttl-dt
    if p.ttl<=1e-10 then pushes[id]=nil end
  end
  for i=#impulses,1,-1 do
    local p=impulses[i]
    if p.linearMax and p.linearMax>0 then linearMax=min(linearMax,p.linearMax);angularMax=min(angularMax,p.angularMax) end
    local scale=min(1,p.ttl/dt)
    local a=p.a
    x,y,z=x+a[1]*scale,y+a[2]*scale,z+a[3]*scale
    ax,ay,az=ax+a[4]*scale,ay+a[5]*scale,az+a[6]*scale
    p.ttl=p.ttl-dt
    if p.ttl<=1e-10 then table.remove(impulses,i) end
  end
  if x==0 and y==0 and z==0 and ax==0 and ay==0 and az==0 then return end
  -- Limit the actual summed actuator command, not each worker independently.
  if linearMax<math.huge then
    local l=math.sqrt(x*x+y*y+z*z)
    local a=math.sqrt(ax*ax+ay*ay+az*az)
    if l>linearMax then
      local f=linearMax/l;x,y,z=x*f,y*f,z*f;stats.linearClipped=stats.linearClipped+1;l=linearMax
    end
    if a>angularMax then
      local f=angularMax/a;ax,ay,az=ax*f,ay*f,az*f;stats.angularClipped=stats.angularClipped+1;a=angularMax
    end
    stats.peakLinear=math.max(stats.peakLinear,l);stats.peakAngular=math.max(stats.peakAngular,a)
  end
  local nodeId=v.data.refNodes[0].ref
  -- The native cluster's live velocity bounds the summed command from all workers.
  if propSpeed>0 and (x~=0 or y~=0 or z~=0) then
    local vel=obj:getClusterVelocityWithoutWheels(nodeId)
    local scale=propLimit(vel.x,vel.y,vel.z,x*dt,y*dt,z*dt,propSpeed,propUpSpeed)
    x,y,z=x*scale,y*scale,z*scale
    ax,ay,az=ax*scale,ay*scale,az*scale
    if scale<1 then stats.linearClipped=stats.linearClipped+1 end
  end
  if not linear then linear,angular=vec3(0,0,0),vec3(0,0,0) end
  linear:set(x,y,z);angular:set(ax,ay,az)
  obj:applyClusterLinearAngularAccel(nodeId,linear,angular)
  stats.lastTargetNode=nodeId
  stats.steps=stats.steps+1
  stats.dvx,stats.dvy,stats.dvz=stats.dvx+x*dt,stats.dvy+y*dt,stats.dvz+z*dt
  stats.dwx,stats.dwy,stats.dwz=stats.dwx+ax*dt,stats.dwy+ay*dt,stats.dwz+az*dt
end
return M
