-- V188 lightweight read-only traffic debug. No swept-path generation,
-- obsolete passing-line geometry, or per-wheel experimental profiling.
local M={}
local physics=require('envTraffic/physics/geRuntime')
local envelope=require('envTraffic/physics/predictiveEnvelope')
local V=physics.V
local lod=require('envTraffic/presentation/lod')
local stationaryGate=require('envTraffic/presentation/stationaryGate')
local poseCompareDebug=require('envTraffic/presentation/poseCompareDebug')
local handoffTimeline=require('envTraffic/presentation/handoffTimeline')
local geLua=require('envTraffic/manual/geLuaRegistry')
local managedAI=require('envTraffic/ai/managedVehicles')
local aircraftWheelDebug=require('envTraffic/presentation/aircraftWheelDebug')
local dffDummyDebug=require('envTraffic/presentation/dffDummyDebug')
-- Reuse native colors, including the mandatory userdata background passed to
-- drawTextAdvanced. BeamNG exposes ColorI as a callable type rather than a
-- Lua function on some builds: type(ColorI)=="function" must NOT gate it.
-- Constructing native colors per car per frame also creates avoidable garbage.
local colors
local function palette()
  if not colors then
    colors={
      label=ColorF(1,.91,.1,1),plain=ColorF(.04,.17,.47,1),
      backdrop=ColorI(0,0,0,230),brake=ColorF(1,.2,.1,1),
      chassis=ColorF(.15,.85,1,1),center=ColorF(.16,.32,.72,.72),
      road=ColorF(.10,.78,.9,.55),
      sight=ColorF(1,0.18,0.82,0.95),
      colSphere=ColorF(.10,1,.86,.16),colFace=ColorF(1,.67,.16,.80),rotor=ColorF(.22,.88,1,.30),
      rigidSupportSphere=ColorF(1,.32,.09,.80),rigidSupportCenter=ColorF(1,.85,.24,1),
      wheelFixed=ColorF(.38,.72,1,1),wheelSteer=ColorF(.23,1,.35,1),
      wheelUnknown=ColorF(1,.74,.25,1),
      wheelSuspension=ColorF(.73,.20,1,1),
      wheelRay=ColorF(.42,.16,.67,.85),
      wheelContact=ColorF(1,.58,1,1)
    }
  end
  return colors
end
local lastGeometryLines=0
local lastVluaTotal=0
local lastVluaEligible=0
local lastVluaNearby=0
local lastVluaLabels=0
local lastManualLabels=0
function M.snapshot()
  return {debugRouteLineCount=lastGeometryLines,
    debugLabels=lastVluaLabels+lastManualLabels,
    debugVluaTotal=lastVluaTotal,debugVluaEligible=lastVluaEligible,
    debugVluaNearby=lastVluaNearby,debugVluaLabels=lastVluaLabels,
    debugManualLabels=lastManualLabels}
end
local function label(p,msg)
  if not debugDrawer then return end
  local v=vec3(p.x,p.y,(p.z or 0)+2.3)
  local col=palette()
  if debugDrawer.drawTextAdvanced then
    debugDrawer:drawTextAdvanced(v,String(' '..msg..' '),col.label,
      true,false,col.backdrop)
  elseif debugDrawer.drawText then
    debugDrawer:drawText(v,msg,col.plain)
  end
end
-- Four world-space corners, not four V.mul / V.add vectors, four transient
-- pair tables and eight vec3s for each debug rectangle every render frame.
local function rect(car,col,extension)
  if not car.halfWidth or not car.frontExtent or not car.rearExtent then return end
  local s=car.state
  local p,f,r=s.pos,s.forward,s.right
  if not (p and f and r) then return end
  local extra=extension or 0
  local fw,bb,w=car.frontExtent+extra,car.rearExtent+extra,car.halfWidth
  local ax,ay,az=p.x+f.x*fw,p.y+f.y*fw,(p.z or 0)+f.z*fw+.12
  local bx,by,bz=p.x-f.x*bb,p.y-f.y*bb,(p.z or 0)-f.z*bb+.12
  local rx,ry,rz=r.x*w,r.y*w,r.z*w
  local a=vec3(ax+rx,ay+ry,az+rz)
  local b=vec3(ax-rx,ay-ry,az-rz)
  local c=vec3(bx-rx,by-ry,bz-rz)
  local d=vec3(bx+rx,by+ry,bz+rz)
  debugDrawer:drawLine(a,b,col,2)
  debugDrawer:drawLine(b,c,col,2)
  debugDrawer:drawLine(c,d,col,2)
  debugDrawer:drawLine(d,a,col,2)
