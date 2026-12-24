-- Isolated mission-start benchmark. Advance returns longitudinal distance and speed in SI.
local M={}
function M.run(handling,dt,advance)
  local t,x,v=0,0,0
  local t60,t100,t8
  for i=1,math.floor(120/dt+.5) do
    local nextX,nextV=advance(dt,x)
    if nextV~=nextV or math.abs(nextV)==math.huge or nextX~=nextX or math.abs(nextX)==math.huge then
      return nil,'Nonfinite simulated motion'
    end
    if not t60 and nextV>=26.8224 then t60=t+dt*(26.8224-v)/(nextV-v) end
    if not t100 and nextV>=100/3.6 then t100=t+dt*(100/3.6-v)/(nextV-v) end
    if not t8 and nextX>=201.168 then t8=t+dt*(201.168-x)/(nextX-x) end
    if nextX>=402.336 then
      local f=(402.336-x)/(nextX-x)
      return {handling=handling,time_1_4=t+dt*f,time_60=t60,time_100=t100,
        time_1_8=t8,velAt_1_4=v+(nextV-v)*f,steps=i}
    end
    t,x,v=t+dt,nextX,nextV
  end
  return nil,'Quarter mile not reached within 120 simulated seconds'
end
return M
