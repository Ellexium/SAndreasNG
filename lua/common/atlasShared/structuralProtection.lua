-- Authored occupant simulation ownership, shared by native force receivers.
local M={}
local auxiliary,sourceNodes,sourceBeams
function M.isOccupantGroup(g)
  return type(g)=='string' and g:lower():sub(1,9)=='ocpattach'
end
function M.classify(nodes,beams)
  local protected={}
  for cid,n in pairs(nodes) do
    if (n.partOrigin or ''):lower():find('occupant',1,true) or
      (n.partPath or ''):lower():find('occupant',1,true) then protected[cid]=true end
  end
  for _,b in pairs(beams) do
    local g=b.breakGroup
    local occupant=M.isOccupantGroup(g)
    if type(g)=='table' then
      for _,name in pairs(g) do if M.isOccupantGroup(name) then occupant=true;break end end
    end
    if occupant then
      for _,cid in ipairs({b.id1,b.id2}) do
        local n=nodes[cid]
        if n and (n.name or ''):lower():sub(1,3)=='ocp' then protected[cid]=true end
      end
    end
  end
  return protected
end
function M.prepare()
  local nodes,beams=v.data.nodes,v.data.beams
  if sourceNodes~=nodes or sourceBeams~=beams then
    auxiliary=M.classify(nodes,beams)
    sourceNodes,sourceBeams=nodes,beams
  end
end
function M.get()
  if not auxiliary then M.prepare() end
  return auxiliary
end
function M.reset() auxiliary,sourceNodes,sourceBeams=nil,nil,nil end
return M
