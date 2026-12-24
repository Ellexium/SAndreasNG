-- Builds rigid proxy boxes from the undeformed JBeam body.

local M = {}
local math3d = require("atlasShared/math3d")
local structuralProtection=require("atlasShared/structuralProtection")

local MIN_HALF_EXTENT = 0.035
local BOX_OVERLAP = 0.055
local LOWER_UPPER_OVERLAP = 0.075
local PROXY_PAD = 0.035
local MAX_SLICES = 6
local MIN_SLICES = 5
local TARGET_SLICE_LENGTH = 0.72

local clamp=math3d.clamp
local quatRotate=math3d.quatRotate
local quatInvRotate=math3d.quatInvRotate
local component=math3d.component

local function resolveNodeCid(vdata,id)
  if id==nil then return nil end
  if type(id)=="table" then return id.cid end
  local node=vdata.nodes[id]
  if node then return node.cid end
  return tonumber(id)
end

local function numberFrom(v,a,b)
  local n=v[a]
  if n==nil then n=v[b] end
  return tonumber(n)
end

local function localPositionFromNode(node)
  if not node then return nil end
  local p=node.pos or node.position or node.initialPos
  if p then
    local x=numberFrom(p,"x",1)
    local y=numberFrom(p,"y",2)
    local z=numberFrom(p,"z",3)
    if x and y and z then return {x=x,y=y,z=z} end
  end
  local x=tonumber(node.x)
  local y=tonumber(node.y)
  local z=tonumber(node.z)
  if x and y and z then return {x=x,y=y,z=z} end
  return nil
end

