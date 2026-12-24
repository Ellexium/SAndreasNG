-- Shared wheel visual resolver for the procedural GTA traffic renderer.
-- The converter vehicle.json authors wheel dimensions and wheel centers.
-- Source DAE wheel_lf/rf/lr/rr parts provide the original visual meshes.
local M={}
local materials=require("envTraffic/presentation/materials")
M.TIRE="__envTraffic_generated_tire__"
M.RIM="__envTraffic_generated_rim__"
local tags={
  [1]={"lf","fl","front_left","frontleft"},
  [2]={"lr","rl","rear_left","rearleft"},
  [3]={"rf","fr","front_right","frontright"},
  [4]={"rr","rear_right","rearright"},
}
local function validPart(p)
  if not p then return false end
  for _,s in ipairs(p.submeshes or {}) do if #(s.faces or {})>=3 then return true end end
  return false
end
local function namedWheel(name,id)
  name=(name or ""):lower()
  if not (name:match("^wheel[_%-]") or name:match("^tire[_%-]") or name:match("^rim[_%-]")) then return false end
  for _,token in ipairs(tags[id]) do
    if name:match("^%w+[_%-]"..token.."$") or name:match("^%w+[_%-]"..token.."[_%-]")
        or name:match("^%w+[_%-]"..token.."%d") then return true end
  end
  return false
