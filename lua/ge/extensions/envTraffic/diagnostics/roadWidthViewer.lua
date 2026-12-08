-- V188.23 read-only COMPLETE BeamNG navigation graph inspector.
-- Every valid map link is visible, even if populationManager would reject it.
-- Only the optional ambient-only view uses the V164 spawn eligibility gate.
-- No AI, spawn, navigation, one-way, or map graph modifications.
local M={}
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local intersectionIndex=require("envTraffic/traffic/intersectionIndex")
local roadPolicy=require("envTraffic/traffic/roadPolicy")
local spawnRoadIndex=require("envTraffic/traffic/spawnRoadIndex")
local population=require("envTraffic/traffic/populationManager")
local segments,adjacency,graphNodes={}, {},nil -- ambient-spawn eligible only
local allSegments,allAdjacency={},{} -- complete BeamNG graph (including ineligible links)
local exclusionCounts={private=0,drivability=0,width=0,length=0,redundant_branch=0,parking_access=0,terminal_access=0,invalid=0}
local oneWayOnly=0
local oneWayCount,twoWayCount=0,0
local selected,stretch=nil,{}
local summary={totalLength=0,minimumWidth=0,maximumWidth=0,rows={}}
local graphError='Not indexed yet'
local enabled=false
local nearEnabled=false
local allEnabled=false -- show all links; not merely ambient-spawn-eligible
local allEligibleOnly=false -- optional comparison with populationManager's filtered index
local spawnOverlay=false -- classify full-map edges by actual spawn policy
local allDriveColors=nil -- cached userdata, no ColorF per-link allocation on each frame
local excludedColors=nil -- distinguish reasons that a road cannot be populated
local widthColors=nil -- reusable normal/highlighted width colors
local labelTextColor,labelBackColor=nil,nil
local driveMin,driveMax=0,0
local driveLow,driveMedium,driveHigh=0,0,0
local nearRadius=200
local widthLimit=6.0 -- purely a visualization classification, NOT a one-way rule
local stretchLength=300
local nearCache,nearX,nearY,nearZ,nearCacheRadius={},nil,nil,nil,nil
local signalJunctions,nearSignals,signalRejections,nearRejections,signalStats={},{},{},{},{}
local signalColors,signalBack,rejectionColors=nil,nil,nil
local turnStats={sharpJunctions=0,normalJunctions=0,sharpSplits=0,normalSplits=0,blockedMovements=0}

local navCount,detourRuleCount=0,0
local narrowCount=0
local function sq(x) return x*x end
local function clamp(v,a,b) return math.max(a,math.min(b,v)) end
local function point(v) return {x=v.x,y=v.y,z=v.z or 0} end
local function getCamera()
  if core_camera and type(core_camera.getPosition)=='function' then
    local ok,p=pcall(core_camera.getPosition)
    if ok and p then return p end
  end
  if type(getCameraPosition)=='function' then
    local ok,p=pcall(getCameraPosition)
    if ok and p then return p end
  end
end
local function getPlayer()
  local obj=be and type(be.getPlayerVehicle)=='function' and be:getPlayerVehicle(0)
  if obj and type(obj.getPosition)=='function' then
    local ok,p=pcall(obj.getPosition,obj)
    if ok and p then return p end
  end
end
local function cameraForward()
  if core_camera and type(core_camera.getForward)=='function' then
    local ok,v=pcall(core_camera.getForward)
    if ok and v then return v end
  end
  if type(getCameraQuat)=='function' and type(vec3)=='function' then
    local ok,q=pcall(getCameraQuat)
    if ok and q then
      local success,v=pcall(function() return q*vec3(0,1,0) end)
      if success and v then return v end
    end
  end
end
local function project(seg,p)
  local ax,ay=seg.pa.x,seg.pa.y
  local dx,dy=seg.pb.x-ax,seg.pb.y-ay
  local t=clamp(((p.x-ax)*dx+(p.y-ay)*dy)/(dx*dx+dy*dy),0,1)
  local x,y=ax+t*dx,ay+t*dy
  local z=seg.pa.z+t*(seg.pb.z-seg.pa.z)
  return sq(p.x-x)+sq(p.y-y),math.abs((p.z or z)-z),t