end
-- Steering sight, distinct from both the blue lane line and the green
-- committed bypass. Magenta arrow is the exact direction used for ranking
-- far-ahead AI hazards; its base is the actual chassis front bumper.
local function sightArrow(car)
  if not car.frontExtent then return end
  local s=car.state
  local dx,dy=physics.trafficLookDirection(s,car.ai)
  local p=s.pos
  local fx,fy=s.forward.x,s.forward.y
  local baseX,baseY=p.x+fx*car.frontExtent,p.y+fy*car.frontExtent
  local length=8.5
  local ex,ey=baseX+dx*length,baseY+dy*length
  local z=(p.z or 0)+0.65
  local color=palette().sight
  debugDrawer:drawLine(vec3(baseX,baseY,z),vec3(ex,ey,z),color,3)
  local wing=1.35
  debugDrawer:drawLine(vec3(ex,ey,z),
    vec3(ex-dx*wing-dy*wing*0.55,ey-dy*wing+dx*wing*0.55,z),color,3)
  debugDrawer:drawLine(vec3(ex,ey,z),
    vec3(ex-dx*wing+dy*wing*0.55,ey-dy*wing-dx*wing*0.55,z),color,3)
end

-- COL debug uses the converter-normalized physical shape, not the shadow mesh.
-- Draw only nearby geometry when general fleet debug is enabled; no extra
-- physics, workers or collision-data IPC per render frame.
local function drawCOL(car,align,sweepFactor,sweepCurve,sweepSquish)
  local shape=car.vehicleDef and car.vehicleDef.collision
  local s=align and not car._offscreenFrozen and not car.paused and car.renderPose or car.state
  if not (shape and s and s.pos and s.right and s.forward and s.up) then return end
  local p,r,f,u=s.pos,s.right,s.forward,s.up
  local colors=palette()
  if sweepFactor>0 then
    local v=car.state.moveSpeed
    sweepFactor=sweepFactor*envelope.curveWeightGta(v.x,v.y,v.z,sweepCurve)
  end
  if debugDrawer.drawSphere then
    for i=1,#shape.spheres do
      local v=shape.spheres[i]
      local x=p.x+r.x*v[1]+f.x*v[2]+u.x*v[3]
      local y=p.y+r.y*v[1]+f.y*v[2]+u.y*v[3]
      local z=p.z+r.z*v[1]+f.z*v[2]+u.z*v[3]
      if sweepFactor>0 then
        local v=car.state.moveSpeed
        local startX,startY,startZ=x+v.x*sweepFactor*sweepSquish,y+v.y*sweepFactor*sweepSquish,z+v.z*sweepFactor*sweepSquish
        local endX,endY,endZ=x+v.x*sweepFactor,y+v.y*sweepFactor,z+v.z*sweepFactor
        debugDrawer:drawSphere(vec3(startX,startY,startZ),shape.spheres[i][4],colors.colSphere)
        if (endX-startX)^2+(endY-startY)^2+(endZ-startZ)^2>0.0001 then
          debugDrawer:drawSphere(vec3(endX,endY,endZ),shape.spheres[i][4],colors.colSphere)
          debugDrawer:drawLine(vec3(startX,startY,startZ),vec3(endX,endY,endZ),colors.colSphere,1)
        end
      else
        debugDrawer:drawSphere(vec3(x,y,z),v[4],colors.colSphere)
      end
    end
  end
  -- Aircraft rigid underside supports are separate COL primitives and must
  -- be visualized independently of the filtered hull collision geometry.
  local rotor=car._debugRotorSpheres
  if rotor and debugDrawer.drawSphere then
    for i=1,#rotor do
      local sp=rotor[i]
      local x=p.x-r.x*sp[1]-f.x*sp[2]+u.x*sp[3]
      local y=p.y-r.y*sp[1]-f.y*sp[2]+u.y*sp[3]
      local z=p.z-r.z*sp[1]-f.z*sp[2]+u.z*sp[3]
      debugDrawer:drawSphere(vec3(x,y,z),sp[4],colors.rotor)
    end
  end
  local underside=car._debugRigidUndersideSpheres
  if underside and debugDrawer.drawSphere then
    for i=1,#underside do
      local sp=underside[i]
      local x=p.x+r.x*sp[1]+f.x*sp[2]+u.x*sp[3]
      local y=p.y+r.y*sp[1]+f.y*sp[2]+u.y*sp[3]
      local z=p.z+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]
      debugDrawer:drawSphere(vec3(x,y,z),sp[4],colors.rigidSupportSphere)
      if debugDrawer.drawLine then
        local e=math.max(.035,sp[4]*.35)
        debugDrawer:drawLine(vec3(x-e,y,z),vec3(x+e,y,z),colors.rigidSupportCenter,2)
        debugDrawer:drawLine(vec3(x,y-e,z),vec3(x,y+e,z),colors.rigidSupportCenter,2)
      end
    end
  end
  local faces=shape.faces
  for i=1,#faces do
    local q=faces[i]
    for edge=0,2 do
      local a=edge*3+1
      local b=((edge+1)%3)*3+1
      debugDrawer:drawLine(
        vec3(p.x+r.x*q[a]+f.x*q[a+1]+u.x*q[a+2],
          p.y+r.y*q[a]+f.y*q[a+1]+u.y*q[a+2],
          p.z+r.z*q[a]+f.z*q[a+1]+u.z*q[a+2]),
        vec3(p.x+r.x*q[b]+f.x*q[b+1]+u.x*q[b+2],
          p.y+r.y*q[b]+f.y*q[b+1]+u.y*q[b+2],
          p.z+r.z*q[b]+f.z*q[b+1]+u.z*q[b+2]),colors.colFace,1)
    end
  end
