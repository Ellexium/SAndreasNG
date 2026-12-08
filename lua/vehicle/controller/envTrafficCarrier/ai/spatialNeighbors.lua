-- Reusable broad phase for live AI peers. Chassis SAT uses its own x-axis sweep.
local M={}
local floor=math.floor
local trafficJunction=require('controller/envTrafficCarrier/ai/junctionConflict')
local narrowRoadPass=require('envTraffic/ai/narrowRoadPass')
local trafficRecorder=require('controller/envTrafficCarrier/diagnostics/trafficRecorder')
local clock=0
local CELL=180
local BUCKETS=2048
local heads={}
local headGeneration={}
local generation=0
local function slot(x,y)
  return ((x*73856093+y*19349663)%BUCKETS)+1
end

function M.rebuild(jobs,now)
  trafficJunction.setClock(now)
  clock=now
  generation=generation+1
  for i=1,#jobs do
    local j=jobs[i]
    if not j.paused and j.state and j.state.pos and j.car then
      local p=j.state.pos
      local x,y=floor(p.x/CELL),floor(p.y/CELL)
      local h=slot(x,y)
      j._spatialX=x;j._spatialY=y;j._spatialIndex=i
      j._spatialNext=headGeneration[h]==generation and heads[h]
      heads[h]=j;headGeneration[h]=generation
    end
  end
end

local function orderedAdd(out,count,job)
  local i=count+1
  while i>1 and out[i-1]._neighborOrder>job._spatialIndex do
    out[i]=out[i-1]
    i=i-1
  end
  out[i]=job.car
  -- The car is the AI-facing object, not the job. Its order is stable for this tick.
  job.car._neighborOrder=job._spatialIndex
  return count+1
end

local function collectNearby(job,out,broad)
  local p=job.state.pos
  local cx,cy=floor(p.x/CELL),floor(p.y/CELL)
  local count,broadCount,checks,ignored=0,0,0,0
  for x=cx-1,cx+1 do
    for y=cy-1,cy+1 do
      local h=slot(x,y)
      local other=headGeneration[h]==generation and heads[h]
      while other do
        if other~=job and other._spatialX==x and other._spatialY==y then
          checks=checks+1
          local q=other.state.pos
          local dx,dy=q.x-p.x,q.y-p.y
          local d2=dx*dx+dy*dy
          if math.abs(q.z-p.z)<4.5 then
            if d2<=4225 and narrowRoadPass.workerIgnore(job,other,clock) then
              ignored=ignored+1
              local a=job.agent
              if a._diagCapture then trafficRecorder.prediction(other.car,'narrow_road_pair_excluded') end
              if a._predictionThreatId==other.id or a._predictionFollowId==other.id then a._predictionDesiredSpeed=nil end
              if a._recovery and a._recovery.blocker==other.id then a._recovery=nil end
            else
              if d2<=4225 then count=orderedAdd(out,count,other) end
              if broad and d2<=30625 then broadCount=orderedAdd(broad,broadCount,other) end
            end
          end
        end
        other=other._spatialNext
      end
    end
  end
  if ignored~=(job._narrowIgnoredCount or 0) then
    job.agent._predictionDesiredSpeed=nil
    job._narrowIgnoredCount=ignored
  end
  return count,broadCount,checks
end

function M.collect(job)
  local out=job.liveNeighbors
  if not out then out={};job.liveNeighbors=out end
  local junctionActive=trafficJunction.needsPeers(job.agent,job.car)
  local broad=junctionActive and job.junctionNeighbors
  if junctionActive and not broad then broad={};job.junctionNeighbors=broad end
  local count,broadCount,checks=collectNearby(job,out,broad)
  local external=job.neighbors
  if external then
    for i=1,#external do
      local o=external[i]
      if o.isPlayerProxy and o.state and o.state.pos and job.state and job.state.pos then
        local p,q=job.state.pos,o.state.pos
        local dz=math.abs(p.z-q.z)
        local clearance=(job.car and job.car.halfHeight or 1.2)+(o.halfHeight or 1.2)+0.65
        local dx,dy=q.x-p.x,q.y-p.y
        if dz<=clearance and dx*dx+dy*dy<=4225 then
          count=count+1;out[count]=o
          if broad then broadCount=broadCount+1;broad[broadCount]=o end
        end
      end
    end
  end
  for i=count+1,#out do out[i]=nil end
  if broad then
    for i=broadCount+1,#broad do broad[i]=nil end
    job.car._junctionPeers=broad
  else
    job.car._junctionPeers=nil
  end
  return out,checks
end

return M
