-- Regional rooftop cruise and physical corridor protection.
local M={}
local terra=require('envTraffic/bridge/terraEnvironment')
local debug=require('envTraffic/ai/navigationDebug')
local min,max,sqrt,abs=math.min,math.max,math.sqrt,math.abs
local DECEL,REACTION=3.5,.85
local function speedFor(d)
  local lag=DECEL*REACTION
  return sqrt(lag*lag+2*DECEL*max(0,d))-lag
end
local function envelope(n,s,b,rotor)
  rotor=rotor or s.mainRotorCollision
  n.radius=sqrt(max(b.frontExtent,b.rearExtent)^2+b.halfWidth^2)+1.2
  n.top=b.chassisTopExtent+1.2;n.bottom=b.chassisBottomExtent+1.2
  if rotor then
    local p=rotor.pivot;local r,f,u=s.right,s.forward,s.up
    n.radius=max(n.radius,sqrt(p.x*p.x+p.y*p.y)+rotor.radius+abs(p.z)*.65+1.2)
    n.top=max(n.top,p.z+rotor.radius*.65+rotor.thickness+1)
    n.bottom=max(n.bottom,rotor.radius*.65-p.z+rotor.thickness+1)
    n.hubX=-r.x*p.x-f.x*p.y+u.x*p.z
    n.hubY=-r.y*p.x-f.y*p.y+u.y*p.z
    n.hubZ=-r.z*p.x-f.z*p.y+u.z*p.z
  end
  n.rotor=rotor
end
function M.spawnEnvelope(s,shell,rotor)
  local n={};envelope(n,s,shell,rotor)
  n.sphereRadius=sqrt(n.radius^2+max(n.top,n.bottom)^2)
  return n
end
-- Airborne replacements use the existing conservative flight envelope. No
-- resources are constructed until an off-screen, clear candidate is found.
function M.findAirSpawn(n,anchor,f,occupied,unseen)
  if not terra.hasStaticRays() or not terra.hasStaticTopHeight() then
    return nil,'Helicopter respawn clearance unavailable'
  end
  local r=n.radius
  local function candidate(distance,side)
    local x=anchor.x-f.x*distance+f.y*side
    local y=anchor.y-f.y*distance-f.x*side
    local roof=terra.getStaticTopHeight(x,y,anchor.z)
    if not roof then return end
    for i=0,7 do
      local angle=i*math.pi*.25
      local h=terra.getStaticTopHeight(x+math.cos(angle)*r,y+math.sin(angle)*r,anchor.z)
      if not h then return end
      roof=max(roof,h)
    end
    local z=max(anchor.z+35,roof+35+n.bottom)
    local pos={x=x,y=y,z=z}
    if not unseen(pos,n.sphereRadius) or occupied(x,y,z-n.bottom,z+n.top,r) then return end
    local low,high=z-n.bottom,z+n.top
    local function hit(px,py,pz,dx,dy,dz,reach)
      local d=terra.castStaticRay(px,py,pz,dx,dy,dz,reach)
      return d and d<reach
    end
    if hit(x,y,low,0,0,1,high-low) or hit(x,y,high,0,0,-1,high-low) then return end
    for i=0,7 do
      local angle=i*math.pi*.25
      local dx,dy=math.cos(angle),math.sin(angle)
      for j=1,2 do
        local px,py=x+dx*r*j*.5,y+dy*r*j*.5
        if hit(px,py,low,0,0,1,high-low) or hit(px,py,high,0,0,-1,high-low) then return end
      end
      if hit(x,y,low,dx,dy,0,r) or hit(x,y,z,dx,dy,0,r) or hit(x,y,high,dx,dy,0,r) then return end
    end
    return pos
  end
  for _,distance in ipairs({80,110,150}) do
    local pos=candidate(distance,0) or candidate(distance,-distance*.5) or candidate(distance,distance*.5)
    if pos then return pos end
  end
  return nil,'No clear off-screen helicopter respawn location'
