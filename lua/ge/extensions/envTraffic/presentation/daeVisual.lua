-- EnvTraffic GTA vehicle COLLADA -> BeamNG ProceduralMesh data.
-- Reads converted traffic-car DAE parts, authored transforms, material slots,
-- normals and UVs for the standalone GTA SA ProceduralMesh vehicle renderer.

local M = {}
local startup_readFile=readFile

local tonumber, find, sub, match, gmatch = tonumber, string.find, string.sub, string.match, string.gmatch
local sin, cos, rad, sqrt = math.sin, math.cos, math.rad, math.sqrt

local buildParts

local function numbers(s)
  local out = {}
  for v in gmatch(s or "", "[^%s]+") do out[#out + 1] = tonumber(v) or 0 end
  return out
end

local function xmlName(s)
  if not s then return nil end
  return (s:gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&"))
end

-- 4x4 row-major matrices, COLLADA column-vector convention: p' = M * p.
local function ident() return {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1} end
local function copy16(a)
  local r = {}
  for i=1,16 do r[i]=a[i] end
  return r
end
local function mul(a,b)
  local r={}
  for i=0,3 do
    for j=0,3 do
      r[i*4+j+1] = a[i*4+1]*b[j+1] + a[i*4+2]*b[4+j+1] + a[i*4+3]*b[8+j+1] + a[i*4+4]*b[12+j+1]
    end
  end
  return r
end
local function translate(x,y,z) return {1,0,0,x, 0,1,0,y, 0,0,1,z, 0,0,0,1} end
local function scale(x,y,z) return {x,0,0,0, 0,y,0,0, 0,0,z,0, 0,0,0,1} end
local function rotate(x,y,z,deg)
  local l=sqrt(x*x+y*y+z*z)
  if l<1e-12 then return ident() end
  x,y,z=x/l,y/l,z/l
  local c,s=cos(rad(deg)),sin(rad(deg)); local t=1-c
  return {
    t*x*x+c,     t*x*y-s*z, t*x*z+s*y, 0,
    t*x*y+s*z,   t*y*y+c,   t*y*z-s*x, 0,
    t*x*z-s*y,   t*y*z+s*x, t*z*z+c,   0,
    0,0,0,1
  }
end

local function transformPoint(m,x,y,z,unit,up)
  local wx=(m[1]*x+m[2]*y+m[3]*z+m[4])*unit
  local wy=(m[5]*x+m[6]*y+m[7]*z+m[8])*unit
  local wz=(m[9]*x+m[10]*y+m[11]*z+m[12])*unit
  if up=="Y_UP" then wy,wz=-wz,wy end
  return wx,wy,wz
end

-- Inverse-transpose of the upper-left 3x3, for normals.
local function transformNormal(m,x,y,z,up)
  local a,b,c=m[1],m[2],m[3]
  local d,e,f=m[5],m[6],m[7]
  local g,h,i=m[9],m[10],m[11]
  local A=e*i-f*h; local B=-(d*i-f*g); local C=d*h-e*g
  local D=-(b*i-c*h); local E=a*i-c*g; local F=-(a*h-b*g)
  local G=b*f-c*e; local H=-(a*f-c*d); local I=a*e-b*d
  local det=a*A+b*B+c*C
  local nx,ny,nz
  if math.abs(det)>1e-12 then
    local inv=1/det
    -- (M^-1)^T * n == cofactor(M) / det * n
    nx=(A*x+B*y+C*z)*inv
    ny=(D*x+E*y+F*z)*inv
    nz=(G*x+H*y+I*z)*inv
  else
    nx,ny,nz=x,y,z
  end
  if up=="Y_UP" then ny,nz=-nz,ny end
  local l=sqrt(nx*nx+ny*ny+nz*nz)
  if l<1e-12 then return 0,0,1 end
  return nx/l,ny/l,nz/l
end

local function determinant3(m)
  return m[1]*(m[6]*m[11]-m[7]*m[10]) - m[2]*(m[5]*m[11]-m[7]*m[9]) + m[3]*(m[5]*m[10]-m[6]*m[9])
end

local function isCollisionName(name)
  local n=string.lower(name or "")
  return sub(n,1,9)=="collision" or sub(n,1,7)=="colmesh"
end

local function materialInfo(text)
  local names={}
  local materialEffect={}
  for attrs,inner in gmatch(text,'<material([^>]*)>(.-)</material>') do
    local id=xmlName(match(attrs,'id="([^"]+)"'))
    local name=xmlName(match(attrs,'name="([^"]+)"'))
    local effect=xmlName(match(inner,'<instance_effect[^>]-url="#([^"]+)"'))
    if id then
      names[id]=(name and name~="") and name or id
      if effect then materialEffect[id]=effect end
    end
  end

  -- COLLADA materials can name the UV semantic used by a texture (for example
  -- CHANNEL0 / UVMap). instance_material then binds that semantic to a concrete
  -- TEXCOORD input_set. The COLLADA binding selects the concrete TEXCOORD input set.
  local effectTexcoord={}
  for attrs,inner in gmatch(text,'<effect([^>]*)>(.-)</effect>') do
    local id=xmlName(match(attrs,'id="([^"]+)"'))
    if id then
      local diffuse=match(inner,'<diffuse[^>]*>(.-)</diffuse>')
      local texcoord=(diffuse and match(diffuse,'<texture[^>]-texcoord="([^"]+)"'))
        or match(inner,'<texture[^>]-texcoord="([^"]+)"')
      if texcoord then effectTexcoord[id]=xmlName(texcoord) end
    end
  end

  local materialTexcoord={}
  for matId,effectId in pairs(materialEffect) do
    if effectTexcoord[effectId] then materialTexcoord[matId]=effectTexcoord[effectId] end
  end
  return names,materialTexcoord
end

-- Walk visual scene while preserving node transforms and instance material bindings.
local function sceneInstances(text)
  local s0=find(text,"<library_visual_scenes",1,true)
  if not s0 then return {} end
  local s1=find(text,"</library_visual_scenes>",s0,true) or #text
  local scene=sub(text,s0,s1)
  local out={}
  local stack={{m=ident(),col=false,lod=nil}}
  local currentInst=nil
  local currentMatBinding=nil
  local pos=1
  while true do
    local a,b,close,tag,attrs,selfClose=find(scene,"<(/?)([%w_]+)([^>]-)(/?)>",pos)
    if not a then break end
    pos=b+1
    local top=stack[#stack]
    if tag=="node" then
      if close=="/" then
        if #stack>1 then stack[#stack]=nil end
      else
        local name=xmlName(match(attrs,'name="([^"]*)"') or match(attrs,'id="([^"]*)"') or "")
        -- Numeric suffixes are routinely part of authored mesh identities:
        -- chassis_2, fara444, door_lf_ok_2, etc.  They are NOT LOD levels.
        -- Only an explicit LOD token is eligible to select a detail branch.
        local lower=name:lower()
        local lod=tonumber(match(lower,"^lod[_%-]?(%d+)$")
          or match(lower,"[_%-]lod[_%-]?(%d+)$"))
        local entry={m=copy16(top.m),col=top.col or isCollisionName(name),lod=lod or top.lod,name=name}
        if selfClose~="/" then stack[#stack+1]=entry end
      end
    elseif close~="/" and (tag=="matrix" or tag=="translate" or tag=="rotate" or tag=="scale") then
      local e=find(scene,"</"..tag..">",pos,true)
      local v=numbers(sub(scene,pos,(e or pos)-1))
      local t
      if tag=="matrix" and #v>=16 then t=v
      elseif tag=="translate" and #v>=3 then t=translate(v[1],v[2],v[3])
      elseif tag=="rotate" and #v>=4 then t=rotate(v[1],v[2],v[3],v[4])
      elseif tag=="scale" and #v>=3 then t=scale(v[1],v[2],v[3]) end
      if t then top.m=mul(top.m,t) end
      if e then pos=e end
    elseif tag=="instance_geometry" then
      if close=="/" then
        currentInst=nil
        currentMatBinding=nil
      elseif close~="/" then
        local url=match(attrs,'url="#([^"]+)"')
        if url then
          currentInst={geom=xmlName(url),m=copy16(top.m),col=top.col,lod=top.lod,name=top.name,materialMap={}}
          out[#out+1]=currentInst
          currentMatBinding=nil
          if selfClose=="/" then currentInst=nil end
        end
      end
    elseif tag=="instance_material" and currentInst then
      if close=="/" then
        currentMatBinding=nil
      elseif close~="/" then
        local symbol=xmlName(match(attrs,'symbol="([^"]+)"'))
        local target=xmlName(match(attrs,'target="#([^"]+)"'))
        if symbol and target then
          currentMatBinding={target=target,uvBySemantic={},onlyUvSet=nil,uvBindingCount=0}
          currentInst.materialMap[symbol]=currentMatBinding
          if selfClose=="/" then currentMatBinding=nil end
        end
      end
    elseif tag=="bind_vertex_input" and close~="/" and currentMatBinding then
      local semantic=xmlName(match(attrs,'semantic="([^"]+)"'))
      local inputSemantic=match(attrs,'input_semantic="([^"]+)"')
      local inputSet=tonumber(match(attrs,'input_set="(%d+)"') or "")
      if semantic and inputSemantic=="TEXCOORD" and inputSet~=nil then
        currentMatBinding.uvBySemantic[semantic]=inputSet
        currentMatBinding.uvBindingCount=currentMatBinding.uvBindingCount+1
        currentMatBinding.onlyUvSet=inputSet
      end
    end
  end
  return out
end



local function selectedInstances(text)
  local inst=sceneInstances(text)
  -- LOD 0 is the highest-detail authored branch.  Keep untagged nodes
  -- regardless: a model can have an LOD-specific body plus untagged wheels,
  -- glass, accessories, and other required geometry.
  local best=nil
  for _,it in ipairs(inst) do
    if not it.col and it.lod~=nil and (best==nil or it.lod<best) then best=it.lod end
  end
  local selected={}
  for _,it in ipairs(inst) do
    if not it.col and (best==nil or it.lod==nil or it.lod==best) then selected[#selected+1]=it end
  end
  return selected,inst
end

local function geometryBody(text,id)
  local pat=id:gsub("(%W)","%%%1")
  local a=find(text,'<geometry[^>]-id="'..pat..'"')
  if not a then return nil end
  local e=find(text,"</geometry>",a,true)
  return e and sub(text,a,e) or nil
end

local function parseSources(body)
  local sources={}
  for attrs,inner in gmatch(body,'<source([^>]*)>(.-)</source>') do
    local sid=xmlName(match(attrs,'id="([^"]+)"'))
    if sid then
      local arr=match(inner,"<float_array[^>]*>(.-)</float_array>")
      local acc=match(inner,"<accessor([^>]*)>") or ""
      local stride=tonumber(match(acc,'stride="(%d+)"')) or 1
      local offset=tonumber(match(acc,'offset="(%d+)"')) or 0
      sources[sid]={values=numbers(arr),stride=stride,offset=offset}
    end
  end
  local vertices={}
  for attrs,inner in gmatch(body,'<vertices([^>]*)>(.-)</vertices>') do
    local vid=xmlName(match(attrs,'id="([^"]+)"'))
    if vid then
      local sems={}
      for inputTag in gmatch(inner,"<input[^>]*>") do
        local sem=match(inputTag,'semantic="([^"]+)"')
        local src=xmlName(match(inputTag,'source="#([^"]+)"'))
        if sem and src then sems[sem]=src end
      end
      vertices[vid]=sems
    end
  end
  return sources,vertices
end

local function tuple(src,idx,n)
  if not src then return nil end
  local base=src.offset + idx*src.stride
  local v=src.values
  if base+1>#v then return nil end
  if n==2 then return v[base+1] or 0,v[base+2] or 0 end
  return v[base+1] or 0,v[base+2] or 0,v[base+3] or 0
end

local function faceNormal(ax,ay,az,bx,by,bz,cx,cy,cz)
  local ux,uy,uz=bx-ax,by-ay,bz-az
  local vx,vy,vz=cx-ax,cy-ay,cz-az
  local nx=uy*vz-uz*vy; local ny=uz*vx-ux*vz; local nz=ux*vy-uy*vx
  local l=sqrt(nx*nx+ny*ny+nz*nz)
  if l<1e-12 then return 0,0,1 end
  return nx/l,ny/l,nz/l
end

local function sectionFor(sections,order,material,candidates)
  local s=sections[material]
  if not s then
    s={verts={},normals={},uvs={},faces={},material=material,materialCandidates=candidates or {material}}
    sections[material]=s; order[#order+1]=s
  end
  return s
end

local windingFixes=0 -- Legacy diagnostic retained for compatibility; no per-face repair.
local globalWindingFlips=0
local uvBindingHits=0
local uvBindingMisses=0
local uvSetFallbacks=0
local uvVFlips=0
-- BeamNG's TSShape/Collada import path effectively presents V in the opposite
-- orientation from raw COLLADA UVs when the same triangles are fed directly to
-- ProceduralMesh. Keep this ON for the converted GTA vehicle assets.
local flipV=true
-- Likewise, ProceduralMesh's visible front-face convention for these imported
-- triangles is opposite the canonical DAE order we derive below. Flip the final
-- submitted winding by default, while keeping each corner's UV/normal attached.
local flipWinding=true

local function appendTriangle(section,corners,m,unit,up,mirrored)
  local ord=mirrored and {1,3,2} or {1,2,3}
  local wp={}
  for oi=1,3 do
    local c=corners[ord[oi]]
    local x,y,z=transformPoint(m,c.px,c.py,c.pz,unit,up)
    wp[oi]={x=x,y=y,z=z,c=c}
  end

  -- Do not infer face winding from averaged vertex normals. Smooth/authored
  -- normals can point against a triangle's geometric face normal, and flipping
  -- only those triangles makes isolated faces disappear under backface culling.
  -- Preserve the source triangle order, aside from mirrored-node transforms.
  local fnx,fny,fnz=faceNormal(wp[1].x,wp[1].y,wp[1].z,wp[2].x,wp[2].y,wp[2].z,wp[3].x,wp[3].y,wp[3].z)

  -- ProceduralMesh uses the opposite submitted winding from the source DAE
  -- convention for these assets. Flip every triangle uniformly, keeping each
  -- corner's position, authored normal, and UV attached to that corner.
  if flipWinding then
    wp[2],wp[3]=wp[3],wp[2]
    globalWindingFlips=globalWindingFlips+1
    fnx,fny,fnz=faceNormal(wp[1].x,wp[1].y,wp[1].z,wp[2].x,wp[2].y,wp[2].z,wp[3].x,wp[3].y,wp[3].z)
  end

  for oi=1,3 do
    local w=wp[oi]; local c=w.c
    local nx,ny,nz=fnx,fny,fnz
    if c.nx then nx,ny,nz=transformNormal(m,c.nx,c.ny,c.nz,up) end
    local idx=#section.verts -- zero based index before append
    section.verts[#section.verts+1]={x=w.x,y=w.y,z=w.z}
    section.normals[#section.normals+1]={x=nx,y=ny,z=nz}
    local uvV=c.v or 0
    if flipV then uvV=1-uvV; uvVFlips=uvVFlips+1 end
    section.uvs[#section.uvs+1]={u=c.u or 0,v=uvV}
    section.faces[#section.faces+1]={v=idx,n=idx,u=idx}
  end
end

local function parseGeometry(body,inst,materials,materialTexcoords,unit,up,sections,order)
  local sources,vertices=parseSources(body)
  local kinds={"triangles","polylist","polygons"}
  for _,kind in ipairs(kinds) do
    local patt="<"..kind.."([^>]*)>(.-)</"..kind..">"
    for attrs,pbody in gmatch(body,patt) do
      local symbol=xmlName(match(attrs,'material="([^"]+)"')) or ""
      local binding=inst.materialMap[symbol]
      local target=(type(binding)=="table" and binding.target) or binding
      local resolved=(target and materials[target]) or nil
      local material=resolved or target or symbol
      if material=="" or not material then material="WarningMaterial" end
      local candidates={}
      local function addCandidate(v)
        if not v or v=="" then return end
        for _,x in ipairs(candidates) do if x==v then return end end
        candidates[#candidates+1]=v
      end
      addCandidate(resolved); addCandidate(target); addCandidate(symbol); addCandidate(material)
      local section=sectionFor(sections,order,material,candidates)

      local stride=0
      local posOff,posSrc=nil,nil
      local normOff,normSrc=nil,nil
      local uvOff,uvSrc=nil,nil
      local uvChoices={}
      local uvSetBest=999
      for inputTag in gmatch(pbody,"<input[^>]*>") do
        local sem=match(inputTag,'semantic="([^"]+)"')
        local off=tonumber(match(inputTag,'offset="(%d+)"') or "0") or 0
        local srcId=xmlName(match(inputTag,'source="#([^"]+)"'))
        if off+1>stride then stride=off+1 end
        if sem=="VERTEX" then
          posOff=off
          local vi=vertices[srcId] or {}
          posSrc=sources[vi.POSITION or srcId]
          if not normSrc and vi.NORMAL then normOff,normSrc=off,sources[vi.NORMAL] end
          if vi.TEXCOORD and not uvChoices[0] then uvChoices[0]={off=off,src=sources[vi.TEXCOORD]} end
        elseif sem=="POSITION" then posOff,posSrc=off,sources[srcId]
        elseif sem=="NORMAL" then normOff,normSrc=off,sources[srcId]
        elseif sem=="TEXCOORD" then
          local set=tonumber(match(inputTag,'%sset="(%d+)"') or "0") or 0
          uvChoices[set]={off=off,src=sources[srcId]}
          if set<uvSetBest then uvSetBest=set end
        end
      end

      -- Resolve the UV set exactly the way COLLADA describes it:
      -- effect texture texcoord semantic -> bind_vertex_input -> TEXCOORD set.
      local desiredUvSet=nil
      if type(binding)=="table" then
        local texSemantic=target and materialTexcoords[target]
        if texSemantic and binding.uvBySemantic[texSemantic]~=nil then
          desiredUvSet=binding.uvBySemantic[texSemantic]
          uvBindingHits=uvBindingHits+1
        elseif binding.uvBindingCount==1 and binding.onlyUvSet~=nil then
          desiredUvSet=binding.onlyUvSet
          uvBindingHits=uvBindingHits+1
        elseif binding.uvBindingCount>0 then
          uvBindingMisses=uvBindingMisses+1
        end
      end
      local chosen=desiredUvSet~=nil and uvChoices[desiredUvSet]
      if not chosen then
        if desiredUvSet~=nil then uvSetFallbacks=uvSetFallbacks+1 end
        chosen=uvChoices[0]
        if not chosen and uvSetBest<999 then chosen=uvChoices[uvSetBest] end
      end
      if chosen then uvOff,uvSrc=chosen.off,chosen.src end
      if stride>0 and posOff and posSrc then
        local function corner(p,base)
          local pi=p[base+posOff+1]
          if pi==nil then return nil end
          local px,py,pz=tuple(posSrc,pi,3)
          if px==nil then return nil end
          local c={px=px,py=py,pz=pz}
          if normSrc and normOff then
            local ni=p[base+normOff+1]
            if ni~=nil then c.nx,c.ny,c.nz=tuple(normSrc,ni,3) end
          end
          if uvSrc and uvOff then
            local ui=p[base+uvOff+1]
            if ui~=nil then c.u,c.v=tuple(uvSrc,ui,2) end
          end
          return c
        end
        local mirrored=determinant3(inst.m)<0
        local function emitPoly(p,base,n)
          local c0=corner(p,base)
          if not c0 then return end
          for k=1,n-2 do
            local c1=corner(p,base+k*stride)
            local c2=corner(p,base+(k+1)*stride)
            if c1 and c2 then appendTriangle(section,{c0,c1,c2},inst.m,unit,up,mirrored) end
          end
        end
        if kind=="triangles" then
          local p=numbers(match(pbody,"<p>(.-)</p>") or "")
          local nvert=math.floor(#p/stride)
          for v=0,nvert-3,3 do emitPoly(p,v*stride,3) end
        elseif kind=="polylist" then
          local counts=numbers(match(pbody,"<vcount>(.-)</vcount>") or "")
          local p=numbers(match(pbody,"<p>(.-)</p>") or "")
          local base=0
          for _,n in ipairs(counts) do
            if n>=3 then emitPoly(p,base,n) end
            base=base+n*stride
          end
        else
          for ptxt in gmatch(pbody,"<p>(.-)</p>") do
            local p=numbers(ptxt); local n=math.floor(#p/stride)
            if n>=3 then emitPoly(p,0,n) end
          end
        end
      end
    end
  end
end

function M.parse(text)
  windingFixes=0
  globalWindingFlips=0
  uvBindingHits=0
  uvBindingMisses=0
  uvSetFallbacks=0
  uvVFlips=0
  local up=match(text,"<up_axis>%s*([%w_]+)%s*</up_axis>") or "Z_UP"
  local unit=tonumber(match(text,'<unit[^>]-meter="([%d%.eE%-]+)"') or "1") or 1
  local materials,materialTexcoords=materialInfo(text)
  local selected=selectedInstances(text)

  local sections,order={},{}
  local geomCache={}
  for _,it in ipairs(selected) do
    local body=geomCache[it.geom]
    if body==nil then body=geometryBody(text,it.geom) or false; geomCache[it.geom]=body end
    if body then parseGeometry(body,it,materials,materialTexcoords,unit,up,sections,order) end
  end

  local tris=0
  for i=#order,1,-1 do
    local s=order[i]
    if #s.faces<3 then table.remove(order,i) else tris=tris+math.floor(#s.faces/3) end
  end
  if tris==0 then return nil,"no visible triangles" end
  return {
    submeshes=order,triangles=tris,materials=#order,windingFixes=windingFixes,
    globalWindingFlips=globalWindingFlips,flipWinding=flipWinding,
    uvBindingHits=uvBindingHits,uvBindingMisses=uvBindingMisses,
    uvSetFallbacks=uvSetFallbacks,uvVFlips=uvVFlips,flipV=flipV
  }
end


-- Variant used by moving compound visuals such as the SA traffic car.  Unlike
-- M.parse(), which flattens the entire COLLADA scene by material, this preserves
-- the visual-scene node/part boundary while still baking each node's authored
-- transform into the returned vertices.  That lets callers keep a rigid body as
-- one ProceduralMesh while promoting localized wheel meshes to independently
-- transformed ProceduralMeshes.
function M.parseParts(text,selectedNames)
  windingFixes=0
  globalWindingFlips=0
  uvBindingHits=0
  uvBindingMisses=0
  uvSetFallbacks=0
  uvVFlips=0

  local up=match(text,"<up_axis>%s*([%w_]+)%s*</up_axis>") or "Z_UP"
  local unit=tonumber(match(text,'<unit[^>]-meter="([%d%.eE%-]+)"') or "1") or 1
  local materials,materialTexcoords=materialInfo(text)
  local selected,nativeInstances=selectedInstances(text)

  local parts={}
  local byName={}
  local geomCache={}
  local totalTris=0
  local totalSubmeshes=0

  for index,it in ipairs(selected) do
    if not selectedNames or selectedNames[it.name] then
      local body=geomCache[it.geom]
    if body==nil then body=geometryBody(text,it.geom) or false; geomCache[it.geom]=body end
    if body then
      local sections,order={},{}
      parseGeometry(body,it,materials,materialTexcoords,unit,up,sections,order)

      local tris=0
      for i=#order,1,-1 do
        local s=order[i]
        if #s.faces<3 then
          table.remove(order,i)
        else
          tris=tris+math.floor(#s.faces/3)
        end
      end

      if tris>0 then
        local name=(it.name and it.name~="" and it.name) or it.geom or ("part_"..tostring(index))
        local part=byName[name]
        if not part then
          part={name=name,geom=it.geom,submeshes={},triangles=0}
          byName[name]=part
          parts[#parts+1]=part
        end
        for _,s in ipairs(order) do
          part.submeshes[#part.submeshes+1]=s
          totalSubmeshes=totalSubmeshes+1
        end
        part.triangles=part.triangles+tris
        totalTris=totalTris+tris
      end
    end
    end
  end

  if totalTris==0 then return nil,"no visible triangles" end
  local nativeMeshNames={}
  if byName.misc_a then
    local seen={}
    for _,instance in ipairs(nativeInstances) do
      local name=instance.name
      if name and name~='' and not seen[name] then
        seen[name]=true;nativeMeshNames[#nativeMeshNames+1]=name
      end
    end
  end
  return {
    parts=parts,byName=byName,triangles=totalTris,submeshes=totalSubmeshes,
    nativeMeshNames=nativeMeshNames,
    windingFixes=windingFixes,globalWindingFlips=globalWindingFlips,
    flipWinding=flipWinding,uvBindingHits=uvBindingHits,
    uvBindingMisses=uvBindingMisses,uvSetFallbacks=uvSetFallbacks,
    uvVFlips=uvVFlips,flipV=flipV
  }
end

local function daePath(shape)
  local p=tostring(shape or "")
  return p:gsub("%.cdae$", ".dae")
end

local function parseFile(path,parser)
  local text=startup_readFile(path)
  if not text then return nil,"cannot read "..path end
  local ok,res,err=pcall(parser,text)
  if not ok then return nil,tostring(res) end
  return res,err
end

function M.get(shape)
  return parseFile(daePath(shape),M.parse)
end

function M.getParts(shape)
  local path=daePath(shape)
  if not buildParts then return parseFile(path,M.parseParts) end
  local parsed=buildParts[path]
  if parsed then return parsed end
  local result,err=parseFile(path,M.parseParts)
  if result then buildParts[path]=result end
  return result,err
end

-- Aircraft construction is synchronous; physics and presentation borrow the same parse.
function M.withBuildParts(build)
  assert(not buildParts,'Nested DAE build scope')
  buildParts={}
  local ok,result,reason=pcall(build)
  buildParts=nil
  return ok,result,reason
end

-- Dynamic closure experiment: parse only closed-position nodes, not all poses.
-- No persistent mesh-data cache: scene-object lifetime owns the PM geometry.
function M.getNamedParts(shape,names)
  local selected={}
  for _,name in ipairs(names or {}) do selected[name]=true end
  local text=startup_readFile(daePath(shape))
  if not text then return nil,'cannot read '..tostring(shape) end
  local ok,res,err=pcall(M.parseParts,text,selected)
  if not ok then return nil,tostring(res) end
  return res,err
end

function M.setFlipV(enabled) flipV=(not not enabled) end
function M.getFlipV() return flipV end
function M.setFlipWinding(enabled) flipWinding=(not not enabled) end
function M.getFlipWinding() return flipWinding end
function M.daePath(shape) return daePath(shape) end


function M._installStartupTiming(C)
  C.wrap(M,'getParts','presentation.daeVisual.getParts',false)
  C.wrap(M,'getNamedParts','presentation.daeVisual.getNamedParts',false,function(shape) return shape end)
  C.wrap(M,'parseParts','presentation.daeVisual.parseParts',false)
  C.wrap(M,'get','presentation.daeVisual.get',false)
  C.wrap(M,'parse','presentation.daeVisual.parse',false)
  C.bind('presentation.daeVisual.parseFile',parseFile,function(f) parseFile=f end,false,function(path) return path end)
  C.bind('presentation.daeVisual.parseGeometry',parseGeometry,function(f) parseGeometry=f end,false)
  C.bind('presentation.daeVisual.sceneInstances',sceneInstances,function(f) sceneInstances=f end,false)
  C.bind('presentation.daeVisual.selectedInstances',selectedInstances,function(f) selectedInstances=f end,false)
  C.bind('presentation.daeVisual.materialInfo',materialInfo,function(f) materialInfo=f end,false)
  C.bind('presentation.daeVisual.startup_readFile',startup_readFile,function(f) startup_readFile=f end,false)
end
return M
