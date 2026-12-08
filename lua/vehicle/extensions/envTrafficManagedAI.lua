-- Own native input axes only while a managed AI assignment is active.
local M={}
local source='EnvTrafficManagedAI'
local names={'throttle','brake','steering','parkingbrake'}
local active=false
function M.start()
  if active then return end
  ai.setMode('disabled')
  for _,name in ipairs(names) do
    input.setAllowedInputSource(name,'local',false)
    input.setAllowedInputSource(name,source,true)
  end
  active=true
end
local function send(name,value)
  input.event(name,value,FILTER_DIRECT,nil,nil,nil,source)
end
function M.apply(throttle,brake,steering,parking,reverseBrake)
  if not active then M.start() end
  -- Arcade pedal semantics: brake requests reverse; accelerator brakes reverse motion.
  local forward,backward=math.max(0,throttle),math.max(0,-throttle)
  if reverseBrake then forward=math.max(forward,brake) else backward=math.max(backward,brake) end
  send('throttle',forward);send('brake',backward)
  send('steering',steering);send('parkingbrake',parking)
end
function M.release()
  if not active then return end
  for _,name in ipairs(names) do
    send(name,0)
    input.setAllowedInputSource(name,source,false)
    input.setAllowedInputSource(name,'local',true)
  end
  active=false
end
M.onReset=M.release
M.onExtensionUnloaded=M.release
return M