end
local function append(s,a,b,c,normal,uv1,uv2,uv3)
  local points={a,b,c}
  local uvs={uv1 or {0,0},uv2 or {1,0},uv3 or {0,1}}
  for i=1,3 do
    local idx=#s.verts
    s.verts[#s.verts+1]={x=points[i][1],y=points[i][2],z=points[i][3]}
    s.normals[#s.normals+1]={x=normal[1],y=normal[2],z=normal[3]}
    s.uvs[#s.uvs+1]={u=uvs[i][1],v=uvs[i][2]}
    s.faces[#s.faces+1]={v=idx,n=idx,u=idx}
  end
end
local function quad(s,a,b,c,d,n)
  append(s,a,b,c,n)
  append(s,a,c,d,n)
end
local function mesh(material)
  return {verts={},normals={},uvs={},faces={},material=material}
end
-- Only for *absent* authored DAE wheel geometry: true radius/tireWidth from
-- converter metadata, rendered as independently spinning/steering wheels.
function M.generatedWheel(radius,width)
  radius=math.max(0.10,math.min(1.5,tonumber(radius) or .3))
  width=math.max(.08,math.min(.65,tonumber(width) or .22))
  local n=24
  local half=width*.5
  local inner=radius*.64
  local tire,rim=mesh(M.TIRE),mesh(M.RIM)
  for i=0,n-1 do
    local a,b=2*math.pi*i/n,2*math.pi*(i+1)/n
    local ay,az,by,bz=math.cos(a),math.sin(a),math.cos(b),math.sin(b)
    local radiusNormal={0,math.cos((a+b)*.5),math.sin((a+b)*.5)}
    quad(tire,{-half,radius*ay,radius*az},{half,radius*ay,radius*az},
      {half,radius*by,radius*bz},{-half,radius*by,radius*bz},radiusNormal)
    for _,side in ipairs({-1,1}) do
      local x=half*side
      quad(tire,{x,radius*ay,radius*az},{x,radius*by,radius*bz},
        {x,inner*by,inner*bz},{x,inner*ay,inner*az},{side,0,0})
      -- The rim is a visible solid disk, rather than an empty ring.
      append(rim,{x,0,0},{x,inner*ay,inner*az},{x,inner*by,inner*bz},{side,0,0})
    end
    quad(rim,{-half,inner*ay,inner*az},{-half,inner*by,inner*bz},
      {half,inner*by,inner*bz},{half,inner*ay,inner*az},radiusNormal)
  end
  return {name="Converter wheel fallback",submeshes={tire,rim},triangles=(#tire.faces+#rim.faces)/3}
end

-- Geometry selection is per vehicle definition; parsing/asset caching is done
-- by the calling renderer. Converter wheel names are preferred, followed by
-- general wheel name conventions. Missing geometry gets a dimensioned wheel,
-- never a hard spawn failure or an unrelated body mesh.
function M.select(parsed,def,selectedExtras)
  -- Single-DAE schema 2 embeds alternative damaged meshes. Keep these out
  -- of the intact chassis/wheel PMs, without affecting legacy vehicles.
  local skip={}
  if def and def.damage and def.damage.embeddedInDae then
    for _,record in pairs(def.damage.parts or {}) do
      for _,name in ipairs(record.damObjects or {}) do skip[name:lower()]=true end
    end
  end
  -- Unified extras: exclude ALL unselected extras before body/wheel split.
  -- The selected subtree is merged into the body PM at spawn, not attached
  -- as separately transformed PMs. Older DAEs have no extraGeometry manifest.
  if def and def.extraGeometry then
    local selected={}
    for _,id in ipairs(selectedExtras or {}) do selected[id]=true end
    for id,objects in pairs(def.extraGeometry) do
      if not selected[id] then
        for _,name in ipairs(objects) do skip[name:lower()]=true end
      end
    end
  end
  local byLower={}
  for _,part in ipairs(parsed.parts or {}) do
    local key=(part.name or ""):lower()
    if not skip[key] then
    if not byLower[key] then byLower[key]={} end
    byLower[key][#byLower[key]+1]=part
    end
  end
  local used={}
  local wheels={}
  local generated=0
  for id=1,4 do
    local pieces={}
    local function add(part)
      if part and validPart(part) and not used[part] then
        used[part]=true; pieces[#pieces+1]=part
      end
    end
    for _,name in ipairs((def and def.visualWheelMeshes and def.visualWheelMeshes[id]) or {}) do
      for _,part in ipairs(byLower[name:lower()] or {}) do add(part) end
    end
    for _,part in ipairs(parsed.parts or {}) do
      if not skip[(part.name or ''):lower()] and namedWheel(part.name,id) then add(part) end
    end
    if #pieces==0 then
      pieces[1]=M.generatedWheel(def and def.radii and def.radii[id],
        def and def.wheelWidths and def.wheelWidths[id])
      generated=generated+1
    end
    wheels[id]=pieces
  end
  local body={}
  for _,part in ipairs(parsed.parts or {}) do
    -- Wheel-named but unmatched nodes must not stay welded into the body.
    if not used[part] and not skip[(part.name or ''):lower()]
        and not (part.name or ""):lower():match("^wheel[_%-]") then
      body[#body+1]=part
    end
  end
  return body,wheels,generated
end

-- Both renderers share this one-time wheel-mount calculation.  Most
-- converted wheel meshes are baked to source wheel centers, but other DAEs
-- may use wheel-local geometry. Detect which axes are actually authored before
-- trusting a DAE center rather than the converter metadata. Trust only
-- spatial axes that are demonstrably authored across opposing wheel corners.
local function centerOf(parts)
  local loX,loY,loZ=math.huge,math.huge,math.huge
  local hiX,hiY,hiZ=-math.huge,-math.huge,-math.huge
  for _,p in ipairs(parts or {}) do
    for _,s in ipairs(p.submeshes or {}) do
      for _,v in ipairs(s.verts or {}) do
        loX=math.min(loX,v.x);loY=math.min(loY,v.y);loZ=math.min(loZ,v.z)
        hiX=math.max(hiX,v.x);hiY=math.max(hiY,v.y);hiZ=math.max(hiZ,v.z)
      end
    end
  end
  if loX==math.huge then return {x=0,y=0,z=0} end
  return {x=(loX+hiX)*.5,y=(loY+hiY)*.5,z=(loZ+hiZ)*.5}
end
M.center=centerOf

function M.mounts(partsByCorner,def)
  local centers,available={},{}
  local mounted={}
  for id=1,4 do
    local p=partsByCorner[id] or {}
    local generated=#p==1 and p[1].name=="Converter wheel fallback"
    available[id]=not generated
    centers[id]=centerOf(p)
    local wp=def and def.wheels and def.wheels[id] or {x=0,y=0,z=0}
    mounted[id]={x=wp.x,y=wp.y,z=wp.z}
  end
  -- X/Y need independent evidence: a local-origin wheel does not author its
  -- placement at all.  Opposing corner separation proves an authored axis.
  local all=true
  for id=1,4 do if not available[id] then all=false end end
  local useX,useY=false,false
  if all and def and def.wheels then
    local left=(centers[1].x+centers[2].x)*.5
    local right=(centers[3].x+centers[4].x)*.5
    local front=(centers[1].y+centers[3].y)*.5
    local rear=(centers[2].y+centers[4].y)*.5
    local track=math.abs((def.wheels[3].x+def.wheels[4].x-def.wheels[1].x-def.wheels[2].x)*.5)
    local wheelbase=math.abs((def.wheels[1].y+def.wheels[3].y-def.wheels[2].y-def.wheels[4].y)*.5)
    -- DAE faces -Y and has positive X on the car's left.
    useX=(left-right)>math.max(.5,track*.5)
    useY=(rear-front)>math.max(.8,wheelbase*.5)
    for id=1,4 do
      local wp=def.wheels[id]
      local radius=def.radii and def.radii[id] or .35
      local tolerance=math.max(radius*2,.55)
      if math.abs(-centers[id].x-wp.x)>tolerance then useX=false end
      if math.abs(-centers[id].y-wp.y)>tolerance then useY=false end
    end
  end
  for id=1,4 do
    if useX then mounted[id].x=-centers[id].x end
    if useY then mounted[id].y=-centers[id].y end
  end
  return mounted,centers,{daeX=useX,daeY=useY}
end

-- Namespaced for each renderer to avoid cross-owner lifetime dependencies.
function M.ensureMaterial(kind,name,owned,runtime,protectMotionBlur)
  local mat=scenetree.findObject(name)
  if mat then return name end
  mat=createObject("Material")
  if not mat then return nil end
  mat:setField("mapTo",0,name)
  mat:setField("version",0,"1.5")
  mat:setField("baseColorFactor",0,kind==M.TIRE and "0.075 0.075 0.075 1" or "0.46 0.48 0.51 1")
  mat:setField("roughnessFactor",0,kind==M.TIRE and "0.88" or "0.36")
  mat:setField("metallicFactor",0,kind==M.TIRE and "0" or "0.65")
  mat:setField("doubleSided",0,"1")
  if protectMotionBlur then materials.tagMotionBlur(mat,7) end
  mat.canSave=false
  mat:registerObject(name)
  owned[name]=true
  mat:flush();mat:reload()
  runtime[#runtime+1]=mat
  return name
end

function M._installStartupTiming(C)
  C.wrap(M,'ensureMaterial','presentation.wheels.ensureMaterial',false)
end
return M
