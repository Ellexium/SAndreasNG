-- Collision damage authorization and bounded worker->GE contact packets.
-- This code does not affect the native pair solver.
local M={}
local policy=require('controller/envTrafficCarrier/physics/interactionPolicy')
local impacts={}
local sounds={}
local LIMIT=64
local SOUND_LIMIT=48
local freeImpacts={}
local freeSounds={}
local encoded={}
for i=1,LIMIT do freeImpacts[i]={} end
for i=1,SOUND_LIMIT do freeSounds[i]={} end
local function impactAt(slot,job,cx,cy,cz,ix,iy,iz,speed,source)
  local row=impacts[slot]
  if not row then
    local n=#freeImpacts
    row=freeImpacts[n]
    freeImpacts[n]=nil
    impacts[slot]=row
  end
  row[1],row[2],row[3],row[4],row[5]=job.id,job.populationEpoch or 0,cx,cy,cz
  row[6],row[7],row[8],row[9],row[10]=ix,iy,iz,speed,source
end
M.reset=policy.reset
M.lockRollRecovery=policy.lockRollRecovery
M.rollRecoveryMode=policy.rollRecoveryMode
M.expire=policy.expire
M.pairAllowed=policy.pairAllowed
M.classifyPair=policy.classifyPair
function M.record(job,cx,cy,cz,ix,iy,iz,speed,external,now,gunContact)
  if not job or speed<0.5 then return end
  local magnitude=math.sqrt(ix*ix+iy*iy+iz*iz)
  if magnitude<10 or magnitude~=magnitude then return end
  if not (cx==cx and cy==cy and cz==cz and ix==ix and iy==iy and iz==iz and
      math.abs(cx)<1e7 and math.abs(cy)<1e7 and math.abs(cz)<1e7 and
      math.abs(ix)<1e7 and math.abs(iy)<1e7 and math.abs(iz)<1e7) then return end
  local slot=#impacts+1
  if external then policy.arm(job,now) end
  if slot>LIMIT then
    if not external then return end
    -- Preserve a real player/BeamNG contact even in a crowded traffic pileup.
    for i,row in ipairs(impacts) do
      if row[10]~=1 and row[10]~=3 then slot=i;break end
    end
    if slot>LIMIT then return end
  end
  -- Source 3 authorizes interaction without ordinary collision damage.
  impactAt(slot,job,cx,cy,cz,ix,iy,iz,speed,gunContact and 3 or external and 1 or 0)
end
function M.recordWorld(job,cx,cy,cz,ix,iy,iz,speed)
  if not job or not job.playerInteracted or speed<1.4 or #impacts>=LIMIT then return end
  local magnitude=math.sqrt(ix*ix+iy*iy+iz*iz)
  if magnitude<10 or magnitude~=magnitude then return end
  if not (cx==cx and cy==cy and cz==cz and ix==ix and iy==iy and iz==iz and
      math.abs(cx)<1e7 and math.abs(cy)<1e7 and math.abs(cz)<1e7 and
      math.abs(ix)<1e7 and math.abs(iy)<1e7 and math.abs(iz)<1e7) then return end
  impactAt(#impacts+1,job,cx,cy,cz,ix,iy,iz,speed,2)
end
function M.recordSound(job,x,y,z,impulseNs,speed,now,kind,peer,directExternal)
  if not job or not job.id or not (type(impulseNs)=='number' and type(speed)=='number')
      or impulseNs<8 or speed<0.12 then return end
  if not (type(x)=='number' and type(y)=='number' and type(z)=='number' and
      x==x and y==y and z==z and impulseNs==impulseNs and speed==speed and
      math.abs(x)<1e7 and math.abs(y)<1e7 and math.abs(z)<1e7 and
      impulseNs<1e7 and speed<1e5) then return end
  local epoch=job.populationEpoch or 0
  kind=(kind==1 or kind=='underside') and 1 or 0
  local peerId=peer and peer.id or 0
  local peerEpoch=peer and (peer.populationEpoch or 0) or 0
  local direct=directExternal==true and 1 or 0
  now=tonumber(now) or 0
  local epochKey=kind==1 and '_undersideSoundEpoch' or '_collisionSoundEpoch'
  local timeKey=kind==1 and '_undersideSoundAt' or '_collisionSoundAt'
  for i=1,#sounds do
    local row=sounds[i]
    if row[1]==job.id and row[8]==kind and row[9]==peerId and row[10]==peerEpoch and row[11]==direct then
      if impulseNs>row[6] then
        row[3],row[4],row[5],row[6],row[7]=x,y,z,impulseNs,speed
      end
      return
    end
  end
  if job[epochKey]==epoch and now-(job[timeKey] or -1e9)<0.08 then return end
  if #sounds>=SOUND_LIMIT then return end
  local n=#freeSounds
  local row=freeSounds[n]
  freeSounds[n]=nil
  row[1],row[2],row[3],row[4],row[5],row[6]=job.id,epoch,x,y,z,impulseNs
  row[7],row[8],row[9],row[10],row[11]=speed,kind,peerId,peerEpoch,direct
  sounds[#sounds+1]=row
  job[epochKey]=epoch
  job[timeKey]=now
end
function M.report(obj,vehicleId)
  if #impacts==0 and #sounds==0 then return end
  if obj and obj.queueGameEngineLua then
    for i,row in ipairs(impacts) do
      encoded[i]=string.format('{%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d}',
        row[1],row[2],row[3],row[4],row[5],row[6],row[7],row[8],row[9],row[10])
    end
    local damage=table.concat(encoded,',')
    for i=#encoded,1,-1 do encoded[i]=nil end
    for i,row in ipairs(sounds) do
      encoded[i]=string.format('{%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d,%d,%d}',
        row[1],row[2],row[3],row[4],row[5],row[6],row[7],row[8],row[9],row[10],row[11])
    end
    obj:queueGameEngineLua(string.format(
      'if envTraffic and envTraffic._vluaAmbientDamageContacts then envTraffic._vluaAmbientDamageContacts(%d,{%s},{%s}) end',
      vehicleId,damage,table.concat(encoded,',')))
  end
  M.clear()
end
function M.clear()
  for i=#impacts,1,-1 do
    freeImpacts[#freeImpacts+1]=impacts[i]
    impacts[i]=nil
  end
  for i=#sounds,1,-1 do
    freeSounds[#freeSounds+1]=sounds[i]
    sounds[i]=nil
  end
  for i=#encoded,1,-1 do encoded[i]=nil end
end
return M
