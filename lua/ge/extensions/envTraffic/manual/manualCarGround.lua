-- Per-car GE terrain acquisition and authored-COL ground support.
-- Shared landVehicle remains authoritative for contact impulses and integration.
local core=require('envTraffic/physics/geRuntime')
local terraEnvironment=require('envTraffic/bridge/terraEnvironment')
local surfaceContinuity=require('envTraffic/physics/surfaceContinuity')
local wheelMaterial=require('envTraffic/physics/wheelMaterial')
local bodySlidingSettings=require('envTraffic/physics/bodySlidingSettings')
local manualCapture=require('envTraffic/diagnostics/manualCollisionCapture')
local V=core.V
local GTA_DT=50/30
local M={}
function M.new(onWheelGroundTrace,onBodyGroundTrace)
  local G={contacts={},hits=0,floor=nil}
  local state,vehicle,wheelLocals,wheelRadii
  local tick=0
  local softGroundEnabled=false
  local wheelSurfaces,bodySurfaces={},{}
  local materialRecords={}
  local normalScratch,arm,velocityScratch,axis,force=V.new(),V.new(),V.new(),V.new(),V.new()
  function G.bind(st,def,locals,radii)
    state,vehicle,wheelLocals,wheelRadii=st,def,locals,radii
  end
  function G.reset()
    G.contacts={}
    G.hits=0
    G.floor=nil
    wheelSurfaces,bodySurfaces={},{}
    materialRecords={}
  end
local function staticSurfaceHeight(x,y,startZ,reach,hole)
  -- Continuity has already established the hole policy for this point.
  if not hole then return nil end
  return terraEnvironment.getStaticGroundHeight(x,y,startZ,reach)
end
local function surfaceHeight(x,y,z)
  if terraEnvironment.isHole(x,y) then return nil end
  return terraEnvironment.getSurfaceHeightBelow(x,y,z)
end
G.surfaceHeight=surfaceHeight

local function surfaceNormal(x,y,z,out)
  local e=0.065
  local start=z+0.34
  local hp=surfaceHeight(x+e,y,start)
  local hm=surfaceHeight(x-e,y,start)
  local vp=surfaceHeight(x,y+e,start)
  local vm=surfaceHeight(x,y-e,start)
  out=out or V.new()
  if not hp or not hm or not vp or not vm
    or math.abs(hp-z)>0.33 or math.abs(hm-z)>0.33
    or math.abs(vp-z)>0.33 or math.abs(vm-z)>0.33 then
    out.x,out.y,out.z=0,0,1
    return out
  end
  local nx,ny=-(hp-hm)/(2*e),-(vp-vm)/(2*e)
  local inv=1/math.sqrt(nx*nx+ny*ny+1)
  out.x,out.y,out.z=nx*inv,ny*inv,inv
  return out
end

local function carWheelSurface(wheelId,x,y,z)
  return surfaceContinuity.sample(wheelSurfaces,wheelId,
    x,y,z,terraEnvironment.getSurfaceHeightBelow,staticSurfaceHeight,nil,nil,
    state._envWorldTrace and onWheelGroundTrace)
end
local function makeContact(wheelId)
  return core.sampleWheelContact(state,wheelLocals[wheelId],
    ((wheelRadii and wheelRadii[wheelId]) or (vehicle and vehicle.radius)),
    wheelId,carWheelSurface,surfaceNormal)
end

function G.buildContacts(currentTick)
  tick=currentTick
  -- Each wheel record is owned by its current chassis state. The list itself
  -- is persistent for the life of the manual instance.
  for i=1,(state._envWheelCount or 4) do
    local c=makeContact(i)
    G.contacts[i]=c
    if c.hit and c.point then
      local m=materialRecords[i]
      if not m then m={};materialRecords[i]=m end
      wheelMaterial.resolve(m,c.point.x,c.point.y,c.point.z,
        wheelSurfaces[i] and wheelSurfaces[i].source,tick)
      wheelMaterial.assign(c,m)
    else
      c.surfaceId=0;c.surfaceReason='wheel_not_grounded'
      c.surfacePaint=nil;c.surfaceLayer=nil;c.surfaceTerrainHeight=nil
      c.surfaceSource=nil;c.surfacePaintStatus=nil
    end
  end
  return G.contacts
end