end
-- Ground deployment shares the flight corridor radius, including the actual
-- main rotor. Test the final supported pose before the actor is registered.
function M.findGroundSpawn(s,shell,bottom,anchor,resolvePose,occupied)
  if not terra.hasStaticRays() or not bottom or not s.mainRotorCollision then
    return nil,'Helicopter spawn clearance geometry or static rays unavailable'
  end
  local n={};envelope(n,s,shell)
  local f=s.forward
  local function floorAt(x,y,reference)
    local ground=terra.getSurfaceHeightBelow(x,y,reference+3)
    local road=terra.getStaticGroundHeight(x,y,reference+3,20)
    local z=max(ground or -math.huge,road or -math.huge)
    if z>=reference-12 and z<=reference+3 then return z end
  end
  local function hit(x,y,z,dx,dy,dz,reach)
    local d=terra.castStaticRay(x,y,z,dx,dy,dz,reach)
    return d and d<reach
  end
  local function candidate(distance,side)
    local x=anchor.x-f.x*distance+f.y*side
    local y=anchor.y-f.y*distance-f.x*side
    local ground=floorAt(x,y,anchor.z)
    if not ground then return end
    local pose=resolvePose({pos={x=x,y=y,z=ground-bottom+.45},forward=f,up=s.up})
    local z=pose.pos.z
    if z+bottom>ground+1.25 then return end
    local low=z+bottom-.45
    local top=max(z,ground+35)+n.top
    local r=n.radius
    if occupied(x,y,low,top,r) then return end
    -- Require a coherent, dry landing footprint; do not launch from a ledge.
    for along=-1,1 do
      for lateral=-1,1 do
        local a=along*(along<0 and shell.rearExtent or shell.frontExtent)
        local px=x+f.x*a+f.y*lateral*shell.halfWidth
        local py=y+f.y*a-f.x*lateral*shell.halfWidth
        local h=floorAt(px,py,ground)
        if not h or abs(h-ground)>.8 then return end
        local water=terra.waterSurfaceAt(px,py,h-.1)
        if water and water>h+.1 then return end
      end
    end
    -- Sample the entire takeoff column at the center, two rings and across
    -- the rotor/body. These sparse rays are conservative evidence, not a
    -- mathematical proof of an empty volume.
    local base=ground+.9
    local reach=top-base
    if reach<=0 then return end
    if hit(x,y,base,0,0,1,reach) or hit(x,y,top,0,0,-1,reach) then return end
    for i=0,7 do
      local angle=i*math.pi*.25
      local dx,dy=math.cos(angle),math.sin(angle)
      for j=1,2 do
        local px,py=x+dx*r*j*.5,y+dy*r*j*.5
        local terrain=terra.getSurfaceHeightBelow(px,py,top)
        if terrain and terrain>base then return end
        if hit(px,py,base,0,0,1,reach) or hit(px,py,top,0,0,-1,reach) then return end
      end
      if hit(x,y,z,dx,dy,0,r) or hit(x,y,z+n.hubZ,dx,dy,0,r) then return end
    end
    return pose.pos
  end
  for _,distance in ipairs({20,35,50,75}) do
    local pos=candidate(distance,0) or candidate(distance,-distance*.5) or candidate(distance,distance*.5)
    if pos then return pos end
  end
  return nil,'No clear helicopter landing and takeoff area behind the player'
end
local function ray(n,x,y,z,dx,dy,dz,reach,trace)
  local d=terra.castStaticRay(x,y,z,dx,dy,dz,reach)
  if trace and n.trace then debug.ray(n.trace,x,y,z,dx,dy,dz,reach,d or reach) end
  return d or reach
