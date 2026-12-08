-- SR23: vehicle.json is the sole authority for vehicle classifications.
-- Spawn selection, ordinary routing, and detour validation share this policy.
local M={}
local roadPurpose=require("envTraffic/traffic/roadPurpose")
local function trim(s) return (s or ''):gsub('^%s+',''):gsub('%s+$','') end
local function normalized(v)
  return type(v)=='string' and trim(v):lower() or ''
end
-- Classification was moved out of classification.csv by the converter, but
-- SR23 mistakenly read only an invented classification.size object. The
-- converter also writes the original CSV fields to referenceDimensions.
-- This reader is tolerant of the two converter layouts, not model/IDE guesses.
local function sizeFrom(raw,source)
  if type(raw)=='string' then
    local size=normalized(raw)
    if size~='' then return size,source end
  elseif type(raw)=='table' then
    local size=normalized(raw.size or raw.sizeClass or raw.size_class
      or raw.vehicleSize or raw.vehicle_size or raw.classificationSize)
    if size~='' then return size,source end
    if type(raw.classification)=='table' then
      return sizeFrom(raw.classification,source..'.classification')
    elseif type(raw.classification)=='string' then
      return sizeFrom(raw.classification,source..'.classification')
    end
  end
  return nil,nil
end
function M.classify(model,desc,category,halfWidth)
  local authored=type(desc)=='table' and desc or {}
  local size,source=sizeFrom(authored.classification,'classification')
  if not size then size,source=sizeFrom(authored.referenceDimensions,'referenceDimensions') end
  if not size then size,source=sizeFrom(authored.reference_dimensions,'reference_dimensions') end
  if not size then size,source=sizeFrom(authored.size,'size') end
  if not size then size,source=sizeFrom(authored.vehicleSize,'vehicleSize') end
  local c=type(authored.classification)=='table' and authored.classification or {}
  local ref=type(authored.referenceDimensions)=='table' and authored.referenceDimensions or {}
  local cat=normalized(c.category or ref.category or authored.category or category)
  local low=cat=='off-road & special' or cat=='off road & special'
    or cat=='off-road' or cat=='special' or cat=='offroad'
  return {size=size or '',category=cat,big=size=='big',offroadSpecial=low,halfWidth=halfWidth,
    metadataMissing=not size,metadataSource='vehicle.json',sizeSource=source or 'not found'}
end

function M.width(nodes,a,b)
  local aa,bb=nodes and nodes[a],nodes and nodes[b]
  if not aa or not bb then return 0 end
  return 2*math.min(tonumber(aa.radius) or 3,tonumber(bb.radius) or 3)
end
function M.isBigRestricted(profile)
  -- Only an explicit authored BIG classification activates heavy-vehicle
  -- restrictions. Missing data must not ban every other traffic car.
  return type(profile)=='table' and profile.big==true
end
function M.allowed(profile,width,oneWay,drivability,continuation)
  if type(profile)~='table' then return true end
  local restricted=M.isBigRestricted(profile)
  -- A one-way road may be very narrow, but the actual body still has to fit.
  if profile.halfWidth and width<profile.halfWidth*2+0.30 then
    return false,'vehicle_too_wide_for_road'
  end
  -- Big vehicles may NEVER enter a graph edge below 1.0 drivability, even
  -- when one-way, off-road classified or finishing a narrow corridor.
  local drive=tonumber(drivability)
  if restricted and drive==nil then return false,'big_drivability_unknown' end
  if restricted and drive<1.0 then return false,'big_drivability_under_1_00' end
  drive=drive or 1.0
  -- Existing narrow-corridor continuation exception applies only to WIDTH.
  if restricted and not oneWay and width<5.8 and not continuation then
    return false,'big_two_way_under_5_8m'
  end
  if drive<0.80 and not profile.offroadSpecial then
    return false,'drivability_under_0_80'
  end
  return true
end
function M.allowedSegment(profile,seg)
  if M.isBigRestricted(profile) and seg.drivabilityKnown==false then
    return false,'big_drivability_unknown'
  end
  return M.allowed(profile,seg.width,seg.oneWay,seg.drivability,false)
