-- Explicit population creation owns the expensive, reusable movement search.
local M={}
local startup=require('envTraffic/diagnostics/ambientStartup')
local ai=require('envTraffic/ai/driver')
local geometry=require('envTraffic/ai/routeGeometry')
local drivingProfile=require('envTraffic/ai/drivingProfile')

-- The worker consumes seven-significant-digit route and vehicle packets.
-- Match those exact inputs before computing geometry, not the unrounded GE path.
local function wire(v,fmt) return tonumber(fmt(v)) end
local function normalizePath(path,fmt)
  local out={}
  for i,n in ipairs(path) do
    local p,r=n.pos,n.roadPos
    local z=wire(p.z,fmt)
    local speed=wire(n.link and n.link.speedLimit or 0,fmt)
    out[i]={pos={x=wire(p.x,fmt),y=wire(p.y,fmt),z=z},
      roadPos=r and {x=wire(r.x,fmt),y=wire(r.y,fmt),z=z},
      radius=(r and n.radius) and wire(n.radius,fmt) or 5,link=speed>0 and {speedLimit=speed} or nil,
      flowJunction=n.flowJunction==true,opposingSide=n.opposingSide or 0}
  end
  return out
end
local function profileFor(car,fmt)
  local wheels={}
  for i,p in ipairs(car.wheelLocals) do wheels[i]={x=wire(p.x,fmt),y=wire(p.y,fmt)} end
  local proxy={state=car.state,halfWidth=wire(car.halfWidth,fmt),
    frontExtent=wire(car.frontExtent,fmt),rearExtent=wire(car.rearExtent,fmt)}
  drivingProfile.configure(proxy,wheels)
  return proxy.drivingProfile
end

-- Round-trip full precision for the already calculated samples. One profile
-- batch at a time, bounded commands to avoid oversized native Lua literals.
local function encodeRows(rows)
  local parts={}
  for i,p in ipairs(rows) do
    local fields={}
    for j,v in ipairs(p) do fields[j]=string.format('%.17g',v) end
    parts[i]='{'..table.concat(fields,',')..'}'
  end
  return '{'..table.concat(parts,',')..'}'
end
local function encodeEntry(e)
  return string.format('{%s,%s,%s,%s,%d}',tostring(e[1]),tostring(e[2]),encodeRows(e[3]),encodeRows(e[4]),e[5])
end

function M.build(cars,fmt)
  local start=os.clock()
  local seeds,seen={},{}
  for _,car in ipairs(cars) do
    local path=car.ai and car.ai.path
    if car.ai and car.ai.routeIsRoad and path and path._roadNodeIds and not car.parkedStatus then
      local key=table.concat(path._roadNodeIds,'\0')
      if not seen[key] then seen[key]=true;seeds[#seeds+1]=path end
    end
  end
  log('I','EnvTraffic.TurnPrewarm',string.format('Preparing reusable traffic turns from %d initial topology routes',#seeds))
  local library={}
  local tested,improved=0,0
  -- Recenter the initial topology for every admitted vehicle's geometry and
  -- lane ordinal. A different future movement must match exactly or use the
  -- inexpensive ordinary route. No lazy search is allowed.
  for _,car in ipairs(cars) do
    if car.ai and car.ai.routeIsRoad and not car.parkedStatus then
      local profile=profileFor(car,fmt)
      local key=geometry.profileKey(profile)
      for _,seed in ipairs(seeds) do
        local path=ai.selectLanePath(seed,car.id,car.halfWidth)
        ai.markJunctions(path)
        local a,b=geometry.precompute(library,normalizePath(path,fmt),profile,key)
        tested=tested+a;improved=improved+b
      end
    end
  end
  local commands,bytes={},0
  for key,group in pairs(library) do
    local prefix='c.installTrafficTurnLibrary('..string.format('%q',key)..',{'
    local parts,size={},#prefix+2
    local function flush()
      if #parts==0 then return end
      local cmd=prefix..table.concat(parts,',')..'})'
      commands[#commands+1]=cmd;bytes=bytes+#cmd
      parts={};size=#prefix+2
    end
    for _,column in pairs(group) do
      for _,row in pairs(column) do
        for _,entry in ipairs(row) do
          if entry[4] then
            local literal=encodeEntry(entry)
            if #parts>0 and size+#literal+1>48000 then flush() end
            parts[#parts+1]=literal;size=size+#literal+1
          end
        end
      end
    end
    flush()
  end
  log('I','EnvTraffic.TurnPrewarm',string.format('Population turn preparation: %d initial topology routes, %d unique geometry blocks tested, %d improved, %.3f CPU seconds, %d transfer bytes',#seeds,tested,improved,os.clock()-start,bytes))
  if startup.active then startup.mark('turnPrewarm.statistics',{topologies=#seeds,blocksTested=tested,blocksImproved=improved,commands=#commands,bytes=bytes}) end
  return commands
end

function M._installStartupTiming(C)
  C.wrap(M,'build','ai.turnPrewarm.build',false)
  C.bind('ai.turnPrewarm.normalizePath',normalizePath,function(f) normalizePath=f end,false)
  C.bind('ai.turnPrewarm.profileFor',profileFor,function(f) profileFor=f end,false)
  C.bind('ai.turnPrewarm.encodeEntry',encodeEntry,function(f) encodeEntry=f end,false)
  C.wrap(geometry,'precompute','turnPrewarm.geometry.precompute')
  geometry._installStartupTiming(C)
  C.wrap(drivingProfile,'configure','turnPrewarm.profile.configure')
end
return M
