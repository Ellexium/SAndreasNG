local M={}
local structure=require("atlasShared/structuralProtection")
local auxiliary,groups,protected,stats
function M.reset()
  stats={detachedGroups=0,protectedIslands=0,protectedGroups=stats and stats.protectedGroups or 0}
end
function M.unload()
  auxiliary,groups,protected,stats=nil,nil,nil,nil
  M.reset()
end
function M.prepare()
  if auxiliary and auxiliary~=structure.get() then M.unload() end
end
M.reset()
function M.status() return stats end
local function names(g)
  return type(g)=='table' and g or {g}
end
local function build()
  auxiliary,groups,protected=structure.get(),{},{}
  local nodes=v.data.nodes
  local shared={}
  local function collect(raw,unsafe,candidate)
    local list={}
    for _,g in pairs(names(raw)) do
      if type(g)=='string' then
        list[#list+1]=g
        if candidate then groups[g]=true end
        if unsafe or structure.isOccupantGroup(g) then protected[g]=true end
      end
    end
    if #list>1 then shared[#shared+1]=list end
  end
  for _,b in pairs(v.data.beams) do
    collect(b.breakGroup,auxiliary[b.id1] or auxiliary[b.id2],true)
  end
  for cid,n in pairs(nodes) do
    collect(n.breakGroup,auxiliary[cid],n.couplerTag~=nil or n.tag~=nil)
  end
  -- Native break callbacks can propagate through shared breakgroups. Preserve
  -- every group connected to an occupant group, not unrelated shared groups.
  local changed=true
  while changed do
    changed=false
    for _,list in ipairs(shared) do
      local unsafe=false
      for _,g in ipairs(list) do if protected[g] then unsafe=true;break end end
      if unsafe then
        for _,g in ipairs(list) do if not protected[g] then protected[g]=true;changed=true end end
      end
    end
  end
  for g in pairs(groups) do if protected[g] then stats.protectedGroups=stats.protectedGroups+1 end end
end
function M.isDebris(group)
  local classified=structure.get()
  for _,cid in ipairs(group.nodes) do
    if classified[cid] then stats.protectedIslands=stats.protectedIslands+1;return false end
  end
  return true
end
function M.detach()
  if not auxiliary then build() end
  local count=0
  for g in pairs(groups) do
    if not protected[g] then beamstate.breakBreakGroup(g);count=count+1 end
  end
  stats.detachedGroups=stats.detachedGroups+count
  return count
end
return M