end
local function clearIndex()
  segments={};adjacency={};allSegments={};allAdjacency={};graphNodes=nil;selected=nil;stretch={}
  signalJunctions={};nearSignals={};signalRejections={};nearRejections={};signalStats={};signalColors=nil;signalBack=nil;rejectionColors=nil
  turnStats={sharpJunctions=0,normalJunctions=0,sharpSplits=0,normalSplits=0,blockedMovements=0}
  exclusionCounts={private=0,drivability=0,width=0,length=0,redundant_branch=0,parking_access=0,terminal_access=0,invalid=0};oneWayOnly=0
  oneWayCount,twoWayCount=0,0
  summary={totalLength=0,minimumWidth=0,maximumWidth=0,rows={}}
  navCount=0;detourRuleCount=0;narrowCount=0;nearCache={};nearX,nearY,nearZ,nearCacheRadius=nil,nil,nil,nil
  allDriveColors=nil;excludedColors=nil;widthColors=nil;labelTextColor,labelBackColor=nil,nil
  driveMin,driveMax=0,0;driveLow,driveMedium,driveHigh=0,0,0
end
function M.reset()
  intersectionIndex.clear()
  clearIndex();graphError='Not indexed yet';enabled=false;nearEnabled=false;allEnabled=false;allEligibleOnly=false;spawnOverlay=false
end
-- Use precisely the same 105-degree decision as SR14 route validation.
-- Run once when the graph is indexed, never in onPreRender or VLUA.
-- A node with any forbidden incoming -> outgoing pair is SHARP; an approach
-- arm is red only if entering through that arm has a forbidden continuation.
-- Non-node graphical crossings stay neutral: there is no connected turn.
local function classifyTurnMarker(marker,nodes)
  local checked,blocked,worst=0,0,0
  local redApproaches={}
  for via in pairs(marker.nodeIds or {}) do
    if nodes[via] then
      local arms=roadPolicy.junctionNeighbors(nodes,via)
      if arms then
        for incoming in pairs(arms) do
          for outgoing in pairs(arms) do
            if incoming~=outgoing then
              local legal,reason,angle=roadPolicy.turnAllowed(nodes,incoming,via,outgoing)
              if reason~='immediate_road_link_backtrack' then
                checked=checked+1
                if not legal and reason=='sharp_junction_turn_over_105deg' then
                  blocked=blocked+1
                  redApproaches[tostring(incoming)]=true
                  worst=math.max(worst,angle or 0)
                end
              end
            end
          end
        end
      end
    end
  end
  marker._turnChecked=checked
  marker._turnBlocked=blocked
  marker._turnWorst=worst
  marker._turnRedApproaches=redApproaches
  if blocked>0 then marker._turnClass='SHARP'
  elseif checked>0 then marker._turnClass='NORMAL'
  else marker._turnClass='UNCLASSIFIED' end
  -- Most indexed arms carry the neighboring graph node ID as their key.
  -- This keeps legal approaches green even at mixed-turn junctions.
  local matchCount=0
  for _,arm in ipairs(marker.arms or {}) do
    arm._turnBlocked=redApproaches[arm.key]==true
    if arm._turnBlocked then matchCount=matchCount+1 end
  end
  -- At merged nodes, deduplication may have discarded the red approach's
  -- original arm. Keep the center red and tell the viewer it has a ban.
  marker._turnMatchedRedArms=matchCount
end

