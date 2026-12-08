-- GE owns verified wheel-footprint ground observations; VLua consumes their heights.
-- Revisions reject queued evidence from an earlier recycled traffic body.
local M={}
M.groundPeriod=0.10
M.worldPeriod=0.10
M.groundStale=0.35
M.ground={id=1,center=4,normal=5,wheels=8,body=20,epoch=21,serial=22,sourceAge=23}
M.world={id=1,hits=2,epoch=3,serial=4}
M.worldHitFields=11

function M.stampPayload(row,epoch,serial,sourceAge)
  -- Ground geometry text is cached across stationary samples; append changing
  -- metadata only when a row is sent, without invalidating its geometry cache.
  return row:sub(1,-2)..','..epoch..','..serial..','..string.format('%.7g',sourceAge)..'}'
end

function M.admitGround(job,row)
  local ix=M.ground
  if row[ix.epoch]~=job.populationEpoch or
     row[ix.serial]<=(job.groundEvidenceSerial or 0) then return false end
  local age=row[ix.sourceAge]
  if type(age)~='number' or age<0 or age~=age or age==math.huge then return false end
  job.groundEvidenceSerial=row[ix.serial]
  job.groundEvidenceAge=age
  return true
end

function M.admitWorld(job,row)
  local ix=M.world
  if row[ix.epoch]~=job.populationEpoch or
     row[ix.serial]<=(job.worldEvidenceSerial or 0) then return false end
  local hits=row[ix.hits]
  if type(hits)~='table' or #hits>8 then return false end
  for i=1,#hits do
    local hit=hits[i]
    if type(hit)~='table' or #hit~=M.worldHitFields then return false end
    for k=1,M.worldHitFields do
      local n=hit[k]
      if type(n)~='number' or n~=n or n==math.huge or n==-math.huge then return false end
    end
  end
  job.worldEvidenceSerial=row[ix.serial]
  return true
end
return M
