local M={}
function M.motion(st)
  return {velocityMps={st.moveSpeed.x*50,st.moveSpeed.y*50,st.moveSpeed.z*50},
    angularRadS={st.turnSpeed.x*50,st.turnSpeed.y*50,st.turnSpeed.z*50},
    positionM={st.pos.x,st.pos.y,st.pos.z}}
end
function M.stageDelta(before,st)
  return {linearMps={st.moveSpeed.x*50-before.velocityMps[1],
    st.moveSpeed.y*50-before.velocityMps[2],st.moveSpeed.z*50-before.velocityMps[3]},
    angularRadS={st.turnSpeed.x*50-before.angularRadS[1],
    st.turnSpeed.y*50-before.angularRadS[2],st.turnSpeed.z*50-before.angularRadS[3]},
    positionM={st.pos.x-before.positionM[1],st.pos.y-before.positionM[2],st.pos.z-before.positionM[3]}}
end
function M.startForensics(st,steps)
  local evidence={schema='EnvTrafficAircraftContactForensicsV2',tick=steps,
    wheels={{},{},{},{}},stages={},groundCOL={points={}},
    before=M.motion(st),wheelSlotOrder={'FL','RL','FR','RR'}}
  st._envAircraftProbe=evidence
  st._envWorldTrace=function(event,data)
    local group=evidence.groundCOL
    if event=='authored_col_ground_point' then
      if #group.points<8 then group.points[#group.points+1]=data end
    elseif event=='authored_col_ground_solver' then
      if data.localHeights then
        for i=1,4 do
          local v=data.localHeights[i]
          if type(v)=='number' and (v~=v or v==math.huge or v==-math.huge) then
            data.localHeights[i]=nil
          end
        end
      end
      group.summary=data
    elseif event=='wall_manifold' then
      if not group.wallSummary then group.wallSummary=data end
    end
  end
  return evidence
end
function M.endForensics(st)
  st._envWorldTrace=nil
  local p=st._envAircraftProbe
  if p then p.after=M.motion(st) end
end
return M