local function indexGraph()
  if graphNodes then return true end
  local ok,mapData=pcall(function() return map and map.getMap and map.getMap() end)
  local nodes=ok and mapData and mapData.nodes
  if not nodes then graphError='BeamNG navigation graph is not ready';return false,graphError end
  clearIndex()
  graphNodes=nodes
  driveMin,driveMax=math.huge,-math.huge
  local classification=roadPolicy.purpose(nodes)
  local detourEdges={}
  detourRuleCount=#classification.rules
  for _,rule in ipairs(classification.rules) do
    local path=rule.detour
    for i=1,#path-1 do detourEdges[spawnRoadIndex.key(path[i],path[i+1])]=true end
  end
  spawnRoadIndex.each(nodes,function(id,other,a,b,link,meta)
    local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
    local dist=meta.length
    local widthA,widthB=(tonumber(a.radius) or 3)*2,(tonumber(b.radius) or 3)*2
    local width=meta.width
    local drive=meta.drivability
    local reason=meta.rejection
    local eligible=meta.eligible
    local oneWay=meta.oneWay
    local spawnPolicy
    local purpose=classification.spawn[id] and classification.spawn[id][other]
    local detour=detourEdges[meta.key]==true
    if purpose then spawnPolicy='DO NOT SPAWN: '..purpose
    elseif not eligible then spawnPolicy='FILTER: '..reason
    elseif drive<0.80 then spawnPolicy='OFFROAD ONLY'
    elseif drive<1 or not meta.drivabilityKnown or (not oneWay and width<5.8) then spawnPolicy='NOT BIG'
    else spawnPolicy='SPAWN OK' end
    if detour then spawnPolicy=spawnPolicy..' / DETOUR MOVEMENT' end
    if eligible and spawnRoadIndex.spanCount(dist)>1 then
      spawnPolicy=spawnPolicy..' / '..spawnRoadIndex.spanCount(dist)..' SPAWN SPANS'
    end
    local seg={a=id,b=other,pa=point(a.pos),pb=point(b.pos),length=dist,
      key=meta.key,widthA=widthA,widthB=widthB,width=width,drivability=drive,
      oneWay=oneWay,directionLabel=oneWay and 'ONE-WAY' or 'TWO-WAY',
      eligible=eligible,rejection=reason,purpose=purpose,detour=detour,spawnPolicy=spawnPolicy,id=#allSegments+1}
    allSegments[#allSegments+1]=seg
    local aa=allAdjacency[id] or {};allAdjacency[id]=aa;aa[#aa+1]=seg
    local bb=allAdjacency[other] or {};allAdjacency[other]=bb;bb[#bb+1]=seg
    if meta.oneSided then oneWayOnly=oneWayOnly+1 end
    if oneWay then oneWayCount=oneWayCount+1 else twoWayCount=twoWayCount+1 end
    if eligible then
      segments[#segments+1]=seg
      local ea=adjacency[id] or {};adjacency[id]=ea;ea[#ea+1]=seg
      local eb=adjacency[other] or {};adjacency[other]=eb;eb[#eb+1]=seg
      if width<widthLimit then narrowCount=narrowCount+1 end
    else
      exclusionCounts[reason]=exclusionCounts[reason]+1
    end
    driveMin=math.min(driveMin,drive);driveMax=math.max(driveMax,drive)
    if drive<0.55 then driveLow=driveLow+1
    elseif drive<0.8 then driveMedium=driveMedium+1
    else driveHigh=driveHigh+1 end
  end)
  -- Shared source of truth: the same map-wide index used by route admission.
  -- Markers therefore cannot invent lights that cars will never obey.
  local signalIndex=intersectionIndex.get()
  signalJunctions=signalIndex and signalIndex.junctions or {}
  signalRejections=signalIndex and signalIndex.rejected or {}
  signalStats=signalIndex and signalIndex.stats or {}
  for i=1,#signalJunctions do
    local j=signalJunctions[i]
    classifyTurnMarker(j,nodes)
    if j._turnClass=='SHARP' then
      turnStats.sharpJunctions=turnStats.sharpJunctions+1
      turnStats.blockedMovements=turnStats.blockedMovements+j._turnBlocked
    elseif j._turnClass=='NORMAL' then
      turnStats.normalJunctions=turnStats.normalJunctions+1
    end
  end
  for i=1,#signalRejections do
    local j=signalRejections[i]
    if j.reason=='NON-CONFLICTING SPLIT' then
      classifyTurnMarker(j,nodes)
      if j._turnClass=='SHARP' then
        turnStats.sharpSplits=turnStats.sharpSplits+1
        turnStats.blockedMovements=turnStats.blockedMovements+j._turnBlocked
      elseif j._turnClass=='NORMAL' then
        turnStats.normalSplits=turnStats.normalSplits+1
      end
    end
  end
  navCount=#segments
  if #allSegments==0 then driveMin,driveMax=0,0 end
  graphError=#allSegments==0 and 'BeamNG map contains no drawable navigation links' or nil
  if #allSegments==0 then graphNodes=nil end
  return #allSegments>0,graphError
end
function M.load() return indexGraph() end
-- Find a road by its nearest point on the *entire* nav edge, not midpoint.
-- Explicitly reject roads on a bridge/level far above or below the pick point.
local function pickAt(p,maxHeight)
  if not p then return false,'No pick location available' end
  local ok,msg=indexGraph();if not ok then return false,msg end
  local nearest,best=nil,math.huge
  for _,seg in ipairs(allSegments) do
    local d2,dz=project(seg,p)
    if dz<=(maxHeight or 13) and d2<=55*55 then
      -- A high free-camera pick uses a soft Z penalty; ground/player/aim
      -- picks reject stacked navigation levels more strictly.
      local score=d2+sq(math.max(0,dz-3))*((maxHeight or 13)>13 and .015 or 4)
      if score<best then best=score;nearest=seg end
    end
  end
  if not nearest then return false,'No navigation road within 55 m of selection' end
  selected=nearest
  M.refreshStretch()
  return true
end
function M.pickPlayer() return pickAt(getPlayer()) end
function M.pickCamera() return pickAt(getCamera(),250) end
function M.pickAim()
  local origin,dir=getCamera(),cameraForward()
  if not origin or not dir then return false,'Camera direction is unavailable; use nearest camera/player' end
  local magnitude=math.sqrt(sq(dir.x)+sq(dir.y)+sq(dir.z or 0))
  if magnitude<0.001 then return false,'Camera direction is invalid' end
  local nx,ny,nz=dir.x/magnitude,dir.y/magnitude,(dir.z or 0)/magnitude
  if not terraEnvironment.hasStaticRays() then
    return false,'Terrain ray is unavailable; use nearest camera/player'
  end
  -- One ray, only when the user clicks Pick. No continuous terrain queries.
  local dist=terraEnvironment.castStaticRay(origin.x,origin.y,origin.z,nx,ny,nz,4000)
  if not dist or dist<=0 then
    return false,'Camera aim does not hit solid terrain; aim at road or use nearest camera'
  end
  return pickAt({x=origin.x+nx*dist,y=origin.y+ny*dist,z=origin.z+nz*dist})
end
local function addOutward(start,dx,dy,limit,visited,output)
  local walked=0;local node=start
  for _=1,64 do
    if walked>=limit then break end
    local candidates=allAdjacency[node]
    if not candidates then break end
    local best,bestDot,bestOther=nil,0.68,nil
    for _,edge in ipairs(candidates) do
      if not visited[edge] then
        local other=edge.a==node and edge.b or edge.a
        local p=edge.a==node and edge.pb or edge.pa
        local q=edge.a==node and edge.pa or edge.pb
        local xx,yy=(p.x-q.x)/edge.length,(p.y-q.y)/edge.length
        local dot=xx*dx+yy*dy
        -- Follow the straightest continuation, never jump unrelated roads
        -- and never continue a sharp hairpin as a single width stretch.
        if dot>bestDot then best,bestDot,bestOther=edge,dot,other end
      end
    end
    if not best then break end
    visited[best]=true;output[#output+1]=best
    local outPos=bestOther==best.a and best.pa or best.pb
    local atPos=bestOther==best.a and best.pb or best.pa
    dx,dy=(outPos.x-atPos.x)/best.length,(outPos.y-atPos.y)/best.length
    node=bestOther;walked=walked+best.length
  end
end
function M.refreshStretch()
  stretch={}
  summary={totalLength=0,minimumWidth=0,maximumWidth=0,rows={}}
  if not selected then return end
  local visited={[selected]=true}
  local dX=(selected.pb.x-selected.pa.x)/selected.length
  local dY=(selected.pb.y-selected.pa.y)/selected.length
  local left,right={},{}
  addOutward(selected.a,dX*-1,dY*-1,stretchLength*.5,visited,left)
  addOutward(selected.b,dX,dY,stretchLength*.5,visited,right)
  for i=#left,1,-1 do stretch[#stretch+1]=left[i] end
  stretch[#stretch+1]=selected
  for _,edge in ipairs(right) do stretch[#stretch+1]=edge end
  -- Cached presentation data: avoid reallocating one row per edge every UI frame.
  local minWidth=math.huge
  for i,edge in ipairs(stretch) do
    summary.totalLength=summary.totalLength+edge.length
    minWidth=math.min(minWidth,edge.width)
    summary.maximumWidth=math.max(summary.maximumWidth,edge.widthA,edge.widthB)
    summary.rows[i]={index=i,id=edge.id,width=edge.width,widthA=edge.widthA,
      widthB=edge.widthB,length=edge.length,drivability=edge.drivability,
      active=edge==selected,a=tostring(edge.a),b=tostring(edge.b),
      eligible=edge.eligible,rejection=edge.rejection,spawnPolicy=edge.spawnPolicy,
      roadDirection=edge.directionLabel}
  end
  summary.minimumWidth=minWidth==math.huge and 0 or minWidth
end
function M.setLength(v)
  stretchLength=clamp(tonumber(v) or 300,30,1600)
  M.refreshStretch()
end
function M.setLimit(v)
  widthLimit=clamp(tonumber(v) or 6,2.4,15)
  narrowCount=0
  for _,seg in ipairs(segments) do if seg.width<widthLimit then narrowCount=narrowCount+1 end end
end
function M.setEnabled(v)
  if v and not graphNodes then
    local ok=indexGraph();if not ok then return false,graphError end
  end
  enabled=not not v
  return true
end
-- Explicit on-demand map-wide view. Does not alter road graph or AI routes.
-- All eligible links get a lightweight drivability centerline. Detailed width
-- edges and numeric readouts remain camera-local to bound heavy draw calls.
function M.setAll(v)
  if v and not graphNodes then
    local ok,msg=indexGraph();if not ok then return false,msg end
  end
  allEnabled=not not v
  nearX=nil
  return true
end
function M.setSpawnOverlay(v) spawnOverlay=not not v end
function M.setAllEligibleOnly(v)
  allEligibleOnly=not not v
  nearX=nil
  return true
end
function M.setNearby(v) nearEnabled=not not v;nearX=nil end
function M.setNearbyRadius(v) nearRadius=clamp(tonumber(v) or 200,30,700);nearX=nil end
function M.selectStretchIndex(i)
  i=math.floor(tonumber(i) or 0)
  if not stretch[i] then return false end
  selected=stretch[i];M.refreshStretch();return true
end
function M.getSnapshot()
  local pop=population.snapshot()
  local matched=pop.roadIndexReady and (pop.roadIndexedEdges==navCount) or nil
  return {spawnOverlay=spawnOverlay,spawnIndexReady=pop.roadIndexReady,
    spawnIndexedEdges=pop.roadIndexedEdges or 0,
    spawnVirtualSpans=pop.roadSegments or 0,spawnSplitEdges=pop.roadSplitEdges or 0,
    spawnIndexMatches=matched,
    selectedIndexed=selected and pop.roadIndexReady and population.isIndexedRoad(selected.a,selected.b) or nil,
    ready=graphNodes~=nil,error=graphError,edges=navCount,belowLimit=narrowCount,
    graphEdges=#allSegments,filteredEdges=#allSegments-navCount,
    junctionSignals=signalStats.signals or 0,
    junctionNodeCandidates=signalStats.nodeCandidates or 0,
    junctionCrossingCandidates=signalStats.crossingCandidates or 0,
    junctionNonConflicting=signalStats.nonConflicting or 0,
    junctionGradeSeparated=signalStats.gradeSeparated or 0,
    junctionMergedClusters=signalStats.clusters or 0,
    sharpTurnThreshold=roadPolicy.MAX_JUNCTION_TURN_DEGREES,
    sharpTurnJunctions=turnStats.sharpJunctions,
    sharpTurnSplits=turnStats.sharpSplits,
    normalTurnJunctions=turnStats.normalJunctions,
    normalTurnSplits=turnStats.normalSplits,
    blockedTurnMovements=turnStats.blockedMovements,
    filteredPrivate=exclusionCounts.private,filteredDrive=exclusionCounts.drivability,
    filteredWidth=exclusionCounts.width,filteredLength=exclusionCounts.length,
    filteredRedundant=exclusionCounts.redundant_branch,filteredParking=exclusionCounts.parking_access,
    filteredTerminal=exclusionCounts.terminal_access,detourRules=detourRuleCount,
    ignoredDegenerate=exclusionCounts.invalid,oneWayOnly=oneWayOnly,
    oneWayEdges=oneWayCount,twoWayEdges=twoWayCount,
    allEligibleOnly=allEligibleOnly,selectedEligible=selected and selected.eligible,
    selectedRejection=selected and selected.rejection,
    selectedSpawnPolicy=selected and selected.spawnPolicy,
    selectedRoadDirection=selected and selected.directionLabel,
    selected=selected~=nil,selectedEdge=selected and selected.id,
    enabled=enabled,nearby=nearEnabled,all=allEnabled,
    driveMin=driveMin,driveMax=driveMax,driveLow=driveLow,
    driveMedium=driveMedium,driveHigh=driveHigh,
    nearbyRadius=nearRadius,widthLimit=widthLimit,
    stretchLength=stretchLength,totalLength=summary.totalLength,minimumWidth=summary.minimumWidth,
    maximumWidth=summary.maximumWidth,rows=summary.rows}
end

local function colorFor(w,highlight)
  if not widthColors then
    widthColors={
      {ColorF(1,0.24,0.16,.65),ColorF(1,0.75,0.2,.65),ColorF(.14,.92,.40,.65)},
      {ColorF(1,0.24,0.16,.95),ColorF(1,0.75,0.2,.95),ColorF(.14,.92,.40,.95)}
    }
  end
  local row=highlight and widthColors[2] or widthColors[1]
  if w<widthLimit then return row[1] end
  if w<widthLimit+2 then return row[2] end
  return row[3]
end
local function line(ax,ay,az,bx,by,bz,c,w)
  debugDrawer:drawLine(vec3(ax,ay,az),vec3(bx,by,bz),c,w)
end
-- Three fixed drivability tiers so full-map drawing does not create per-edge
-- ColorF objects, strings, or label userdata on the hot path.
local function drivePalette()
  if not allDriveColors then
    allDriveColors={
      ColorF(1,0.31,0.28,0.85), -- 0.35..0.54
      ColorF(1,0.79,0.20,0.85), -- 0.55..0.79
      ColorF(0.18,0.92,0.45,0.85), -- >=0.80
    }
  end
  return allDriveColors
end
local function rejectionPalette()
  if not excludedColors then
    excludedColors={
      private=ColorF(.56,.57,.65,.82),      -- private roadway / marked inaccessible
      drivability=ColorF(1,.31,.28,.88),  -- below traffic drivability minimum
      width=ColorF(.97,.34,.83,.93),      -- too narrow for ambient cars
      length=ColorF(.24,.72,1,.91),       -- sub-7m links lack safe spawn room
      redundant_branch=ColorF(.65,.44,.94,.95),
      parking_access=ColorF(.98,.54,.17,.95),
      terminal_access=ColorF(.91,.32,.27,.95),
    }
  end
  return excludedColors
end
local spawnColors=nil
local function spawnPalette()
  if not spawnColors then
    spawnColors={
      regular=ColorF(.33,.72,.49,.9),
      offroad=ColorF(.39,.72,.90,.9),
      redundant=ColorF(.84,.44,.94,.95),
      purpose=ColorF(1,.45,.42,.95),
      detour=ColorF(.90,.74,.36,.95),
      excluded=ColorF(.5,.52,.58,.67),
    }
  end
  return spawnColors
end
local function drawAllCenterlines()
  local colors=drivePalette()
  local rejected=rejectionPalette()
  local spawn=spawnOverlay and spawnPalette() or nil
  -- Unlike V188.17 this traverses every valid graph link, even when a
  -- spawner filter would reject it. Cached endpoints/colors, zero per-edge
  -- label/string allocation. Details remain camera-local.
  local source=allEligibleOnly and segments or allSegments
  for i=1,#source do
    local edge=source[i]
    if not edge.worldStart then
      edge.worldStart=vec3(edge.pa.x,edge.pa.y,edge.pa.z+0.5)
      edge.worldEnd=vec3(edge.pb.x,edge.pb.y,edge.pb.z+0.5)
    end
    local drive=edge.drivability
    local color
    if spawn then
      color=edge.purpose=='redundant_branch' and spawn.redundant or
        edge.purpose and spawn.purpose or
        not edge.eligible and spawn.excluded or
        drive<0.80 and spawn.offroad or spawn.regular
    else
      color=edge.rejection and rejected[edge.rejection] or
        (drive<0.55 and colors[1] or (drive<0.8 and colors[2] or colors[3]))
    end
    debugDrawer:drawLine(edge.worldStart,edge.worldEnd,color,2)
    if spawn and edge.detour then
      if not edge.detourDashes then
        local a,b=edge.pa,edge.pb
        local n=math.max(1,math.min(16,math.ceil(edge.length/8)))
        local dx,dy,dz=b.x-a.x,b.y-a.y,b.z-a.z
        local dashes={}
        for j=0,n-1 do
          local t0,t1=(j+.12)/n,(j+.65)/n
          dashes[#dashes+1]=vec3(a.x+dx*t0,a.y+dy*t0,a.z+dz*t0+.65)
          dashes[#dashes+1]=vec3(a.x+dx*t1,a.y+dy*t1,a.z+dz*t1+.65)
        end
        edge.detourDashes=dashes
      end
      local dashes=edge.detourDashes
      for j=1,#dashes,2 do debugDrawer:drawLine(dashes[j],dashes[j+1],spawn.detour,4) end
    end
  end
end
local function drawRoadLabel(edge)
  local a,b=edge.pa,edge.pb
  local mid=vec3((a.x+b.x)*.5,(a.y+b.y)*.5,(a.z+b.z)*.5+1.7)
  if not edge.widthDriveLabel then
    edge.widthDriveLabel=string.format('W %.1fm  |  L %.0fm  |  D %.2f  |  %s  |  %s',
      edge.width,edge.length,edge.drivability,edge.directionLabel,edge.spawnPolicy)
  end
  if not labelTextColor then labelTextColor=ColorF(1,1,1,1) end
  if debugDrawer.drawTextAdvanced and type(String)=='function' and type(ColorI)=='function' then
    if not labelBackColor then labelBackColor=ColorI(0,0,0,210) end
    debugDrawer:drawTextAdvanced(mid,String(edge.widthDriveLabel),labelTextColor,true,false,labelBackColor)
  elseif debugDrawer.drawText then
    debugDrawer:drawText(mid,edge.widthDriveLabel,labelTextColor)
  end
end
local function drawEdge(edge,detailed,highlight,skipCenter)
  local a,b=edge.pa,edge.pb
  local nx,ny=-(b.y-a.y)/edge.length,(b.x-a.x)/edge.length
  local z=.35
  local col=colorFor(edge.width,highlight)
  local w=highlight and 4 or 2
  if not skipCenter then line(a.x,a.y,a.z+z,b.x,b.y,b.z+z,col,w) end
  if not edge.widthLeftA then
    edge.widthLeftA=vec3(a.x+nx*edge.widthA*.5,a.y+ny*edge.widthA*.5,a.z+z)
    edge.widthLeftB=vec3(b.x+nx*edge.widthB*.5,b.y+ny*edge.widthB*.5,b.z+z)
    edge.widthRightA=vec3(a.x-nx*edge.widthA*.5,a.y-ny*edge.widthA*.5,a.z+z)
    edge.widthRightB=vec3(b.x-nx*edge.widthB*.5,b.y-ny*edge.widthB*.5,b.z+z)
  end
  debugDrawer:drawLine(edge.widthLeftA,edge.widthLeftB,col,w)
  debugDrawer:drawLine(edge.widthRightA,edge.widthRightB,col,w)
  if detailed then
    local count=math.min(10,math.max(1,math.ceil(edge.length/20)))
    for j=0,count do
      local t=j/count
      local x=a.x+(b.x-a.x)*t;local y=a.y+(b.y-a.y)*t
      local zz=a.z+(b.z-a.z)*t+z
      local half=(edge.widthA+(edge.widthB-edge.widthA)*t)*.5
      line(x-nx*half,y-ny*half,zz,x+nx*half,y+ny*half,zz,col,2)
    end
  end
end
local function refreshNear(p,allowAerialView)
  if not p then return end
  if nearX and nearCacheRadius==nearRadius and
      sq(p.x-nearX)+sq(p.y-nearY)<30*30 and math.abs((p.z or 0)-(nearZ or 0))<25 then return end
  nearX,nearY,nearZ,nearCacheRadius=p.x,p.y,p.z,nearRadius
  local candidates={}
  local source=allEnabled and (allEligibleOnly and segments or allSegments) or segments
  for _,edge in ipairs(source) do
    local d2,dz=project(edge,p)
    -- In full-map mode a high/free camera should still see the ground widths
    -- below it. The original local-only view retains its stricter height filter.
    if d2<sq(nearRadius) and dz<(allowAerialView and 2000 or 65) then
      candidates[#candidates+1]={edge=edge,dist=d2}
    end
  end
  table.sort(candidates,function(a,b) return a.dist<b.dist end)
  nearCache={}
  for i=1,math.min(#candidates,160) do nearCache[i]=candidates[i].edge end
  nearSignals={}
  local signalRadius=allEnabled and math.max(nearRadius,550) or nearRadius
  local cutoff=signalRadius*signalRadius
  for i=1,#signalJunctions do
    local j=signalJunctions[i]
    local dx,dy=j.pos.x-p.x,j.pos.y-p.y
    local dist=dx*dx+dy*dy
    if dist<cutoff and (allowAerialView or math.abs(j.pos.z-(p.z or j.pos.z))<65) then
      nearSignals[#nearSignals+1]={junction=j,distance=dist}
    end
  end
  table.sort(nearSignals,function(a,b) return a.distance<b.distance end)
  nearRejections={}
  for i=1,#signalRejections do
    local j=signalRejections[i]
    local dx,dy=j.x-p.x,j.y-p.y
    local dist=dx*dx+dy*dy
    if dist<cutoff and (allowAerialView or math.abs(j.z-(p.z or j.z))<65) then
      nearRejections[#nearRejections+1]={item=j,distance=dist}
    end
  end
  table.sort(nearRejections,function(a,b) return a.distance<b.distance end)
end
-- SR15: reuse the old virtual-stoplight presentation as STATIC turn legality.
-- No alternating phases and no traffic controls. The same roadPolicy used by
-- every route validates each colored junction once at graph-index time.
local function drawTurnRestrictions()
  if not signalColors then
    signalColors={ColorF(.25,1,.36,.95),ColorF(1,.19,.16,.95),ColorF(.35,.70,1,.72)}
    rejectionColors={ColorF(1,.73,.17,.72),ColorF(.55,.60,.65,.55)}
    signalBack=ColorI(0,0,0,210)
  end
  local green,red,unknown=signalColors[1],signalColors[2],signalColors[3]
  -- Small unsignaled splits are critical: these are often the skewed Y mouths
  -- that route validation rejects even though signal classification omits them.
  if debugDrawer.drawSphere then
    for i=1,math.min(#nearRejections,110) do
      local r=nearRejections[i].item
      local col=(r._turnClass=='SHARP' and red)
        or (r._turnClass=='NORMAL' and green)
        or (r.reason=='NON-CONFLICTING SPLIT' and rejectionColors[1] or rejectionColors[2])
      debugDrawer:drawSphere(vec3(r.x,r.y,r.z+1.0),.65,col)
      if debugDrawer.drawTextAdvanced and type(String)=='function' and i<=28 then
        if not r._turnLabel then
          if r._turnClass=='SHARP' then
            r._turnLabel=String('Y SPLIT: RED | '..r._turnBlocked..' TURNS >'..roadPolicy.MAX_JUNCTION_TURN_DEGREES..' deg')
          elseif r._turnClass=='NORMAL' then
            r._turnLabel=String('Y SPLIT: GREEN | ALL TURNS <='..roadPolicy.MAX_JUNCTION_TURN_DEGREES..' deg')
          else
            r._turnLabel=String(r.reason..' (NO CONNECTED TURN)')
          end
        end
        debugDrawer:drawTextAdvanced(vec3(r.x,r.y,r.z+2),r._turnLabel,col,true,false,signalBack)
      end
    end
  end
  for i=1,math.min(#nearSignals,110) do
    local junction=nearSignals[i].junction
    local p=junction.pos
    local cls=junction._turnClass
    local col=cls=='SHARP' and red or cls=='NORMAL' and green or unknown
    if debugDrawer.drawSphere then
      debugDrawer:drawSphere(vec3(p.x,p.y,p.z+1.4),1.35,col)
    end
    for k=1,#junction.arms do
      local arm=junction.arms[k]
      local armColor=cls=='UNCLASSIFIED' and unknown or (arm._turnBlocked and red or green)
      local span=math.min(13,math.max(5,arm.len-1))
      debugDrawer:drawLine(vec3(p.x+arm.x*2,p.y+arm.y*2,p.z+1.1),
        vec3(p.x+arm.x*span,p.y+arm.y*span,p.z+1.1),armColor,4)
      if debugDrawer.drawSphere then
        local d=math.min(arm.len-1,math.max(2.5,math.min(8,junction.radius))+9)
        if d>1 then
          debugDrawer:drawSphere(vec3(p.x+arm.x*d,p.y+arm.y*d,p.z+.9),.55,armColor)
        end
      end
    end
    if i<=28 and debugDrawer.drawTextAdvanced and type(String)=='function' then
      if not junction._turnLabel then
        local label=tostring(junction.id)..' ['..junction.kind..']'
        if cls=='SHARP' then
          label=label..' RED | '..junction._turnBlocked..' TURNS >'..roadPolicy.MAX_JUNCTION_TURN_DEGREES..' deg'
        elseif cls=='NORMAL' then
          label=label..' GREEN | ALL TURNS <='..roadPolicy.MAX_JUNCTION_TURN_DEGREES..' deg'
        else
          label=label..' NO CONNECTED TURN DATA'
        end
        junction._turnLabel=String(label)
      end
      debugDrawer:drawTextAdvanced(vec3(p.x,p.y,p.z+3),junction._turnLabel,col,true,false,signalBack)
    end
  end
end
function M.onPreRender()
  if (not enabled and not allEnabled) or not graphNodes or not debugDrawer or not vec3 or not ColorF then return end
  local camera=getCamera()
  if allEnabled then
    drawAllCenterlines()
    -- Far network is one line per link; near network gets real width edges.
    -- The near list is independently cached and sorted, capped at 160.
    refreshNear(camera,true)
    for _,edge in ipairs(nearCache) do drawEdge(edge,false,false,true) end
    -- Numeric drivability + width stays readable instead of rendering tens
    -- of thousands of text primitives on dense maps.
    for i=1,math.min(#nearCache,64) do drawRoadLabel(nearCache[i]) end
  elseif nearEnabled then
    refreshNear(camera)
    for _,edge in ipairs(nearCache) do drawEdge(edge,false,false) end
  else
    -- Selected-stretch nav view must also show its nearby turn markers;
    -- previously only the all-roads / nearby modes populated this cache.
    refreshNear(camera)
  end
  drawTurnRestrictions()
  if not enabled then return end
  local shown=0
  for _,edge in ipairs(stretch) do
    local important=edge==selected
    local nearEnough=not camera or project(edge,camera)<sq(650)
    if nearEnough then drawEdge(edge,true,important) end
    if nearEnough and (important or (shown<22 and camera and project(edge,camera)<sq(350))) then
      shown=shown+1
      local a,b=edge.pa,edge.pb
      local mid=vec3((a.x+b.x)*.5,(a.y+b.y)*.5,(a.z+b.z)*.5+1.4)
      -- The values are fixed for the lifetime of this graph index. Build
      -- labels lazily once per edge rather than formatting every frame.
      if not edge.stretchLabel then
        edge.stretchLabel=string.format('%.1fm (%.1f / %.1f)  D %.2f  %s  %s',
          edge.width,edge.widthA,edge.widthB,edge.drivability,edge.directionLabel,
          edge.spawnPolicy)
        edge.stretchSelectedLabel='> '..edge.stretchLabel
      end
      local label=important and edge.stretchSelectedLabel or edge.stretchLabel
      if debugDrawer.drawTextAdvanced and type(String)=='function' and type(ColorI)=='function' then
        debugDrawer:drawTextAdvanced(mid,String(label),ColorF(1,1,1,1),true,false,ColorI(0,0,0,210))
      elseif debugDrawer.drawText then
        debugDrawer:drawText(mid,label,ColorF(1,1,1,1))
      end
    end
  end
end
return M