-- Only terrain acquisition is GE-specific; the COL response stays in the shared solver.
local function manualGroundOracle(st,quadrant,lx,ly,lz,radius,wx,wy,wz,gtaDt)
  local bottom=wz-radius
  local height=surfaceContinuity.sample(bodySurfaces,quadrant,
    wx,wy,bottom,terraEnvironment.getSurfaceHeightBelow,staticSurfaceHeight,nil,nil,
    st._envWorldTrace and onBodyGroundTrace)
  if st._envWorldTrace then st._envWorldTrace('manual_body_surface',{
    phase=st._envCOLGroundPost and 'post' or 'pre',point=quadrant,
    authoredBottomM=bottom,sphereCenter={wx,wy,wz},radiusM=radius,heightM=height}) end
  if not height then return nil end
  local normal=surfaceNormal(wx,wy,height,normalScratch)
  local nx,ny,nz=normal.x,normal.y,normal.z
  local gap=(wz-height)*nz-radius
  if st._envWorldTrace then st._envWorldTrace('manual_body_candidate',{
    phase=st._envCOLGroundPost and 'post' or 'pre',point=quadrant,
    normal={nx,ny,nz},gapM=gap,supported=gap>=-0.62 and nz>=0.18}) end
  if gap < -0.62 or nz < 0.18 then return nil end
  G.floor=height
  if gap<0.085 then
    local support=st._worldGroundSupport or {}
    support.x,support.y,support.z=wx,wy,height
    support.nx,support.ny,support.nz=nx,ny,nz
    support.tick=tick
    st._worldGroundSupport=support
  end
  -- Predictive terrain data must not be promoted into confirmed support state.
  if not st._envCOLGroundPost and gap<0.70 then
    local p,f=st.pos,st.forward
    arm.x,arm.y,arm.z=wx-p.x,wy-p.y,wz-p.z
    local pointVelocity=core.getSpeedAt(st,arm,velocityScratch)
    local dx,dy=pointVelocity.x*gtaDt,pointVelocity.y*gtaDt
    local dist2=dx*dx+dy*dy
    local forwardTravel=dx*f.x+dy*f.y
    local leading=(math.abs(forwardTravel)<0.10)
      or (forwardTravel>=0 and quadrant<=2)
      or (forwardTravel<0 and quadrant>=3)
    if (leading and dist2>0.0256) or pointVelocity.z*gtaDt< -0.12 then
      local futureZ=wz+pointVelocity.z*gtaDt
      local predictedBottom=futureZ-radius
      local history=st._manualCOLLookaheadHistory
      if not history then history={};st._manualCOLLookaheadHistory=history end
      local previous=history[quadrant] or {}
      previous.x,previous.y,previous.z=wx,wy,height
      previous.source,previous.misses='height',0
      history[quadrant]=previous
      local nextX,nextY=wx+dx,wy+dy
      local nextHeight=surfaceContinuity.sample(history,quadrant,nextX,nextY,
        math.max(bottom,predictedBottom),terraEnvironment.getSurfaceHeightBelow,staticSurfaceHeight,nil,nil,nil)
      if nextHeight then
        local fx,fy,fz=nx,ny,nz
        if dist2>0.0256 then
          local slope=math.max(-5,math.min(5,(nextHeight-height)/dist2))
          fx,fy,fz=-dx*slope,-dy*slope,1
          local invLen=1/math.sqrt(fx*fx+fy*fy+1)
          fx,fy,fz=fx*invLen,fy*invLen,invLen
        end
        local predictedGap=(futureZ-nextHeight)*fz-radius
        if predictedGap<0.003 then
          local vn=pointVelocity.x*fx+pointVelocity.y*fy+pointVelocity.z*fz
          if vn < -0.0001 then
            local desired=math.min(0.020,vn+(0.003-predictedGap)/gtaDt)
            if vn<desired then
              axis.x,axis.y,axis.z=fx,fy,fz
              local mass=core.getMassAt(st,arm,axis)
              local strength=(desired-vn)*mass
              force.x,force.y,force.z=fx*strength,fy*strength,fz*strength
              core.applyForce(st,force,arm,true)
              if st._envWorldTrace then st._envWorldTrace('manual_body_prediction',{
                point=quadrant,oldHeightM=height,futureHeightM=nextHeight,
                currentGapM=gap,predictedGapM=predictedGap,
                normal={fx,fy,fz},incomingNormalSpeedMps=vn*50,
                limitedNormalSpeedMps=desired*50,action='limited_crossing'}) end
            end
          end
        end
      end
    end
  end
  local surfaceId
  if softGroundEnabled and gap<0.035 and st.up.x*nx+st.up.y*ny+st.up.z*nz>0.35 then
    local key=-quadrant -- wheel records use positive indices; hull records use their own footprint.
    local m=materialRecords[key]
    if not m then m={};materialRecords[key]=m end
    surfaceId=wheelMaterial.resolve(m,wx,wy,height,bodySurfaces[quadrant].source,tick)
  end
  return wx,wy,height,nx,ny,nz,surfaceId
end

local manualGroundDummy={{},{},{},{}}
local manualGroundFallbackNormal=V.new(0,0,1)
function G.support(postStep)
  local shape=vehicle and vehicle.collision
  if not shape or not state then G.hits=0;return 0 end
  state._envCOLGroundPost=(not not postStep)
  local support=state._worldGroundSupport
  local normal=manualGroundFallbackNormal
  if support and tick-(support.tick or -1e6)<=6 then
    local n=state._envManualGroundNormal
    if not n then n=V.new(0,0,1);state._envManualGroundNormal=n end
    n.x,n.y,n.z=support.nx or 0,support.ny or 0,support.nz or 1
    if n.z>=0.18 then normal=n end
  end
  softGroundEnabled=bodySlidingSettings.get().carUndersideSoftGround>0
  G.hits=core.constrainCOLGround(state,shape,manualGroundDummy,
    normal,nil,GTA_DT,nil,manualGroundOracle)
  state._envCOLGroundPost=nil
  if postStep and G.hits>0 and manualCapture.active() then
    manualCapture.event('terrain_body_contact',{
      supports=G.hits,groundHeight=G.floor})
  end
  return G.hits
end
  return G
end
return M
