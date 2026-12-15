-- Per-car light controls, time-based signals, and authored light emitters.
local emergencyLights=require('envTraffic/presentation/emergencyLights')
local hybridNative=require('envTraffic/presentation/hybridNative')
local spotlights=require('envTraffic/presentation/spotlights')
local source2DFX=require('envTraffic/presentation/source2DFXLights')
local M={}
function M.new(instanceId,materialsOwner)
  local L={headlights=false,foglights=false,indicator='off',emergencyEnabled=false,controller=nil}
  local indicatorClock=0
  local halfPeriod=0.5
  local sourceKey='car_'..tostring(instanceId)
  local spotSignals={braking=false,reversing=false,indicatorLeft=false,indicatorRight=false,foglights=false}

  function L.setHeadlights(value)
    L.headlights=value==true
    return L.headlights
  end
  function L.setFoglights(value)
    L.foglights=value==true
    return L.foglights
  end
  function L.setIndicator(side)
    if side~='left' and side~='right' and side~='off' and side~='hazards' then return false end
    if side=='left' or side=='right' then
      local left=L.indicator=='left' or L.indicator=='hazards'
      local right=L.indicator=='right' or L.indicator=='hazards'
      if side=='left' then left=not left else right=not right end
      side=left and right and 'hazards' or (left and 'left' or (right and 'right' or 'off'))
    end
    if side~=L.indicator then
      L.indicator=side
      indicatorClock=0
    end
    return L.indicator
  end
  function L.indicatorLit()
    return (indicatorClock%(halfPeriod*2))<halfPeriod
  end
  function L.advance(dtSim,state)
    -- Only simulation time advances turn indicators; pause keeps their phase.
    local dt=math.max(0,tonumber(dtSim) or 0)
    if state and L.indicator~='off' then
      indicatorClock=indicatorClock+dt
      if indicatorClock>=halfPeriod*2 then indicatorClock=indicatorClock%(halfPeriod*2) end
    end
    return dt
  end
  function L.signals(state,inputs)
    local braking=(inputs.brake>0.10 or inputs.handbrake>0.5)
      or (state~=nil and ((state.brakePedal or 0)>0.10 or state.handbrake==true))
    local reversing=state~=nil and state.currentGear==0
    return braking,reversing
  end
  function L.updateVehicle(car,state,inputs,disabled)
    local eligible=not (disabled or (state and state.waterDisabled))
    local braking,reversing=L.signals(state,inputs)
    local isLeft=L.indicator=='left' or L.indicator=='hazards'
    local isRight=L.indicator=='right' or L.indicator=='hazards'
    if car then
      car._brakeLightSignal=eligible and braking
      car.ai.reversing=eligible and reversing
      car._indicatorLeft=eligible and isLeft
      car._indicatorRight=eligible and isRight
      car._indicatorOn=L.indicatorLit()
      car._fogLights=eligible and L.foglights
      hybridNative.update(car,eligible and L.headlights)
    else
      local flash=L.indicatorLit()
      materialsOwner.updateGlow(eligible and braking,eligible and reversing,
        eligible and L.headlights,eligible and isLeft and flash,
        eligible and isRight and flash,eligible and L.foglights)
    end
  end
  function L.prepareEmergency(siren,scene,car)
    L.controller=emergencyLights.create(siren,scene)
    if L.controller then
      emergencyLights.setEnabled(L.controller,L.emergencyEnabled,car)
    else
      L.emergencyEnabled=false
    end
  end
  function L.setEmergencyLights(value,car)
    if not L.controller or not car then
      L.emergencyEnabled=false
      return false,'No compatible siren.json for the selected manual vehicle'
    end
    L.emergencyEnabled=emergencyLights.setEnabled(L.controller,value,car)
    return L.emergencyEnabled
  end
  function L.getEmergencyLightConeAngle() return emergencyLights.getConeAngle() end
  function L.setEmergencyLightConeAngle(angle)
    return emergencyLights.setConeAngle(angle,L.controller)
  end
  function L.getEmergencyLightOriginOffset() return emergencyLights.getOriginOffset() end
  function L.setEmergencyLightOriginOffset(offset,pose,drop)
    return emergencyLights.setOriginOffset(offset,L.controller,pose,drop)
  end
  function L.getEmergencyLightMode() return emergencyLights.getEmitterMode() end
  function L.setEmergencyLightMode(mode,pose,drop)
    return emergencyLights.setEmitterMode(mode,L.controller,pose,drop)
  end
  function L.prepareSources(def,scene,car)
    spotlights.prepareManual(def,scene,car,instanceId)
    source2DFX.prepare(sourceKey,def,scene)
  end
  function L.renderSources(state,inputs,car,def,pose,drop,scene,hasVisual,disabled,flashDt,dtSim)
    if L.controller then emergencyLights.update(L.controller,car,pose,drop,flashDt) end
    local braking,reversing=L.signals(state,inputs)
    local eligible=not (disabled or state.waterDisabled)
    local flash=L.indicatorLit()
    spotSignals.braking=eligible and braking
    spotSignals.reversing=eligible and reversing
    spotSignals.indicatorLeft=eligible and (L.indicator=='left' or L.indicator=='hazards') and flash
    spotSignals.indicatorRight=eligible and (L.indicator=='right' or L.indicator=='hazards') and flash
    spotSignals.foglights=eligible and L.foglights
    spotlights.updateManual(def,pose,eligible and L.headlights,drop,spotSignals,scene,instanceId)
    source2DFX.update(sourceKey,pose,drop,dtSim,hasVisual and eligible,nil)
  end
  function L.noState()
    spotlights.updateManual(nil,nil,false,nil,nil,nil,instanceId)
  end
  function L.setMissionDormant(value)
    emergencyLights.setMissionDormant(L.controller,value)
    if value then
      spotlights.updateManual(nil,nil,false,nil,nil,nil,instanceId)
      source2DFX.hide(sourceKey)
    end
  end
  function L.destroy(car,preserveSwitches)
    if L.controller then emergencyLights.destroy(L.controller,car) end
    L.controller=nil
    spotlights.clearManual(instanceId)
    source2DFX.release(sourceKey)
    if not preserveSwitches then
      L.headlights=false
      L.foglights=false
      L.indicator='off'
      indicatorClock=0
      L.emergencyEnabled=false
    end
  end
  return L
end
return M
