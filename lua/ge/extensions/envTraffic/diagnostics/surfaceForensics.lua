-- SR21: GELua surface-support forensics. Profiling only. This does not
-- issue ANY extra ground or ray queries; it wraps existing ones when enabled.
-- IMPORTANT: getSurfaceHeightBelow returns a number, not a TerrainBlock ID.
-- 'height' != proven terrain and 'static' != proven TSStatic ownership.
local M={}
local enabled=false
local hpt=(type(HighPerfTimer)=='function') and HighPerfTimer() or nil
local function now() return hpt and hpt:elapsed() or os.clock()*1000 end
local MAX_EVENTS=160
local carTotals={}
local events={}
local totals={}
local active=nil
local batch=nil
local batchSerial=0
local function fresh()
 return {sampleCars=0,reusedCars=0,sampleCalls=0,acceptedHeight=0,acceptedStatic=0,
  unsupported=0,primaryHeightQueries=0,retryHeightQueries=0,overheadCandidates=0,
  heightInvalid=0,staticQueries=0,staticHits=0,staticRejected=0,
  staticDueToInvalid=0,staticDueToGap=0,staticDueToSticky=0,
  sourceSwitches=0,sourceToStatic=0,sourceToHeight=0,
  heightMs=0,staticMs=0,sampleMs=0,otherMs=0,
  heightMaxMs=0,staticMaxMs=0,
  cachedHeight=0,cachedStatic=0,cachedOther=0,
  nativeHeightCalls=0,nativeStaticCalls=0,
  staticNormalRequests=0,staticNormalFlatFallbacks=0}
end
local carScratch=fresh()
local function add(target,ctx)
 for k,v in pairs(ctx) do
  if type(v)=='number' and type(target[k])=='number' then
   if k=='heightMaxMs' or k=='staticMaxMs' then
     if v>target[k] then target[k]=v end
   else target[k]=target[k]+v end
  end
 end
end
local function reset()
 carTotals={};events={};totals=fresh();batch=nil;active=nil;batchSerial=0
end
reset()
function M.enabled() return enabled end
function M.setEnabled(value)
 enabled=value==true
 if not enabled then active=nil;batch=nil end
end
function M.reset() reset() end
function M.now() return now() end
function M.getActive() return active end
function M.beginBatch()
 if not enabled then return end
 batchSerial=batchSerial+1
 batch={started=now(),rows=0,encodedBytes=0,sampleCars=0,reusedCars=0,
  sampleMs=0,heightMs=0,staticMs=0,encodeMs=0,queueMs=0,
  worstCar=-1,worstMs=0,staticCars=0,heightCars=0,mixedCars=0,unsupportedCars=0}
end
function M.beginCar(car,path)
 if not enabled then return nil end
 local id=car.id or -1
 local s=car.state and car.state.pos or {}
 local ctx=carScratch
 for k in pairs(totals) do if type(totals[k])=='number' then ctx[k]=0 end end
 ctx.id=id;ctx.path=path or 'bridge';ctx.started=now()
 ctx.x=s.x;ctx.y=s.y;ctx.z=s.z
 ctx.previous=carTotals[id] and carTotals[id].lastSource
 active=ctx
 return ctx
end
function M.heightTime(ms)
 local ctx=active;if not ctx then return end
 ctx.heightMs=ctx.heightMs+ms
 ctx.nativeHeightCalls=ctx.nativeHeightCalls+1
 if ms>ctx.heightMaxMs then ctx.heightMaxMs=ms end
end
function M.staticTime(ms)
 local ctx=active;if not ctx then return end
 ctx.staticMs=ctx.staticMs+ms
 ctx.nativeStaticCalls=ctx.nativeStaticCalls+1
 if ms>ctx.staticMaxMs then ctx.staticMaxMs=ms end