end

function M.drawDummies(cars,routeOnlyId,visualAlignment)
  if not debugDrawer then return end
  local ref=lod.referencePosition(lod.camera())
  local labeled=0
  for _,car in ipairs(cars) do
    if car.state and not car._debugManualCar then
      local p=car.state.pos
      local d2=ref and ((p.x-ref.x)^2+(p.y-ref.y)^2) or 0
      if routeOnlyId==car.id or labeled<6 and d2<35^2 or car._debugManualAircraft then
        local pose=visualAlignment and not car._offscreenFrozen and not car.paused and car.renderPose or car.state
        dffDummyDebug.draw(car,pose)
        labeled=labeled+1
      end
    end
  end
end

function M.draw(cars,routeOnlyId,poseOverlay,backendClock,visualAlignment,sweepFactor,sweepCurve,sweepSquish)
  if not debugDrawer then return end
  local ref=lod.referencePosition(lod.camera())
  local col=palette()
  local vluaTotal,vluaEligible,vluaNearby=0,0,0
  local vluaLabels,manualLabels=0,0
  local routeLines=0
  for _,car in ipairs(cars) do
    local manual=car._debugManualAircraft or car._debugManualBoat or car._debugManualCar
    if not manual then vluaTotal=vluaTotal+1 end
    if car.state and not car.dormant then
      if not manual then vluaEligible=vluaEligible+1 end
      local p=car.state.pos
      local d2=ref and ((p.x-ref.x)^2+(p.y-ref.y)^2) or 0
      local close=not ref or d2<135^2
      if close then
        if not manual then vluaNearby=vluaNearby+1 end
        local labeled=manual and manualLabels or vluaLabels
        rect(car,car.ai and car.ai.braking and col.brake or col.chassis)
        if poseOverlay and not car._debugManualCar and car.renderPose and (labeled<15 or routeOnlyId==car.id)
            and (not ref or d2<55*55) then
          local age=handoffTimeline.lastPacketAge(car,backendClock)
          age=age and age*1000 or nil
          poseCompareDebug.draw(car.state,car.renderPose,car.halfWidth,
            car.frontExtent,car.rearExtent,0.9,'#'..tostring(car.id),age,nil,
            car._rawPresentationPacketAgeMs~=nil)
        end
        if (routeOnlyId~=nil and routeOnlyId==car.id) or (labeled<35 and d2<95^2) then
          if not car._debugManualCar then
            drawCOL(car,visualAlignment,sweepFactor or 0,sweepCurve or 0,sweepSquish or 0)
          end
        end
        if car._debugManualAircraft and (car._debugAircraftKind=='plane' or car._debugAircraftKind=='heli') then
          aircraftWheelDebug.draw(car,debugDrawer,col.wheelFixed,col.wheelSteer,
            col.wheelUnknown,col.wheelSuspension,col.wheelRay,col.wheelContact)
        end
        -- Debug only; don't draw 200 arrows per frame in a dense fleet.
        if labeled<35 and (routeOnlyId==nil or routeOnlyId==car.id or car._debugManualAircraft)
            and (not ref or d2<95^2) then
          if not car._debugManualAircraft and not car._debugManualBoat and not car._debugManualCar then sightArrow(car) end
        end
        if labeled<35 and (not ref or d2<95^2) then
          local status=car.disabled and 'DISABLED' or car.paused and 'PAUSED' or car.manualControlled and 'MANUAL'
            or (car.ai and car.ai.workerStatus) or 'DRIVE'
          local v=car.state.moveSpeed
          local speedFtS=v and math.sqrt(v.x*v.x+v.y*v.y+v.z*v.z)*50/0.3048 or 0
          local paused=stationaryGate.isSimulationPaused()
          local frozen=stationaryGate.isZeroFrozen(car)
          local hz=car._presentationMeasuredHz
          local measuredHz=(paused or frozen) and '0.0 Hz' or
            (hz and string.format('%.1f Hz',hz) or '-- Hz')
          local tier=paused and ' (simulation paused)' or frozen and ' (0 Hz tier)' or
            (car._cameraPresentationUncapped and ' (25 m uncapped)' or
              (stationaryGate.isActive(car) and (' ('..stationaryGate.getRate()..' Hz tier)') or ''))
          local msg
          if manual then
            local vehicleType=car._debugManualCar and 'CAR'
              or car._debugManualBoat and 'BOAT'
              or car._debugAircraftKind=='plane' and 'PLANE'
              or car._debugAircraftKind=='heli' and 'HELI'
              or car._debugAircraftKind=='hovercraft' and 'HOVERCRAFT' or 'AIRCRAFT'
            msg=string.format('GELUA %s #%s | %s | %.1f ft/s | -- Hz | MANUAL',
              vehicleType,tostring(car._debugEntityId or car.id),
              tostring(car.vehicleModel or '?'),speedFtS)
            local entry=geLua.get(car._debugEntityId)
            if entry then msg=msg..string.format(' | %.0f HP',entry.health) end
            local assignment=managedAI.status('gelua',car._debugEntityId)
            if assignment then msg=msg..' | '..assignment end
            if car.disabled then msg=msg..' | DISABLED' end
          else
            msg=string.format('#%d | %s | %.1f ft/s | %s%s | %s',car.id,
              tostring(car.vehicleModel or '?'),speedFtS,measuredHz,tier,status)
          end
          if not manual then
            msg=msg..string.format(' | %.0f HP',car.health)
          end
          if not manual and car._playerInteracted then
            local left=math.max(0,(car._playerInteractedUntil or backendClock or 0)-(backendClock or 0))
            msg=msg..(car._playerInteractedPermanent and ' [playerInteracted=true PERMANENT]'
              or string.format(' [playerInteracted=true %.1fs]',left))
          elseif not manual then
            msg=msg..' [playerInteracted=false]'
          end
          if car._vluaPhysicsSleeping then
            msg=msg..' [PHYS: SLEEP 0 Hz]'
          end
          local a=car.ai
          if a and (a.workerWait or 0)>0 then
            msg=msg..string.format(' [%.1fs]',a.workerWait)
          end
          if a and a.workerStatusCode==22 and a.path then
            msg=msg..' [NODE '..tostring(a.pathIndex or '?')..'/'..tostring(#a.path)..']'
          elseif a and a.workerStatusCode==26 then
            msg=msg..string.format(' [ALLOW %.1f m/s]',a.lastAllowedSpeed or 0)
          end
          if a and (a.workerBlocker or -1)>=0 then
            msg=msg..' [BLOCK #'..tostring(a.workerBlocker)..']'
          end
          -- Detour result is already GELua-owned, no per-frame worker IPC.
          -- Keep normal fleet labels compact; show details for stalled cars
          -- or the selected inspector vehicle.
          if a and a.workerReroutePending then msg=msg..' [REROUTE PENDING]' end
          local detour=car._detourStats
          if detour and detour.lastResult and (routeOnlyId==car.id
              or ((a and a.workerStatusCode) or 0)==12
              or speedFtS<0.65) then
            msg=msg..' [DETOUR '..tostring(detour.lastResult):sub(1,42)..']'
          end
          if a and (a.workerGreen or -1)>=0 then
            msg=msg..(a.workerGreen==1 and ' [GREEN]' or ' [RED]')
          end
          if car.signal then msg=msg..' [LIGHT '..tostring(car.signal.state)..']' end
          label(p,msg)
          if manual then manualLabels=manualLabels+1 else vluaLabels=vluaLabels+1 end
        end
        if car.ai and car.ai.path and (routeOnlyId==nil or routeOnlyId==car.id) then
          -- The centerline is still the normal cruising lane. Draw the
          -- full cached ROAD envelope alongside it, to show the outer limits
          -- a coordinated pair may use. Debug-only; no new road queries.
          local path=car.ai.path
          local first=math.max(2,(car.ai.pathIndex or 2)-2)
          local showRoadEdges=routeOnlyId==car.id
          local centerCol=col.center
          local edgeCol=col.road
          -- Fleet overview keeps the nearby road shape, not 28 segments for
          -- every one of 100 cars each frame. A selected car retains every
          -- original line and envelope, including distant path segments.
          local detail=routeOnlyId and 28 or (d2<35*35 and 18 or
            d2<65*65 and 9 or d2<100*100 and 4 or 0)
          for i=first,math.min(#path,first+detail) do
            local pa,pb=path[i-1],path[i]
            local a,b=pa and pa.pos,pb and pb.pos
            if a and b then
              debugDrawer:drawLine(vec3(a.x,a.y,a.z+.25),
                vec3(b.x,b.y,b.z+.25),centerCol,2)
              routeLines=routeLines+1
            end
            if showRoadEdges and pa and pb and pa.roadPos and pb.roadPos
                and pa.radius and pb.radius then
              local ax,ay,bx,by=pa.roadPos.x,pa.roadPos.y,pb.roadPos.x,pb.roadPos.y
              local dx,dy=bx-ax,by-ay
              local length=math.sqrt(dx*dx+dy*dy)
              if length>0.1 then
                local nx,ny=-dy/length,dx/length
                for side=-1,1,2 do
                  local ar,br=pa.radius*side,pb.radius*side
                  debugDrawer:drawLine(vec3(ax+nx*ar,ay+ny*ar,(pa.roadPos.z or 0)+.3),
                    vec3(bx+nx*br,by+ny*br,(pb.roadPos.z or 0)+.3),edgeCol,2)
                  routeLines=routeLines+1
                end
              end
            end
          end
        end
      end
    end
    -- V194: the retired dynamicPair subsystem no longer exists.  All active
    -- chassis/route debug is drawn above, without stale cross-module calls.
  end
  lastGeometryLines=routeLines
  lastVluaTotal=vluaTotal
  lastVluaEligible=vluaEligible
  lastVluaNearby=vluaNearby
  lastVluaLabels=vluaLabels
  lastManualLabels=manualLabels
end
return M
