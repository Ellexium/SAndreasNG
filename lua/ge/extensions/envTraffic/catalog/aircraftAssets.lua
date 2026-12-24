-- Catalog source for fixed-wing planes and hovercraft, no temporary model lists.
local M={}
local discovery=require('envTraffic/catalog/discovery')
local collisionDonor=require('envTraffic/catalog/collisionDonor')
local dae=require('envTraffic/presentation/daeVisual')
local rigidHull=require('envTraffic/physics/heliHullSupports')
local min,max,abs=math.min,math.max,math.abs
local function finite(x) return type(x)=='number' and x==x and abs(x)<100000 end
local function triplet(t)
  if type(t)~='table' then return end
  local x,y,z=tonumber(t[1]),tonumber(t[2]),tonumber(t[3])
  if finite(x) and finite(y) and finite(z) then return x,y,z end
end
local function lookup(kind)
  if kind=='plane' then return discovery.planes(),discovery.plane,'EnvTrafficAirplane' end
  if kind=='hovercraft' then return discovery.hovercrafts(),discovery.hovercraft,'EnvTrafficHovercraft' end
end
function M.catalog(kind)
  local rows=lookup(kind)
  local result={}
  for _,row in ipairs(rows or {}) do result[#result+1]=row.model end
  return result
end
function M.resolve(kind,id,full)
  id=tostring(id or ''):lower()
  if not id:match('^[%w_%-]+$') then return nil,'Unsafe aircraft model ID' end
  local _,find,format=lookup(kind)
  if not find then return nil,'Unsupported aircraft kind' end
  local row=find(id)
  if not row then return nil,'No '..kind..' descriptor for '..id..'; refresh catalog after installing converted assets' end
  local d=row.descriptor
  if full then
    local reason
    d,reason=discovery.loadDescriptor(row)
    if not d then return nil,reason end
  end
  local file=((d or {}).geometry or {}).dae
  if d.format~=format or type(file)~='string' or not file:match('^[%w_%-]+%.dae$') then
    return nil,'Invalid aircraft catalog model descriptor'
  end
  local path=row.base..file
  local found=FS and FS.fileExists and FS:fileExists(path)
  if not found then local ok,data=pcall(function() return readFile(path) end);found=ok and type(data)=='string' end
  if not found then return nil,'Aircraft DAE missing: '..path end
  if d.collision~='collision.json' and d.collision~=nil then return nil,'Invalid aircraft collision reference' end
  if type((d.handling or {}).rawLine)~='string' or type((d.flyingHandling or {}).rawLine)~='string' then
    return nil,'Missing base and $ handling lines in aircraft descriptor'
  end
  return {model=id,kind=kind,name=d.displayName or id,descriptor=d,base=row.base,dae=path}
end
local function readJson(file)
  local ok,d=pcall(function() return jsonReadFile(file) end)
  return ok and type(d)=='table' and d
end
local function wheelPartName(dummy)
  local prefix=dummy and dummy:match('^(wheel_%a%a)')
  if prefix=='wheel_lb' then return 'wheel_lr' end
  if prefix=='wheel_rb' then return 'wheel_rr' end
  return prefix
end
local function wheelMeshRadii(path)
  local parsed=dae.getParts(path)
  local radii={}
  if not parsed then return radii end
  for _,part in ipairs(parsed.parts) do
    local name=part.name:lower()
    if name:match('^wheel_%a%a$') then
      local low,high=math.huge,-math.huge
      for _,section in ipairs(part.submeshes) do
        for _,v in ipairs(section.verts) do
          low=min(low,v.z);high=max(high,v.z)
        end
      end
      local radius=(high-low)*.5
      if radius>.025 and radius<2.5 then radii[name]=radius end
    end
  end
  return radii
end
function M.geometry(asset)
  local d=asset.descriptor
  local geo=d.geometry or {}
  local bounds=geo.chassisBounds or geo.bounds or {}
  local bx,by,bz=triplet(bounds.minimum)
  local cx,cy,cz=triplet(bounds.maximum)
  if not bx or not cx or cx<=bx or cy<=by or cz<=bz then return nil,'Invalid converted chassis bounds' end
  local col=collisionDonor.load(asset,asset.kind)
  local tr=col and col.beamngTransform
  local physical=col and col.physical
  if not col or col.schemaVersion~=1 or col.coordinateSpace~='GTA_SA_vehicle_local'
      or type(tr)~='table' or tr.appliedToData~=false
      or type(tr.axisSigns)~='table' or tr.axisSigns[1]~=-1
      or tr.axisSigns[2]~=-1 or tr.axisSigns[3]~=1 or type(physical)~='table' then
    return nil,'Unsupported or missing converted Rockstar aircraft collision'
  end
  local scale=tonumber(tr.scale)
  if not scale or scale<=0 or scale>2 then return nil,'Invalid COL scale' end
  local shape={spheres={},faces={},groundSphereIndices={},source='rockstar_col'}
  for _,row in ipairs(physical.spheres or {}) do
    local x,y,z=triplet(row.center)
    local r=tonumber(row.radius)
    if x and finite(r) and r>.025 and r<15 and #shape.spheres<92 then
      shape.spheres[#shape.spheres+1]={x*scale,y*scale,z*scale,r*scale}
      shape.groundSphereIndices[#shape.groundSphereIndices+1]=#shape.spheres
    end
  end
  local mesh=physical.mesh or {}
  for _,face in ipairs(mesh.faces or {}) do
    if #shape.faces>=128 then break end
    local idx=face.indices
    if type(idx)=='table' and #idx==3 then
      local line={}
      for i=1,3 do
        local n=tonumber(idx[i])
        if n==nil then break end
        local x,y,z=triplet((mesh.vertices or {})[n+1])
        if not x then break end
        line[#line+1]=x*scale;line[#line+1]=y*scale;line[#line+1]=z*scale
      end
      if #line==9 then shape.faces[#shape.faces+1]=line end
    end
  end
  if #shape.spheres==0 then return nil,'Aircraft COL has no source physical spheres' end
  shape.donorModel=col.donorModel
  local meta=d.wheels or {}
  local unique=meta.uniqueContactPoints
  if meta.source~='rockstar_dff_wheel_dummies' or meta.coordinateSpace~='beamng_vehicle_local_meters'
      or meta.complete~=true or type(unique)~='table' or #unique==0 then
    return nil,'Aircraft DFF wheel metadata is unavailable or incomplete'
  end
  -- Legacy shared car wheel solver has four tire slots. Three-point gear uses
  -- three real contacts, never a duplicated tail wheel. Fifth/sixth DFF gear
  -- positions remain collision-supported but lack separate tire stages.
  local wheels,extras={},{}
  local slots={FL=1,RL=2,FR=3,RR=4}
  local baseRadius=min(.4,max(.12,(cx-bx)*.04))
  -- DAE wheel vertical spans provide measured radii; missing meshes use metadata.
  local meshRadii=wheelMeshRadii(asset.dae)
  -- The converter retains wheel dummies even on floatplanes. Only actual
  -- source DFF wheel meshes authorize the tire/suspension solver.
  local underside,undersideMode,undersideMetrics
  if asset.kind=='plane' then
    underside,undersideMode,undersideMetrics=rigidHull.fromAsset(asset,true,asset)
  else
    -- Hovercraft (Vortex) deliberately uses its authored DFF dummy contacts.
    -- Lack of visual wheel meshes must not reroute it into the airplane skid path.
    undersideMode='hovercraft_dummy_gear'
  end
  local rigidUnderside=asset.kind=='plane' and undersideMode=='hull_support' and underside
  if asset.kind=='plane' and undersideMode~='visual_wheels' and not rigidUnderside then
    return nil,'Wheel-less plane lacks a valid four-point DFF underside: '..tostring(undersideMode)
  end
  local measured=(meta.sourceWheelRenderMesh or {}).radiusBeamUnits
  if not finite(measured) or measured<=.025 or measured>=2.5 then measured=nil end
  for _,entry in ipairs(unique) do
    local nozzle=false
    if asset.kind=="plane" and asset.model:lower()=="hydra" then
      for _,dummy in ipairs(entry.sourceDummies or {}) do
        local part=wheelPartName(dummy)
        if part=="wheel_lm" or part=="wheel_rm" then nozzle=true;break end
      end
    end
    if not nozzle then
    local x,y,z=triplet(entry.position)
    local gx,gy,gz=triplet(entry.sourcePositionGta)
    if not x or not gx or abs(x+gx*scale)>.015 or abs(y+gy*scale)>.015
        or abs(z-gz*scale)>.015 then
      return nil,'DFF wheel-to-COL coordinate transform mismatch'
    end
    -- Prefer the converter's actual DFF wheel-render measurement. Older
    -- exports lacking sourceWheelRenderMesh keep the historical fallback.
    local radius=nil
    for _,dummy in ipairs(entry.sourceDummies or {}) do
      local r=meshRadii[wheelPartName(dummy)]
      if r then radius=radius and max(radius,r) or r end
    end
    radius=radius or measured or max(baseRadius,min(.4,max(0,z-bz)))
    local wheel={x=-x,y=-y,z=z,radius=radius,sourceDummies=entry.sourceDummies}
    local slot=nil
    for _,label in ipairs(entry.corners or {}) do
      if slots[label] and not wheels[slots[label]] then slot=slots[label];break end
    end
    if slot then wheels[slot]=wheel else extras[#extras+1]=wheel end
    end
  end
  local count=0
  for i=1,4 do if wheels[i] then count=count+1 end end
  if count<1 then return nil,'No physically usable landing wheel dummies' end
  -- Non-wheeled planes use only true DFF underside contacts, no fake tires.
  -- Keep original authored hull collision for side impacts and penetration checks.
  if rigidUnderside then
    local filtered={spheres={},faces=shape.faces,groundSphereIndices={},source='rockstar_col_plane_rigid_underside'}
    local excluded=0
    for _,sp in ipairs(shape.spheres) do
      local near=false
      for _,w in ipairs(rigidUnderside) do
        local dx,dy=sp[1]-w[1],sp[2]-w[2]
        local footprint=w[4]+min(sp[4],.55)+.20
        if dx*dx+dy*dy<=footprint*footprint
          and sp[3]<=w[3]+max(.18,w[4]*.55)
          and abs(sp[3]-w[3])<=sp[4]+w[4]+.18 then
          near=true;break
        end
      end
      if near then excluded=excluded+1 else
        filtered.spheres[#filtered.spheres+1]=sp
        filtered.groundSphereIndices[#filtered.groundSphereIndices+1]=#filtered.spheres
      end
    end
    if #filtered.spheres>0 then shape=filtered else excluded=0 end
    return {lower={-cx,-cy,bz},upper={-bx,-by,cz},
      halfWidth=(cx-bx)*.5,frontExtent=max(.1,-by),rearExtent=max(.1,cy),
      halfHeight=max(abs(bz),abs(cz)),collision=shape,collisionHull=shape,dummies=d.dummies,
      wheels={},wheelCount=0,sourceWheelCount=0,additionalWheels={},
      landingSupportMode='hull_support',rigidUndersideSpheres=rigidUnderside,
      undersideMetrics=undersideMetrics,excludedWheelAreaSpheres=excluded,
      source='catalog_dff_col',model=asset.model}
  end
  -- Collision spheres on/under the wheel assemblies are NOT body contacts.
  -- The tyre solver handles the four primary wheel slots; extra wheel dummies
  -- are deliberately not replaced with stationary COL spheres. Filter only
  -- the in-memory aircraft collision shapes, never the source collision.json.
  -- Use both a horizontal footprint and a vertical guard to avoid removing
  -- large belly/fuselage coverage merely because a wheel sits underneath it.
  local allWheels={}
  for i=1,4 do if wheels[i] then allWheels[#allWheels+1]=wheels[i] end end
  for _,w in ipairs(extras) do allWheels[#allWheels+1]=w end
  local filtered={spheres={},faces=shape.faces,groundSphereIndices={},source=shape.source}
  local excluded=0
  for _,sp in ipairs(shape.spheres) do
    local nearGear=false
    for _,w in ipairs(allWheels) do
      local dx,dy=sp[1]-w.x,sp[2]-w.y
      local footprint=w.radius+min(sp[4],.55)+.20
      local lowEnough=sp[3] <= w.z+max(.18,w.radius*.55)
      local verticallyNear=abs(sp[3]-w.z)<=sp[4]+w.radius+.18
      if dx*dx+dy*dy<=footprint*footprint and lowEnough and verticallyNear then
        nearGear=true
        break
      end
    end
    if nearGear then
      excluded=excluded+1
    else
      filtered.spheres[#filtered.spheres+1]=sp
      filtered.groundSphereIndices[#filtered.groundSphereIndices+1]=#filtered.spheres
    end
  end
  -- Never create a zero-sphere shape: a pathological model gets the original
  -- source collision rather than silently losing all wall contact probes.
  if #filtered.spheres>0 then shape=filtered else excluded=0 end
  local hullCollision={spheres=shape.spheres,faces=shape.faces,
    groundSphereIndices=shape.groundSphereIndices,source=shape.source}
  return {lower={-cx,-cy,bz},upper={-bx,-by,cz},
    halfWidth=(cx-bx)*.5,frontExtent=max(.1,-by),rearExtent=max(.1,cy),
    halfHeight=max(abs(bz),abs(cz)),collision=shape,collisionHull=hullCollision,dummies=d.dummies,wheels=wheels,
    wheelCount=count,sourceWheelCount=#unique,additionalWheels=extras,
    source='catalog_dff_col',model=asset.model,excludedWheelAreaSpheres=excluded}
end
return M
