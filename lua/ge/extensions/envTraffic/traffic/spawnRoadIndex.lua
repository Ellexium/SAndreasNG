-- Shared, read-only population road indexing. Once per map load in GELua.
-- A BeamNG link can be stored at either node, independent of oneWay.
-- The spawner and road-width viewer must classify the same unique edges.
local M={}
local roadPolicy=require("envTraffic/traffic/roadPolicy")
-- A long navigation edge is one real graph edge, but has several virtual
-- spawn spans. The graph itself is never split or modified.
M.MAX_SPAWN_SPAN_M=80
function M.spanCount(length)
  return math.max(1,math.ceil((tonumber(length) or 0)/M.MAX_SPAWN_SPAN_M))
end
function M.key(a,b)
  local x,y=tostring(a),tostring(b)
  if x<y then return x..'\0'..y end
  return y..'\0'..x
end
local function classify(a,b,link,reverse)
  local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
  local len=math.sqrt(dx*dx+dy*dy)
  if len<=0.001 or len>=1000000 then return nil end
  local width=math.min(tonumber(a.radius) or 3,tonumber(b.radius) or 3)*2
  local rawDrive=tonumber(link.drivability)
  local drive=rawDrive or 1
  local reason
  if link.private or (reverse and reverse.private) then reason='private'
  elseif drive<0 then reason='drivability'
  elseif width<2.4 then reason='width'
  elseif len<7 then reason='length' end
  return {length=len,width=width,drivability=drive,drivabilityKnown=rawDrive~=nil,
    oneWay=(link.oneWay==true or (reverse and reverse.oneWay==true)) or false,
    eligible=reason==nil,rejection=reason,
    oneSided=reverse==nil}
end
-- Callback: (canonical aId, bId, aNode, bNode, link, metadata).
-- Canonical orientation also makes one-way interpretation independent of
-- arbitrary pairs() iteration order, while explicit one-way link wins.
function M.each(nodes,visit)
  local seen={}
  local purpose=roadPolicy.purpose(nodes)
  for id,node in pairs(nodes or {}) do
    if node and node.pos and node.links then
      for other,entry in pairs(node.links) do
        local peer=nodes[other]
        if peer and peer.pos and type(entry)=='table' and tostring(id)~=tostring(other) then
          local key=M.key(id,other)
          if not seen[key] then
            seen[key]=true
            local aId,bId=id,other
            if tostring(aId)>tostring(bId) then aId,bId=bId,aId end
            local a,b=nodes[aId],nodes[bId]
            local direct=a.links and a.links[bId]
            local reverse=b.links and b.links[aId]
            -- Either side can be the only stored record. Always select the
            -- explicitly directed record first for inNode/outNode metadata.
            local link=direct
            if type(reverse)=='table' and (type(link)~='table' or
                (reverse.oneWay==true and link.oneWay~=true)) then link=reverse end
            if type(link)=='table' then
              local otherLink=link==direct and reverse or direct
              local meta=classify(a,b,link,otherLink)
              if meta then
                local reason=purpose.spawn[aId] and purpose.spawn[aId][bId]
                if meta.eligible and reason then meta.eligible=false;meta.rejection=reason end
                meta.key=key
                meta.oneSided=not (type(direct)=='table' and type(reverse)=='table')
                visit(aId,bId,a,b,link,meta)
              end
            end
          end
        end
      end
    end
  end
end
return M
