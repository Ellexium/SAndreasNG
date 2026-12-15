-- Routes native carrier controls to GELua cars, boats, and manually controlled VLua traffic.
local audio=require('envTraffic/audio/customVehicleSfx')
local limiterConfig=require('envTraffic/manual/geluaInputLimiter')
local instances={}
local function new(playerIndex)
  local M={}
  local limiter=limiterConfig.new()
  local mode,identity,rig,fleet='off',nil,nil,nil
  local parkingLatched=false
  local ignitionOn=true
  -- A single set of driver axes supplied by the native carrier. The limiter
  -- is applied once, then the selected GELua or VLua physics owner receives it.
  local physical={0,0,0,0}
  local applied={-2,-2,-2,-2,-2}
  local pendingId=nil
  local pendingAxes={0,0,0,0}
  local values={0,0,0,0,0}
  local names={'throttle','reverse','left','right','handbrake'}
  local function drive(dt)
    if mode~='car' and mode~='boat' and mode~='vlua' then return end
    if mode=='car' and rig.managedControl then return end
    local gas,reverse,steer=limiter.apply(dt,physical[1],physical[2],-physical[3])
    local left,right=math.max(0,steer),math.max(0,-steer)
    local handbrake=math.max(physical[4],parkingLatched and 1 or 0)
    values[1],values[2],values[3],values[4],values[5]=gas,reverse,left,right,handbrake
    if mode=='boat' then
      local rudder=right-left
      if values[1]~=applied[1] then rig.setInput('throttleUp',gas) end
      if values[2]~=applied[2] then rig.setInput('throttleDown',reverse) end
      if rudder~=applied[3] then rig.setInput('yaw',rudder) end
      applied[1],applied[2],applied[3],applied[4]=gas,reverse,rudder,handbrake
      return
    end
    for i=1,5 do
      if values[i]~=applied[i] then
        if mode=='car' then rig.setInput(names[i],values[i])
        else fleet.setManualInput(names[i],values[i]) end
        applied[i]=values[i]
      end
    end
  end
  local function clearAxes()
    for i=1,4 do physical[i]=0 end
    for i=1,5 do applied[i]=-2 end
    limiter.reset()
  end
  local signal='off'
  local hornDown=false
  local hornKey=nil
  local function target(render)
    if mode=='car' or mode=='boat' then
      return rig.getActiveVehicleDefinition(),rig.getSoundPosition(render)
    end
    if mode=='vlua' then return fleet.getManualSoundSource(render) end
  end
  local function releaseDriving()
    if mode=='car' or mode=='boat' then rig.releaseControls()
    elseif mode=='vlua' then
      for _,name in ipairs({'throttle','reverse','brake','left','right','handbrake'}) do
        fleet.setManualInput(name,0)
      end
    end
  end
  local function stopSound()
    if hornKey then audio.driverHorn(hornKey,nil,nil,false) end
    hornKey=nil;hornDown=false
  end
  function M.sync(nextMode,nextId,nextRig,nextFleet)
    local changed=(mode~=nextMode or identity~=nextId)
    if changed then
      log('I','EnvTraffic.OwnershipTrace',string.format('GROUND_FOCUS player=%d old=%s/%s new=%s/%s pending=%s',playerIndex,mode,tostring(identity),nextMode,tostring(nextId),tostring(pendingId)))
      releaseDriving()
      stopSound()
      parkingLatched=false;signal='off';ignitionOn=true
      clearAxes()
    end
    mode,identity,rig,fleet=nextMode,nextId,nextRig,nextFleet
    if changed and (nextMode=='car' or nextMode=='boat') then
      ignitionOn=rig.isIgnitionEnabled()
    elseif changed and nextMode=='vlua' then
      ignitionOn=fleet.getManualIgnition()
    end
    if changed and nextMode=='car' then
      signal=rig.getSnapshot().indicator or 'off'
    elseif changed and nextMode=='vlua' then
      local focused=fleet.getControlledDriverFocus(nextId)
      signal=focused and focused._driverSignal or 'off'
    end
    if changed and identity==pendingId then
      if mode~='managed' then
        for i=1,4 do physical[i]=pendingAxes[i] end
        drive(0)
      end
      pendingId=nil
    end
  end
  function M.input(name,value)
    -- Legacy direct API; ordinary ground driving bindings use native axes now.
    if mode~='car' and mode~='vlua' and mode~='boat' then return false end
    local idx=({throttle=1,reverse=2,handbrake=4})[name]
    if idx then physical[idx]=math.max(0,math.min(1,value))
    elseif name=='left' then physical[3]=-math.max(0,math.min(1,value))
    elseif name=='right' then physical[3]=math.max(0,math.min(1,value))
    else return false end
    drive(0)
    return true
  end
  function M.nativeAxes(id,throttle,brake,steering,parking)
    if identity==id and mode=='managed' then return true end
    if identity~=id or (mode~='car' and mode~='boat' and mode~='vlua') then
      pendingId=id
      pendingAxes[1],pendingAxes[2],pendingAxes[3],pendingAxes[4]=throttle,brake,steering,parking
      return false
    end
    physical[1],physical[2],physical[3],physical[4]=throttle,brake,steering,parking
    drive(0)
    return true
  end
  function M.appliedAxes()
    if mode=='managed' then return rig.getManagedDriverAxes() end
    if mode~='car' then return nil end
    return math.max(0,applied[1]),math.max(0,applied[2]),
      applied[4]-applied[3],math.max(0,applied[5])
  end
  function M.resetLimiter()
    limiter.reset()
    if mode~='off' then drive(0) end
    return true
  end
  function M.toggleParking()
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if mode~='car' and mode~='vlua' then return false end
    parkingLatched=not parkingLatched
    drive(0)
    return true
  end
  function M.signal(side)
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if mode~='car' and mode~='vlua' then return false end
    signal=signal==side and 'off' or side
    if mode=='car' then
      if signal=='off' then return rig.setIndicator('off') end
      if side=='hazards' then return rig.setIndicator('hazards') end
      -- A side toggle uses the car's real signal state; clearing avoids stale sides.
      rig.setIndicator('off')
      return rig.setIndicator(side)
    end
    return fleet.setManualIndicator(signal)
  end
  function M.horn(value)
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if (mode=='car' and rig.disabled) or (mode=='vlua' and fleet.isManualDisabled()) then
      if hornKey then audio.driverHorn(hornKey,nil,nil,false) end
      hornDown=false
      return false
    end
    if mode~='car' and mode~='boat' and mode~='vlua' then return false end
    hornDown=value>0.5
    local key=mode..':'..identity
    local def,pos=target()
    hornKey=key
    return audio.driverHorn(key,def,pos,hornDown)
  end
  function M.headlights()
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if mode=='car' then
      local snap=rig.getSnapshot()
      return rig.setHeadlights(not snap.headlightsOn)
    end
    if mode=='vlua' then return fleet.toggleManualHeadlights() end
    return false
  end
  -- Native electrics supply state, not button-press requests. Avoid toggling
  -- signals or headlights twice and follow the actual selected control state.
  function M.nativeState(name,value)
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if mode~='car' and mode~='boat' and mode~='vlua' then return false end
    if name=='headlightsState' then
      if mode=='car' then return rig.setHeadlights(value>0) end
      if mode=='vlua' then
        local car=fleet.getControlledDriverFocus(identity)
        if car and (car._driverHeadlights==true)~=(value>0) then
          return fleet.toggleManualHeadlights()
        end
        return true
      end
    elseif name=='foglightsState' then
      if mode=='car' then return rig.setFoglights(value>0) end
      return false
    elseif name=='signalsState' then
      if mode=='boat' then return false end
      local side=value==2 and 'hazards' or value==-1 and 'left' or value==1 and 'right' or 'off'
      if side==signal then return true end
      signal=side
      if mode=='car' then
        -- GELua's setIndicator toggles the requested side, so clear it first.
        if side=='left' or side=='right' then rig.setIndicator('off') end
        return rig.setIndicator(side)
      end
      return fleet.setManualIndicator(side)
    elseif name=='ignitionState' then
      local enabled=value>0
      if enabled==ignitionOn then return true end
      ignitionOn=enabled
      if mode=='vlua' then return fleet.setManualIgnition(enabled) end
      return rig.setIgnitionEnabled(enabled)
    end
    return false
  end
  function M.nativeAction(name,value)
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if name=='signalToggleLeft' then return M.signal('left') end
    if name=='signalToggleRight' then return M.signal('right') end
    if name=='signalToggleHazards' then return M.signal('hazards') end
    if name=='headlightsToggle' then return M.headlights() end
    if name=='foglightsToggle' then
      if mode~='car' then return false end
      return rig.setFoglights(not rig.getSnapshot().foglightsOn)
    end
    if name=='horn'  then return M.horn(value) end
    if name=='lightbar' then return M.lightbar() end
    return M.nativeState(name,value)
  end
  function M.lightbar()
    if mode=='managed' or (mode=='car' and rig.managedControl) then return false end
    if mode=='car' and (rig.disabled or rig.isWaterDisabled()) then return false,'Vehicle disabled' end
    if mode=='vlua' then return false,'VLua lightbar visual controller is not implemented' end
    if mode~='car' then return false end
    if not rig.getEmergencyLightsEnabled() then
      local enabled,reason=rig.setEmergencyLights(true)
      if not enabled then return false,reason end
      return true
    end
    if audio.isSirenOn(identity) then
      rig.setEmergencyLights(false)
      if rig.getEmergencyLightsEnabled() then return false,'Emergency lights did not switch off' end
      return true
    end
    local def,pos=target()
    if audio.toggleSiren(identity,def,pos) then return true end
    rig.setEmergencyLights(false)
    if rig.getEmergencyLightsEnabled() then return false,'Emergency lights did not switch off' end
    return true
  end
  function M.tick(dt)
    if limiter.active() and (mode=='car' or mode=='boat' or mode=='vlua') then drive(dt or 0) end
    if hornKey and hornDown and ((mode=='car' and rig.disabled) or
        (mode=='vlua' and fleet.isManualDisabled())) then
      audio.driverHorn(hornKey,nil,nil,false)
      hornDown=false
    end
  end
  function M.hornRender()
    if hornKey and hornDown then
      local def,pos=target(true)
      audio.driverHorn(hornKey,def,pos,true)
    end
  end
  function M.destroy()
    M.sync('off',nil,nil,nil)
    pendingId=nil
  end
  function M.dispose()
    M.destroy()
    instances[M]=nil
  end
  function M.getStatus() return {mode=mode,id=identity,emergencyStage=mode=='car' and (audio.isSirenOn(identity) and 2 or rig.getEmergencyLightsEnabled() and 1 or 0) or 0} end
  instances[M]=true
  return M
end
local primary=new(0)
primary.new=new
function primary.setInputLimiter(accel,brake,steerIn,steerReturn)
  limiterConfig.configure(accel,brake,steerIn,steerReturn)
  for instance in pairs(instances) do instance.resetLimiter() end
  return true
end
return primary
