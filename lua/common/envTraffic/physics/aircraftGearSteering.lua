-- Landing-gear classification is owned by the immutable aircraft definition.
-- Wheel-slot numbers follow the DFF-derived landing contacts; slots above four
-- can be drawn but are not independently solved by the shared tire pipeline.
local M={}
local abs,min,max=math.abs,math.min,math.max
function M.fromDefinition(def)
  local wheels={}
  for i=1,4 do
    local w=def.wheels[i]
    if w then wheels[#wheels+1]={x=w.x,y=w.y,z=w.z,radius=w.radius,slot=i} end
  end
  for i,w in ipairs(def.additionalWheels or {}) do
    wheels[#wheels+1]={x=w.x,y=w.y,z=w.z,radius=w.radius,slot=4+i}
  end
  local result={wheels=wheels,selected={},signs={},reason='insufficient wheel contacts',sign=1}
  if #wheels<3 then return result end
  local minY,maxY,minX,maxX=math.huge,-math.huge,math.huge,-math.huge
  for i=1,#wheels do
    local w=wheels[i]
    minY=min(minY,w.y);maxY=max(maxY,w.y)
    minX=min(minX,w.x);maxX=max(maxX,w.x)
  end
  local wheelbase,track=maxY-minY,maxX-minX
  if wheelbase<.55 or track<.25 then result.reason='ambiguous wheelbase or track';return result end
  local midpoint=(minY+maxY)*.5
  local front,rear={},{}
  for i=1,#wheels do
    local bucket=wheels[i].y>=midpoint and front or rear
    bucket[#bucket+1]=i
  end
  if #front==0 or #rear==0 then result.reason='no opposing gear group';return result end
  local function spread(indices)
    local low,high=math.huge,-math.huge
    local sum=0
    for i=1,#indices do
      local x=wheels[indices[i]].x
      low=min(low,x);high=max(high,x);sum=sum+x
    end
    return high-low,abs(sum/#indices)
  end
  local frontWidth,frontOffset=spread(front)
  local rearWidth,rearOffset=spread(rear)
  local narrowLimit=max(.14,track*.25)
  local wideLimit=max(.30,track*.55)
  local offsetLimit=max(.18,track*.17)
  local selected
  if frontWidth<=narrowLimit and frontOffset<=offsetLimit and rearWidth>=wideLimit then
    selected=front;result.reason='nose gear'
  elseif rearWidth<=narrowLimit and rearOffset<=offsetLimit and frontWidth>=wideLimit then
    selected=rear;result.reason='tail gear';result.sign=-1
  else
    result.reason='ambiguous gear arrangement'
    return result
  end
  for i=1,#selected do
    local index=selected[i]
    result.selected[index]=true
    local slot=wheels[index].slot
    if slot<=4 then result.signs[slot]=result.sign end
  end
  return result
end
return M
