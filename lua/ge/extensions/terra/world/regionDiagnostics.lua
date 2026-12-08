-- Opt-in synchronous experiment. No timers, scene queries or allocations in draw().
local M={}
local regions=require('terra/world/regions')
local terrain=require('terra/terrain/index')
local world=require('terra/world/queries')
local min,max,sqrt,abs=math.min,math.max,math.sqrt,math.abs
local clock=os.clock
local capture,report,lines,points,index
local function ms(t) return (clock()-t)*1000 end
local function setOf(records)
  local set={};for _,b in ipairs(records) do set[b.id]=true end;return set
end
local function diff(a,b)
  local missing,extra=0,0
  for id in pairs(a) do if not b[id] then missing=missing+1 end end
  for id in pairs(b) do if not a[id] then extra=extra+1 end end
  return missing,extra
end
local function benchmark(region,idx,count)
  local b=region.bounds
  local out,tests={},{}
  local results={clock='os.clock CPU milliseconds',queries=count,groups={}}
  for _,fraction in ipairs({.1,.25,.5}) do
    local row={fraction=fraction,treeMs=0,linearMs=0,nativeMs=0,treeHits=0,linearHits=0,nativeHits=0,
      treeMismatches=0,nativeMissing=0,nativeExtra=0,nativePartial=0}
    local dx,dy,dz=(b.maxx-b.minx)*fraction,(b.maxy-b.miny)*fraction,(b.maxz-b.minz)*fraction
    for j=1,count do
      local x=b.minx+(b.maxx-b.minx-dx)*((j*0.61803398875)%1)
      local y=b.miny+(b.maxy-b.miny-dy)*((j*0.41421356237)%1)
      local z=b.minz+(b.maxz-b.minz-dz)*((j*0.73205080757)%1)
      local q=regions.bounds(x,y,z,x+dx,y+dy,z+dz)
      local t=clock();regions.queryIndex(idx,q,out);row.treeMs=row.treeMs+ms(t)
      local treeSet={};for _,i in ipairs(out) do treeSet[region.records[i].id]=true end
      row.treeHits=row.treeHits+#out
      t=clock();for i=#tests,1,-1 do tests[i]=nil end
      for i,r in ipairs(region.records) do if regions.overlaps(r,q) then tests[#tests+1]=i end end
      row.linearMs=row.linearMs+ms(t);row.linearHits=row.linearHits+#tests
      local linearSet={};for _,i in ipairs(tests) do linearSet[region.records[i].id]=true end
      local missing,extra=diff(linearSet,treeSet)
      if missing+extra>0 then row.treeMismatches=row.treeMismatches+1 end
      t=clock();local live=regions.acquire(q,region.worldGeneration);row.nativeMs=row.nativeMs+ms(t)
      row.nativeHits=row.nativeHits+#live.records
      if live.status~='observed' then row.nativePartial=row.nativePartial+1 end
      missing,extra=diff(linearSet,setOf(live.records));row.nativeMissing=row.nativeMissing+missing;row.nativeExtra=row.nativeExtra+extra
    end
    results.groups[#results.groups+1]=row
  end
  return results
end
local function observeRays(region,idx,grid)
  local b=region.bounds
  local out,samples={},{}
  local summary={count=0,physicsHits=0,terrainHits=0,enabledBoundsHits=0,uncertainBoundsHits=0,compoundOnlyHits=0,unexplainedHits=0,horizontalRays=0,horizontalSkipped=0,
    terrainSamples=0,terrainUnavailable=0,physicsMs=0,terrainMs=0,physicsAvailable=world.hasStaticRays(),engine={}}
  local function probe(ox,oy,oz,ex,ey,ez,vertical)
    local dx,dy,dz=ex-ox,ey-oy,ez-oz
    local reach=sqrt(dx*dx+dy*dy+dz*dz)
    local sample={origin={x=ox,y=oy,z=oz},target={x=ex,y=ey,z=ez}}
    samples[#samples+1]=sample;summary.count=summary.count+1
    if vertical then
      local t=clock();local h,status=terrain.heightAt(ox,oy);summary.terrainMs=summary.terrainMs+ms(t)
      sample.terrainHeight=h;sample.terrainStatus=status
      if h then summary.terrainSamples=summary.terrainSamples+1 else summary.terrainUnavailable=summary.terrainUnavailable+1 end
    end
    local t=clock();local d=world.castStaticRay(ox,oy,oz,dx/reach,dy/reach,dz/reach,reach);summary.physicsMs=summary.physicsMs+ms(t)
    if d then
      local x,y,z=ox+dx*d/reach,oy+dy*d/reach,oz+dz*d/reach
      sample.physics={x=x,y=y,z=z};summary.physicsHits=summary.physicsHits+1
      local h=sample.terrainHeight
      if not vertical then
        t=clock();h=terrain.heightAt(x,y);summary.terrainMs=summary.terrainMs+ms(t)
      end
      if h and abs(h-z)<=.35 then sample.coverage='terrain';summary.terrainHits=summary.terrainHits+1
      else
        local q=regions.bounds(max(x-.35,b.minx),max(y-.35,b.miny),max(z-.35,b.minz),min(x+.35,b.maxx),min(y+.35,b.maxy),min(z+.35,b.maxz))
        regions.queryIndex(idx,q,out)
        local enabled,uncertain,compound=false,false,false
        for _,i in ipairs(out) do
          local r=region.records[i]
          if r.geometry=='compound' then compound=true
          elseif r.collision=='enabled' then enabled=true else uncertain=true end
        end
        if enabled then sample.coverage='enabledBounds';summary.enabledBoundsHits=summary.enabledBoundsHits+1
        elseif uncertain then sample.coverage='uncertainBounds';summary.uncertainBoundsHits=summary.uncertainBoundsHits+1
        elseif compound then sample.coverage='compoundOnly';summary.compoundOnlyHits=summary.compoundOnlyHits+1
        else sample.coverage='unexplained';summary.unexplainedHits=summary.unexplainedHits+1 end
      end
    end
  end
  for i=1,grid do
    local x=b.minx+(b.maxx-b.minx)*(i-.5)/grid
    local y=b.miny+(b.maxy-b.miny)*(i-.5)/grid
    for j=1,grid do probe(x,b.miny+(b.maxy-b.miny)*(j-.5)/grid,b.maxz,x,b.miny+(b.maxy-b.miny)*(j-.5)/grid,b.minz,true) end
    -- Low-altitude cross sections, relative to terrain at each ray origin.
    for axis=1,2 do
      local ox,oy,ex,ey=b.minx,y,b.maxx,y
      if axis==2 then ox,oy,ex,ey=x,b.miny,x,b.maxy end
      local t=clock();local h=terrain.heightAt(ox,oy);summary.terrainMs=summary.terrainMs+ms(t)
      for _,offset in ipairs({15,35}) do
        local z=h and h+offset
        if z and z>=b.minz and z<=b.maxz then
          summary.horizontalRays=summary.horizontalRays+1;probe(ox,oy,z,ex,ey,z,false)
        else summary.horizontalSkipped=summary.horizontalSkipped+1 end
      end
    end
  end
  -- Compare the two observed Engine.castRay signatures. Do not infer flag semantics.
  for _,lastFlag in ipairs({true,false}) do
    local row={firstFlag=true,lastFlag=lastFlag,attempts=0,hits=0,bothHits=0,physicsOnly=0,engineOnly=0,bothMiss=0,positionMismatch=0,maxDifferenceM=0,ms=0}
    local ok,err=pcall(function()
      for _,s in ipairs(samples) do
        local a,e=s.origin,s.target
        local t=clock();local hit=Engine.castRay(vec3(a.x,a.y,a.z),vec3(e.x,e.y,e.z),true,lastFlag);row.ms=row.ms+ms(t)
        row.attempts=row.attempts+1
        local field=lastFlag and 'engineTrue' or 'engineFalse'
        if hit then
          local p,n=hit.pt,hit.norm
          s[field]={x=p.x,y=p.y,z=p.z,nx=n.x,ny=n.y,nz=n.z}
          if row.hits==0 then
            row.resultType=type(hit)
            if type(hit)=='table' then
              row.resultFields={}
              for key in pairs(hit) do row.resultFields[#row.resultFields+1]=tostring(key) end
              table.sort(row.resultFields)
              row.objectFieldType=type(hit.obj)
            end
          end
          local obj=hit.obj
          local kind=type(obj)
          row.objectTypes=row.objectTypes or {}
          row.objectTypes[kind]=(row.objectTypes[kind] or 0)+1
          if kind=='number' or kind=='string' then s[field].object=obj
          elseif obj and not row.objectExample then
            local ok,id=pcall(function() return obj:getID() end)
            row.objectExample={type=kind,id=ok and id or nil,representation=tostring(obj)}
          end
          row.hits=row.hits+1
          if s.physics then
            row.bothHits=row.bothHits+1
            local dx,dy,dz=p.x-s.physics.x,p.y-s.physics.y,p.z-s.physics.z
            local dist=sqrt(dx*dx+dy*dy+dz*dz);row.maxDifferenceM=max(row.maxDifferenceM,dist)
            if dist>.35 then row.positionMismatch=row.positionMismatch+1 end
          else row.engineOnly=row.engineOnly+1 end
        elseif s.physics then row.physicsOnly=row.physicsOnly+1 else row.bothMiss=row.bothMiss+1 end
      end
    end)
    row.status=ok and 'queried' or 'failed';if not ok then row.error=tostring(err) end
    summary.engine[#summary.engine+1]=row
  end
  return summary,samples
end
function M.clear() capture,report,lines,points,index=nil,nil,nil,nil,nil end
function M.capture(bounds,generation,grid,queries,audit)
  M.clear()
  local before=collectgarbage('count')
  local t=clock();local region=regions.acquire(bounds,generation);local acquisition=ms(t)
  t=clock();local idx=regions.build(region);local build=ms(t)
  capture=region;index=idx
  report={worldGeneration=generation,regionStatus=region.status,coverage=region.coverage,bounds=bounds,counts=region.counts,excludedClasses=region.excludedClasses,sources=region.sources,
    acquisitionMs=acquisition,buildMs=build,clock='os.clock CPU milliseconds',memoryDeltaKiB=collectgarbage('count')-before}
  if audit then t=clock();report.classAudit=regions.auditClasses(region);report.classAuditMs=ms(t) end
  if queries>0 then report.benchmark=benchmark(region,idx,queries) end
  if grid>0 then report.rays,report.samples=observeRays(region,idx,grid) end
  report.totalMemoryDeltaKiB=collectgarbage('count')-before
  return report
end
local function addLine(a,b,c) lines[#lines+1]={a,b,c} end
local function box(b,c)
  local p={vec3(b.minx,b.miny,b.minz),vec3(b.maxx,b.miny,b.minz),vec3(b.maxx,b.maxy,b.minz),vec3(b.minx,b.maxy,b.minz),
    vec3(b.minx,b.miny,b.maxz),vec3(b.maxx,b.miny,b.maxz),vec3(b.maxx,b.maxy,b.maxz),vec3(b.minx,b.maxy,b.maxz)}
  for i=1,4 do local j=i%4+1;addLine(p[i],p[j],c);addLine(p[i+4],p[j+4],c);addLine(p[i],p[i+4],c) end
end
local function orientedBox(b,c)
  local p={}
  for z=-1,1,2 do
    for _,xy in ipairs({{-1,-1},{1,-1},{1,1},{-1,1}}) do
      local x,y=xy[1],xy[2]
      p[#p+1]=vec3(b.cx+x*b.ux+y*b.vx+z*b.wx,b.cy+x*b.uy+y*b.vy+z*b.wy,b.cz+x*b.uz+y*b.vz+z*b.wz)
    end
  end
  for i=1,4 do local j=i%4+1;addLine(p[i],p[j],c);addLine(p[i+4],p[j+4],c);addLine(p[i],p[i+4],c) end
end
function M.show(enabled,limit,showRays,showCompound,surface,mode)
  lines,points=nil,nil
  if not enabled then return true end
  if not capture then return false,'no_capture' end
  lines,points={},{}
  local colors={enabled=ColorF(1,.2,.15,.8),configured=ColorF(1,.7,.15,.75),unknown=ColorF(.65,.65,.65,.6),forest=ColorF(.15,.9,.35,.75),region=ColorF(1,1,1,.7)}
  box(capture.bounds,colors.region)
  local drawn,compoundDrawn,obbDrawn,aabbDrawn=0,0,0,0
  local compoundColor=ColorF(.75,.25,1,.5)
  local overlayColor=ColorF(.2,.85,1,.95)
  for _,r in ipairs(capture.records) do
    if drawn>=limit then break end
    local compound=r.geometry=='compound'
    if not compound or showCompound then
      local color=compound and compoundColor or (r.source=='forest' and r.collision=='enabled' and colors.forest or colors[r.collision])
      if r.obb and mode~='aabb' then
        orientedBox(r.obb,mode=='both' and overlayColor or color);obbDrawn=obbDrawn+1
      end
      if mode~='obb' or not r.obb then
        if compound then
          local b=capture.bounds
          box({minx=max(r.minx,b.minx),miny=max(r.miny,b.miny),minz=max(r.minz,b.minz),
            maxx=min(r.maxx,b.maxx),maxy=min(r.maxy,b.maxy),maxz=min(r.maxz,b.maxz)},color)
        else box(r,color) end
        aabbDrawn=aabbDrawn+1
      end
      drawn=drawn+1
      if compound then compoundDrawn=compoundDrawn+1 end
    end
  end
  if report.samples then
    local terrainColor=ColorF(.2,.8,1,.9);local hitColor=ColorF(1,.15,.8,.9);local clearColor=ColorF(.2,.9,.3,.2)
    for _,s in ipairs(report.samples) do
      local a,e=s.origin,s.target
      if s.terrainHeight then points[#points+1]={vec3(a.x,a.y,s.terrainHeight),.3,terrainColor} end
      if showRays then
        local p=s.physics or e
        addLine(vec3(a.x,a.y,a.z),vec3(p.x,p.y,p.z),s.physics and hitColor or clearColor)
        if s.physics then points[#points+1]={vec3(p.x,p.y,p.z),.25,hitColor} end
      end
    end
  end
  local surfaceDrawn=0
  if surface and limit>0 then
    local c=ColorF(.95,.2,.85,.9)
    local tc=ColorF(.2,.8,1,.9)
    local stride=max(1,math.ceil(surface.done/max(1,limit)))
    for i=1,surface.done,stride do
      local h=surface.heights[i]
      if h then
        local x=surface.bounds.minx+((i-1)%surface.nx+.5)*surface.dx
        local y=surface.bounds.miny+(math.floor((i-1)/surface.nx)+.5)*surface.dy
        local th=surface.terrain[i]
        points[#points+1]={vec3(x,y,h),.35,th and abs(h-th)<=.35 and tc or c}
        surfaceDrawn=surfaceDrawn+1
      end
    end
  end
  report.visualization={mode=mode,obbDrawn=obbDrawn,aabbDrawn=aabbDrawn,surfaceDrawn=surfaceDrawn,drawn=drawn,compoundDrawn=compoundDrawn,total=#capture.records,lineCount=#lines,pointCount=#points}
  return true,report.visualization
end
function M.draw()
  if not lines then return end
  for _,l in ipairs(lines) do debugDrawer:drawLine(l[1],l[2],l[3]) end
  for _,p in ipairs(points) do debugDrawer:drawSphere(p[1],p[2],p[3]) end
end
function M.getReport() return report end
function M.getCapture() return capture end
function M.getIndex() return index end
return M