local function bodyTopology(vehicleId)
  local vd=core_vehicle_manager.getVehicleData(vehicleId)
  local vdata=vd and vd.vdata
  if not vdata or not vdata.triangles or not vdata.nodes then return nil,"vehicle data has no nodes/triangles" end

  local nodeSet={}
  local nodeRecordByCid={}
  for _,node in pairs(vdata.nodes) do
    if node and node.cid~=nil then nodeRecordByCid[node.cid]=node end
  end

  for _,tri in pairs(vdata.triangles) do
    local pg=tri.pressureGroup
    if not (pg and tostring(pg):match("^_wheelPressureGroup%d+$")) then
      local a=resolveNodeCid(vdata,tri.id1 or tri[1])
      local b=resolveNodeCid(vdata,tri.id2 or tri[2])
      local c=resolveNodeCid(vdata,tri.id3 or tri[3])
      if a and b and c then
        nodeSet[a]=true; nodeSet[b]=true; nodeSet[c]=true
      end
    end
  end

  local ids={}
  for cid in pairs(nodeSet) do ids[#ids+1]=cid end
  table.sort(ids)
  return {nodeIds=ids,nodeRecordByCid=nodeRecordByCid,vdata=vdata}
end

local function median(values)
  if #values==0 then return 0 end
  table.sort(values)
  local n=#values
  local m=math.floor((n+1)*0.5)
  if n%2==1 then return values[m] end
  return (values[n/2]+values[n/2+1])*0.5
end

local function sampleCalibration(vehicle,q,points,maxSamples)
  maxSamples=maxSamples or 64
  local samples={}
  local dxs,dys,dzs={},{},{}
  local step=math.max(1,math.floor(#points/maxSamples))
  for i=1,#points,step do
    local p=points[i]
    if p.cid~=nil then
      local ok,live=pcall(function() return vehicle:getNodePosition(p.cid) end)
      if ok and live then
        local rx,ry,rz=quatRotate(q,p.x,p.y,p.z)
        local dx=(live.x or 0)-rx
        local dy=(live.y or 0)-ry
        local dz=(live.z or 0)-rz
        samples[#samples+1]={dx=dx,dy=dy,dz=dz}
        dxs[#dxs+1]=dx; dys[#dys+1]=dy; dzs[#dzs+1]=dz
        if #samples>=maxSamples then break end
      end
    end
  end
  if #samples<3 then return nil end

  -- getNodePosition() is vehicle-position-relative but already expressed in
  -- world axes. vdata node positions use the JBeam reference origin. Those
  -- origins are not guaranteed to coincide, so solve the translation before
  -- scoring quaternion convention. V039A omitted this and could choose the
  -- wrong convention while also shifting the whole compound sideways/upward.
  local tx,ty,tz=median(dxs),median(dys),median(dzs)
  local err=0
  for i=1,#samples do
    local a=samples[i]
    local ex,ey,ez=a.dx-tx,a.dy-ty,a.dz-tz
    err=err+ex*ex+ey*ey+ez*ez
  end
  local rms=math.sqrt(err/#samples)
  local ox,oy,oz=quatInvRotate(q,tx,ty,tz)
  return {
    rms=rms,samples=#samples,
    worldOffset={x=tx,y=ty,z=tz},
    localOffset={x=ox,y=oy,z=oz},
  }
end

-- A few micrometres of live-node motion must not make a conjugated pose win.
-- The inverse convention can score identically at headings close to 0/180,
-- then turn in the opposite direction once the vehicle starts steering.
local CONJUGATE_RMS_PENALTY=0.025 -- metres; preserve clearly better calibrations
local MIN_FORWARD_DOT=0.985       -- refuse visibly reversed local forward axes
local MIN_UP_DOT=0.95
local function poseMatchesNative(vehicle,q,mode)
  local ok,dir,up=pcall(function()
    return vehicle:getDirectionVector(),vehicle:getDirectionVectorUp()
  end)
  if not ok or not dir or not up then return true end
  local sign=(mode=='dirPosY' or mode=='dirPosYConjugate') and 1 or -1
  if mode=='fallbackRotation' or mode=='fallbackRotationConjugate' then
    -- A fallback has no known reference-forward sign; assess up only.
    local x,y,z=quatRotate(q,0,0,1)
    return x*up.x+y*up.y+z*up.z>=MIN_UP_DOT
  end
  local x,y,z=quatRotate(q,0,sign,0)
  local a,b,c=quatRotate(q,0,0,1)
  return x*dir.x+y*dir.y+z*dir.z>=MIN_FORWARD_DOT and
         a*up.x+b*up.y+c*up.z>=MIN_UP_DOT
end

local function chooseRotationCalibration(vehicle,points)
  local candidates={}
  local neg=math3d.vehicleDirectionQuat(vehicle,-1)
  local pos=math3d.vehicleDirectionQuat(vehicle,1)
  if neg then
    candidates[#candidates+1]={mode="dirNegY",q=neg}
    candidates[#candidates+1]={mode="dirNegYConjugate",q=math3d.conjugateQuat(neg)}
  end
  if pos then
    candidates[#candidates+1]={mode="dirPosY",q=pos}
    candidates[#candidates+1]={mode="dirPosYConjugate",q=math3d.conjugateQuat(pos)}
  end

  -- Last-resort compatibility candidates for unusual BeamNG builds/objects that
  -- do not expose live direction vectors. They are deliberately not preferred.
  local fq=math3d.vehicleRotation(vehicle)
  candidates[#candidates+1]={mode="fallbackRotation",q=fq}
  candidates[#candidates+1]={mode="fallbackRotationConjugate",q=math3d.conjugateQuat(fq)}

  local best=nil
  local rmsByMode={}
  for i=1,#candidates do
    local c=candidates[i]
    local cal=sampleCalibration(vehicle,c.q,points,64)
    rmsByMode[c.mode]=cal and cal.rms or -1
    if cal and poseMatchesNative(vehicle,c.q,c.mode) then
      local inverse=c.mode:find('Conjugate',1,true)~=nil
      local fallback=c.mode:find('fallbackRotation',1,true)~=nil
      local score=cal.rms+(inverse and CONJUGATE_RMS_PENALTY or 0)+
        ((neg or pos) and fallback and 0.05 or 0)
      if not best or score<best.score then
        best={mode=c.mode,cal=cal,score=score}
      end
    end
  end

  if not best then
    return {
      mode="dirNegY",
      localOffset={x=0,y=0,z=0},
      worldOffset={x=0,y=0,z=0},
      rms=-1,samples=0,rmsByMode=rmsByMode,
    }
  end

  return {
    mode=best.mode,
    localOffset=best.cal.localOffset,
    worldOffset=best.cal.worldOffset,
    rms=best.cal.rms,
    samples=best.cal.samples,
    rmsByMode=rmsByMode,
    conventionGuardM=CONJUGATE_RMS_PENALTY,
    directionNegYRms=rmsByMode.dirNegY or -1,
    directionPosYRms=rmsByMode.dirPosY or -1,
    directionNegYConjugateRms=rmsByMode.dirNegYConjugate or -1,
    directionPosYConjugateRms=rmsByMode.dirPosYConjugate or -1,
    fallbackRotationRms=rmsByMode.fallbackRotation or -1,
    fallbackRotationConjugateRms=rmsByMode.fallbackRotationConjugate or -1,
  }
end

local function applyLocalOffset(points,offset)
  local ox,oy,oz=offset.x,offset.y,offset.z
  for i=1,#points do
    local p=points[i]
    p.x=p.x+ox; p.y=p.y+oy; p.z=p.z+oz
  end
end

local function collectInitialPoints(vehicle,topology)
  local points={}
  for i=1,#topology.nodeIds do
    local cid=topology.nodeIds[i]
    local p=localPositionFromNode(topology.nodeRecordByCid[cid])
    if p then
      p.cid=cid
      local node=topology.nodeRecordByCid[cid]
      -- Original JBeam mass, when available in GE-side vehicle data. Never
      -- infer load-bearing capability from a part or node name.
      p.mass=tonumber(node.nodeWeight or node.nodeMass or node.mass or node.weight)
      points[#points+1]=p
    end
  end

  -- Fallback for unusual vehicle data where GE-side vdata has no reference
  -- positions. It is intentionally a build-time-only live-node read.
  if #points<8 then
    points={}
    local rawQ=math3d.vehicleDirectionQuat(vehicle,-1) or math3d.vehicleRotation(vehicle)
    for i=1,#topology.nodeIds do
      local cid=topology.nodeIds[i]
      local ok,live=pcall(function() return vehicle:getNodePosition(cid) end)
      if ok and live then
        local x,y,z=quatInvRotate(rawQ,live.x or 0,live.y or 0,live.z or 0)
        local node=topology.nodeRecordByCid[cid]
        points[#points+1]={cid=cid,x=x,y=y,z=z,
          mass=tonumber(node and (node.nodeWeight or node.nodeMass or node.mass or node.weight))}
      end
    end
  end
  return points
end

local function sortedValues(points,axis,filter)
  local out={}
  for i=1,#points do
    local p=points[i]
    if not filter or filter(p) then out[#out+1]=component(p,axis) end
  end
  table.sort(out)
  return out
end

local function quantileSorted(v,q)
  local n=#v
  if n==0 then return nil end
  if n==1 then return v[1] end
  local f=q*(n-1)+1
  local i=math.floor(f)
  local frac=f-i
  if i>=n then return v[n] end
  return v[i]*(1-frac)+v[i+1]*frac
end

local function robustExtent(points,axis,lowQ,highQ,filter)
  local v=sortedValues(points,axis,filter)
  if #v==0 then return nil,nil,0 end
  if #v<12 then return v[1],v[#v],#v end
  return quantileSorted(v,lowQ),quantileSorted(v,highQ),#v
end

local function addBox(boxes,longAxis,widthAxis,l0,l1,w0,w1,z0,z1,tier,sliceIndex)
  if not l0 or not l1 or not w0 or not w1 or not z0 or not z1 then return end
  if l1<l0 then l0,l1=l1,l0 end
  if w1<w0 then w0,w1=w1,w0 end
  if z1<z0 then z0,z1=z1,z0 end
  if l1-l0<MIN_HALF_EXTENT*2 or w1-w0<MIN_HALF_EXTENT*2 or z1-z0<MIN_HALF_EXTENT*2 then return end
  local lc=(l0+l1)*0.5
  local wc=(w0+w1)*0.5
  local zc=(z0+z1)*0.5
  local cx,cy=wc,lc
  if longAxis=="x" then cx,cy=lc,wc end
  local hx,hy,hz
  if longAxis=="x" then
    hx=(l1-l0)*0.5; hy=(w1-w0)*0.5; hz=(z1-z0)*0.5
  else
    hx=(w1-w0)*0.5; hy=(l1-l0)*0.5; hz=(z1-z0)*0.5
  end
  boxes[#boxes+1]={
    id=#boxes+1,
    slice=sliceIndex,
    tier=tier,
    cx=cx,cy=cy,cz=zc,
    hx=hx,hy=hy,hz=hz,
  }
end

local function buildBoxes(points)
  local minx,maxx=robustExtent(points,"x",0.01,0.99)
  local miny,maxy=robustExtent(points,"y",0.01,0.99)
  local minz,maxz=robustExtent(points,"z",0.01,0.99)
  if not minx or not miny or not minz then return nil,"not enough initial node positions" end

  local spanx=maxx-minx
  local spany=maxy-miny
  local longAxis,widthAxis,longMin,longMax
  if spanx>spany then
    longAxis,widthAxis,longMin,longMax="x","y",minx,maxx
  else
    longAxis,widthAxis,longMin,longMax="y","x",miny,maxy
  end
  local length=math.max(longMax-longMin,0.5)
  local slices=clamp(math.floor(length/TARGET_SLICE_LENGTH+0.5),MIN_SLICES,MAX_SLICES)
  local sliceLen=length/slices
  local zSpan=math.max(maxz-minz,0.25)
  local splitZ=minz+zSpan*0.52
  local boxes={}

  for s=1,slices do
    local core0=longMin+(s-1)*sliceLen
    local core1=(s==slices) and longMax or (longMin+s*sliceLen)
    local gather0=core0-sliceLen*0.18
    local gather1=core1+sliceLen*0.18
    local function inSlice(p)
      local l=component(p,longAxis)
      return l>=gather0 and l<=gather1
    end
    local function lowerFilter(p)
      return inSlice(p) and p.z<=splitZ+LOWER_UPPER_OVERLAP
    end
    local function upperFilter(p)
      return inSlice(p) and p.z>=splitZ-LOWER_UPPER_OVERLAP
    end

    local sliceZ0,sliceZ1=robustExtent(points,"z",0.02,0.985,inSlice)
    local lw0,lw1,lowerCount=robustExtent(points,widthAxis,0.035,0.965,lowerFilter)
    if lowerCount>=2 and lw0 and sliceZ0 and sliceZ1 then
      local lowerTop=math.min(splitZ+LOWER_UPPER_OVERLAP,sliceZ1+PROXY_PAD)
      addBox(boxes,longAxis,widthAxis,
        core0-BOX_OVERLAP,core1+BOX_OVERLAP,
        lw0-PROXY_PAD,lw1+PROXY_PAD,
        sliceZ0-PROXY_PAD,lowerTop,"lower",s)
    end

    local uw0,uw1,upperCount=robustExtent(points,widthAxis,0.06,0.94,upperFilter)
    if upperCount>=2 and uw0 and sliceZ0 and sliceZ1 and sliceZ1>splitZ+0.02 then
      local upperBottom=math.max(splitZ-LOWER_UPPER_OVERLAP,sliceZ0-PROXY_PAD)
      addBox(boxes,longAxis,widthAxis,
        core0-BOX_OVERLAP*0.7,core1+BOX_OVERLAP*0.7,
        uw0-PROXY_PAD,uw1+PROXY_PAD,
        upperBottom,sliceZ1+PROXY_PAD,"upper",s)
    end
  end

  if #boxes<3 then
    boxes={}
    addBox(boxes,longAxis,widthAxis,longMin,longMax,
      widthAxis=="x" and minx or miny,widthAxis=="x" and maxx or maxy,
      minz,maxz,"fallback",1)
  end

  return {
    boxes=boxes,
    longAxis=longAxis,widthAxis=widthAxis,
    bounds={minx=minx,maxx=maxx,miny=miny,maxy=maxy,minz=minz,maxz=maxz},
    sliceCount=slices,
  }
end

function M.build(vehicle,vehicleId)
  local topology,terr=bodyTopology(vehicleId)
  if not topology then return nil,terr end
  local points=collectInitialPoints(vehicle,topology)
  local protected=structuralProtection.classify(topology.nodeRecordByCid,topology.vdata.beams or {})
  for _,p in ipairs(points) do p.auxiliary=protected[p.cid] end
  if #points<8 then return nil,"fewer than 8 body nodes available" end

  -- Calibrate authored reference coordinates to the native live pose once.
  local calibration=chooseRotationCalibration(vehicle,points)
  applyLocalOffset(points,calibration.localOffset)

  local shape,serr=buildBoxes(points)
  if not shape or #shape.boxes==0 then return nil,serr or "box build failed" end

  return {
    points=points,
    boxes=shape.boxes,
    bounds=shape.bounds,
    longAxis=shape.longAxis,
    widthAxis=shape.widthAxis,
    sliceCount=shape.sliceCount,
    rotationMode=calibration.mode,
    calibration=calibration,
  }
end

return M
