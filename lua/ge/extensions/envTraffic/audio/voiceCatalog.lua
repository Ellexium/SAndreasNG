-- V184: fixed native audio host definitions are DISCOVERED from converter-owned
-- /EnvTraffic_Vehicles/<model>/vehicle.json -> audio.pool metadata.
-- Absolutely no GTA model lookup, engine-family classification, or fallbacks
-- are authored in GELua.  Configuration is built once, not during hot scans.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local MAX_TYPES=20 -- upper safety ceiling, NOT a vehicle-to-sound mapping
local function valid(key)
  return type(key)=='string' and #key>0 and #key<=64 and key:match('^[a-z][a-z0-9_]*$')~=nil
end
local function goodPool(def)
  local a=def and def.audio
  local p=a and a.pool
  return a and a.mode=='combustion' and type(p)=='table' and p.enabled==true and valid(p.preferredVoice) and p
end
-- Called once for a descriptor on first use, including catalog-refreshed
-- descriptors while the sound roster is prewarmed. No per-frame string logic.
function M.policyFor(def,index)
  if not def then return nil end
  if def.audioPolicy~=nil then return def.audioPolicy end
  local p=goodPool(def)
  if not p then def.audioPolicy=false;return nil end
  local voices={}
  local seen={}
  local function take(key)
    local i=index[key]
    if i and not seen[i] then
      voices[#voices+1]=i
      seen[i]=true
    end
  end
  take(p.preferredVoice)
  for _,key in ipairs(type(p.fallbackVoices)=='table' and p.fallbackVoices or {}) do
    if valid(key) then take(key) end
  end
  if #voices==0 then def.audioPolicy=false;return nil end
  def.audioPolicy={voices=voices,priority=math.max(0,math.min(100,tonumber(p.priority) or 50)),
    major=p.major,subpool=p.subpool,preferred=p.preferredVoice}
  return def.audioPolicy
end

-- Returns an immutable build product; attaches a compact indexed policy to
-- each catalog definition after validating the complete voice roster.
function M.build()
  local entries=catalog.selectedEntries()
  local raw={}
  local weights={}
  local errors={}
  local described=0
  for _,entry in ipairs(entries) do
    local def=catalog.resolve(entry)
    if def then
      def.audioPolicy=nil
      local p=goodPool(def)
      if p then
        described=described+1
        local preferred=p.preferredVoice
        weights[preferred]=(weights[preferred] or 0)+3
        local allowed={preferred}
        local used={[preferred]=true}
        for _,voice in ipairs(type(p.fallbackVoices)=='table' and p.fallbackVoices or {}) do
          if valid(voice) and not used[voice] then
            allowed[#allowed+1]=voice
            used[voice]=true
            weights[voice]=(weights[voice] or 0)+0.25
          end
        end
        raw[#raw+1]={def=def,pool=p,allowed=allowed}
      elseif type(def.audio)=='table' and type(def.audio.pool)=='table' and def.audio.pool.enabled==true then
        errors[#errors+1]='Invalid converter audio.pool: '..tostring(def.model)
      end
    end
  end
  local keys={}
  for k in pairs(weights) do keys[#keys+1]=k end
  -- Prewarm the most frequently requested types first; stable ties by ID.
  table.sort(keys,function(a,b)
    if weights[a]~=weights[b] then return weights[a]>weights[b] end
    return a<b
  end)
  if #keys>MAX_TYPES then
    errors[#errors+1]='Metadata requests '..#keys..' types; safety maximum '..MAX_TYPES..'; excess types remain unavailable'
    for i=#keys,MAX_TYPES+1,-1 do keys[i]=nil end
  end
  local index={}
  for i,k in ipairs(keys) do index[k]=i end
  for _,row in ipairs(raw) do
    local voices={}
    for _,k in ipairs(row.allowed) do
      if index[k] then voices[#voices+1]=index[k] end
    end
    if #voices>0 then
      row.def.audioPolicy={voices=voices,priority=math.max(0,math.min(100,tonumber(row.pool.priority) or 50)),
        major=row.pool.major,subpool=row.pool.subpool,preferred=row.pool.preferredVoice}
    else
      row.def.audioPolicy=false
    end
  end
  return {keys=keys,index=index,errors=errors,modelCount=described,discovered=#entries}
end
function M.configPath(key)
  if not valid(key) then return nil end
  return 'vehicles/envtrafficaudio/'..key..'.pc'
end

function M._installStartupTiming(C)
  C.wrap(M,'build','audio.voiceCatalog.build',false)
end
return M
