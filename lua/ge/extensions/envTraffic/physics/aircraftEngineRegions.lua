-- Experimental runtime aircraft-engine-region inference from converted COL spheres.
-- This does not alter physics collisions, damage, audio or the source descriptors.
local M={}
local storage=require('envTraffic/config/storage')
local assets=require('envTraffic/catalog/aircraftAssets')
local dae=require('envTraffic/presentation/daeVisual')
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local FILE='aircraft_engine_regions.json'
local cache,overrides={},{}
local audioCenterCache={}
local loaded=false
local debugEnabled=false
local VERSION=2
local function finite(v) return type(v)=='number' and v==v and abs(v)<1e6 end
local function clamp(v,a,b) v=tonumber(v) or 0;if not finite(v) then v=0 end;return max(a,min(b,v)) end
local function validModel(v) return type(v)=='string' and v:match('^[%w_%-]+$') and v:lower() or nil end
local function cleanAdjust(row)
  row=type(row)=='table' and row or {}
  return {forward=clamp(row.forward,-8,8),side=clamp(row.side,-8,8),up=clamp(row.up,-8,8),size=clamp(row.size or 1,0.25,3),enabled=row.enabled~=false}
end
local function load()
  if loaded then return end
  loaded=true
  local saved=storage.readSetting(FILE) or {}
  debugEnabled=saved.showDebug==true
  -- Version 1 mirrored both COL horizontal axes in the debug/inference path.
  -- That put each logical left/right ID on the opposite real nacelle. Preserve
  -- existing per-nacelle edits by swapping the legacy IDs during load.
  local legacySides=(tonumber(saved.version) or 1)<2
  for model,row in pairs(type(saved.models)=='table' and saved.models or {}) do
    local k=validModel(model)
    if k and type(row)=='table' then
      overrides[k]={}
      for id,v in pairs(type(row.engines)=='table' and row.engines or {}) do
        if type(id)=='string' and id:match('^%a[%w_]*$') then
          local mapped=id
          if legacySides then
            if id:match('^left_%d+$') then mapped=id:gsub('^left_','right_')
            elseif id:match('^right_%d+$') then mapped=id:gsub('^right_','left_') end
          end
          overrides[k][mapped]=cleanAdjust(v)
        end
      end
    end
  end
