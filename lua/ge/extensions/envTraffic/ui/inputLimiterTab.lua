-- Four original GT4 controls for GELua cars; the standalone native app has separate settings.
local M={}
local ptrs,stepPtrs={},{}
local fields={
  {'accel','ACCEL','Maximum accelerator input (%)'},
  {'brake','BRAKE','Maximum brake input (%)'},
  {'steerIn','STEER IN','Steering turn-in speed (%)'},
  {'steerReturn','STEER RETURN','Steering return/reversal speed (%)'},
}
local function clamp(n,lo,hi)
  return math.max(lo,math.min(hi,n))
end
local function write(name,value)
  local ok,why=envTraffic.setGT4LimiterSetting(name,value)
  if not ok then error('GT4 limiter: '..tostring(why)) end
end
local function scroll(im,name,step,minimum,maximum,ptr)
  if im.IsItemHovered() then
    local delta=im.GetIO().MouseWheel
    if delta~=0 then
      local value=clamp(ptr[0]+(delta>0 and step or -step),minimum,maximum)
      ptr[0]=value
      write(name,value)
    end
  end
end
function M.render(im)
  local values,steps,err=envTraffic.getGT4LimiterSettings()
  im.TextUnformatted('GT4 Input Limiter')
  im.TextWrapped('Original GT4 pedal caps and steering rate curves for GELua cars. The standalone GT4 app has its own native-vehicle controls.')
  for _,field in ipairs(fields) do
    local name,label,help=field[1],field[2],field[3]
    local value=ptrs[name]
    if not value then value=im.IntPtr(values[name]);ptrs[name]=value end
    local step=stepPtrs[name]
    if not step then step=im.IntPtr(steps[name]);stepPtrs[name]=step end
    value[0]=values[name];step[0]=steps[name]
    local minimum=0
    if im.SliderInt(label..'##gt4_'..name,value,minimum,100) then
      write(name,value[0])
    end
    scroll(im,name,step[0],minimum,100,value)
    im.SameLine()
    if im.InputInt('Value##gt4_val_'..name,value,1,10) then
      value[0]=clamp(value[0],minimum,100)
      write(name,value[0])
    end
    im.SameLine()
    if im.InputInt('STEP##gt4_step_'..name,step,1,10) then
      step[0]=clamp(step[0],1,100)
      local ok,why=envTraffic.setGT4LimiterStep(name,step[0])
      if not ok then error('GT4 limiter step: '..tostring(why)) end
    end
    if im.IsItemHovered() and im.SetTooltip then im.SetTooltip(help..'; mouse-wheel STEP is configurable') end
  end
  if err then im.TextWrapped('GT4 settings: '..err) end
end
return M