end
-- Single-sided BeamNG adjacency needs an undirected degree count; the number
-- of raw links on a node may omit roads stored by its neighbors.
-- SR14: A graph connection can permit a physically unreasonable turn at
-- an acute/skewed road mouth. At real multi-arm junctions, prohibit a
-- *movement* exceeding 105 degrees of heading change. A 90-degree corner
-- and all ordinary degree-two road bends remain legal.
M.MAX_JUNCTION_TURN_DEGREES=105
local MAX_JUNCTION_TURN_COS=math.cos(math.rad(M.MAX_JUNCTION_TURN_DEGREES))
local cachedNodes,cachedDegrees,cachedNeighbors=nil,nil,nil
local function graphDegrees(nodes)
  if cachedNodes==nodes and cachedDegrees then return cachedDegrees end
  cachedNodes=nodes
  local neighbors={}
  for a,node in pairs(nodes) do
    if node and node.links then
      for b in pairs(node.links) do
        local an=neighbors[a] or {};neighbors[a]=an;an[b]=true
        local bn=neighbors[b] or {};neighbors[b]=bn;bn[a]=true
      end
    end
  end
  local degrees={}
  for id,row in pairs(neighbors) do
    local count=0
    for _ in pairs(row) do count=count+1 end
    degrees[id]=count
  end
  cachedDegrees=degrees
  cachedNeighbors=neighbors
  return degrees
end
function M.junctionNeighbors(nodes,id)
  graphDegrees(nodes)
  return cachedNeighbors[id]
end
local function getLink(nodes,a,b)
  local na,nb=nodes[a],nodes[b]
  local direct=na and na.links and na.links[b]
  local reverse=nb and nb.links and nb.links[a]
  if reverse and reverse.oneWay==true and (not direct or direct.oneWay~=true) then return reverse end
  return direct or reverse
end
-- Analyze the directed incoming -> outgoing movement, NOT the unsigned
-- intersection angle between centerlines. The same two roads may admit one
-- comfortable turn and prohibit the opposite, near-hairpin turn. This check
-- is GELua route-admission only: never add geometry work to the VLUA tick.
function M.turnAllowed(nodes,from,via,to)
  if from==to then return false,'immediate_road_link_backtrack',180 end
  local degrees=graphDegrees(nodes)
  if (degrees[via] or 0)<3 then return true,nil,0 end
  local a,b,c=nodes and nodes[from],nodes and nodes[via],nodes and nodes[to]
  if not a or not b or not c or not a.pos or not b.pos or not c.pos then
    return true,nil,0 -- incomplete geometry cannot justify banning a route
  end
  local ax,ay=b.pos.x-a.pos.x,b.pos.y-a.pos.y
  local bx,by=c.pos.x-b.pos.x,c.pos.y-b.pos.y
  local al=math.sqrt(ax*ax+ay*ay)
  local bl=math.sqrt(bx*bx+by*by)
  if al<1 or bl<1 then return true,nil,0 end
  local dot=math.max(-1,math.min(1,(ax*bx+ay*by)/(al*bl)))
  -- Compare the cosine, avoiding acos in the route-admission hot loop.
  if dot<MAX_JUNCTION_TURN_COS then
    return false,'sharp_junction_turn_over_105deg',math.deg(math.acos(dot))
  end
  return true,nil,nil
end

function M.narrowStart(profile,ids,allowCurrentNarrow)
  return M.isBigRestricted(profile) and type(allowCurrentNarrow)=='table' and
    ((allowCurrentNarrow.a==ids[1] and allowCurrentNarrow.b==ids[2]) or
     (allowCurrentNarrow.b==ids[1] and allowCurrentNarrow.a==ids[2]))
end

-- The narrow-road exception can continue only along the occupied corridor.
-- Its state travels with each route prefix, including during backtracking.
function M.edgeAllowed(profile,nodes,a,b,narrowContinuation,first)
  local link=getLink(nodes,a,b)
  if not link then return false,'missing_road_link' end
  local oneWay=link.oneWay==true
  local width=M.width(nodes,a,b)
  local continuation=narrowContinuation and not oneWay and width<5.8
    and (first or (graphDegrees(nodes)[a] or 0)<=2)
  local ok,reason=M.allowed(profile,width,oneWay,link.drivability,continuation)
  return ok,reason,continuation==true
end

function M.validateNodes(profile,ids,nodes,allowCurrentNarrow)
  if not ids then return false,'route_missing_graph_nodes' end
  if #ids<2 then return false,'route_too_short' end
  for i=2,#ids-1 do
    local ok,reason=M.turnAllowed(nodes,ids[i-1],ids[i],ids[i+1])
    if not ok then return false,reason end
  end
  if not profile then return true end
  local narrow=M.narrowStart(profile,ids,allowCurrentNarrow)
  for i=1,#ids-1 do
    local ok,reason,nextNarrow=M.edgeAllowed(profile,nodes,ids[i],ids[i+1],narrow,i==1)
    if not ok then return false,reason end
    narrow=nextNarrow
  end
  return true
