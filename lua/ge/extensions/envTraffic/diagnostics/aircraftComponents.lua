-- Visual-only aircraft component inspection. Uses the same world OBB drawing
-- primitive as car closure damage sensors; never changes collision ownership.
local M={}
local dae=require('envTraffic/presentation/daeVisual')
local componentRegistry=require('envTraffic/presentation/aircraftComponentRegistry')
local sensors=require('envTraffic/diagnostics/damageSensors')
local fragments=require('envTraffic/physics/generalFragmentManager')
local cache={}
local prepared={}
local lastImpact={}
local damageStats={}
local gunPartHits={}
local enabled=false
local showBounds=true
local showMesh=false
local showOwnership=false
local showGenerated=false
local generationSpacing=.42
local perPartSpacing={}
local generationRadius=.10
local generationMaxRadius=1.25
local generationLimit=1500
local generationPreviewLimit=12000
local generatedCache={}
local ownerCache={}
local faceOwnerCache={}
local MAX_EDGES=22000
local colors=nil
local function p3(x,y,z) return {x=x,y=y,z=z} end
local function summaryFor(path)
  local data,why=dae.getParts(path)
  if not data or type(data.parts)~='table' then return nil,why or 'DAE unavailable' end
  local list={}
  for _,part in ipairs(data.parts) do
    local mn={math.huge,math.huge,math.huge}
    local mx={-math.huge,-math.huge,-math.huge}
    local edges={}
    local triCount=0
    local triangles={}
    for _,sm in ipairs(part.submeshes or {}) do
      for _,v in ipairs(sm.verts or {}) do
        if v.x<mn[1] then mn[1]=v.x end
        if v.y<mn[2] then mn[2]=v.y end
        if v.z<mn[3] then mn[3]=v.z end
        if v.x>mx[1] then mx[1]=v.x end
        if v.y>mx[2] then mx[2]=v.y end
        if v.z>mx[3] then mx[3]=v.z end
      end
      local faces=sm.faces or {}
      triCount=triCount+math.floor(#faces/3)
      -- DAE parser stores zero-based indices in groups of three.
      for k=1,#faces-2,3 do
        if #edges>=MAX_EDGES then break end
        local a=sm.verts[(faces[k].v or -1)+1]
        local b=sm.verts[(faces[k+1].v or -1)+1]
        local c=sm.verts[(faces[k+2].v or -1)+1]
        if a and b and c then
          triangles[#triangles+1]={a.x,a.y,a.z,b.x,b.y,b.z,c.x,c.y,c.z}
          edges[#edges+1]={a.x,a.y,a.z,b.x,b.y,b.z}
          edges[#edges+1]={b.x,b.y,b.z,c.x,c.y,c.z}
          edges[#edges+1]={c.x,c.y,c.z,a.x,a.y,a.z}
        end
      end
    end
    if mn[1]~=math.huge then
      list[#list+1]={name=part.name or 'unnamed',triangles=triCount,edges=edges,triData=triangles,
        center={(mn[1]+mx[1])*.5,(mn[2]+mx[2])*.5,(mn[3]+mx[3])*.5},
        halfExtents={math.max(.001,(mx[1]-mn[1])*.5),math.max(.001,(mx[2]-mn[2])*.5),math.max(.001,(mx[3]-mn[3])*.5)}}
    end
  end
  table.sort(list,function(a,b) return a.name<b.name end)
  return list
end
local function parts(path)
  if not path then return nil,'No aircraft DAE' end
  if not cache[path] then
    local list,why=summaryFor(path)
    cache[path]={items=list,error=why}
  end
  return cache[path].items,cache[path].error
end
function M.setEnabled(v) enabled=v==true;return enabled end
function M.setBounds(v) showBounds=v==true;return showBounds end
function M.setMesh(v) showMesh=v==true;return showMesh end
function M.setOwnership(v) showOwnership=v==true;fragments.setRockstarDebug(showOwnership);return showOwnership end
function M.setGenerated(v) showGenerated=v==true;return showGenerated end
function M.setGenerationSpacing(v)
  generationSpacing=math.max(.15,math.min(2.5,tonumber(v) or generationSpacing))
  return generationSpacing
end
function M.setPartSpacing(name,v)
  name=tostring(name or '')
  if #name==0 then return nil end
  local n=tonumber(v)
  if not n then return perPartSpacing[name] or generationSpacing end
  perPartSpacing[name]=math.max(.15,math.min(2.5,n))
  return perPartSpacing[name]
end
function M.setGenerationRadius(v)
  generationRadius=math.max(.04,math.min(.6,tonumber(v) or generationRadius))
  return generationRadius
end
function M.setGenerationMaxRadius(v)
  generationMaxRadius=math.max(.25,math.min(5.0,tonumber(v) or generationMaxRadius))
  return generationMaxRadius
end
function M.setGenerationPreviewLimit(v)
  generationPreviewLimit=math.floor(math.max(250,math.min(25000,tonumber(v) or generationPreviewLimit)))
  return generationPreviewLimit
end
function M.setGenerationLimit(v)
  generationLimit=math.floor(math.max(32,math.min(5000,tonumber(v) or generationLimit)))
  return generationLimit
end
-- Exclude door / landing gear / miscellaneous frame geometry from physical
-- structural ownership. Their visual bounds still appear in the inspector.
-- Also exclude spinning rotor and propeller meshes from the generated rigid
-- sphere hull; those are animated and not rigid parts of the airframe.
local function eligible(name)
  name=tostring(name or ''):lower()
  if name:match('^misc[_%-]') or name:match('^door') or name:find('door_',1,true)
      or name:match('^gear') or name:find('_gear',1,true)
      or name:find('wheel',1,true) or name:find('rotor',1,true)
      or name:find('propell',1,true) or name:find('prop_',1,true) then return false end
  return true
end
-- One-time, non-destructive ownership probe. Original Rockstar COL spheres
-- are in GTA vehicle-local (+right,+forward,+up). The converter's DAE
-- vertices are baked with axisSigns {-1,-1,+1}, while the aircraft visual
-- basis is (-pose.right,-pose.forward,pose.up). Always convert COL centers
-- into DAE coordinates BEFORE comparing them against component triangles.
-- Collision data itself is never modified or mirrored in the physics solver.
local function colToDae(x,y,z) return -x,-y,z end
local function dot(ax,ay,az,bx,by,bz) return ax*bx+ay*by+az*bz end
local function distance2(px,py,pz,t)
  -- Ericson closest-point-on-triangle test; handles thin wings and open meshes.
  local ax,ay,az,bx,by,bz,cx,cy,cz=unpack(t)
  local abx,aby,abz=bx-ax,by-ay,bz-az
  local acx,acy,acz=cx-ax,cy-ay,cz-az
  local apx,apy,apz=px-ax,py-ay,pz-az
  local d1=dot(abx,aby,abz,apx,apy,apz)
  local d2=dot(acx,acy,acz,apx,apy,apz)
  local qx,qy,qz
  if d1<=0 and d2<=0 then qx,qy,qz=ax,ay,az else
    local bpx,bpy,bpz=px-bx,py-by,pz-bz
    local d3=dot(abx,aby,abz,bpx,bpy,bpz)
    local d4=dot(acx,acy,acz,bpx,bpy,bpz)
    if d3>=0 and d4<=d3 then qx,qy,qz=bx,by,bz else
      local vc=d1*d4-d3*d2
      if vc<=0 and d1>=0 and d3<=0 then
        local v=d1/(d1-d3);qx,qy,qz=ax+v*abx,ay+v*aby,az+v*abz
      else
        local cpx,cpy,cpz=px-cx,py-cy,pz-cz
        local d5=dot(abx,aby,abz,cpx,cpy,cpz)
        local d6=dot(acx,acy,acz,cpx,cpy,cpz)
        if d6>=0 and d5<=d6 then qx,qy,qz=cx,cy,cz else
          local vb=d5*d2-d1*d6
          if vb<=0 and d2>=0 and d6<=0 then
            local w=d2/(d2-d6);qx,qy,qz=ax+w*acx,ay+w*acy,az+w*acz
          else
            local va=d3*d6-d5*d4
            if va<=0 and (d4-d3)>=0 and (d5-d6)>=0 then
              local w=(d4-d3)/((d4-d3)+(d5-d6))
              qx,qy,qz=bx+w*(cx-bx),by+w*(cy-by),bz+w*(cz-bz)
            else
              local denom=va+vb+vc
              if math.abs(denom)<1e-14 then
                -- Degenerate triangle: use its nearest vertex instead.
                local da=apx*apx+apy*apy+apz*apz
                local db=bpx*bpx+bpy*bpy+bpz*bpz
                local dc=cpx*cpx+cpy*cpy+cpz*cpz
                return math.min(da,db,dc)
              end
              local inv=1/denom;local v=vb*inv;local w=vc*inv
              qx,qy,qz=ax+v*abx+w*acx,ay+v*aby+w*acy,az+v*abz+w*acz
            end
          end
        end
      end
    end
  end
  local dx,dy,dz=px-qx,py-qy,pz-qz
  return dx*dx+dy*dy+dz*dz
end
local function boxDistance2(part,x,y,z)
  local c,h=part.center,part.halfExtents
  local dx=math.max(0,math.abs(x-c[1])-h[1])
  local dy=math.max(0,math.abs(y-c[2])-h[2])
  local dz=math.max(0,math.abs(z-c[3])-h[3])
  return dx*dx+dy*dy+dz*dz
end
local function ownership(path,list,spheres)
  if not spheres or #spheres==0 then return {},{} end
  -- Generation by coordinates rather than count; respawning/replacing models
  -- cannot silently reuse ownership from a different Rockstar COL shape.
  local sig={'col_to_dae_neg_xy_v2_exclude_misc_gear_doors',path,tostring(#spheres)}
  for _,sp in ipairs(spheres) do
    sig[#sig+1]=string.format('%.3f,%.3f,%.3f,%.3f',sp[1] or 0,sp[2] or 0,sp[3] or 0,sp[4] or 0)
  end
  local key=table.concat(sig,'|')
  if ownerCache[key] then return ownerCache[key].rows,ownerCache[key].counts end
  local rows,counts={},{}
  for i,sp in ipairs(spheres) do
    local x,y,z=colToDae(sp[1],sp[2],sp[3])
    local best,second=math.huge,math.huge
    local winner,runner=0,0
    for j,part in ipairs(list) do
      -- A component box is only an acceleration bound, never ownership proof.
      if eligible(part.name) and part.triData and #part.triData>0 and boxDistance2(part,x,y,z)<second then
        local near=math.huge
        for _,t in ipairs(part.triData) do
          local d=distance2(x,y,z,t)
          if d<near then near=d end
        end
        if near<best then second=best;runner=winner;best=near;winner=j
        elseif near<second then second=near;runner=j end
      end
    end
    -- Uncertain at boundaries: expose both distances, don't silently assign
    -- an ambiguous sphere as detachment-safe.
    local dist=math.sqrt(best)
    local margin=math.sqrt(second)-dist
    local uncertain=(winner==0) or (margin<math.max(.10,(sp[4] or 0)*.35))
    rows[#rows+1]={index=i,partIndex=winner,name=list[winner] and list[winner].name or 'unassigned',
      x=x,y=y,z=z,radius=sp[4] or 0,distance=dist,margin=margin,ambiguous=uncertain,
      runnerUp=list[runner] and list[runner].name}
    local name=rows[#rows].name
    counts[name]=(counts[name] or 0)+1
  end
  ownerCache[key]={rows=rows,counts=counts}
  return rows,counts
end


-- Original COL faces are standalone physical triangles, not DAE face indices.
-- Assign a PRIMARY owner by comparing the three COL vertices and their centroid
-- to the exported DAE component triangles in the exact same -X/-Y/+Z basis
-- used for the sphere ownership inspector. This runs only on a model change.
local function faceOwnership(path,list,faces)
  if not faces or #faces==0 then return {},{} end
  local sig={'col_face_to_dae_neg_xy_v1',path,tostring(#faces)}
  for _,f in ipairs(faces) do
    sig[#sig+1]=string.format('%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f',
      f[1] or 0,f[2] or 0,f[3] or 0,f[4] or 0,f[5] or 0,f[6] or 0,f[7] or 0,f[8] or 0,f[9] or 0)
  end
  local key=table.concat(sig,'|')
  local cached=faceOwnerCache[key]
  if cached then return cached.rows,cached.counts end
  local rows,counts={},{}
  for i,face in ipairs(faces) do
    local ax,ay,az=colToDae(face[1],face[2],face[3])
    local bx,by,bz=colToDae(face[4],face[5],face[6])
    local cx,cy,cz=colToDae(face[7],face[8],face[9])
    local px,py,pz=(ax+bx+cx)/3,(ay+by+cy)/3,(az+bz+cz)/3
    local best,second=math.huge,math.huge
    local winner,runner=0,0
    for j,part in ipairs(list) do
      if eligible(part.name) and part.triData and #part.triData>0 then
        -- The centroid is the primary reference. Vertex proximity discourages
        -- assigning a large triangle to a narrow adjoining appendage just
        -- because one of its tips intersects that appendage's bounding box.
        local centroid=math.huge
        if boxDistance2(part,px,py,pz)*.7<second then
          for _,t in ipairs(part.triData) do
            local d=distance2(px,py,pz,t)
            if d<centroid then centroid=d end
          end
        end
        if centroid<math.huge then
          local sum=0
          for n=1,3 do
            local x,y,z= n==1 and ax or n==2 and bx or cx,
              n==1 and ay or n==2 and by or cy,
              n==1 and az or n==2 and bz or cz
            local nearest=math.huge
            for _,t in ipairs(part.triData) do
              local d=distance2(x,y,z,t)
              if d<nearest then nearest=d end
            end
            sum=sum+nearest
          end
          local score=centroid*.7+(sum/3)*.3
          if score<best then second=best;runner=winner;best=score;winner=j
          elseif score<second then second=score;runner=j end
        end
      end
    end
    local d=math.sqrt(best)
    local margin=math.sqrt(second)-d
    -- Ambiguous faces retain a primary association, just as ambiguous spheres
    -- do. Primary ownership alone controls live collision activation.
    local ambiguous=(winner==0) or margin<.10
    local name=list[winner] and list[winner].name or 'unassigned'
    local row={index=i,partIndex=winner,name=name,ambiguous=ambiguous,
      runnerUp=list[runner] and list[runner].name,
      x=px,y=py,z=pz,distance=d,margin=margin,
      vertices={ax,ay,az,bx,by,bz,cx,cy,cz}}
    rows[#rows+1]=row
    counts[name]=(counts[name] or 0)+1
  end
  faceOwnerCache[key]={rows=rows,counts=counts}
  return rows,counts
end


-- Physics-oriented, preview-only component collision proxies. Unlike the old
-- surface-coverage voxelizer, these favor the silhouette, attachment extremities
-- and spatial separation. The original Rockstar collision remains authoritative.
-- All points here are DAE-local; exported spheres are also GTA-local (-x,-y,+z).
local generatedCacheOrder={}
local function generatedEligible(name)
  name=name:lower()
  return name:match('^door')~=nil or name=='boot_ok' or eligible(name)
end
local function generate(path)
  local list,err=parts(path)
  if not list then return nil,err end
  local overrides={}
  for name,spacing in pairs(perPartSpacing) do
    overrides[#overrides+1]=name..'='..string.format('%.3f',spacing)
  end
  table.sort(overrides)
  local cacheKey=table.concat({'physics_silhouette_v2_doors',path,
    string.format('%.3f',generationSpacing),string.format('%.3f',generationRadius),
    string.format('%.3f',generationMaxRadius),tostring(generationLimit),
    table.concat(overrides,';')},'|')
  if generatedCache[cacheKey] then return generatedCache[cacheKey] end

  -- Sample at modest resolution for a candidate cloud. Each candidate keeps
  -- its actual averaged surface position, not the center of a large voxel.
  -- A small collection of well-spaced samples is preferable to a vast set of
  -- redundant points. No per-frame triangle analysis is required.
  local eligibleParts={}
  local samples=0
  local effectiveMin=math.huge
  for _,part in ipairs(list) do
    if generatedEligible(part.name) and #part.triData>0 then
      local spacing=perPartSpacing[part.name] or generationSpacing
      effectiveMin=math.min(effectiveMin,spacing)
      local candidatePitch=math.max(.25,spacing*1.45)
      local occupied={}
      local candidates={}
      local function add(px,py,pz)
        local ix=math.floor(px/candidatePitch+.5)
        local iy=math.floor(py/candidatePitch+.5)
        local iz=math.floor(pz/candidatePitch+.5)
        local key=ix..','..iy..','..iz
        local row=occupied[key]
        if row then
          row.x=row.x+px;row.y=row.y+py;row.z=row.z+pz;row.n=row.n+1
        else
          row={x=px,y=py,z=pz,n=1}
          occupied[key]=row;candidates[#candidates+1]=row
        end
        samples=samples+1
      end
      for _,t in ipairs(part.triData) do
        local ax,ay,az,bx,by,bz,cx,cy,cz=unpack(t)
        local ab=math.sqrt((ax-bx)^2+(ay-by)^2+(az-bz)^2)
        local bc=math.sqrt((bx-cx)^2+(by-cy)^2+(bz-cz)^2)
        local ca=math.sqrt((cx-ax)^2+(cy-ay)^2+(cz-az)^2)
        local n=math.min(18,math.max(1,math.ceil(math.max(ab,bc,ca)/candidatePitch)))
        for i=0,n do
          for j=0,n-i do
            local u=i/n;local v=j/n;local w=1-u-v
            add(ax*w+bx*u+cx*v,ay*w+by*u+cy*v,az*w+bz*u+cz*v)
          end
        end
      end
      for _,c in ipairs(candidates) do
        c.x=c.x/c.n;c.y=c.y/c.n;c.z=c.z/c.n
      end
      eligibleParts[#eligibleParts+1]={part=part,spacing=spacing,candidates=candidates}
    end
  end
  if #eligibleParts==0 then return nil,'No eligible structural triangles found' end

  -- Allocate whole-vehicle budget to each part. Square-root weighting protects
  -- small, thin control surfaces without allowing the large fuselage to consume
  -- the entire budget. Never select more than available candidates.
  local weights,total= {},0
  local available=0
  for i,row in ipairs(eligibleParts) do
    local n=#row.candidates
    weights[i]=math.sqrt(n)*math.sqrt(generationSpacing/row.spacing)
    total=total+weights[i];available=available+n
  end
  local remaining=math.min(generationLimit,available)
  local quotas={}
  for i,row in ipairs(eligibleParts) do
    local minParts=(row.part.name:lower():match('^door') or row.part.name:lower()=='boot_ok') and 2 or 1
    local q=math.min(#row.candidates,math.max(minParts,math.floor(remaining*weights[i]/total)))
    quotas[i]=q
  end
  local used=0
  for _,q in ipairs(quotas) do used=used+q end
  -- Distribute rounding leftovers proportionally without starving other parts.
  while used<remaining do
    local best,bestScore=nil,-math.huge
    for i,row in ipairs(eligibleParts) do
      if quotas[i]<#row.candidates then
        local score=weights[i]/(quotas[i]+1)
        if score>bestScore then best,bestScore=i,score end
      end
    end
    if not best then break end
    quotas[best]=quotas[best]+1;used=used+1
  end

  local spheres,metadata,partCounts={},{},{}
  local maxSeparation=0
  for pi,row in ipairs(eligibleParts) do
    local points=row.candidates
    local count=math.min(quotas[pi],#points)
    local p=row.part
    local c,h=p.center,p.halfExtents
    local selected={}
    -- Greedy farthest-point sampling, seeded at the silhouette's extremities.
    -- Bias toward outline/tips but still distribute points across the surface.
    -- Incremental nearest-selected distances avoid repeated full comparisons.
    for i,point in ipairs(points) do
      local dx=math.abs((point.x-c[1])/math.max(.05,h[1]))
      local dy=math.abs((point.y-c[2])/math.max(.05,h[2]))
      local dz=math.abs((point.z-c[3])/math.max(.05,h[3]))
      point.edgeBias=1+.32*math.max(dx,dy,dz)
      point.minD=math.huge
      point.used=false
    end
    for k=1,count do
      local pick,best=nil,-math.huge
      for i,point in ipairs(points) do
        if not point.used then
          local score
          if k==1 then
            -- First point at a far extremity, useful for wings and tails.
            local dx=(point.x-c[1])/math.max(.05,h[1])
            local dy=(point.y-c[2])/math.max(.05,h[2])
            local dz=(point.z-c[3])/math.max(.05,h[3])
            score=dx*dx+dy*dy+dz*dz
          else
            score=point.minD*point.edgeBias
          end
          if score>best then pick,best=i,score end
        end
      end
      if not pick then break end
      local pt=points[pick];pt.used=true
      -- Keep proxy spheres relatively small. On thin control surfaces use
      -- the minimum component dimension to cap the resting clearance.
      local minDimension=2*math.min(h[1],h[2],h[3])
      local nominal=.45*row.spacing+generationRadius*.5
      local radius=math.max(.045,math.min(generationMaxRadius,nominal,
        math.max(.06,minDimension*.6)))
      spheres[#spheres+1]={-pt.x,-pt.y,pt.z,radius}
      metadata[#metadata+1]={name=p.name,x=pt.x,y=pt.y,z=pt.z,radius=radius,sampleCount=pt.n}
      partCounts[p.name]=(partCounts[p.name] or 0)+1
      if k>1 and pt.minD>maxSeparation then maxSeparation=pt.minD end
      for _,q in ipairs(points) do
        if not q.used then
          local dx=q.x-pt.x;local dy=q.y-pt.y;local dz=q.z-pt.z
          local dist=dx*dx+dy*dy+dz*dz
          if dist<q.minD then q.minD=dist end
        end
      end
    end
  end
  local result={spheres=spheres,metadata=metadata,parts=#eligibleParts,samples=samples,
    -- Coverage is intentionally omitted: the physics silhouette algorithm
    -- does not attempt to enclose every sampled triangle.
    coverage=nil,pitch=effectiveMin,count=#spheres,requiredCount=available,
    partCounts=partCounts,source='dae_physics_silhouette_farthest_point_v1',
    faces={},maxSeparation=math.sqrt(maxSeparation)}
  generatedCache[cacheKey]=result
  generatedCacheOrder[#generatedCacheOrder+1]=cacheKey
  if #generatedCacheOrder>2 then
    generatedCache[table.remove(generatedCacheOrder,1)]=nil
  end
  return result
end
function M.generate(path) return generate(path) end
local damageTuning=require('envTraffic/config/aircraftDamageTuning')
function M.getDamageTuning() return damageTuning.get() end
function M.setDamageTuning(key,value) return damageTuning.set(key,value) end
function M.resetDamageTuning() damageTuning.reset();return true end
local function structurallyDetachable(name,kind,instance)
  name=tostring(name or ''):lower()
  -- The renderer's geometry classifier is authoritative for arbitrary names.
  if kind=='plane' and instance and instance.isAircraftAileronPart
      and instance.isAircraftAileronPart(name) then return true end
  -- The converter has standalone fuselage islands, not always wing/tail names.
  -- Retain the persistent root chassis, but permit its independently exported
  -- helicopter islands and doors to detach into GELua bodies.
  if kind=='helicopter' and (name:match('^main_fuselage_island_%d+$')
      or name:match('^door_.*_ok$') or name=='boot_ok') then return true end
  if kind=='plane' and name:match('^gear[_%-]') then return true end
  if name:find('chassis',1,true) or name:find('fuselage',1,true)
      or name:find('body',1,true) then return false end
  return name:find('wing',1,true) or name:find('tail',1,true)
    or name:find('stabil',1,true) or name:find('fin',1,true)
    or name:find('aileron',1,true) or name:find('elevator',1,true)
    or name:find('rudder',1,true) or name:find('flap',1,true)
    or name:find('static_prop',1,true) or name:find('propeller',1,true)
    or name:find('pontoon',1,true) or name:find('float_',1,true)
    or (kind=='plane' and (name=='misc_a' or name=='misc_b'))
end
function M.prepare(instance,kind)
  local ok,err=pcall(function()
    local source=instance.getStructuralDebugSource(true)
    local list,why=parts(source.path)
    if not list then error(why) end
    local g,problem=generate(source.path)
    if not g then error(problem) end
    local rows=ownership(source.path,list,source.spheres)
    local faces=faceOwnership(source.path,list,source.faces)
    local compact={}
    for i,part in ipairs(list) do compact[i]={name=part.name,center=part.center,halfExtents=part.halfExtents,kind=kind} end
    fragments.prepareAircraft(instance,kind,source,compact,g,rows,faces)
    prepared[instance]={parts=compact,ownership=rows,faceOwnership=faces}
    damageStats[instance]={automaticDetachments=0,brokenGear=0}
    gunPartHits[instance]={}
  end)
  cache={};ownerCache={};faceOwnerCache={};generatedCache={};generatedCacheOrder={}
  if ok then
    local effectsOK,effectsWhy=pcall(require('envTraffic/physics/explosionBody').prepareDestruction)
    if not effectsOK then log('W','EnvTrafficAircraft',tostring(effectsWhy)) end
  end
  return ok,err
end
local function preparedSource(instance)
  local data=prepared[instance]
  if not data then return nil,nil,'Aircraft destruction was not prepared' end
  return instance.getStructuralDebugSource(true),data.parts,nil,data.ownership
end
-- Match filtered/retracted COL variants to the original ownership rows. This
-- runs only when the worker receives new geometry, never on a contact tick.
function M.collisionOwners(instance,shape)
  local data=prepared[instance]
  if not data then return {},{} end
  local source=instance.getStructuralDebugSource(true)
  local function owners(original,active,rows,format)
    local byGeometry,result={},{}
    for i,row in ipairs(original) do
      byGeometry[string.format(format,unpack(row))]=rows[i].partIndex
    end
    for i,row in ipairs(active) do
      result[i]=byGeometry[string.format(format,unpack(row))] or 0
    end
    return result
  end
  return owners(source.spheres,shape.spheres,data.ownership,'%.6f,%.6f,%.6f,%.6f'),
    owners(source.faces,shape.faces,data.faceOwnership,'%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f')
end
local function relatedStructural(part,root)
  local a,b=tostring(part.name or ''):lower(),tostring(root.name or ''):lower()
  if not damageTuning.get().cascadeEnabled then return false end
  local floatSide=b:match('^pontoon_([lr])')
  if floatSide then
    if a:match('^pontoon_crossbar_') then return true end
    return a:match('^pontoon_([lr])')==floatSide and
      (a:find('_strut_',1,true)~=nil or b:find('_strut_',1,true)~=nil)
  end
  local wing=b:find('wing',1,true)~=nil
  local tail=b:find('tail',1,true) or b:find('stabil',1,true) or b:find('fin',1,true)
  if not wing and not tail then return false end
  if wing and not a:find('wing',1,true) then return false end
  if tail and not (a:find('tail',1,true) or a:find('stabil',1,true) or a:find('fin',1,true)) then return false end
  -- A helicopter tail boom forms one connected load-bearing assembly.
  -- All recognized tail sections release together on impact.
  if tail and root.kind=='helicopter' then return true end
  -- Source DAE has +X on the left. Refuse to join opposite-side islands.
  local x,y=part.center[1],root.center[1]
  if math.abs(x)<.4 or math.abs(y)<.4 or x*y<=0 then return false end
  -- A large airplane can have several islands separated by tens of metres.
  -- Side membership wins over proximity once both are recognized as the
  -- same structural class. Never leave outboard sections floating in space.
  return true
end
function M.dismantlePart(instance,kind,name)
  local source,list,err=preparedSource(instance)
  if not list then return false,err end
  local target
  for _,part in ipairs(list) do if part.name==name then target=part;break end end
  if not target then return false,'Unknown part: '..name end
  fragments.beginBatch(instance)
  local ok,result=fragments.detachPart(instance,kind,source,name)
  local count=1
  if ok then
    for _,part in ipairs(list) do
      if part.name~=name and relatedStructural(part,target) and instance.canDetachAircraftPart(part.name) then
        if fragments.detachPart(instance,kind,source,part.name) then count=count+1 end
      end
    end
  end
  fragments.endBatch(instance)
  if not ok then return false,result end
  return true,count
end
-- Explosion detachment uses the existing aircraft component ownership and
-- fragment staging. AABB distance is evaluated in DAE-local coordinates.
function M.explosionDamage(instance,kind,blast)
  if blast.breakRadius<=0 then return 0 end
  local source,list,_,owned=preparedSource(instance)
  if not source or not source.pose or not list then return 0 end
  local pose=source.pose
  local dx,dy,dz=blast.x-pose.pos.x,blast.y-pose.pos.y,blast.z-pose.pos.z
  local x=-(dx*pose.right.x+dy*pose.right.y+dz*pose.right.z)
  local y=-(dx*pose.forward.x+dy*pose.forward.y+dz*pose.forward.z)
  local z=dx*pose.up.x+dy*pose.up.y+dz*pose.up.z
  local count=0
  fragments.beginBatch(instance)
  local detached=fragments.detachedNames(instance)
  for _,part in ipairs(list) do
    if not detached[part.name] and structurallyDetachable(part.name,kind,instance)
        and instance.canDetachAircraftPart(part.name)
        and boxDistance2(part,x,y,z)<=blast.breakRadius*blast.breakRadius then
      -- Preserve the directional policy: rear-facing structural pieces are
      -- downgraded out of the detach band, just like opposite-side car panels.
      local c=part.center
      if c[1]*x+c[2]*y+c[3]*z>=0 then
        if fragments.detachPart(instance,kind,source,part.name) then count=count+1 end
      end
    end
  end
  fragments.endBatch(instance)
  return count
end
-- Worker collision impulses are received in the existing GELua aircraft state.
-- Use the actual impact WORLD position and the original DAE bounds to choose
-- the local damage site. No global per-model damage, no random part selection.
function M.onImpact(instance,kind,event)
  if not instance or not event or not event.point then return false end
  local impulse=tonumber(event.impulse) or 0
  local speed=tonumber(event.speed) or 0
  local mass=tonumber(event.mass) or 1000
  local tuning=damageTuning.get()
  if not tuning.impactEnabled or speed<tuning.impactSpeed
      or impulse<math.max(tuning.impactImpulse,mass*tuning.impactMassFactor) then return false end
  local now=os.clock()
  if now-(lastImpact[instance] or -math.huge)<tuning.impactCooldown then return false end
  local source,list,_,owned=preparedSource(instance)
  if not source or not source.pose or not list then return false end
  local pose=source.pose
  local point=event.point
  local dx,dy,dz=point.x-pose.pos.x,point.y-pose.pos.y,point.z-pose.pos.z
  local x=-(dx*pose.right.x+dy*pose.right.y+dz*pose.right.z)
  local y=-(dx*pose.forward.x+dy*pose.forward.y+dz*pose.forward.z)
  local z=dx*pose.up.x+dy*pose.up.y+dz*pose.up.z
  local detached=fragments.detachedNames(instance)
  local chosen,nearest=nil,math.huge
  for _,part in ipairs(list) do
    if structurallyDetachable(part.name,kind,instance) and not detached[part.name]
        and instance.canDetachAircraftPart and instance.canDetachAircraftPart(part.name) then
      local d=boxDistance2(part,x,y,z)
      if d<nearest then chosen,nearest=part.name,d end
    end
  end
  -- Rockstar COL sphere ownership is a more direct localization cue than a
  -- bounding box when the collision lands on a recognized tail/wing sphere.
  -- Preserve ambiguous spheres' primary assignment, as in debug/physics masks.
  local bestSphere=math.huge
  for _,sp in ipairs(owned) do
    if structurallyDetachable(sp.name,kind,instance) and not detached[sp.name]
        and instance.canDetachAircraftPart and instance.canDetachAircraftPart(sp.name) then
      local sx,sy,sz=-sp.x,-sp.y,sp.z
      local dx,dy,dz=x-sx,y-sy,z-sz
      local dist2=dx*dx+dy*dy+dz*dz
      local limit=math.max(.25,(sp.radius or 0)+.20)
      if dist2<=limit*limit and dist2<bestSphere then
        chosen=sp.name;nearest=dist2;bestSphere=dist2
      end
    end
  end
  -- Never break a distant wing just because it is the nearest detachable part.
  if not chosen or nearest>tuning.impactRadius*tuning.impactRadius then return false end
  local ok,result=M.dismantlePart(instance,kind,chosen)
  if ok then
    lastImpact[instance]=now
    local stats=damageStats[instance]
    stats.automaticDetachments=stats.automaticDetachments+1
    stats.lastPart=chosen;stats.lastImpulse=impulse;stats.lastSpeed=speed
    damageStats[instance]=stats
    if log then log('I','EnvTrafficAircraftDamage',
      string.format('impact detached %s | impulse %.1f Ns | speed %.1f m/s',chosen,impulse,speed)) end
  end
  return ok,result,chosen
end
function M.onGunImpact(instance,kind,point)
  local cfg=require('envTraffic/config/healthSettings').get()
  if cfg.gunAircraftEnabled<0.5 then return false end
  local source,list,_,owned=preparedSource(instance)
  if not source or not source.pose or not list then return false end
  local pose=source.pose
  local dx,dy,dz=point.x-pose.pos.x,point.y-pose.pos.y,point.z-pose.pos.z
  local x=-(dx*pose.right.x+dy*pose.right.y+dz*pose.right.z)
  local y=-(dx*pose.forward.x+dy*pose.forward.y+dz*pose.forward.z)
  local z=dx*pose.up.x+dy*pose.up.y+dz*pose.up.z
  local closest,best=nil,cfg.gunAircraftRadius*cfg.gunAircraftRadius
  local detached=fragments.detachedNames(instance)
  for _,part in ipairs(list) do
    if not detached[part.name] and structurallyDetachable(part.name,kind,instance)
        and instance.canDetachAircraftPart(part.name) then
      local d=boxDistance2(part,x,y,z)
      if d<=best then best=d;closest=part.name end
    end
  end
  if not closest then return false end
  local hits=gunPartHits[instance]
  hits[closest]=(hits[closest] or 0)+1
  if hits[closest]>=cfg.gunAircraftHits then
    local ok=M.dismantlePart(instance,kind,closest)
    if ok then hits[closest]=nil end
    return ok
  end
  return true
end
-- Positive owner indices refer to the same prepared parts used by the COL
-- inspector. Negative codes are reserved for the rotor and unowned contacts.
function M.onExplosiveProjectileImpact(instance,kind,owner)
  if owner==-1 then return instance.detachMainRotor(true) end
  local data=prepared[instance]
  local part=data and data.parts[owner]
  if not part then return false end
  local name=part.name:lower()
  if name:find('chassis',1,true) or name:find('fuselage',1,true) or name:find('body',1,true) then
    return true,'body'
  end
  if structurallyDetachable(part.name,kind,instance) and instance.canDetachAircraftPart(part.name) then
    local ok=M.dismantlePart(instance,kind,part.name)
    return ok,'part'
  end
  return false
end
function M.breakGear(instance,kind,slot)
  local source=preparedSource(instance)
  if not source then return false,'Aircraft destruction was not prepared' end
  local ok,why=fragments.detachGear(instance,kind,slot,source)
  -- Only a created, detached mesh can release its parent ground support.
  if ok then
    local stats=damageStats[instance]
    stats.brokenGear=stats.brokenGear+1
    stats.lastGearSlot=slot
    damageStats[instance]=stats
    if log then log('I','EnvTrafficAircraftDamage','landing support slot '..tostring(slot)..' broken; renderable debris='..tostring(ok)) end
  end
  return ok,why
end
function M.restorePart(instance,name) return fragments.restorePart(name,instance) end
function M.dismantle(instance,kind)
  local source,list,err=preparedSource(instance)
  if not list then return false,err end
  return fragments.dismantle(instance,kind,source,list)
end
function M.resetDebris(instance,permanent)
  if instance then
    lastImpact[instance]=nil
    if permanent then prepared[instance]=nil;damageStats[instance]=nil;gunPartHits[instance]=nil
    elseif prepared[instance] then
      local stats=damageStats[instance]
      for k in pairs(stats) do stats[k]=nil end
      stats.automaticDetachments=0;stats.brokenGear=0
      for k in pairs(gunPartHits[instance]) do gunPartHits[instance][k]=nil end
    end
  else
    damageStats={};lastImpact={};gunPartHits={}
    prepared={};cache={};ownerCache={};faceOwnerCache={};generatedCache={};generatedCacheOrder={}
  end
  return fragments.reset(instance,permanent)
end
function M.reapplyDebrisCollision(instance) return fragments.reapplyDetached(instance) end

function M.getStatus(instance,kind)
  local active=instance and (kind=='plane' or kind=='helicopter')
  local source=active and instance.getStructuralDebugSource and instance.getStructuralDebugSource()
  local list,why=nil,nil
  if source and source.path then list,why=parts(source.path) end
  local owned,counts=ownership(source and source.path or '',list or {},source and source.spheres)
  local faceRows,faceCounts=faceOwnership(source and source.path or '',list or {},source and source.faces)
  local created,createdError=showGenerated and source and source.path and generate(source.path) or nil,nil
  local rotorCount=showGenerated and source and source.rotorSpheres and #source.rotorSpheres or 0
  local rows={}
  local detached=fragments.detachedNames(instance)
  for _,part in ipairs(list or {}) do
    rows[#rows+1]={name=part.name,triangles=part.triangles,spheres=counts[part.name] or 0,colFaces=faceCounts[part.name] or 0,
      generated=created and (created.partCounts[part.name] or 0) or 0,
      registryRole=componentRegistry.resolve(source and source.descriptor,part.name).role,
      registrySource=componentRegistry.resolve(source and source.descriptor,part.name).source,
      spacing=perPartSpacing[part.name] or generationSpacing,eligible=eligible(part.name),
      detachable=structurallyDetachable(part.name,kind,instance) and instance and instance.canDetachAircraftPart and instance.canDetachAircraftPart(part.name) or false,
      detached=detached[part.name]==true}
  end
  return {enabled=enabled,showBounds=showBounds,showMesh=showMesh,showOwnership=showOwnership,
    showGenerated=showGenerated,generationSpacing=generationSpacing,
    generationRadius=generationRadius,generationMaxRadius=generationMaxRadius,generationLimit=generationLimit,
    generationPreviewLimit=generationPreviewLimit,generatedCount=created and created.count or 0,generatedPitch=created and created.pitch or 0,
    generatedSamples=created and created.samples or 0,generatedRequired=created and created.requiredCount or 0,generatedCoverage=created and created.coverage or 0,generatedError=createdError,generatedRotorCount=rotorCount,
    ownership=owned,faceOwnership=faceRows,faceCount=#faceRows,sphereCount=#owned,ambiguousFaceCount=(function() local n=0;for _,row in ipairs(faceRows) do if row.ambiguous then n=n+1 end end;return n end)(),ambiguousCount=(function() local n=0;for _,row in ipairs(owned) do if row.ambiguous then n=n+1 end end;return n end)(),
    debris=fragments.status(instance),impactDamage=damageStats[instance],available=source~=nil,kind=kind,parts=rows,count=#rows,
    error=why or (not source and 'Select a spawned GELua helicopter or airplane' or nil)}
end
local function world(p,x,y,z,a,b,c)
  return p3(p.x+x.x*a+y.x*b+z.x*c,
            p.y+x.y*a+y.y*b+z.y*c,
            p.z+x.z*a+y.z*b+z.z*c)
end
function M.draw(instance,kind)
  if not (enabled or showOwnership or showGenerated) or not (kind=='helicopter' or kind=='plane')
      or not instance or not instance.getStructuralDebugSource
      or not debugDrawer or not vec3 or not ColorF then return end
  local source=instance.getStructuralDebugSource()
  if not source or not source.pose or not source.path then return end
  local list=parts(source.path)
  if not list then return end
  -- Ownership rows store converted DAE-local centers, the same space as
  -- part triangles and bounds, so the existing aircraft visual basis applies.
  local owned=showOwnership and ownership(source.path,list,source.spheres) or nil
  local originalFaces=showOwnership and faceOwnership(source.path,list,source.faces) or nil
  local generated=showGenerated and generate(source.path) or nil
  local detached=fragments.detachedNames(instance)
  local pose=source.pose
  if not (pose.pos and pose.right and pose.forward and pose.up) then return end
  if not colors then colors={ColorF(.15,.88,1,.9),ColorF(1,.71,.2,.95),ColorF(.54,1,.4,.95),ColorF(1,.45,.75,.95)} end
  local x=p3(-pose.right.x,-pose.right.y,-pose.right.z)
  local y=p3(-pose.forward.x,-pose.forward.y,-pose.forward.z)
  local z=pose.up
  -- Match the aircraft visual pose directly; no camera or player-car offset.
  local origin=pose.pos
  local budget=MAX_EDGES
  if owned then
    for _,sp in ipairs(owned) do
      if not detached[sp.name] then
      local color=sp.ambiguous and ColorF(1,.25,.20,.92) or colors[((math.max(1,sp.partIndex)-1)%#colors)+1]
      local c=world(origin,x,y,z,sp.x,sp.y,sp.z)
      local p=vec3(c.x,c.y,c.z)
      debugDrawer:drawSphere(p,math.max(.015,sp.radius),color)
      if debugDrawer.drawText then
        debugDrawer:drawText(vec3(c.x,c.y,c.z+sp.radius+.10),
          string.format('#%d %s%s',sp.index,sp.name,sp.ambiguous and (' (? '..tostring(sp.runnerUp or 'unassigned')..')') or ''),color)
      end
      end
    end
  end
  -- Source COL face outlines in aircraft space; after detachment they are
  -- drawn on the detached GELua fragments with their original face index.
  if originalFaces then
    local faceColor=ColorF(.93,.73,.22,.65)
    local ambiguousColor=ColorF(1,.25,.20,.88)
    for _,face in ipairs(originalFaces) do
      if not detached[face.name] then
        local v=face.vertices
        local a=world(origin,x,y,z,v[1],v[2],v[3])
        local b=world(origin,x,y,z,v[4],v[5],v[6])
        local c=world(origin,x,y,z,v[7],v[8],v[9])
        local color=face.ambiguous and ambiguousColor or faceColor
        debugDrawer:drawLine(vec3(a.x,a.y,a.z),vec3(b.x,b.y,b.z),color,1)
        debugDrawer:drawLine(vec3(b.x,b.y,b.z),vec3(c.x,c.y,c.z),color,1)
        debugDrawer:drawLine(vec3(c.x,c.y,c.z),vec3(a.x,a.y,a.z),color,1)
      end
    end
  end
  if generated then
    local gc=ColorF(.16,.65,1,.40)
    -- Limit only debug DRAW CALLS, not generated physics-preview data.
    -- Users can raise the preview count to inspect densely fitted geometry.
    local stride=math.max(1,math.ceil(#generated.metadata/generationPreviewLimit))
    for i,sp in ipairs(generated.metadata) do
      if (i-1)%stride==0 and not detached[sp.name] then
      local c=world(origin,x,y,z,sp.x,sp.y,sp.z)
      debugDrawer:drawSphere(vec3(c.x,c.y,c.z),sp.radius,gc)
      if debugDrawer.drawText and i<=24 then
        debugDrawer:drawText(vec3(c.x,c.y,c.z+sp.radius+.08),
          string.format('gen #%d %s',i,sp.name),gc)
      end
      end
    end
    if source.rotorSpheres then
      local strideRotor=math.max(1,math.ceil(#source.rotorSpheres/generationPreviewLimit))
      for i,sp in ipairs(source.rotorSpheres) do
        if (i-1)%strideRotor==0 then
          local c=world(origin,x,y,z,sp[1],sp[2],sp[3])
          debugDrawer:drawSphere(vec3(c.x,c.y,c.z),sp[4],gc)
          if debugDrawer.drawText and i<=12 then
            debugDrawer:drawText(vec3(c.x,c.y,c.z+sp[4]+.08),string.format('rotor #%d',i),gc)
          end
        end
      end
    end
  end
  for i,part in ipairs(list) do
    if not detached[part.name] then
    local color=colors[(i-1)%#colors+1]
    local c=part.center
    if enabled and showBounds then
      local center=world(origin,x,y,z,c[1],c[2],c[3])
      sensors.drawWireBox({center=center,x=x,y=y,z=z,halfExtents=part.halfExtents},color,part.name)
    elseif enabled and debugDrawer.drawText then
      local center=world(origin,x,y,z,c[1],c[2],c[3])
      debugDrawer:drawText(vec3(center.x,center.y,center.z),part.name,color)
    end
    if enabled and showMesh and budget>0 then
      for _,edge in ipairs(part.edges) do
        if budget<=0 then break end
        local a=world(origin,x,y,z,edge[1],edge[2],edge[3])
        local b=world(origin,x,y,z,edge[4],edge[5],edge[6])
        debugDrawer:drawLine(vec3(a.x,a.y,a.z),vec3(b.x,b.y,b.z),color,1)
        budget=budget-1
      end
    end
    end
  end
end
return M
