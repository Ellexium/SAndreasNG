local M={}
local catalog=require('envTraffic/catalog/catalog')
local V=require('envTraffic/physics/geRuntime').V
local allowed={['Coupes & Compacts']=true,Lowriders=true,['SUVs & Pickups']=true,
  ['Sedans & Wagons']=true,['Sports & Super']=true,Tuners=true,Vans=true}
local slots,grid,collection,revision,status={},{},nil,nil,nil
local bySpot,eligible,templates={},{},{}
local nearbyCaches={}
local CELL=100
local PLACEMENT_RADIUS,QUERY_MOVEMENT=500,50
local QUERY_RADIUS=PLACEMENT_RADIUS+QUERY_MOVEMENT
M.placementRadius=PLACEMENT_RADIUS
M.placementRadiusSq=PLACEMENT_RADIUS*PLACEMENT_RADIUS
local function cell(x) return math.floor(x/CELL) end
local function fits(s,d)
  return d.halfWidth*2<=s.width and d.frontExtent+d.rearExtent<=s.length
    and d.chassisTopExtent+.83<=s.height
end
function M.refresh()
  local rev=catalog.selectionRevision()
  if collection and rev==revision then return true end
  local source=collection or (gameplay_parking and gameplay_parking.getParkingSpots())
  if not source or not source.sorted or #source.sorted==0 then
    -- Native parking may not be initialized before the traffic UI opens.
    local manager=gameplay_sites_sitesManager
    if manager then
      local file=manager.getCurrentLevelSitesFileByName('city')
      local sites=file and manager.loadSites(file)
      source=sites and sites.parkingSpots or source
    end
  end
  if not source or not source.sorted then
    slots,grid,collection,revision,status={},{},nil,nil,'Parked cars not supported by level'
    bySpot,eligible,templates={},{},{};nearbyCaches={}
    return false
  end
  collection,revision=source,rev
  slots={};grid={};bySpot={};eligible={};templates={};status=nil;nearbyCaches={}
  local models={}
  for _,entry in ipairs(catalog.selectedEntries()) do
    if allowed[entry.category] then
      local def=catalog.resolve(entry)
      if def then models[#models+1]=def end
    end
  end
  for _,spot in ipairs(source.sorted) do
    local p,q,s=spot.pos,spot.rot,spot.scl
    local tags=spot.customFields.tags
    if p and q and s and s.x>0 and s.y>0 and s.z>0 and not tags.banned and not tags.ignoreOthers and not spot.ignoreOthers then
      local probability=spot.customFields:has('probability') and spot.customFields:get('probability') or 1
      if type(probability)~='number' then probability=1 end
      if probability>0 then
        local f=vec3(0,1,0):rotated(q)
        local len=math.sqrt(f.x*f.x+f.y*f.y)
        if len>0.001 then
          local slot={pos=V.new(p.x,p.y,p.z),forward=V.new(f.x/len,f.y/len,0),
            width=s.x,length=s.y,height=s.z,probability=probability,spot=spot}
          local compatible=false
          for _,d in ipairs(models) do
            if fits(slot,d) then
              compatible=true
              if not eligible[d.path] then
                eligible[d.path]=true
                templates[#templates+1]={def=d,slot=slot}
              end
            end
          end
          if compatible then slots[#slots+1]=slot;bySpot[spot]=slot end
        end
      end
    end
  end
  for _,slot in ipairs(slots) do
    local x,y=cell(slot.pos.x),cell(slot.pos.y)
    local row=grid[x]
    if not row then row={};grid[x]=row end
    local bucket=row[y]
    if not bucket then bucket={};row[y]=bucket end
    bucket[#bucket+1]=slot
  end
  if #slots==0 then status='No eligible assignable parking spaces' end
  if #source.sorted==0 then collection=nil end
  return true
end
function M.reset()
  slots,grid,collection,revision,status={},{},nil,nil,nil
  bySpot,eligible,templates={},{},{};nearbyCaches={}
end
function M.status() return status end
function M.pickTemplate() return templates[math.random(#templates)] end
function M.hasModels() return #templates>0 end
M.fits=fits
-- The buffered candidate list remains complete inside the movement margin.
-- Placement callers enforce the exact radius against the current focus.
function M.nearby(pos)
  local key=pos.player or 0
  local nearbyCache=nearbyCaches[key]
  if nearbyCache then
    local dx,dy,dz=nearbyCache.x-pos.x,nearbyCache.y-pos.y,nearbyCache.z-pos.z
    if dx*dx+dy*dy+dz*dz<=QUERY_MOVEMENT*QUERY_MOVEMENT then return nearbyCache.slots,nearbyCache end
  end
  local nearby,weights={},{}
  for x=cell(pos.x-QUERY_RADIUS),cell(pos.x+QUERY_RADIUS) do
    local row=grid[x]
    if row then
      for y=cell(pos.y-QUERY_RADIUS),cell(pos.y+QUERY_RADIUS) do
        local bucket=row[y]
        if bucket then
          for _,s in ipairs(bucket) do
            local dx,dy,dz=s.pos.x-pos.x,s.pos.y-pos.y,s.pos.z-pos.z
            if dx*dx+dy*dy+dz*dz<=QUERY_RADIUS*QUERY_RADIUS then
              nearby[#nearby+1]=s
              weights[s]=-math.log(math.max(1e-9,math.random()))/s.probability
            end
          end
        end
      end
    end
  end
  table.sort(nearby,function(a,b) return weights[a]<weights[b] end)
  nearbyCache={x=pos.x,y=pos.y,z=pos.z,slots=nearby,cursor=0}
  nearbyCaches[key]=nearbyCache
  return nearby,nearbyCache
end
function M.current(slot) return bySpot[slot.spot] end
function M.isEligible(path) return eligible[path]==true end
function M.isClear(slot,cars)
  if slot.spot.vehicle then return false end
  for _,car in ipairs(cars) do
    if not car.dormant then
      local p=car.state.pos
      local dx,dy,dz=p.x-slot.pos.x,p.y-slot.pos.y,p.z-slot.pos.z
      if math.abs(dz)<2 and math.abs(dx)<slot.length+2 and math.abs(dy)<slot.length+2 then
        local along=dx*slot.forward.x+dy*slot.forward.y
        local across=dx*slot.forward.y-dy*slot.forward.x
        if math.abs(along)<slot.length*.5+1 and math.abs(across)<slot.width*.5+.5 then return false end
      end
    end
  end
  return not slot.spot:hasAnyVehicles()
end
function M.placement(slot,def)
  local sign=math.random(2)==1 and -1 or 1
  local f=V.mul(slot.forward,sign)
  local p=V.add(slot.pos,V.mul(f,(def.rearExtent-def.frontExtent)*.5))
  return {pos=p,forward=f,index=2,path={{pos=p,radius=5},
    {pos=V.add(p,V.mul(f,35)),radius=5},{pos=V.add(p,V.mul(f,70)),radius=5}}}
end

function M._installStartupTiming(C)
  C.wrap(M,'refresh','traffic.parkingSlots.refresh',false)
  C.wrap(M,'fits','traffic.parkingSlots.fits',false)
  C.wrap(M,'pickTemplate','traffic.parkingSlots.pickTemplate',false)
  C.wrap(M,'nearby','traffic.parkingSlots.nearby',false)
  C.wrap(M,'placement','traffic.parkingSlots.placement',false)
  C.wrap(M,'isClear','traffic.parkingSlots.isClear',false)
end
return M