end
local function storeCar(ctx,kind,source)
 local id=ctx.id
 local t=carTotals[id]
 if not t then t=fresh();carTotals[id]=t end
 add(t,ctx)
 t.lastSource=source;t.lastKind=kind;t.lastPath=ctx.path
 t.x,t.y,t.z=ctx.x,ctx.y,ctx.z
 t.lastSerial=batchSerial
 t.lastSampleMs=ctx.sampleMs
end
function M.normalUsedStatic(source,flat)
 local ctx=active
 if not ctx or source~='static' then return end
 ctx.staticNormalRequests=ctx.staticNormalRequests+1
 if flat then ctx.staticNormalFlatFallbacks=ctx.staticNormalFlatFallbacks+1 end
end
function M.finishCar(ctx,car,cached)
 if not ctx then return end
 local b=batch
 local records=car and car._surfaceHistories
 local height,static=0,0
 if records then
  for i=1,4 do
   local s=records[i]
   if s then
    if s.source=='static' then static=static+1 else height=height+1 end
   end
  end
 end
 local kind=(height>0 and static>0) and 'mixed' or (static>0 and 'staticFallback' or (height>0 and 'heightAPI' or 'unsupported'))
 local center=records and records[5]
 local source=center and center.source or 'missing'
 ctx.sampleMs=cached and 0 or now()-ctx.started
 if cached then
  ctx.reusedCars=1
  if kind=='staticFallback' then ctx.cachedStatic=1
  elseif kind=='heightAPI' then ctx.cachedHeight=1
  else ctx.cachedOther=1 end
 else ctx.sampleCars=1 end
 if ctx.sampleMs>0 then ctx.otherMs=math.max(0,ctx.sampleMs-ctx.heightMs-ctx.staticMs) end
 storeCar(ctx,kind,source)
 add(totals,ctx)
 if b then
  if cached then b.reusedCars=b.reusedCars+1 else b.sampleCars=b.sampleCars+1 end
  b.sampleMs=b.sampleMs+ctx.sampleMs
  b.heightMs=b.heightMs+ctx.heightMs;b.staticMs=b.staticMs+ctx.staticMs
  if ctx.sampleMs>b.worstMs then b.worstMs=ctx.sampleMs;b.worstCar=ctx.id end
  if kind=='mixed' then b.mixedCars=b.mixedCars+1
  elseif kind=='staticFallback' then b.staticCars=b.staticCars+1
  elseif kind=='heightAPI' then b.heightCars=b.heightCars+1
  else b.unsupportedCars=b.unsupportedCars+1 end
 end
 active=nil
end
function M.endBatch(rows,bytes,encodeMs,queueMs)
 if not enabled or not batch then return end
 local b=batch;batch=nil
 b.rows=rows or 0;b.encodedBytes=bytes or 0
 b.encodeMs=encodeMs or 0;b.queueMs=queueMs or 0
 b.totalMs=now()-b.started
 b.otherMs=math.max(0,b.totalMs-b.sampleMs-b.encodeMs-b.queueMs)
 -- Retain the most expensive batches; never accumulate every frame.
 if #events<MAX_EVENTS then events[#events+1]=b
 else
  local small=1
  for i=2,#events do if events[i].totalMs<events[small].totalMs then small=i end end
  if b.totalMs>events[small].totalMs then events[small]=b end
 end
end
function M.export()
 local list={}
 for id,t in pairs(carTotals) do
  local r={id=id}
  for k,v in pairs(t) do r[k]=v end
  list[#list+1]=r
 end
 table.sort(list,function(a,b) return (a.sampleMs or 0)>(b.sampleMs or 0) end)
 return {version=1,enabled=enabled,totals=totals,byCar=list,worstBatches=events,
  note='PROVENANCE LIMIT: heightAPI means accepted be:getSurfaceHeightBelow result (may itself intersect meshes); staticFallback means accepted explicit castRayStatic fallback. Neither API exposes hit object/class; these are query paths, NOT verified TerrainBlock/TSStatic labels. Counters/timings are from profiler-enabled runs only. No extra native raycasts. Individual query ms measured inside GELua; engine work outside Lua call boundaries is not included. Time values may include profiler overhead.'}
end
return M
