-- Explicit dial for heads-up opponent matching. No history mutation.
local M={}
local dial -- nil: estimate; 0: native history; positive: explicit test dial
local modified={}
local owner
local NODE='gameplay/dragRace/generateDragOpponents'

function M.set(value)
  if value==nil then dial=nil; return true end
  if type(value)~='number' or value~=value or value<0 or value==math.huge then
    return false,'Expected nil (automatic), 0 (native) or a finite positive dial'
  end
  dial=value
  return true
end

function M.clear(mgr)
  if not owner or (mgr and owner~=mgr) then return end
  if not owner.destroyed then
    for node,record in pairs(modified) do
      -- Restore only the pin instance we installed, not subsequent user edits.
      if rawget(node.pinIn,'playerDial')==record.installed then
        local old=record.old
        node:_setHardcodedDummyInputPin(node.pinInLocal.playerDial,old and old.value,old and old.hardCodeType)
      end
    end
  end
  table.clear(modified)
  owner=nil
end

-- Mirror native generateDragOpponents eligibility and its asymmetric time window.
-- A real candidate time is always inside its own matching window.
local function matchingDial(requested)
  local closest, distance
  local lower, upper=requested-0.1, requested+0.4
  for key,config in pairs(core_vehicles.getConfigList().configs) do
    local times=config["Performance Data"] or config["Drag Times"]
    local t=times and times.time_1_4
    if type(t)=='number' and t>0 and t<math.huge and config.model_key~='envtrafficcontrol' and not key:find('simple_traffic') then
      local modelData=core_vehicles.getModel(config.model_key)
      local model=modelData and modelData.model
      if model and (model.Type=='Car' or model.Type=='Truck') and model.isAuxiliary~=true then
        if t>=lower and t<upper then return requested end
        local delta=math.abs(t-requested)
        if not distance or delta<distance or (delta==distance and t>closest) then
          closest,distance=t,delta
        end
      end
    end
  end
  return closest
end

function M.apply(mgr,instance,logging)
  M.clear()
  if dial==0 then return end
  local count=0
  local effective,requested
  for _,graph in pairs(mgr.graphs) do
    for _,node in pairs(graph.nodes) do
      if node.nodeType==NODE then
        local pin=node.pinInLocal.playerDial
        local old=rawget(node.pinIn,'playerDial')
        -- Respect authored explicit dials and linked pins in custom missions.
        if not next(pin.links) and (not old or (old._hardcodedDummyPin and (old.value or -1)<0)) then
          if not effective then
            requested=dial
            if requested==nil then
              if not instance.estimateStraightLinePerformance then return end
              local estimate,reason=instance.estimateStraightLinePerformance()
              if not estimate then
                log('W','EnvTraffic.DragDial','Performance estimate failed: '..reason..'; native selection unchanged')
                return
              end
              requested=estimate.time_1_4
              log('I','EnvTraffic.DragDial',string.format('estimate handling=%s quarter=%.6f eighth=%.6f trapKmh=%.3f steps=%d 0-60mph=%s 0-100kmh=%s',
                estimate.handling,requested,estimate.time_1_8,estimate.velAt_1_4*3.6,estimate.steps,
                estimate.time_60 and string.format('%.3f',estimate.time_60) or 'unreached',
                estimate.time_100 and string.format('%.3f',estimate.time_100) or 'unreached'))
            end
            effective=matchingDial(requested)
            if not effective then
              log('W','EnvTraffic.DragDial','No eligible native opponent with valid quarter-mile data; carrier fallback cannot be prevented by a dial override')
              return
            end
          end
          node:_setHardcodedDummyInputPin(pin,effective,'number')
          modified[node]={old=old,installed=rawget(node.pinIn,'playerDial')}
          count=count+1
        end
      end
    end
  end
  if count>0 then
    owner=mgr
    log('I','EnvTraffic.DragDial',string.format('dial=%.6f requested=%.6f adjusted=%s source=%s nodes=%d mission=%s',effective,requested,tostring(effective~=requested),dial==nil and 'estimate' or 'manual',count,mgr.activity.id))
  else
    log('W','EnvTraffic.DragDial','No unlinked opponent dial pins in '..mgr.activity.id)
  end
end

return M
