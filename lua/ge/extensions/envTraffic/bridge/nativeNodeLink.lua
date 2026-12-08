-- Native JBeam endpoint: same external spring submission as the engine nodegrabber.
local M={}
local V=require('envTraffic/physics/geRuntime').V
local carriers=require('envTraffic/audio/carrierRegistry')
local links={}
local occupied={}
local reaction=true
-- Power 0 selects the owning solver's automatic default across GE and VL.
local tow={power=0,traction=1.5,lift=1.2}
function M.towSettings() return tow end
function M.eachNode(visit)
  for i=0,be:getObjectCount()-1 do
    local vehicle=be:getObject(i)
    if vehicle then
      local id=vehicle:getID()
      if not carriers.contains(id) and vehicle.getNodeCount and vehicle.getNodePosition then
        local model=vehicle:getJBeamFilename()
        if model and not model:lower():find('envtraffic',1,true) then
          local origin=vehicle:getPosition()
          local ox,oy,oz=origin.x,origin.y,origin.z
          local used=occupied[id]
          for node=0,vehicle:getNodeCount()-1 do
            if not used or not used[node] then
              local p=vehicle:getNodePosition(node)
              if p then visit(vehicle,id,node,ox+p.x,oy+p.y,oz+p.z) end
            end
          end
        end
      end
    end
  end
end
local function live(l)
  return be:getObjectByID(l.id)==l.vehicle
end
local function submit(l,p,k,damping,limit)
  l.vehicle:applyExternalSpring(p.x,p.y,p.z,l.node,k,damping,limit)
end
local function stop(l)
  if l.sent then
    if live(l) then submit(l,l.g.target,0,0,0) end
    l.sent=false
  end
  l.force=0
  l.compliance=1
  l.previousSource=nil
end
function M.attach(g,candidate)
  if not candidate.vehicle.applyExternalSpring then
    log('E','EnvTrafficNodeLink','Native vehicle does not expose applyExternalSpring in GELua')
    return false
  end
  local l={g=g,vehicle=candidate.vehicle,id=candidate.id,node=candidate.node,force=0,compliance=1,sourceStorage=V.new()}
  g.nativeLink=l;g.nativeReaction=reaction;g.target=V.copy(candidate.point);g.nativeVelocity=V.new()
  g.group.tow=tow
  links[g]=l
  local nodes=occupied[l.id]
  if not nodes then nodes={};occupied[l.id]=nodes end
  nodes[l.node]=(nodes[l.node] or 0)+1
  return true
end
function M.remove(g)
  local l=links[g]
  if not l then return end
  links[g]=nil
  local nodes=occupied[l.id]
  local count=nodes[l.node]-1
  nodes[l.node]=count>0 and count or nil
  if not next(nodes) then occupied[l.id]=nil end
  stop(l)
  g.nativeLink=nil;g.nativeReaction=nil;g.nativeVelocity=nil
end
-- Yield only to native-led separation; source-led towing retains full stiffness.
-- Once yielded, keep the hold soft until the extension falls again.
local function updateCompliance(l,sx,sy,sz,nx,ny,nz,distance,dt)
  local stretch=distance/.65
  local gapScale=1/(1+stretch*stretch)
  local goal=math.max(l.compliance,gapScale)
  if l.previousSource then
    local v,p=l.g.nativeVelocity,l.previousSource
    local outward=v.x*nx+v.y*ny+v.z*nz
    local follow=((sx-p.x)*nx+(sy-p.y)*ny+(sz-p.z)*nz)/dt
    local opening=math.min(outward,outward-follow)
    if opening>.05 then
      local speed=opening/1.5
      goal=1/(1+stretch*stretch+speed*speed)
    end
  end
  local p=l.previousSource or l.sourceStorage
  p.x,p.y,p.z=sx,sy,sz
  l.previousSource=p
  goal=math.max(.1,goal)
  local timeConstant=goal<l.compliance and .055 or .45
  l.compliance=goal+(l.compliance-goal)*math.exp(-dt/timeConstant)
  return l.compliance
