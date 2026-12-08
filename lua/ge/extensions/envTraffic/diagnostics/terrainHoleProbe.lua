-- V292: capture-only diagnostic of possible TerrainBlock hole / heightmap ghosts.
-- Never modifies or invalidates the physics' accepted terrain heights.
-- Some BeamNG ray APIs do not disclose the hit object's class: a missing
-- castRayStatic result is evidence of disagreement, NOT definitive proof of
-- a TerrainBlock hole. Run with tunnel TSStatics removed for isolation.
local M={}
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local abs,sqrt,max=math.abs,math.sqrt,math.max
local DOWN={x=0,y=0,z=-1}
local UP={x=0,y=0,z=1}
local heightPoint={x=0,y=0,z=0}
local rayOrigin={x=0,y=0,z=0}
local SAMPLE_STRIDE=3 -- 30Hz manual physics -> about 10 diagnostic samples/s.
local MAX_USED_PER_KIND=4
local lastUsedTick=-1
local used={wheel={},body={}}
local function staticsAvailable() return terraEnvironment.hasStaticRays() end
local traceTick=-1
local worldHitCount=0
local worldHitSeen={}
function M.beginTick(tick)
  if traceTick~=tick then
    traceTick=tick
    worldHitCount=0
    worldHitSeen={}
  end
end
local function height(x,y,z)
  local result=terraEnvironment.getSurfaceHeightBelow(x,y,z)
  if result~=nil then return result,'returned' end
  return nil,'no_valid_height_or_query_unavailable'
end
local function castVertical(x,y,startZ,direction,distance)
  if not staticsAvailable() then return {status='ray_api_unavailable'} end
  local hit=terraEnvironment.castStaticRay(x,y,startZ,direction.x,direction.y,direction.z,distance)
  if hit==nil then return {status='ray_miss'} end
  return {status='ray_hit',hitZ=startZ+direction.z*hit,distanceM=hit}
end
-- For a claimed surface, ray in BOTH directions across a *narrow* slice.
-- The reverse ray catches surfaces accessible only from below; no long ray
-- from above the mountain is mistaken for a road/tunnel-roof contact.
local function verifyHeight(x,y,h)
  if h==nil then return nil end
  local above=castVertical(x,y,h+0.42,DOWN,0.84)
  local below=castVertical(x,y,h-0.42,UP,0.84)
  local nearest=nil
  if above.status=='ray_hit' then nearest=above.hitZ end
  if below.status=='ray_hit' and (not nearest or abs(below.hitZ-h)<abs(nearest-h)) then nearest=below.hitZ end
  local diff=nearest and abs(nearest-h) or nil
  local status
  if not staticsAvailable() then status='unverifiable_no_static_ray_api'
  elseif above.status=='ray_error' or below.status=='ray_error' then status='unverifiable_ray_error'
  elseif nearest==nil then status='height_without_nearby_static_ray'
  elseif diff<=.12 then status='height_matches_static_ray'
  else status='static_ray_hits_different_elevation' end
  return {status=status,downward=above,upward=below,closestHitZ=nearest,heightRayDifferenceM=diff}
end
local function checked(x,y,roadZ,extraHeight)
  local lowStart=roadZ+1.35
  local highStart=roadZ+(extraHeight or 40)
  local low,lowStatus=height(x,y,lowStart)
  local high,highStatus=height(x,y,highStart)
  local lv=verifyHeight(x,y,low)
  -- Querying above the mountain can return a ceiling or an underlying terrain
  -- heightmap despite the absence of real collision at the tunnel aperture.
  local hv
  if high~=nil and (low==nil or abs(high-low)>.08) then hv=verifyHeight(x,y,high)
  else hv=lv end
  local roadRay=castVertical(x,y,roadZ+.42,DOWN,1.15)
  return {lowStartZ=lowStart,lowHeightM=low,lowQueryStatus=lowStatus,lowStatic=lv,
    highStartZ=highStart,highHeightM=high,highQueryStatus=highStatus,highStatic=hv,
    roadRay=roadRay,roadReferenceZ=roadZ,
    upperDisagreesWithPhysical=(hv and hv.status=='height_without_nearby_static_ray') or false,
    staticRayObjectIdentity='unknown'}
