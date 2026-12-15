-- V183.6 single source of truth for player-relative EnvTraffic ranges.
-- Camera position remains separate for visual LOD, lighting and native audio.
-- No scene scans, raycasts, or table allocations in the hot focus path.
local M={}
local provider,ownedProvider
function M.setProvider(fn,resolveOwned)
  provider=(type(fn)=='function') and fn
  ownedProvider=resolveOwned
end
function M.active()
  if not provider then return nil end
  local ok,body,kind=pcall(provider)
  if ok and body and body.state and body.state.pos and body.state.forward then
    return body,kind
  end
  return nil
end
function M.position()
  local active,kind=M.active()
  if active then return active.state.pos,kind end
  local veh=be and be:getPlayerVehicle(0)
  if veh then
    local ok,p=pcall(function() return veh:getPosition() end)
    if ok and p then return p,'native player' end
  end
  return nil,'none'
end
-- Caller-owned reusable records; count is the valid prefix, not #result.
-- Physical bodies are independent of camera attachment and viewport layout.
local function append(result,player)
  local veh=be:getPlayerVehicle(player)
  if not veh then result.complete=false;return end
  local host=veh:getID()
  for i=1,result.count do
    if result[i].host==host then return end -- shared seats, one physical body
  end
  local kind,id,p,f,vx,vy,vz=ownedProvider(veh,host)
  if not p then result.complete=false;return end
  for i=1,result.count do
    local source=result[i]
    if source.kind==kind and source.id==id then return end
  end
  local i=result.count+1
  local source=result[i]
  if not source then
    source={pos={},forward={},velocity={}}
    result[i]=source
  end
  source.kind,source.id,source.host,source.player=kind,id,host,player
  source.pos.x,source.pos.y,source.pos.z=p.x,p.y,p.z
  source.forward.x,source.forward.y,source.forward.z=f.x,f.y,f.z
  source.velocity.x,source.velocity.y,source.velocity.z=vx,vy,vz -- world m/s
  result.count=i
end
function M.collect(result)
  result.count=0
  result.complete=ownedProvider~=nil and be~=nil
  if not result.complete then return end
  if settings.getValue('multiseat') and core_multiseat.isMultiseatActive() then
    local players=core_multiseat.getJoinedPlayers()
    for i=1,#players do append(result,players[i]) end
  else
    append(result,0)
  end
end
-- The nearest physical body wins; incomplete sets cannot prove distance rejection.
function M.nearest(result,p)
  local best,source
  for i=1,result.count do
    local r=result[i]
    local q=r.pos
    local x,y,z=p.x-q.x,p.y-q.y,p.z-q.z
    local d=x*x+y*y+z*z
    if not best or d<best then best,source=d,r end
  end
  return best,source
end
return M
