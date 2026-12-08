-- Explicit diagnostic snapshots and incremental first-surface observations. No gameplay discovery.
local M={}
local regions=require('terra/world/regions')
local world=require('terra/world/queries')
local terrain=require('terra/terrain/index')
local entries={}
local MAX_ENTRIES,MAX_RECORDS,MAX_CELLS=4,12000,40000
local MAX_RAYS,CPU_BUDGET=100,.0005
local pending=0
local clock=os.clock
local ceil=math.ceil
function M.clear()
  for _,e in ipairs(entries) do
    if e.surface and e.surface.status=='sampling' then e.surface.status='cancelled' end
  end
  entries={};pending=0
end
local function touch(i)
  local e=table.remove(entries,i);entries[#entries+1]=e;return e
end
local function find(bounds)
  for i=#entries,1,-1 do
    if regions.contains(entries[i].index.region.bounds,bounds) then return touch(i).index end
  end
end
function M.get(bounds,generation,refresh)
  if not refresh then
    local cached=find(bounds)
    if cached then return cached,'cached' end
  end
  local region=regions.acquire(bounds,generation)
  return M.remember(regions.build(region),refresh)
end
function M.remember(index,refresh)
  local region=index.region
  local bounds=region.bounds
  for i=#entries,1,-1 do
    local existing=entries[i]
    if existing.index==index then return touch(i).index,'cached' end
    if refresh and regions.overlaps(bounds,existing.index.region.bounds) then
      local e=table.remove(entries,i)
      if e.surface and e.surface.status=='sampling' then e.surface.status='cancelled';pending=pending-1 end
    end
  end
  -- Do not retain partial or unbounded acquisitions. Existing overlapping snapshots were invalidated.
  if region.status~='observed' or #region.records>MAX_RECORDS or bounds.maxx-bounds.minx>1000 or bounds.maxy-bounds.miny>1000 or bounds.maxz-bounds.minz>1000 then return index,'uncached' end
  if #entries==MAX_ENTRIES then
    local e=table.remove(entries,1)
    if e.surface and e.surface.status=='sampling' then e.surface.status='cancelled';pending=pending-1 end
  end
  entries[#entries+1]={index=index};return index,'acquired'
end
function M.surface(index)
  for _,e in ipairs(entries) do if e.index==index then return e.surface end end
end
function M.start(index,spacing)
  for _,e in ipairs(entries) do
    if e.index==index then
      if e.surface and e.surface.spacing==spacing and (e.surface.status=='sampling' or e.surface.status=='complete') then return e.surface end
      local b=index.region.bounds
      local nx,ny=ceil((b.maxx-b.minx)/spacing),ceil((b.maxy-b.miny)/spacing)
      if nx*ny>MAX_CELLS then return nil,'sample_limit' end
      if nx==0 or ny==0 or b.maxz==b.minz then return nil,'invalid_volume' end
      if not world.hasStaticRays() then return nil,'static_rays_unavailable' end
      if e.surface and e.surface.status=='sampling' then e.surface.status='cancelled';pending=pending-1 end
      local s={status='sampling',worldGeneration=index.region.worldGeneration,bounds=b,spacing=spacing,nx=nx,ny=ny,
        dx=(b.maxx-b.minx)/nx,dy=(b.maxy-b.miny)/ny,done=0,total=nx*ny,heights={},terrain={},hits=0,cpuMs=0}
      e.surface=s;pending=pending+1;return s
    end
  end
  return nil,'index_not_cached'
end
function M.update()
  if pending==0 then return end
  local begin=clock();local count=0
  for _,e in ipairs(entries) do
    local s=e.surface
    if s and s.status=='sampling' then
      local t=clock();local b=s.bounds
      if not world.hasStaticRays() then s.status='unavailable';pending=pending-1
      else
        while s.done<s.total do
          local i=s.done
          local x=b.minx+(i%s.nx+.5)*s.dx
          local y=b.miny+(math.floor(i/s.nx)+.5)*s.dy
          local d=world.castStaticRay(x,y,b.maxz,0,0,-1,b.maxz-b.minz)
          s.done=i+1;s.heights[i+1]=d and b.maxz-d or false
          s.terrain[i+1]=terrain.heightAt(x,y) or false
          if d then s.hits=s.hits+1 end
          count=count+1
          if count>=MAX_RAYS or (count%8==0 and clock()-begin>=CPU_BUDGET) then break end
        end
        if s.done==s.total then s.status='complete';pending=pending-1 end
      end
      s.cpuMs=s.cpuMs+(clock()-t)*1000
      if count>=MAX_RAYS or clock()-begin>=CPU_BUDGET then break end
    end
  end
end
function M.stats()
  local records,cells=0,0
  for _,e in ipairs(entries) do
    records=records+#e.index.region.records
    if e.surface then cells=cells+e.surface.done end
  end
  return {entries=#entries,records=records,sampledCells=cells,pending=pending,maxEntries=MAX_ENTRIES,maxRaysPerUpdate=MAX_RAYS,softBudgetMs=CPU_BUDGET*1000}
end
return M