end
function M.validatePath(profile,path,nodes,allowCurrentNarrow)
  return M.validateNodes(profile,path and path._roadNodeIds,nodes,allowCurrentNarrow)
end
-- One owner for the static map classification. The graph table is replaced
-- on level changes. Sites data is optional, not an ambient routing dependency.
local purposeNodes,purpose
function M.resetMap()
  purposeNodes,purpose=nil,nil
  cachedNodes,cachedDegrees,cachedNeighbors=nil,nil,nil
end
function M.purpose(nodes)
  if purposeNodes==nodes and purpose then return purpose end
  local spots={}
  local manager=gameplay_sites_sitesManager
  local file=manager and manager.getCurrentLevelSitesFileByName('city')
  local sites=file and jsonReadFile(file)
  for _,s in ipairs(sites and sites.parkingSpots or {}) do
    local tags=s.customFields and s.customFields.tags or {}
    local street=false
    for _,tag in ipairs(tags) do if tag=='street' then street=true;break end end
    if not street and s.pos then spots[#spots+1]={x=s.pos[1],y=s.pos[2],z=s.pos[3],amount=s.spotAmount or 1} end
  end
  purpose=roadPurpose.build(nodes,M,spots);purpose.sitesAvailable=sites~=nil;purposeNodes=nodes
  return purpose
end
-- Replace an exact inferior subsection or its committed, uniquely continuable
-- tail. Real turns into/from the branch stay legal. Keep the occupied edge and validate joins
-- and vehicle-specific restrictions before committing the substitution.
function M.simplifyAmbient(ids,nodes,profile,classification)
  local result={ids[1]};local i=2;local changed=0
  while i<=#ids do
    local ruleChosen
    for _,rule in ipairs(classification.byStart[ids[i]] or {}) do
      local bad,good=rule.detour,rule.preferred
      local last=i+#bad-1
      local matched=math.min(#bad,#ids-i+1)
      if matched==#bad or matched>=rule.tailStart then
        local same=true
        for j=2,matched do if ids[i+j-1]~=bad[j] then same=false;break end end
        if same and M.turnAllowed(nodes,result[#result],good[1],good[2]) and
          (last>=#ids or M.turnAllowed(nodes,good[#good-1],good[#good],ids[last+1])) then
          local ok=true
          for j=1,#good-1 do
            if not M.edgeAllowed(profile,nodes,good[j],good[j+1],false,false) or
              (classification.entry[good[j]] and classification.entry[good[j]][good[j+1]]) or
              (j>1 and not M.turnAllowed(nodes,good[j-1],good[j],good[j+1])) then ok=false;break end
          end
          if ok and last>=#ids then
            ok=false
            for _,to in ipairs(rule.onward) do
              if not (classification.entry[good[#good]] and classification.entry[good[#good]][to]) and
                M.edgeAllowed(profile,nodes,good[#good],to,false,false) and M.turnAllowed(nodes,good[#good-1],good[#good],to) then ok=true;break end
            end
          end
          if ok and (not ruleChosen or #bad>#ruleChosen.detour) then ruleChosen=rule end
        end
      end
    end
    if ruleChosen then
      for _,id in ipairs(ruleChosen.preferred) do result[#result+1]=id end
      i=i+#ruleChosen.detour;changed=changed+1
    else result[#result+1]=ids[i];i=i+1 end
  end
  return changed>0 and result or ids,changed
end
function M.purposeSnapshot(nodes)
  local c=M.purpose(nodes);local excluded={}
  for a,row in pairs(c.spawn) do for b,reason in pairs(row) do
    if tostring(a)<tostring(b) then excluded[#excluded+1]={a,b,reason} end
  end end
  return {rules=c.rules,parking=c.parking,spawnExcluded=excluded,sitesAvailable=c.sitesAvailable}
end

function M._installStartupTiming(C)
  C.wrap(M,'purpose','traffic.roadPolicy.purpose',false)
  C.wrap(M,'validatePath','traffic.roadPolicy.validatePath',false)
  C.wrap(M,'simplifyAmbient','traffic.roadPolicy.simplifyAmbient',false)
end
return M
