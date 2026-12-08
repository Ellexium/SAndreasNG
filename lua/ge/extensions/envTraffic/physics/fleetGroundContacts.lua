-- Wheel suspension contacts and terrain continuity: GE-side only.
-- Owns the reusable raycast vectors and wheel-ground sample scratch state.
local M={}
local core=require("envTraffic/physics/geRuntime")
local surfaceContinuity=require("envTraffic/physics/surfaceContinuity")
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local surfaceTrace=require("envTraffic/diagnostics/surfaceForensics")
local V=core.V
local GROUND_SAMPLE_EPS=0.22
local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end

local function surfaceHeight(x,y,startZ)
  if terraEnvironment.isHole(x,y) then return nil end
  local ctx=surfaceTrace.enabled() and surfaceTrace.getActive() or nil
  local timer=ctx and surfaceTrace.now() or nil
  local h=terraEnvironment.getSurfaceHeightBelow(x,y,startZ)
  if timer then surfaceTrace.heightTime(surfaceTrace.now()-timer) end
  return h
end
local function staticSurfaceHeight(x,y,startZ,reach)
  local ctx=surfaceTrace.enabled() and surfaceTrace.getActive() or nil
  local timer=ctx and surfaceTrace.now() or nil
  local h=terraEnvironment.getStaticGroundHeight(x,y,startZ,reach)
  if timer then surfaceTrace.staticTime(surfaceTrace.now()-timer) end
  return h
end
local function writeVec(v,x,y,z)
  if not v then return V.new(x,y,z) end
  v.x,v.y,v.z=x,y,z
  return v
end

local function surfaceNormal(x,y,z,out,source)
  local e=GROUND_SAMPLE_EPS
  local start=z+0.26
  local hp=surfaceHeight(x+e,y,start)
  local hm=surfaceHeight(x-e,y,start)
  local vp=surfaceHeight(x,y+e,start)
  local vm=surfaceHeight(x,y-e,start)
  if not hp or not hm or not vp or not vm or math.abs(hp-z)>0.35 or math.abs(hm-z)>0.35
    or math.abs(vp-z)>0.35 or math.abs(vm-z)>0.35 then
    surfaceTrace.normalUsedStatic(source,true)
    return writeVec(out,0,0,1) end
  surfaceTrace.normalUsedStatic(source,false)
  local nx,ny=-(hp-hm)/(2*e),-(vp-vm)/(2*e)
  local inv=1/math.sqrt(nx*nx+ny*ny+1)
  return writeVec(out,nx*inv,ny*inv,inv)
end

-- Ground support repeatedly requests the same 4-point surface normal
-- at each wheel and again at its projected suspension hit. Cache only
-- when the sample origin, confirmed surface height, and source agree inside
-- centimeter bounds. Road queries themselves are NOT cached or skipped.
local function wheelSurfaceNormal(car,wheelId,pass,x,y,z,source,out)
  local cache=car._groundNormalCache
  if not cache then cache={};car._groundNormalCache=cache end
  local key=(wheelId-1)*2+pass
  local entry=cache[key]
  if entry and entry.remaining>0 and entry.source==source
    and math.abs(entry.x-x)<=0.01 and math.abs(entry.y-y)<=0.01
    and math.abs(entry.z-z)<=0.008 then
    entry.remaining=entry.remaining-1
    return writeVec(out,entry.nx,entry.ny,entry.nz)
  end
  local normal=surfaceNormal(x,y,z,out,source)
  if not entry then entry={};cache[key]=entry end
  entry.x,entry.y,entry.z,entry.source=x,y,z,source
  entry.remaining=7  -- At most seven reuse calls between native-normal resamples.
  entry.nx,entry.ny,entry.nz=normal.x,normal.y,normal.z
  return normal
end