end
local function copyAdjust(v) return cleanAdjust(v) end
local function keyFor(side,number) return (side<0 and 'left_' or 'right_')..number end
local function readPoints(asset)
  local ok,col=pcall(function() return jsonReadFile(asset.base..'collision.json') end)
  if not ok or type(col)~='table' or col.coordinateSpace~='GTA_SA_vehicle_local' then return nil,'Missing supported aircraft COL' end
  local t=col.beamngTransform
  if type(t)~='table' or type(t.axisSigns)~='table' or t.axisSigns[1]~=-1 or t.axisSigns[2]~=-1 or t.axisSigns[3]~=1 then
    return nil,'Unsupported collision coordinate basis'
  end
  local scale=tonumber(t.scale)
  if not finite(scale) or scale<=0 then return nil,'Invalid COL scale' end
  local pts={}
  for i,row in ipairs(((col.physical or {}).spheres) or {}) do
    local c=row.center
    local x=c and tonumber(c[1]);local y=c and tonumber(c[2]);local z=c and tonumber(c[3]);local r=tonumber(row.radius)
    if finite(x) and finite(y) and finite(z) and finite(r) and r>.03 and r<12 then
      -- Keep the original GTA vehicle-local basis, just like aircraftAssets.geometry
      -- and the physical COL solver. World positions use state.right/forward/up.
      -- The previous sign inversion mirrored inferred nacelles along the aircraft.
      pts[#pts+1]={x=x*scale,y=y*scale,z=z*scale,r=r*scale,index=i}
    end
  end
  return pts
end
local function hasPropellers(asset)
  for _,f in ipairs((asset.descriptor or {}).aircraftFrames or {}) do
    local name=tostring(f.sourceFrame or ''):lower()
    if name:match('^static_prop') or name:match('^moving_prop') or name:match('^propeller') or name:match('^propellor') then
      return true
    end
  end
  local mode=((asset.descriptor or {}).audioSFX or {}).airplane
  return type(mode)=='table' and (mode.emitterMode=='per_propeller' or mode.emitterMode=='single_fan')
end
local function infer(pts)
  -- Form candidate longitudinal chains with tight lateral and vertical scatter.
  -- A high-confidence region requires a symmetric opposite-side chain.
  local candidates={}
  local maxX=0
  for _,p in ipairs(pts) do maxX=max(maxX,abs(p.x)) end
  local cutoff=max(2.0,maxX*0.18)
  local visited={}
  for i,a in ipairs(pts) do
    if not visited[i] and abs(a.x)>=cutoff and a.r<=2.0 then
      local group={i};local marked={[i]=true};local cursor=1
      while cursor<=#group do
        local b=pts[group[cursor]]
        for j,c in ipairs(pts) do
          if not marked[j] and not visited[j] and b.x*c.x>0 and abs(c.x)>=cutoff and c.r<=2.0
              and abs(c.x-b.x)<=min(.38,max(.16,min(b.r,c.r)*.40))
              and abs(c.z-b.z)<=min(.38,max(.16,min(b.r,c.r)*.40))
              and abs(c.y-b.y)>=.25 and abs(c.y-b.y)<=max(2.7,(b.r+c.r)*1.6) then
            marked[j]=true;group[#group+1]=j
          end
        end
        cursor=cursor+1
      end
      if #group>=2 then
        local x,y,z,r,lo,hi=0,0,0,0,math.huge,-math.huge
        local indices={}
        for _,n in ipairs(group) do
          local p=pts[n];x=x+p.x;y=y+p.y;z=z+p.z;r=r+p.r
          lo=min(lo,p.y-p.r);hi=max(hi,p.y+p.r)
          indices[#indices+1]=p.index;visited[n]=true
        end
        local q={x=x/#group,y=y/#group,z=z/#group,r=r/#group,count=#group,indices=indices,
          length=hi-lo,side=x<0 and -1 or 1}
        if q.length>=1.0 then candidates[#candidates+1]=q end
      end
    end
  end
  local mirrored={}
  for i,a in ipairs(candidates) do
    for j,b in ipairs(candidates) do
      if j~=i and a.side==-b.side
          and abs(abs(a.x)-abs(b.x))<=max(.75,min(a.r,b.r)*1.2)
          and abs(a.y-b.y)<=max(1.0,(a.r+b.r)*.8)
          and abs(a.z-b.z)<=max(.75,(a.r+b.r)*.7)
          and abs(a.length-b.length)<=max(1.4,max(a.length,b.length)*.4) then
        mirrored[i]=true;break
      end
    end
  end
  local chosen={}
  for i,c in ipairs(candidates) do if mirrored[i] then chosen[#chosen+1]=c end end
  table.sort(chosen,function(a,b)
    if a.side~=b.side then return a.side<b.side end
    return abs(a.x)<abs(b.x)
  end)
  local left,right=0,0
  local result={}
  for _,c in ipairs(chosen) do
    local number
    if c.side<0 then left=left+1;number=left else right=right+1;number=right end
    local id=keyFor(c.side,number)
    result[#result+1]={id=id,center={x=c.x,y=c.y,z=c.z},radius=c.r,length=c.length,
      sphereIndices=c.indices,confidence=min(.99,.70+.06*min(4,c.count-2)),source='mirrored_longitudinal_col_chain'}
  end
  return result,#candidates
end
-- A non-COL fallback for rear fuselage jets whose turbines are part of the
-- chassis mesh. The DFF's `engine` frame is an authored location seed, NOT an
-- engine-sized collision primitive. Require mirrored chassis surfaces around it;
-- otherwise return no guessed engines. Geometry is read only once per model.
local function inferFrameNacelles(asset)
  local frames=(asset.descriptor or {}).aircraftFrames or {}
  local markers={}
  for _,f in ipairs(frames) do
    local name=tostring(f.sourceFrame or ''):lower()
    local v=f.pivotBeam
    if (name=='engine' or name:match('^engine_%d+$')) and type(v)=='table' then
      local x,y,z=tonumber(v[1]),tonumber(v[2]),tonumber(v[3])
      if finite(x) and finite(y) and finite(z) and abs(x)>.95 then
        markers[#markers+1]={x=x,y=y,z=z}
      end
    end
  end
  -- Multiple engine markers could describe several non-symmetric layouts. This
  -- conservative fallback handles only one offset seed with mirrored nacelles.
  if #markers~=1 then return {} end
  local m=markers[1]
  local parsed=dae.getParts(asset.dae)
  local chassis=parsed and parsed.byName and parsed.byName.chassis
  if not chassis then return {} end
  local sides={{}, {}}
  for _,section in ipairs(chassis.submeshes or {}) do
    for _,v in ipairs(section.verts or {}) do
      local x,y,z=v.x,v.y,v.z
      if finite(x) and finite(y) and finite(z)
          and abs(abs(x)-abs(m.x))<=.85
          and abs(z-m.z)<=.85
          and y>=m.y-3.5 and y<=m.y+.7 then
        local group=x<0 and sides[1] or sides[2]
        group[#group+1]={x=x,y=y,z=z}
      end
    end
  end
  if #sides[1]<20 or #sides[2]<20 then return {} end
  local function measure(points)
    table.sort(points,function(a,b) return a.y<b.y end)
    local lo=points[max(1,math.floor(#points*.10))].y
    local hi=points[min(#points,math.ceil(#points*.90))].y
    local xlo,xhi,zlo,zhi=math.huge,-math.huge,math.huge,-math.huge
    for _,v in ipairs(points) do
      if v.y>=lo and v.y<=hi then
        xlo=min(xlo,v.x);xhi=max(xhi,v.x)
        zlo=min(zlo,v.z);zhi=max(zhi,v.z)
      end
    end
    return {lo=lo,hi=hi,length=hi-lo,radius=max(.30,min(1.15,max(xhi-xlo,zhi-zlo)*.5))}
  end
  local a,b=measure(sides[1]),measure(sides[2])
  if a.length<1 or b.length<1 or abs(a.length-b.length)>.50
      or abs(a.lo-b.lo)>.40 or abs(a.hi-b.hi)>.40 then return {} end
  -- The DAE/chassis inference uses the opposite longitudinal sign from the
  -- runtime aircraft pose used by world() and soundAnchors(). Unlike COL
  -- regions, mesh-derived regions must reverse Y at this boundary.
  -- Keep offsets in runtime coordinates so saved per-engine edits still apply.
  local y=-(a.lo+a.hi+b.lo+b.hi)*.25
  local length=(a.length+b.length)*.5
  local radius=(a.radius+b.radius)*.5
  return {
    {id='left_1',center={x=-abs(m.x),y=y,z=m.z},radius=radius,length=length,
      sphereIndices={},confidence=.78,source='mirrored_engine_frame_chassis'},
    {id='right_1',center={x=abs(m.x),y=y,z=m.z},radius=radius,length=length,
      sphereIndices={},confidence=.78,source='mirrored_engine_frame_chassis'}
  }
end
local function ensure(model)
  load()
  local key=validModel(model)
  if not key then return nil,'Invalid aircraft model' end
  if cache[key] then return cache[key] end
  local asset,err=assets.resolve('plane',key,true)
  if not asset then return nil,err end
  local pts,why=readPoints(asset)
  if not pts then return nil,why end
  local result={model=key,regions={},rawSpheres=pts,version=VERSION,candidateCount=0,
    skippedPropellers=hasPropellers(asset)}
  if not result.skippedPropellers then
    result.regions,result.candidateCount=infer(pts)
    if #result.regions==0 then
      result.regions=inferFrameNacelles(asset)
    end
  end
  cache[key]=result
  return result
end
function M.ensure(model) return ensure(model) end
function M.get(model)
  local item,err=ensure(model)
  if not item then return nil,err end
  local rows={}
  for _,r in ipairs(item.regions) do
    local adjustment=copyAdjust((overrides[item.model] or {})[r.id])
    rows[#rows+1]={id=r.id,center={x=r.center.x,y=r.center.y,z=r.center.z},
      adjusted={x=r.center.x+adjustment.side,y=r.center.y+adjustment.forward,z=r.center.z+adjustment.up},
      radius=r.radius*adjustment.size,length=r.length*adjustment.size,
      sphereIndices=r.sphereIndices,confidence=r.confidence,source=r.source,adjustment=adjustment}
  end
  return {model=item.model,regions=rows,candidateCount=item.candidateCount,
    skippedPropellers=item.skippedPropellers,showDebug=debugEnabled,source='Runtime COL/engine-frame/chassis inference (not GTA damage labels)'}
end
-- Cached per-model audio anchors, in the same local coordinate basis used by
-- the aircraft visuals and turbine debug drawer. Source COL geometry is not
-- modified. Return nil for unrecognized/disabled regions so descriptor engine
-- frames and the audio system's center fallback remain available.
function M.soundAnchors(model)
  local item=ensure(model)
  if not item or #item.regions==0 then return nil end
  local key=item.model
  local stored=audioCenterCache[key]
  if stored~=nil then return stored~=false and stored end
  local out={}
  local modelOverrides=overrides[key] or {}
  for _,r in ipairs(item.regions) do
    local adjust=copyAdjust(modelOverrides[r.id])
    if adjust.enabled then
      out[#out+1]={x=r.center.x+adjust.side,
        y=r.center.y+adjust.forward,z=r.center.z+adjust.up}
    end
  end
  audioCenterCache[key]=#out>0 and out or false
  return #out>0 and out
end
function M.set(model,id,forward,side,up,size,enabled)
  local item,err=ensure(model);if not item then return false,err end
  local found=false
  for _,r in ipairs(item.regions) do if r.id==id then found=true;break end end
  if not found then return false,'Unknown inferred engine region' end
  overrides[item.model]=overrides[item.model] or {}
  overrides[item.model][id]=cleanAdjust({forward=forward,side=side,up=up,size=size,enabled=enabled})
  audioCenterCache[item.model]=nil
  return true
end
function M.setDebug(enabled) load();debugEnabled=enabled==true;return true end
function M.reset(model)
  local item,err=ensure(model);if not item then return false,err end
  overrides[item.model]=nil;audioCenterCache[item.model]=nil;return true
end
function M.reinfer(model)
  local key=validModel(model);if not key then return false,'Invalid model' end
  cache[key]=nil
  audioCenterCache[key]=nil
  local item,err=ensure(key);return item~=nil,err
end
function M.save()
  load()
  local models={}
  for name,regions in pairs(overrides) do
    local row={engines={}};local any=false
    for id,v in pairs(regions) do row.engines[id]=cleanAdjust(v);any=true end
    if any then models[name]=row end
  end
  return storage.writeSetting(FILE,{version=VERSION,showDebug=debugEnabled,models=models})
end
function M.reload()
  cache={};overrides={};audioCenterCache={};loaded=false;load();return true
end
local function world(p,x,y,z)
  return vec3(p.pos.x+p.right.x*x+p.forward.x*y+p.up.x*z,
    p.pos.y+p.right.y*x+p.forward.y*y+p.up.y*z,
    p.pos.z+p.right.z*x+p.forward.z*y+p.up.z*z)
end
function M.draw(model,pose)
  if not debugEnabled or not pose or not debugDrawer or not vec3 or not ColorF then return end
  local item=ensure(model)
  if not item then return end
  local cfg=M.get(model)
  if not cfg then return end
  local assigned={}
  for i,r in ipairs(cfg.regions) do
    for _,idx in ipairs(r.sphereIndices) do assigned[idx]=i end
  end
  local grey=ColorF(.5,.5,.5,.18)
  -- Wireframe longitudinal cylinders make inferred mesh nacelles visible even
  -- when no source collision spheres exist. Their end rings follow the same
  -- interpolated aircraft pose as every other engine-region debug primitive.
  local function drawNacelleCylinder(c,radius,length,color)
    local segments=16
    local half=length*.5
    for j=0,segments-1 do
      local t0=j*2*math.pi/segments
      local t1=(j+1)*2*math.pi/segments
      local x0,z0=c.x+radius*math.cos(t0),c.z+radius*math.sin(t0)
      local x1,z1=c.x+radius*math.cos(t1),c.z+radius*math.sin(t1)
      local a0=world(pose,x0,c.y-half,z0)
      local a1=world(pose,x1,c.y-half,z1)
      local b0=world(pose,x0,c.y+half,z0)
      local b1=world(pose,x1,c.y+half,z1)
      debugDrawer:drawLine(a0,a1,color,2)
      debugDrawer:drawLine(b0,b1,color,2)
      debugDrawer:drawLine(a0,b0,color,2)
    end
  end
  local colors={ColorF(.1,.9,.2,.65),ColorF(.15,.55,1,.65),ColorF(1,.7,.2,.65),ColorF(.95,.25,.8,.65)}
  for _,s in ipairs(item.rawSpheres) do
    local index=assigned[s.index]
    if debugDrawer.drawSphere then
      debugDrawer:drawSphere(world(pose,s.x,s.y,s.z),s.r,index and colors[(index-1)%4+1] or grey)
    end
  end
  for i,r in ipairs(cfg.regions) do
    if r.adjustment.enabled then
      local col=colors[(i-1)%4+1]
      local c=r.adjusted
      local a=world(pose,c.x,c.y-r.length*.5,c.z)
      local b=world(pose,c.x,c.y+r.length*.5,c.z)
      debugDrawer:drawLine(a,b,col,3)
      if r.source=='mirrored_engine_frame_chassis' then
        drawNacelleCylinder(c,r.radius,r.length,col)
      end
      if r.source~='mirrored_engine_frame_chassis' and debugDrawer.drawSphere then
        debugDrawer:drawSphere(world(pose,c.x,c.y,c.z),max(.08,r.radius),col)
      end
      if debugDrawer.drawText then
        debugDrawer:drawText(world(pose,c.x,c.y,c.z+r.radius+.15),r.id..(r.source=='mirrored_engine_frame_chassis' and ' [mesh]' or ' [COL]')..string.format(' %.0f%%',r.confidence*100),col)
      end
    end
  end
end
return M