end
function M.crosscheckUsed(kind,details,tick)
  if tick%SAMPLE_STRIDE~=0 or type(details)~='table'
    or details.reason~='accepted' or details.acceptedSource~='height' then return nil end
  if lastUsedTick~=tick then
    lastUsedTick=tick;used.wheel={};used.body={}
  end
  local seen=used[kind]
  if not seen then return nil end
  local probe=details.probe
  if not probe or seen[probe] then return nil end
  local count=0
  for _ in pairs(seen) do count=count+1 end
  if count>=MAX_USED_PER_KIND then return nil end
  seen[probe]=true
  local pt=details.point
  local h=details.acceptedHeight
  if not pt or type(h)~='number' then return nil end
  local terrainLayer=terraEnvironment.lookup(pt[1],pt[2])
  return {purpose='crosscheck_height_actually_accepted_by_physics',source=kind,probe=probe,
    terrainLayerIndex=terrainLayer,terrainMaskHole=terrainLayer==255,
    location={pt[1],pt[2],pt[3]},heightQueryStartZ=details.startZ,
    acceptedHeightM=h,acceptedSource=details.acceptedSource,
    physicalSurface=verifyHeight(pt[1],pt[2],h),
    -- Conservative: these events describe measurements, not interventions.
    affectsPhysics=false}
end
function M.crosscheckWorldHit(details)
  if traceTick<0 or traceTick%SAMPLE_STRIDE~=0 or not details or not details.hit
    or worldHitCount>=6 then return nil end
  local hit=details.hit
  if type(hit[1])~='number' or type(hit[2])~='number'
    or type(hit[3])~='number' then return nil end
  local x,y,z=hit[1],hit[2],hit[3]
  -- Avoid repeating the same approximate hit several times on adjacent COL spheres.
  local qx,qy=math.floor(x*2+.5),math.floor(y*2+.5)
  local key=tostring(qx)..':'..tostring(qy)..':'..tostring(math.floor(z*2+.5))
  if worldHitSeen[key] then return nil end
  worldHitSeen[key]=true
  worldHitCount=worldHitCount+1
  local h,status=height(x,y,z+.50)
  return {purpose='independent_height_and_ray_at_actual_world_probe_hit',
    tick=traceTick,position={x,y,z},originalProbeReason=details.reason,
    planeQuality=details.planeQuality,detectedNormal=details.normal,
    heightStartZ=z+.50,nearHitHeightM=h,heightQueryStatus=status,
    heightMinusRayHitM=h and h-z,
    physicalSurfaceAtHitElevation=verifyHeight(x,y,z),
    physicalSurfaceAtHeight=h and verifyHeight(x,y,h) or nil,
    affectsPhysics=false}
end
function M.scanAhead(s,contacts,tick,record)
  if tick%SAMPLE_STRIDE~=0 or not s or not s.pos or not record then return end
  local p,f,r=s.pos,s.forward,s.right
  local vx,vy=50*(s.moveSpeed and s.moveSpeed.x or 0),50*(s.moveSpeed and s.moveSpeed.y or 0)
  local speed=sqrt(vx*vx+vy*vy)
  local fx,fy=f.x,f.y
  local direction='vehicle_forward'
  if speed>2.0 then fx,fy=vx/speed,vy/speed;direction='motion_xy' end
  local l=sqrt(fx*fx+fy*fy)
  if l<1e-4 then fx,fy,l=0,1,1 end
  fx,fy=fx/l,fy/l
  local rx,ry=r.x,r.y
  local rl=sqrt(rx*rx+ry*ry)
  if rl<1e-4 then rx,ry,rl=fy,-fx,1 end
  rx,ry=rx/rl,ry/rl
  local roadZ=p.z-.82
  if contacts then
    for i=1,4 do
      local c=contacts[i]
      if c and c.hit and c.point and type(c.point.z)=='number' then roadZ=c.point.z;break end
    end
  end
  local positions={{'under_car',0,0},{'ahead_1_5m',1.5,0},
    {'ahead_3_5m',3.5,0},{'ahead_6m',6,0},
    {'ahead_left',3.5,-1.3},{'ahead_right',3.5,1.3}}
  for i=1,#positions do
    local item=positions[i]
    local x=p.x+fx*item[2]+rx*item[3]
    local y=p.y+fy*item[2]+ry*item[3]
    local terrainLayer=terraEnvironment.lookup(x,y)
    record('terrain_hole_corridor',{tick=tick,label=item[1],
      terrainLayerIndex=terrainLayer,terrainMaskHole=terrainLayer==255,
      positionXY={x,y},offsetForwardM=item[2],offsetRightM=item[3],
      scanDirection=direction,referenceRoadZ=roadZ,speedXYMps=speed,
      comparison=checked(x,y,roadZ,40),affectsPhysics=false})
  end
end
return M