local function makeContact(car,wheelId,out)
  out.hit=false
  out.compression=nil;out.point=nil;out.pointRel=nil;out.normal=nil
  out.groundX=nil;out.groundY=nil;out.groundZ=nil;out.groundNormal=nil
  local s=car.state
  local h=s.handling
  local wp=assert(car.wheelLocals and car.wheelLocals[wheelId],'Missing converter wheel center')
  local pos,r,f,u=s.pos,s.right,s.forward,s.up
  local lx,ly=wp.x,wp.y
  local startZ=wp.z+h.suspensionUpperLimit
  local endZ=wp.z+h.suspensionLowerLimit-((car.wheelRadii and car.wheelRadii[wheelId]) or assert(car.wheelRadius,'Missing converter wheel radius'))
  local x0=pos.x+(r.x*lx+f.x*ly)+u.x*startZ
  local y0=pos.y+(r.y*lx+f.y*ly)+u.y*startZ
  local z0=pos.z+(r.z*lx+f.z*ly)+u.z*startZ
  local x1=pos.x+(r.x*lx+f.x*ly)+u.x*endZ
  local y1=pos.y+(r.y*lx+f.y*ly)+u.y*endZ
  local z1=pos.z+(r.z*lx+f.z*ly)+u.z*endZ
  local startWorld=writeVec(out._startWorld,x0,y0,z0);out._startWorld=startWorld
  local endWorld=writeVec(out._endWorld,x1,y1,z1);out._endWorld=endWorld
  out.start=startWorld;out.finish=endWorld
  local dx,dy,dz=x1-x0,y1-y0,z1-z0
  local lineLenSq=dx*dx+dy*dy+dz*dz
  if lineLenSq<1e-8 then return out end
  local centerZ=pos.z+(r.z*lx+f.z*ly)+u.z*wp.z
  local histories=car._surfaceHistories
  if not histories then histories={};car._surfaceHistories=histories end
  local gz,source=surfaceContinuity.sample(histories,wheelId,x0,y0,centerZ,
    surfaceHeight,staticSurfaceHeight,nil,surfaceTrace.getActive())
  if not gz then return out end
  local normal=wheelSurfaceNormal(car,wheelId,1,x0,y0,gz,source,out._normalScratch)
  out._normalScratch=normal
  out.groundX,out.groundY,out.groundZ,out.groundNormal=x0,y0,gz,normal
  local strokeLen=math.sqrt(lineLenSq)
  local denom=dx*normal.x+dy*normal.y+dz*normal.z
  if denom>=-0.20*strokeLen then return out end
  local t=((gz-z0)*normal.z)/denom
  if t< -0.03 or t>1.03 then return out end
  local p=clamp(t,0,1)
  local probeX,probeY=x0+dx*p,y0+dy*p
  local gz2,source2=surfaceContinuity.sample(histories,wheelId,probeX,probeY,centerZ,
    surfaceHeight,staticSurfaceHeight,nil,surfaceTrace.getActive())
  if not gz2 then return out end
  normal=wheelSurfaceNormal(car,wheelId,2,probeX,probeY,gz2,source2,normal)
  denom=dx*normal.x+dy*normal.y+dz*normal.z
  if denom>=-0.20*strokeLen then return out end
  t=((probeX-x0)*normal.x+(probeY-y0)*normal.y+(gz2-z0)*normal.z)/denom
  if t< -0.03 or t>1.03 then return out end
  t=clamp(t,0,1)
  local hx,hy,hz=x0+dx*t,y0+dy*t,z0+dz*t
  local ex,ey=hx-probeX,hy-probeY
  if ex*ex+ey*ey>0.09*0.09 then return out end
  local hit=writeVec(out._hitScratch,hx,hy,hz);out._hitScratch=hit
  local rel=writeVec(out._relScratch,hx-pos.x,hy-pos.y,hz-pos.z);out._relScratch=rel
  out.hit=true;out.compression=t;out.point=hit;out.pointRel=rel
  out.normal=normal
  return out
end

local function buildContacts(car)
  local traceCtx=surfaceTrace.enabled() and surfaceTrace.beginCar(car,'legacyContacts') or nil
  local c=car._physicalContactScratch
  if not c then c={{},{},{},{}};car._physicalContactScratch=c end
  for i=1,4 do makeContact(car,i,c[i]) end
  if traceCtx then surfaceTrace.finishCar(traceCtx,car,false) end
  return c
end

local function lightTireInput(car)
  -- The ordinary suspension builder has already queried these four footprints.
  -- No additional terrain calls and no fixed body-box recovery/velocity damping.
  local ground=car._lightGroundSamples
  if not ground then ground={};car._lightGroundSamples=ground end
  local normal
  for i=1,4 do
    local c=car.contacts and car.contacts[i]
    local sample=ground[i]
    if not sample then sample={};ground[i]=sample end
    if c and c.groundZ then
      sample.x,sample.y,sample.z,sample.hit=c.groundX,c.groundY,c.groundZ,true
      if not normal then normal=c.groundNormal end
    else
      sample.hit=false
    end
  end
  if normal then
    local input=car._lightTireInput
    if not input then input={wheels=assert(car.wheelLocals),radii=car.wheelRadii};car._lightTireInput=input end
    input.samples=ground;input.normal=normal;input.center=nil
    return input
  end
end
M.surfaceHeight=surfaceHeight
M.surfaceNormal=surfaceNormal
M.buildContacts=buildContacts
M.lightTireInput=lightTireInput

function M._installStartupTiming(C)
  C.wrap(M,'buildContacts','physics.fleetGroundContacts.buildContacts',false)
end
return M
