-- Opt-in, one-car VLUA physics forensic recorder.
-- This module prevents the 200-local limit in envTrafficCarrier.lua.
local M={}
local activeId,activeSession,lastId,lastSession=0,0,0,0
local rows={}
local dropped=0
local now,tick=0,0
function M.activeId() return activeId end
function M.clock(t,k) now,tick=t,k end
function M.record(phase,payload)
  if #rows>=96 then dropped=dropped+1;return end
  rows[#rows+1]={now,phase,tick,payload}
end
function M.configure(id,token,enabled,jobs,byId)
  for _,job in ipairs(jobs) do
    if job.state then job.state._envWorldTrace=nil end
  end
  if enabled then lastId,lastSession=id,token end
  activeId=enabled and id or 0
  activeSession=enabled and token or 0
  local job=byId[activeId]
  if job and job.state then job.state._envWorldTrace=M.record end
end
local function num(v)
  if type(v)~='number' or v~=v or v==math.huge or v==-math.huge then return 'nil' end
  return string.format('%.8g',v)
end
local function encode(v)
  if type(v)=='number' then return num(v) end
  if type(v)=='boolean' then return tostring(v) end
  if type(v)=='string' then return string.format('%q',v) end
  if type(v)~='table' then return 'nil' end
  local parts={'{'}
  for k,value in pairs(v) do
    parts[#parts+1]='['..encode(k)..']='..encode(value)..','
  end
  parts[#parts+1]='}'
  return table.concat(parts)
end
function M.flush(obj,carrierId)
  if #rows==0 or not obj or not obj.queueGameEngineLua then return end
  local id=activeId>0 and activeId or lastId
  local token=activeSession>0 and activeSession or lastSession
  if id==0 or token==0 then return end
  if dropped>0 then rows[#rows+1]={now,'recorder_dropped',tick,{count=dropped}} end
  obj:queueGameEngineLua(string.format(
    'if envTraffic and envTraffic._vluaWorldCollisionCapture then envTraffic._vluaWorldCollisionCapture(%d,%d,%d,%s) end',
    carrierId,id,token,encode(rows)))
  rows={};dropped=0
end
return M