end
function M.tick(dt,poseOf,spring,remove)
  for g,l in pairs(links) do
    local p=live(l) and l.vehicle:getNodePosition(l.node)
    local pose=p and poseOf(g.group)
    if not pose then remove(g)
    else
      local v,t=g.nativeVelocity,g.target
      local o=l.vehicle:getPosition()
      local x,y,z=o.x+p.x,o.y+p.y,o.z+p.z
      if dt>0 and l.sampled then
        local inv=1/dt
        v.x,v.y,v.z=(x-t.x)*inv,(y-t.y)*inv,(z-t.z)*inv
      else
        v.x,v.y,v.z=0,0,0
      end
      l.sampled=dt>0
      t.x,t.y,t.z=x,y,z
      if g.strength==0 then stop(l)
      elseif dt>0 then
        local sp,r,f,u,pos=g.sphere,pose.right,pose.forward,pose.up,pose.pos
        local sx=pos.x+(r.x*sp[1]+f.x*sp[2]+u.x*sp[3])
        local sy=pos.y+(r.y*sp[1]+f.y*sp[2]+u.y*sp[3])
        local sz=pos.z+(r.z*sp[1]+f.z*sp[2]+u.z*sp[3])
        local nx,ny,nz=x-sx,y-sy,z-sz
        local distance=math.sqrt(nx*nx+ny*ny+nz*nz)
        if distance<1e-12 then nx,ny,nz,distance=0,0,0,0
        else nx,ny,nz=nx/distance,ny/distance,nz/distance end
        if l.strength~=g.strength then
          l.strength=g.strength
          l.k,l.damping,l.limit=spring.nativeParameters(g.strength)
        end
        local k,damping,limit=l.k,l.damping,l.limit
        local scale=reaction and updateCompliance(l,sx,sy,sz,nx,ny,nz,distance,dt) or 1
        k,damping,limit=k*scale,damping*scale,limit*scale
        l.vehicle:applyExternalSpring(sx,sy,sz,l.node,k,damping,limit)
        l.sent=true
        l.force=math.min(distance*k,limit)
      else
        l.previousSource=nil
      end
    end
  end
end
function M.cancelVehicle(id,remove)
  for g,l in pairs(links) do if l.id==id then remove(g) end end
end
-- Bidirectional by default; native-only remains an explicit diagnostic.
function M.setReaction(value)
  if value~=0 and value~=1 then return false,'Use 0 (native only) or 1 (matched elastic reaction)' end
  reaction=value==1
  for g,l in pairs(links) do
    l.compliance=1;l.previousSource=nil
    g.nativeReaction=reaction
    if g.group.fleet then g.group.sendIn=0 end
  end
  return value
end
-- Session-only assistance reserves. Worker groups refresh on the existing grab stream.
local function calibration(key,value)
  if value==nil then return tow[key]==0 and 'auto' or tow[key] end
  if key=='power' and value=='auto' then
    value=0
  elseif type(value)~='number' or not (value>=1 and value<math.huge) then
    return false,'Use a finite towing multiplier >= 1 (1 = no assistance); power also accepts auto'
  end
  tow[key]=value
  if key~='lift' then
    for g in pairs(links) do
      if g.group.fleet then g.group.sendIn=0 end
    end
  end
  return value==0 and 'auto' or value
end
function M.setTowPower(value) return calibration('power',value) end
function M.setTowTraction(value) return calibration('traction',value) end
function M.setLiftPower(value) return calibration('lift',value) end
function M.status()
  local rows={}
  for g,l in pairs(links) do
    rows[#rows+1]={vehicle=l.id,node=l.node,strength=g.strength,estimatedN=l.force,compliance=l.compliance,submitted=l.sent==true}
  end
  return {reaction=reaction,towPower=tow.power==0 and 'auto' or tow.power,towTraction=tow.traction,liftPower=tow.lift,links=rows}
end
return M
