-- GT4-style value/STEP sliders scoped only to GELua helicopters.
local M={}
local valuesPtr,stepPtrs={},{}
local fields={
  {'pitch','PITCH','Scale manual/AI pitch command force; does not scale attitude recovery'},
  {'roll','ROLL','Scale manual/AI roll command force; does not scale attitude recovery'},
  {'yaw','YAW','Scale manual/AI yaw command force; does not scale angular damping'},
}
local function clamp(value,lo,hi) return math.max(lo,math.min(hi,value)) end
local function set(name,value)
  local ok,reason=envTraffic.setHelicopterControlForce(name,value)
  if not ok then log('W','EnvTrafficUI','Helicopter force: '..tostring(reason)) end
end
function M.render(im)
  local values,steps,err=envTraffic.getHelicopterControlForces()
  im.TextWrapped('Control force applied to pitch, roll and yaw. 100% is the V450 baseline, 0% disables commanded force, and 300% triples it. Lift and automatic stabilization are unchanged.')
  for _,field in ipairs(fields) do
    local name,label,hint=field[1],field[2],field[3]
    local ptr=valuesPtr[name]
    if not ptr then ptr=im.IntPtr(values[name]);valuesPtr[name]=ptr end
    local step=stepPtrs[name]
    if not step then step=im.IntPtr(steps[name]);stepPtrs[name]=step end
    ptr[0]=values[name]
    step[0]=steps[name]
    if im.SliderInt(label..'##heli_force_'..name,ptr,0,300) then set(name,ptr[0]) end
    if im.IsItemHovered() then
      local delta=im.GetIO().MouseWheel
      if delta~=0 then set(name,clamp(ptr[0]+(delta>0 and step[0] or -step[0]),0,300)) end
    end
    im.SameLine()
    if im.InputInt('Value##heli_force_value_'..name,ptr,1,10) then
      set(name,clamp(ptr[0],0,300))
    end
    im.SameLine()
    if im.InputInt('STEP##heli_force_step_'..name,step,1,10) then
      local ok,reason=envTraffic.setHelicopterControlForceStep(name,clamp(step[0],1,100))
      if not ok then log('W','EnvTrafficUI','Helicopter force step: '..tostring(reason)) end
    end
    if im.IsItemHovered() and im.SetTooltip then im.SetTooltip(hint..'; wheel STEP configurable') end
  end
  if err then im.TextWrapped(err) end
end
return M
