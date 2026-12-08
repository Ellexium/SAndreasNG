local M={}
local pendingUnicycleId=nil
local keyHeld=false
local suppressUntilKeyUp=false
local lastCarrierSelected=false
local promptVisible=false
local promptElapsed=0
local promptRefresh=0

function M.keyDown(carrierSelected)
  if keyHeld then return end
  keyHeld=true
  if suppressUntilKeyUp or carrierSelected or lastCarrierSelected then return end
  local player=be:getPlayerVehicle(0)
  if player and player:getJBeamFilename()=='unicycle' then
    pendingUnicycleId=player:getID()
  end
end

function M.keyUp(carrierSelected)
  keyHeld=false
  suppressUntilKeyUp=false
  lastCarrierSelected=carrierSelected
end

function M.carrierExited()
  pendingUnicycleId=nil
  suppressUntilKeyUp=true
end

function M.update(enterNearest,carrierSelected)
  if carrierSelected or not keyHeld then lastCarrierSelected=carrierSelected end
  local unicycleId=pendingUnicycleId
  if not unicycleId then return end
  pendingUnicycleId=nil
  local player=be:getPlayerVehicle(0)
  if not player or player:getID()~=unicycleId or gameplay_walk.getVehicleInFront() then return end
  local ok,reason=enterNearest(player:getPosition())
  if not ok and reason then log('E','EnvTraffic.WalkingEntry',reason) end
end

function M.updatePrompt(dt,carrierSelected,registry,carrier)
  promptElapsed=promptElapsed+dt
  if promptElapsed<0.2 then return end
  local elapsed=promptElapsed
  promptElapsed=0
  local visible=false
  if not carrierSelected then
    local player=be:getPlayerVehicle(0)
    if player and player:getJBeamFilename()=='unicycle' and not gameplay_walk.getVehicleInFront() then
      visible=carrier.nearestEntry(registry,player:getPosition(),12.25)~=nil
    end
  end
  if visible~=promptVisible then
    promptVisible=visible
    promptRefresh=0
    if visible then
      ui_message('ui.inputActions.gameplay.toggleWalkingMode.enterMessage',10,'envTrafficWalkingPrompt')
    else
      ui_message('',0,'envTrafficWalkingPrompt')
    end
  elseif visible then
    promptRefresh=promptRefresh+elapsed
    if promptRefresh>=8 then
      promptRefresh=0
      ui_message('ui.inputActions.gameplay.toggleWalkingMode.enterMessage',10,'envTrafficWalkingPrompt')
    end
  end
end

function M.reset()
  if promptVisible then ui_message('',0,'envTrafficWalkingPrompt') end
  promptVisible=false
  promptElapsed=0
  promptRefresh=0
  pendingUnicycleId=nil
  keyHeld=false
  suppressUntilKeyUp=false
  lastCarrierSelected=false
end
return M