end
-- Fixed world-up envelope. Banking and yaw cannot invalidate a planned corridor.
-- Rays are sparse physical evidence, not an exact swept-volume test.
local function sweep(n,a,b,trace)
  local x,y,z=b.x-a.x,b.y-a.y,b.z-a.z
  local length=sqrt(x*x+y*y+z*z)
  if length<.05 then return length,false end
  local h=sqrt(x*x+y*y)
  local dx,dy,dz=x/length,y/length,z/length
  local lx,ly=0,1
  if h>.01 then lx,ly=-y/h,x/h end
  local r=n.radius
  local lead=r*h/length+(z>0 and n.top or n.bottom)*abs(dz)
  local reach=length+lead
  local function probe(ox,oy,oz)
    return ray(n,a.x+ox,a.y+oy,a.z+oz,dx,dy,dz,reach,trace)
  end
  local d=probe(0,0,0)
  if d<=lead and not trace then return 0,true end
  d=min(d,probe(lx*r,ly*r,0),probe(-lx*r,-ly*r,0))
  if h/length<.5 then
    d=min(d,probe(ly*r,-lx*r,0),probe(-ly*r,lx*r,0))
  else
    -- A vertical offset is projected onto the plane perpendicular to travel.
    local ux,uy,uz=-dx*dz,-dy*dz,h*h/(length*length)
    local norm=sqrt(ux*ux+uy*uy+uz*uz)
    ux,uy,uz=ux/norm,uy/norm,uz/norm
    d=min(d,probe(ux*n.top,uy*n.top,uz*n.top),probe(-ux*n.bottom,-uy*n.bottom,-uz*n.bottom))
    local w=r*.7;local top,bottom=n.top*.65,n.bottom*.65
    d=min(d,probe(lx*w+ux*top,ly*w+uy*top,uz*top),probe(-lx*w+ux*top,-ly*w+uy*top,uz*top),
      probe(lx*w-ux*bottom,ly*w-uy*bottom,-uz*bottom),probe(-lx*w-ux*bottom,-ly*w-uy*bottom,-uz*bottom))
  end
  return max(0,d-lead),d<reach
