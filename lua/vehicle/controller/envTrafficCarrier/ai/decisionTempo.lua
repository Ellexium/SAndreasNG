-- SR16: scalar for BEHAVIORAL DECISION delays only. Avoid scaling physics,
-- prediction sampling, physical manoeuvre duration, signal age or geometry.
-- Singleton is shared by the VLUA driver, recovery and junction modules.
local M={}
local percent=100
function M.setPercent(value)
  local n=math.floor(tonumber(value) or 100)
  if n<25 then n=25 elseif n>100 then n=100 end
  percent=n
  return percent
end
function M.getPercent() return percent end
function M.seconds(seconds) return seconds*percent*0.01 end
return M
