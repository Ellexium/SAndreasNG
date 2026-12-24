-- Per-GELua native engine carriers. Selection is routing only, never ownership.
-- Cars with supported vehicle.json audio get one pre-spawned native host each.
local M={}
local native=require('envTraffic/audio/nativeCarrierTest')
local profiler=require('envTraffic/diagnostics/profiler')
local carriers={}
local order={}
local selectedId=nil
local enabled=true
local TAG='EnvTraffic.GELuaAudio'
local function selectedCarrier()
  local entry=carriers[selectedId]
  return entry and entry.audio
end
local function callSelected(method,...)
  local audio=selectedCarrier()
  if not audio then return false,'select a GELua car with native audio' end
  return audio[method](...)
end
local function prepare(entry)
  entry.audio.setEnabled(enabled)
  local ok,why=entry.audio.prepareAtSpawn(entry.rig.getActiveVehicleDefinition(),entry.rig.getSoundPosition())
  if ok then entry.error=nil else entry.error=why end
  if not ok then log('E',TAG,'GELua '..entry.id..' native audio carrier failed: '..tostring(why)) end
  return ok,why
end
function M.attach(id,rig)
  id=tonumber(id)
  if not id or not rig or type(rig.getAudioState)~='function' then
    return false,'GELua audio requires a valid car instance and ID'
  end
  if carriers[id] then return false,'duplicate GELua audio ID '..id end
  local entry={id=id,rig=rig,audio=native.new(id)}
  carriers[id]=entry
  order[#order+1]=id
  return prepare(entry)
end
function M.detach(id)
  id=tonumber(id)
  local entry=carriers[id]
  if not entry then return false end
  entry.audio.destroy()
  carriers[id]=nil
  for i=#order,1,-1 do if order[i]==id then table.remove(order,i);break end end
  if selectedId==id then selectedId=nil end
  return true
end
function M.reconcile(registry)
  registry.each(function(e)
    if e.kind=='car' and not e.audioCarrierDisabled and not carriers[e.id] then M.attach(e.id,e.instance) end
  end)
end
function M.carrierId(id)
  local entry=carriers[id]
  return entry and entry.audio.carrierId()
end
function M.select(id)
  id=tonumber(id)
  selectedId=id and carriers[id] and id
  return selectedId
end
function M.recoverLostCarriers()
  local recovered=0
  for i=1,#order do
    local entry=carriers[order[i]]
    if entry.audio.recoverLostCarrier(entry.rig.getSoundPosition) then
      entry.error=nil
      recovered=recovered+1
    end
  end
  return recovered
end
function M.update(dt,activeRegistry)
  local tp=profiler.begin(false)
  for i=1,#order do
    local entry=carriers[order[i]]
    if entry and (not activeRegistry or activeRegistry.get(entry.id)) then entry.audio.update(dt,entry.rig.getAudioState) end
  end
  profiler.finish('audio.gelua.nativeCarriers',tp,nil,#order)
end
function M.updatePresentation(dt,activeRegistry)
  local tp=profiler.begin(false)
  for i=1,#order do
    local entry=carriers[order[i]]
    if entry and (not activeRegistry or activeRegistry.get(entry.id)) then entry.audio.updatePresentation(dt,entry.rig.getAudioRenderPosition) end
  end
  profiler.finish('audio.gelua.carrierTransforms',tp,nil,#order)
end
function M.receiveDebug(...)
  for i=1,#order do
    local entry=carriers[order[i]]
    if entry then entry.audio.receiveDebug(...) end
  end
end
function M.setEnabled(value)
  enabled=value==true
  for i=1,#order do
    local entry=carriers[order[i]]
    if entry then
      entry.audio.setEnabled(enabled)
      if enabled then prepare(entry) end
    end
  end
  return enabled
end
function M.setSweep(v) return callSelected('setSweep',v) end
function M.setMode(v) return callSelected('setMode',v) end
function M.setSoundPreset(v)
  local entry=carriers[selectedId]
  if not entry then return false,'select a GELua car' end
  local ok,why=entry.audio.setSoundPreset(v)
  if not ok then return false,why end
  -- Audition is an explicit sound change, unlike selecting another vehicle.
  -- Rebuild only this car's voice immediately, never in a per-frame update.
  if not entry.audio.hasActiveCarrier() then return entry.audio.spawnSelectedPreset(entry.rig.getSoundPosition()) end
  return true
end
function M.setTracking(v) return callSelected('setTracking',v) end
function M.reset()
  local entry=carriers[selectedId]
  if not entry then return false,'select a GELua car' end
  entry.audio.reset()
  return prepare(entry)
end
function M.snapshot()
  local entry=carriers[selectedId]
  local snap=entry and entry.audio.snapshot() or native.snapshot()
  local voices={}
  local live=0
  for i=1,#order do
    local e=carriers[order[i]]
    if e then
      local s=e.audio.snapshot()
      if s.active then live=live+1 end
      voices[#voices+1]={geluaId=e.id,carrierId=s.carrierId,lostCarrierId=s.lostCarrierId,preset=s.preset,
        active=s.active,error=e.error or s.lastError,soundSource=s.soundSource,
        rpm=s.rpm,commands=s.commands,moves=s.moves,health=s.health}
    end
  end
  snap.enabled=enabled
  snap.carrierCount=live
  snap.poolCapacity=#order
  snap.voices=voices
  snap.selectedGeluaId=selectedId
  snap.multiVehicle=true
  return snap
end
function M.destroy()
  for i=#order,1,-1 do M.detach(order[i]) end
end
return M
