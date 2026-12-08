-- Per-material terrain sound profiles, separate from pavement squeal and collision audio.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='terrain_audio.json'
-- Source: 0 off, 1 dirt/grass/dust, 2 mud, 3 sand.
local sources={
  [1]=0,[2]=1,[3]=1,[4]=3,[5]=1,[6]=2,[7]=1,[8]=0,[9]=0,
}
local fields={
  enabled={'bool',true},rollingEnabled={'bool',true},slipEnabled={'bool',true},scrapeEnabled={'bool',true},
  masterGain={'num',1,0,4},referenceDistance={'num',4,0.25,100},maxDistance={'num',125,1,1000},
  scrapeGain={'num',0.8,0,4},
}
local profileDefaults={
  source=1,rollingEnabled=true,slipEnabled=true,
  rollingGain=.55,slipGain=.85,
  rollingStartMps=1,rollingFullMps=22,
  slipStartMps=1,slipFullMps=13,
  rollingPitchLow=.88,rollingPitchHigh=1.15,
  slipPitchLow=.88,slipPitchHigh=1.20,
  fadeIn=.13,fadeOut=.28,
}
local profileSpecs={
  source={'choice',0,3},rollingEnabled={'bool'},slipEnabled={'bool'},
  rollingGain={'num',0,4},slipGain={'num',0,4},
  rollingStartMps={'num',0,70},rollingFullMps={'num',0.1,150},
  slipStartMps={'num',0,70},slipFullMps={'num',0.1,150},
  rollingPitchLow={'num',.25,3},rollingPitchHigh={'num',.25,3},
  slipPitchLow={'num',.25,3},slipPitchHigh={'num',.25,3},
  fadeIn={'num',.01,5},fadeOut={'num',.01,5},
}
local state,loaded,dirty,saveAt,clock,lastError={},false,false,0,0,nil
local function valid(spec,value)
  if spec[1]=='bool' then return type(value)=='boolean' and value or (value==false and false or nil) end
  if type(value)~='number' or value~=value or value==math.huge or value==-math.huge then return nil end
  if spec[1]=='choice' and value%1~=0 then return nil end
  return math.max(spec[2],math.min(spec[3],value))
end
local function init()
  for key,spec in pairs(fields) do state[key]=spec[2] end
  state.profiles={}
  for id=1,9 do
    local row={}
    for key,value in pairs(profileDefaults) do row[key]=value end
    row.source=sources[id]
    state.profiles[id]=row
  end
end
function M.get()
  if loaded then return state end
  loaded=true;init()
  local saved=storage.readSetting(FILE)
  if type(saved)=='table' then
    for key,spec in pairs(fields) do
      local v=valid(spec,saved[key]);if v~=nil then state[key]=v end
    end
    if type(saved.profiles)=='table' then
      for id=1,9 do
        local old=saved.profiles[tostring(id)] or saved.profiles[id]
        if type(old)=='table' then
          for key,spec in pairs(profileSpecs) do
            local v=valid(spec,old[key]);if v~=nil then state.profiles[id][key]=v end
          end
        end
      end
    end
  end
  return state
end
function M.snapshot()
  M.get()
  local out={}
  for key in pairs(fields) do out[key]=state[key] end
  out.profiles={}
  for id=1,9 do
    local row={}
    for key,value in pairs(state.profiles[id]) do row[key]=value end
    out.profiles[id]=row
  end
  out.savePending=dirty;out.saveError=lastError
  return out
end
function M.set(id,key,value)
  M.get()
  local spec,slot
  if id==0 then spec=fields[key];slot=state
  elseif type(id)=='number' and id>=1 and id<=9 and id%1==0 then
    spec=profileSpecs[key];slot=state.profiles[id]
  end
  if not spec then return false,'Invalid terrain sound control' end
  local v=valid(spec,value)
  if v==nil then return false,'Invalid terrain sound value' end
  if slot[key]==v then return true end
  slot[key]=v;dirty=true;saveAt=clock+.4
  return true
end
function M.flush()
  if not dirty then return true end
  local data={profiles={}}
  for key in pairs(fields) do data[key]=state[key] end
  for id=1,9 do data.profiles[tostring(id)]=state.profiles[id] end
  local ok,err=storage.writeSetting(FILE,data)
  if not ok then lastError=tostring(err);return false,lastError end
  lastError=nil;dirty=false;return true
end
function M.tick(dt)
  clock=clock+math.max(0,math.min(dt or 0,.2))
  if dirty and clock>=saveAt then M.flush() end
end
function M.reset()
  M.get();init();dirty=true;return M.flush()
end
return M