end
local function point(p,x,y,z) p.x,p.y,p.z=x,y,z;return p end
local function median(samples)
  if #samples<5 then return nil end
  table.sort(samples)
  local i=math.floor((#samples+1)/2)
  return #samples%2==0 and (samples[i]+samples[i+1])*.5 or samples[i]
end
local function sampleRegion(n,p,dx,dy,horizon,referenceZ)
  local localHeights,aheadHeights=n.localHeights,n.aheadHeights
  for i=#localHeights,1,-1 do localHeights[i]=nil end
  for i=#aheadHeights,1,-1 do aheadHeights[i]=nil end
  local width=max(25,n.radius*2)
  for row=-1,1 do
    for side=-1,1 do
      local lateral=side*width
      local function sample(along,out)
        local x,y=p.x+dx*along-dy*lateral,p.y+dy*along+dx*lateral
        local z=terra.getStaticTopHeight(x,y,referenceZ)
        if z then out[#out+1]=z end
        if n.trace then debug.roof(n.samples,x,y,z) end
      end
      sample(row*width,localHeights)
      sample(horizon*(row+2)/3,aheadHeights)
    end
  end
  n.localMedian,n.aheadMedian=median(localHeights),median(aheadHeights)
  n.sampleCount=#localHeights+#aheadHeights
end
function M.new()
  return {mode='direct',vx=0,vy=0,vz=0,guide={},motionEnd={},localHeights={},aheadHeights={},sampleTimer=0}
end
local function cruiseHeight(n,p,t,wx,wy,speed,mode,airTarget)
  n.sampleTimer=n.sampleTimer-1
  local requested=sqrt(wx*wx+wy*wy)
  if n.sampleTimer<=0 then
    n.sampleTimer=5
    local dx,dy=1,0
    if requested>.1 then dx,dy=wx/requested,wy/requested end
    local horizon=max(90,min(350,speed*4+60))
    if n.trace then n.samples={} else n.samples=nil end
    sampleRegion(n,p,dx,dy,horizon,p.z)
  end
  local a,b=n.localMedian,n.aheadMedian
  local floorZ=a and b and max(a,b) or a or b
  local clearance=mode=='hover' and 26 or 16
  local desired=floorZ and floorZ+n.bottom+clearance or max(t.z,n.cruiseZ or p.z)
  if airTarget then desired=max(t.z,desired) end
  -- Immediate upward requests; slow release avoids diving between buildings.
  n.cruiseZ=max(desired,(n.cruiseZ or p.z)-.4)
  return n.cruiseZ
end
local function sweepVelocity(n,p,wx,wy,vz,look)
  return sweep(n,p,point(n.motionEnd,p.x+wx*look,p.y+wy*look,p.z+vz*look),true)
end
function M.plan(n,s,shell,t,tx,ty,tz,limit,gain,regional,airTarget)
  if debug.enabled then n.trace=n.trace or {};for i=#n.trace,1,-1 do n.trace[i]=nil end
  else n.trace=nil;n.samples=nil end
  local p=s.pos;local speed=sqrt(s.vel.x^2+s.vel.y^2)
  n.obstacleDist=nil;n.blockReason=nil
  if not terra.hasStaticRays() or (regional and not terra.hasStaticTopHeight()) then
    n.mode='unavailable';n.vx,n.vy,n.vz=0,0,0;return
  end
  envelope(n,s,shell)
  if not n.takeoffZ and not n.launchCompleted and (not n.launchChecked or s.grounded) then
    n.launchChecked=true
    local ground=terra.getStaticGroundHeight(p.x,p.y,p.z,shell.chassisBottomExtent+3)
    if s.grounded or (ground and speed<2 and abs(s.vel.z)<2) then
      n.takeoffZ=(ground or p.z-shell.chassisBottomExtent)+35
    end
  end
  if n.takeoffZ then
    if p.z>=n.takeoffZ-1 then n.takeoffZ=nil;n.launchCompleted=true
    else
      n.mode='takeoff';n.vx,n.vy,n.vz=0,0,min(8,(n.takeoffZ-p.z)*.8)
      local d,hit=sweepVelocity(n,p,0,0,n.vz,2)
      if hit then n.vz=min(n.vz,speedFor(d-1));n.blockReason='overhead clearance' end
      return
    end
  end
  local wx,wy=tx+(t.x-p.x)*gain,ty+(t.y-p.y)*gain
  local requested=sqrt(wx*wx+wy*wy)
  if requested>limit then wx,wy=wx*limit/requested,wy*limit/requested;requested=limit end
  local z=regional and cruiseHeight(n,p,t,wx,wy,speed,regional,airTarget) or t.z
  if n.avoidZ then
    n.avoidHold=max(0,n.avoidHold-.1)
    if n.avoidHold==0 then n.avoidZ=nil else z=max(z,n.avoidZ) end
  end
  local vz=max(-8,min(8,(z-p.z)*.55+((not regional or airTarget and z<=t.z) and tz or 0)))
  n.mode='direct'
  local look=max(1.5,speed/(2*DECEL)+REACTION)
  local d,hit=sweepVelocity(n,p,wx,wy,vz,look)
  if hit and requested>.2 then
    local levelD,levelHit=sweepVelocity(n,p,wx,wy,0,look)
    if not levelHit then
      -- Preserve forward speed rather than descending into a roof or climbing into an overhang.
      vz=0;d,hit=levelD,false
    else
      n.mode='overflight';n.blockReason='corridor obstruction';n.obstacleDist=levelD
      if not n.avoidZ or p.z>=n.avoidZ-3 then n.avoidZ=p.z+18 end
      n.avoidHold=2;z=max(z,n.avoidZ)
      if regional then n.cruiseZ=max(n.cruiseZ,z) end
      vz=max(vz,min(8,(z-p.z)*.55))
      local cap=min(requested,speedFor(levelD-4))
      wx,wy=wx*cap/requested,wy*cap/requested
      d,hit=sweepVelocity(n,p,wx,wy,vz,look)
    end
  end
  if hit then
    n.mode='overflight';n.blockReason=n.blockReason or 'command clearance';n.obstacleDist=d
    local magnitude=sqrt(wx*wx+wy*wy+vz*vz)
    if magnitude>.05 then
      local scale=min(1,speedFor(d-1)/magnitude)
      wx,wy=wx*scale,wy*scale
      if vz>0 then
        local verticalD,verticalHit=sweepVelocity(n,p,0,0,vz,look)
        if verticalHit then vz=min(vz,speedFor(verticalD-1)) end
      else vz=vz*scale end
    end
  end
  local v=s.vel;local actual=sqrt(v.x*v.x+v.y*v.y+v.z*v.z)
  if actual>1 then
    local clearance,blocked=sweepVelocity(n,p,v.x,v.y,v.z,actual/(2*DECEL)+REACTION)
    if blocked then
      local safe=speedFor(clearance-1)
      if actual>safe then
        n.mode='overflight';n.blockReason='momentum clearance';n.obstacleDist=clearance
        local x,y,zv=v.x/actual,v.y/actual,v.z/actual
        local along=wx*x+wy*y+vz*zv
        local allowed=max(-8,safe-(actual-safe)*.8)
        if along>allowed then wx,wy,vz=wx-x*(along-allowed),wy-y*(along-allowed),vz-zv*(along-allowed) end
      end
    end
  end
  point(n.guide,t.x,t.y,z)
  n.vx,n.vy,n.vz=wx,wy,max(-8,min(8,vz))
end
return M
