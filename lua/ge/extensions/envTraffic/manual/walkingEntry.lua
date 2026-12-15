local M={}
local control=require('envTraffic/manual/controlCarrier')
local registry=require('envTraffic/manual/geLuaRegistry')
local states={}
local promptVisible={}
local promptPlayers={}
local promptElapsed=0
local MAX_ENTRY_SPEED_SQ=(5/3.6)^2
local TAG='EnvTraffic.WalkingEntry'
local function state(player)
  local s=states[player]
  if not s then s={};states[player]=s end
  return s
end
local function eligible(entry,player)
  local _,owner=control.ownerOfActor(entry.id)
  if settings.getValue('multiseat') then
    if not owner then
      if not entry.playerSelectable then return false end
      local c=control.forPlayer(player)
      if c then
        local _,kind,id=c.binding()
        if kind=='gelua' and id then return false end
      end
    end
  elseif owner or not entry.playerSelectable then return false end
  local pos,_,vx,vy,vz=entry.instance.getManagedMotion()
  return pos~=nil and vx*vx+vy*vy+vz*vz<=MAX_ENTRY_SPEED_SQ
end
local function nearest(position,player)
  return control.nearestEntry(registry,position,12.25,eligible,player)
end
function M.keyDown(player)
  local s=state(player)
  if s.held then return end
  s.held=true
  local v=not s.switched and gameplay_walk.getCurrentUnicycle(player)
  if v then
    s.pending=v:getID()
    log('I',TAG,'ENTRY_REQUEST player='..player..' walker='..s.pending)
  end
end
function M.keyUp(player)
  local s=states[player]
  if s then s.held=nil end
end
function M.vehicleSwitched(player,newId)
  if newId==nil or newId<0 then states[player]=nil;return end
  local s=state(player)
  s.pending=nil
  s.switched=true
end
function M.bindingsChanged()
  for _,s in pairs(states) do s.held=nil end
end
function M.update(enterNearest,allowed)
  for player,s in pairs(states) do
    local id=s.pending
    s.pending=nil
    s.switched=nil
    if id and allowed then
      local v=gameplay_walk.getCurrentUnicycle(player)
      if v and v:getID()==id then
        if gameplay_walk.getVehicleInFront(player) then
          log('I',TAG,'ENTRY_NATIVE_PRIORITY player='..player..' walker='..id)
        elseif not gameplay_walk.canToggleWalkingMode(false,player) then
          log('I',TAG,'ENTRY_BLOCKED player='..player..' walker='..id..' reason=native_walking_permission')
        else
          local e=nearest(v:getPosition(),player)
          if e then
            local ok,why=enterNearest(player,e)
            log(ok and 'I' or 'W',TAG,'ENTRY_RESULT player='..player..' actor='..e.id..' result='..tostring(ok)..' reason='..tostring(why))
          else log('I',TAG,'ENTRY_NO_TARGET player='..player..' walker='..id) end
        end
      end
    end
    if not s.held and not s.pending and not s.switched then states[player]=nil end
  end
end
local function clearPrompt(player)
  guihooks.trigger('Message',{category='envTrafficWalkingPrompt',player=player,clear=true})
  promptVisible[player]=nil
end
local function clearPrompts()
  for player in pairs(promptVisible) do clearPrompt(player) end
end
function M.updatePrompt(dt,allowed)
  if not allowed then clearPrompts();promptElapsed=0;return end
  promptElapsed=promptElapsed+dt
  if promptElapsed<0.2 then return end
  promptElapsed=0
  -- Match the native walking roster, reusing the output table.
  core_multiseat.getPlayers(promptPlayers)
  if #promptPlayers==0 then promptPlayers[1]=control.playerIndex() end
  for player in pairs(promptVisible) do promptVisible[player]=false end
  for _,player in ipairs(promptPlayers) do
    local v=gameplay_walk.getCurrentUnicycle(player)
    if v and not gameplay_walk.getVehicleInFront(player) and
      gameplay_walk.canToggleWalkingMode(false,player) and nearest(v:getPosition(),player) then
      if promptVisible[player]==nil then
        guihooks.trigger('Message',{
          ttl=60,category='envTrafficWalkingPrompt',icon='seatArrowInLeft',player=player,
          actionItems=fillActionLabelSimple{'envTraffic_walkEnterGeLua'}
        })
      end
      promptVisible[player]=true
    end
  end
  for player,visible in pairs(promptVisible) do if not visible then clearPrompt(player) end end
end
function M.reset()
  clearPrompts()
  promptElapsed=0
  for player in pairs(states) do states[player]=nil end
end
return M
