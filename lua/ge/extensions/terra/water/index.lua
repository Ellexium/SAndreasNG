-- Terra V001: independent GE scene-water inventory, containment and local River flow.
-- Read-only environment evidence: never drives consumer physics or scene mutations.
-- Method bindings are optional engine boundaries; unknown is not 'outside'.
local M={}
local names={'WaterPlane','WaterBlock','River'}
local objects={}
local cachedSnapshot=nil
local riverNodes -- initialized after native query helpers; cached at level scan
local riverCurve -- initialized below; called on level scan
local bindNative -- cache optional native water bindings once per inventory scan
local state={status='not_scanned',counts={WaterPlane=0,WaterBlock=0,River=0},errors=0}
local sqrt=math.sqrt
local min,max=math.min,math.max
local abs=math.abs
local function numeric(v)
  local n=tonumber(v)
  return n and n==n and n~=math.huge and n~=-math.huge and n or nil
end
local function vector(v)
  if type(v)=='table' or type(v)=='userdata' or type(v)=='cdata' then
    local ok,x,y,z=pcall(function()return numeric(v.x or v[1]),numeric(v.y or v[2]),numeric(v.z or v[3])end)
    if ok and x and y and z then return {x,y,z} end
  elseif type(v)=='string' then
    local a={}
    for n in v:gmatch('[^%s,]+') do a[#a+1]=numeric(n) end
    if a[1] and a[2] and a[3] then return {a[1],a[2],a[3]} end
  end
end
local function safeField(o,key,index)
  if type(o.getField)=='function' then
    local ok,val=pcall(o.getField,o,key,index or 0)
    if ok and val~=nil and val~='' then return val end
  end
  if index~=nil then return nil end
  local ok,val=pcall(function()return o[key]end)
  if ok and val~=nil and val~='' then return val end
end
-- Wave directions are raw spatial phase coefficients, not unit headings.
local function waveDirection(value)
  if type(value)=='string' then
    local x,y=value:match('^%s*([^%s,]+)[%s,]+([^%s,]+)')
    return numeric(x),numeric(y)
  elseif type(value)=='table' or type(value)=='userdata' or type(value)=='cdata' then
    local ok,x,y=pcall(function() return numeric(value.x or value[1]),numeric(value.y or value[2]) end)
    if ok then return x,y end
  end
end
local function readWaves(r)
  local o=r.object
  local overall=numeric(safeField(o,'overallWaveMagnitude'))
  r.waves={};r.waveBound=0;r.waveStatus='unavailable'
  if not overall then return end
  r.overallWaveMagnitude=overall
  if overall==0 then r.waveStatus='calm';return end
  local complete=true
  for i=0,2 do
    local mag=numeric(safeField(o,'waveMagnitude',i))
    local speed=numeric(safeField(o,'waveSpeed',i))
    local dx,dy=waveDirection(safeField(o,'waveDir',i))
    if mag and speed and dx and dy then
      local amplitude=overall*mag
      if amplitude~=0 then
        local w=r.waves
        w[#w+1]=amplitude;w[#w+1]=speed;w[#w+1]=-dx;w[#w+1]=-dy
        r.waveBound=r.waveBound+abs(amplitude)
      end
    else complete=false end
  end
  r.waveStatus=complete and (r.waveBound>0 and 'active' or 'calm') or 'partial'
end
local sin,cos=math.sin,math.cos
local function evaluateWave(r,x,y,phase,amplitude,slope)
  if amplitude==0 then return 0,0,0 end
  local h,gx,gy=0,0,0
  local w=r.waves
  for i=1,#w,4 do
    local a,dx,dy=w[i],w[i+2],w[i+3]
    local angle=w[i+1]*phase+dx*x+dy*y
    h=h+a*sin(angle)
    if slope then
      local c=a*cos(angle)
      gx=gx+c*dx;gy=gy+c*dy
    end
  end
  return h*amplitude,gx*amplitude,gy*amplitude
end
function M.evaluateWave(index,x,y,phase,amplitude)
  local r=objects[index]
  if not r then return nil end
  local h,gx,gy=evaluateWave(r,x,y,phase,amplitude,true)
  return h,gx,gy,r.waveBound*amplitude
end
local function safePosition(o)
  if type(o.getPosition)=='function' then
    local ok,val=pcall(o.getPosition,o)
    if ok then local v=vector(val);if v then return v end end
  end
  return vector(safeField(o,'position'))
end
local function safeScale(o)
  if type(o.getScale)=='function' then
    local ok,val=pcall(o.getScale,o)
    if ok then local v=vector(val);if v then return v end end
  end
  return vector(safeField(o,'scale'))
end
local function matrix(o)
  local v=safeField(o,'rotationMatrix')
  if v==nil then return nil end
  local m={}
  if type(v)=='table' then
    for i=1,9 do m[i]=numeric(v[i]) end
  elseif type(v)=='string' then
    for s in v:gmatch('[^%s,]+') do m[#m+1]=numeric(s) end
  end
  if #m~=9 then return nil end
  return m
end
local props={'material','waterType','liquidType','density','viscosity','gridSize',
  'gridElementSize','fullReflect','FlowMagnitudePhysics','SegmentLength',
  'SubdivideLength','LowLODDistance','foamScale','underwaterFogDensity'}
local function object(name)
  if type(name)=='table' or type(name)=='userdata' then return name end
  if not scenetree or type(scenetree.findObject)~='function' then return nil end
  local ok,v=pcall(scenetree.findObject,name)
  return ok and v or nil
end
local function refresh()
  cachedSnapshot=nil
  objects={}
  state={status='ready',counts={WaterPlane=0,WaterBlock=0,River=0},errors=0}
  if not scenetree or type(scenetree.findClassObjects)~='function' then
    state.status='scene_api_unavailable';return false
  end
  for _,class in ipairs(names) do
    local ok,n=pcall(scenetree.findClassObjects,class)
    if not ok or type(n)~='table' then
      state.errors=state.errors+1
    else
      for _,name in ipairs(n) do
        local o=object(name)
        if o then
          local r={object=o,class=class,name=tostring(safeField(o,'name') or name),
            position=safePosition(o),scale=safeScale(o),rotation=matrix(o),properties={}}
          for _,key in ipairs(props) do
            local v=safeField(o,key)
            if v~=nil and (type(v)=='string' or type(v)=='number' or type(v)=='boolean') then
              r.properties[key]=tostring(v)
            end
          end
          bindNative(r)
          readWaves(r)
          if class=='River' and riverNodes then
            r.nodes=riverNodes(o)
            if r.nodes then r.curve=riverCurve(r.nodes) end
          end
          if class=='River' then r.flowMagnitude=numeric(r.properties.FlowMagnitudePhysics) end
          objects[#objects+1]=r
          state.counts[class]=state.counts[class]+1
        else state.errors=state.errors+1 end
      end
    end
  end
  if state.errors>0 then state.status='partial' end
  return state.errors==0
end
function M.reload() return refresh() end
function M.reset()
  cachedSnapshot=nil
  objects={};state={status='not_scanned',counts={WaterPlane=0,WaterBlock=0,River=0},errors=0}
end
local function rawMethod(o,key,...)
  local ok,fn=pcall(function()return o[key]end)
  if not ok or type(fn)~='function' then return nil end
  local called,value=pcall(fn,o,...)
  if called then return value end
  return nil
end
-- The scalar physics boundary reuses GE vector arguments and cached native
-- method bindings. Full diagnostic queries retain their original methods.
local fastPoint2,fastPoint3
local function nativeBinding(o,key)
  local ok,fn=pcall(function() return o[key] end)
  return ok and type(fn)=='function' and fn or nil
end
bindNative=function(r)
  local o=r.object
  r.fastUnderwater=nativeBinding(o,'isUnderwater')
  r.fastPointSubmerged=nativeBinding(o,'isPointSubmerged')
  r.fastSurfaceHeight=nativeBinding(o,'getSurfaceHeight')
  r.rotationUnknown=r.rotation==nil and safeField(o,'rotationMatrix')~=nil
end
local function fastSubmerged(r,x,y,z)
  if not r.fastUnderwater and not r.fastPointSubmerged then return nil end
  if not fastPoint3 then
    if type(vec3)~='function' then return nil end
    fastPoint3=vec3(0,0,0)
  end
  fastPoint3.x,fastPoint3.y,fastPoint3.z=x,y,z
  local fn=r.fastUnderwater
  if fn then
    local ok,value=pcall(fn,r.object,fastPoint3)
    if ok and type(value)=='boolean' then return value end
  end
  fn=r.fastPointSubmerged
  if fn then
    local ok,value=pcall(fn,r.object,fastPoint3,true)
    if ok and type(value)=='boolean' then return value end
  end
  return nil
end
local function fastHeight(r,x,y)
  local fn=r.fastSurfaceHeight
  if not fn then return nil end
  if not fastPoint2 then
    if type(vec2)~='function' then return nil end
    fastPoint2=vec2(0,0)
  end
  fastPoint2.x,fastPoint2.y=x,y
  local ok,value=pcall(fn,r.object,fastPoint2)
  if not ok then return nil end
  local n=numeric(value)
  return n and n~=-1 and n or nil
end
local function nativeSubmerged(o,x,y,z)
  if type(vec3)~='function' then return nil end
  local p=vec3(x,y,z)
  local v=rawMethod(o,'isUnderwater',p)
  if type(v)=='boolean' then return v end
  v=rawMethod(o,'isPointSubmerged',p,true)
  if type(v)=='boolean' then return v end
  return nil
end
local function nativeHeight(o,x,y)
  if type(vec2)~='function' then return nil end
  local n=numeric(rawMethod(o,'getSurfaceHeight',vec2(x,y)))
  return n and n~=-1 and n or nil
end
local function blockPoint(r,x,y,z)
  local p,s=r.position,r.scale
  if not p or not s or s[1]<=0 or s[2]<=0 or s[3]<=0 then
    return {status='unverified',evidence='missing_waterblock_transform'}
  end
  local dx,dy=x-p[1],y-p[2]
  local m=r.rotation
  if m then
    -- Local XY from transpose of documented 3x3 rotationMatrix.
    dx,dy=m[1]*dx+m[4]*dy,m[2]*dx+m[5]*dy
    -- This approximation supports yaw-only orientation, not tilted water planes.
    if math.abs(m[3])>0.0001 or math.abs(m[6])>0.0001 or
       math.abs(m[7])>0.0001 or math.abs(m[8])>0.0001 then
      return {status='unverified',evidence='tilted_waterblock_requires_native_query'}
    end
  elseif safeField(r.object,'rotationMatrix')~=nil then
    return {status='unverified',evidence='unsupported_rotation_matrix'}
  end
  if math.abs(dx)>s[1]*0.5 or math.abs(dy)>s[2]*0.5 then
    return {status='outside',evidence='block_xy_bounds',surfaceZ=p[3]}
  end
  local below=p[3]-z
  local label=below<0 and 'above' or below<=s[3] and 'submerged' or 'below_volume'
  return {status=label,evidence='block_transform_estimate',surfaceZ=p[3],depthM=below}
end
-- Try native river volume first. If unavailable, use a clearly marked
-- node-interpolated approximation (not equivalent to curved runtime mesh).
riverNodes=function(o)
  local count=numeric(rawMethod(o,'getNodeCount'))
  if count and count>=2 and count<=2048 then
    local nodes={}
    for i=0,count-1 do
      local p=vector(rawMethod(o,'getNodePosition',i))
      local w=numeric(rawMethod(o,'getNodeWidth',i))
      local d=numeric(rawMethod(o,'getNodeDepth',i))
      if not p or not w or w<=0 or not d or d<=0 then return nil end
      nodes[#nodes+1]={x=p[1],y=p[2],z=p[3],width=w,depth=d}
    end
    return nodes
  end
  -- Older Torque-style River scene objects may expose indexed Node fields
  -- even when native node methods are not bound to GE Lua.
  if type(o.getField)=='function' then
    local nodes={}
    for i=0,1023 do
      local ok,raw=pcall(o.getField,o,'Node',i)
      if not ok or type(raw)~='string' or raw=='' then break end
      local fields={}
      for s in raw:gmatch('[^%s,]+') do fields[#fields+1]=numeric(s) end
      if #fields<5 or not fields[1] or not fields[2] or not fields[3] or
        not fields[4] or not fields[5] or fields[4]<=0 or fields[5]<=0 then break end
      nodes[#nodes+1]={x=fields[1],y=fields[2],z=fields[3],width=fields[4],depth=fields[5]}
    end
    if #nodes>=2 then return nodes end
  end
  local fields=safeField(o,'nodes')
  if type(fields)=='table' and #fields>=2 then
    local nodes={}
    for _,row in ipairs(fields) do
      if type(row)~='table' then return nil end
      local x,y,z,w,d=numeric(row[1]),numeric(row[2]),numeric(row[3]),numeric(row[4]),numeric(row[5])
      if not x or not y or not z or not w or not d or w<=0 or d<=0 then return nil end
      nodes[#nodes+1]={x=x,y=y,z=z,width=w,depth=d}
    end
    return nodes
  end
end
-- River flow is node-order-based. The engine generates a Catmull-Rom
-- spline, but does not expose its per-point current vector here. This is a
-- local curve estimate, not the precise generated physics-slice velocity.
-- All static geometry is built at inventory time; runtime only projects XY.
local function catmullComponent(p0,p1,p2,p3,t,t2,t3)
  local a=(-p0+p2)
  local b=(2*p0-5*p1+4*p2-p3)
  local c=(-p0+3*p1-3*p2+p3)
  return 0.5*(2*p1+a*t+b*t2+c*t3),0.5*(a+2*b*t+3*c*t2)
end
local function curveXYZ(a,b,c,d,t)
  local t2,t3=t*t,t*t*t
  local x,dx=catmullComponent(a.x,b.x,c.x,d.x,t,t2,t3)
  local y,dy=catmullComponent(a.y,b.y,c.y,d.y,t,t2,t3)
  local z,dz=catmullComponent(a.z,b.z,c.z,d.z,t,t2,t3)
  return x,y,z,dx,dy,dz
end
riverCurve=function(nodes)
  local n=#nodes
  if n<2 then return nil end
  local pieces={}
  -- Eight low-cost segments per source span is for location lookup only.
  -- Local direction itself uses the continuous analytic spline derivative.
  local subdivisions=8
  for i=1,n-1 do
    local a,b,c,d=nodes[max(1,i-1)],nodes[i],nodes[i+1],nodes[min(n,i+2)]
    local prevX,prevY,prevZ=curveXYZ(a,b,c,d,0)
    for j=1,subdivisions do
      local t1=j/subdivisions
      local x,y,z=curveXYZ(a,b,c,d,t1)
      local dx,dy=x-prevX,y-prevY
      if dx*dx+dy*dy>1e-10 then
        pieces[#pieces+1]={x0=prevX,y0=prevY,x1=x,y1=y,
          segment=i,t0=(j-1)/subdivisions,t1=t1}
      end
      prevX,prevY,prevZ=x,y,z
    end
  end
  return #pieces>0 and pieces or nil
end
local function headingFromXY(x,y)
  -- BeamNG world +X east, +Y north. Eight compass directions.
  local deg
  if math.atan2 then
    deg=math.deg(math.atan2(y,x))
  elseif x>0 then deg=math.deg(math.atan(y/x))
  elseif x<0 then deg=math.deg(math.atan(y/x))+(y>=0 and 180 or -180)
  else deg=y>=0 and 90 or -90 end
  local directions={'E','NE','N','NW','W','SW','S','SE'}
  return directions[(math.floor(((deg%360)+22.5)/45)%8)+1],deg%360
end
-- Return scalar nearest-curve evidence. Physics never needs a hit table.
local function closestCurveScalars(r,x,y)
  local pieces=r.curve
  if not pieces then return nil end
  local segment,t,dist2
  for i=1,#pieces do
    local p=pieces[i]
    local dx,dy=p.x1-p.x0,p.y1-p.y0
    local ls=dx*dx+dy*dy
    local f=max(0,min(1,((x-p.x0)*dx+(y-p.y0)*dy)/ls))
    local nx,ny=p.x0+dx*f,p.y0+dy*f
    local d2=(x-nx)^2+(y-ny)^2
    if not dist2 or d2<dist2 then
      dist2=d2;segment=p.segment;t=p.t0+(p.t1-p.t0)*f
    end
  end
  return segment,t,dist2
end
local function closestCurve(r,x,y)
  local segment,t,dist2=closestCurveScalars(r,x,y)
  if not segment then return nil end
  return {segment=segment,t=t,distanceFromCenterM=sqrt(dist2)}
end
-- Geometry is prebuilt at rescan, so the real-time current needs no tables.
local function riverVelocity(r,x,y)
  local magnitude=r.flowMagnitude
  if not magnitude then return nil,nil,nil,'unavailable' end
  if magnitude==0 then return 0,0,0,'calm' end
  local segment,t=closestCurveScalars(r,x,y)
  if not segment then return nil,nil,nil,'magnitude_only' end
  local n=r.nodes
  local a,b,c,d=n[max(1,segment-1)],n[segment],n[segment+1],n[min(#n,segment+2)]
  local _,_,_,vx,vy,vz=curveXYZ(a,b,c,d,t)
  local len=sqrt(vx*vx+vy*vy+vz*vz)
  if len<1e-6 or vx*vx+vy*vy<1e-12 then
    return nil,nil,nil,'magnitude_only'
  end
  local scale=magnitude/len
  return vx*scale,vy*scale,vz*scale,'estimated'
end
local function riverFlow(r,x,y)
  local flow={status='unavailable',speedSource='FlowMagnitudePhysics',
    directionSource='river_node_order_catmull_rom_estimate'}
  local raw=r.properties.FlowMagnitudePhysics
  local magnitude=numeric(raw)
  if not magnitude then
    flow.reason=raw==nil and 'missing_flow_magnitude_property' or 'invalid_flow_magnitude_property'
    return flow
  end
  flow.speedMps=abs(magnitude)
  flow.signedMagnitudeMps=magnitude
  if magnitude==0 then
    flow.status='calm';flow.vectorMps={0,0,0}
    flow.reason='zero_flow_magnitude'
    return flow
  end
  local best=closestCurve(r,x,y)
  if not best then
    flow.status='magnitude_only'
    flow.reason='river_spline_nodes_unavailable'
    return flow
  end
  local n=r.nodes
  local i=best.segment
  local a,b,c,d=n[max(1,i-1)],n[i],n[i+1],n[min(#n,i+2)]
  local _,_,_,vx,vy,vz=curveXYZ(a,b,c,d,best.t)
  local len=sqrt(vx*vx+vy*vy+vz*vz)
  local horizontal=sqrt(vx*vx+vy*vy)
  if len<1e-6 or horizontal<1e-6 then
    flow.status='magnitude_only'
    flow.reason='degenerate_local_spline_tangent'
    return flow
  end
  local sign=magnitude<0 and -1 or 1
  local dx,dy,dz=vx/len*sign,vy/len*sign,vz/len*sign
  flow.status='estimated'
  flow.unitDirection={dx,dy,dz}
  flow.vectorMps={dx*flow.speedMps,dy*flow.speedMps,dz*flow.speedMps}
  flow.horizontalSpeedMps=sqrt(flow.vectorMps[1]^2+flow.vectorMps[2]^2)
  flow.compass,flow.angleFromEastDeg=headingFromXY(dx,dy)
  flow.bearingDeg=(90-flow.angleFromEastDeg)%360
  flow.distanceFromCenterM=best.distanceFromCenterM
  flow.segment=best.segment
  flow.nodeFraction=best.t
  return flow
end
local function riverPoint(nodes,x,y,z)
  local best=nil
  for i=1,#nodes-1 do
    local a,b=nodes[i],nodes[i+1]
    local dx,dy=b.x-a.x,b.y-a.y
    local ls=dx*dx+dy*dy
    if ls>0 then
      local t=math.max(0,math.min(1,((x-a.x)*dx+(y-a.y)*dy)/ls))
      local nx,ny=a.x+dx*t,a.y+dy*t
      local dist=sqrt((x-nx)^2+(y-ny)^2)
      local width=a.width+(b.width-a.width)*t
      if dist<=width*0.5 then
        local h=a.z+(b.z-a.z)*t
        local depth=a.depth+(b.depth-a.depth)*t
        if not best or dist<best.dist then best={dist=dist,h=h,depth=depth}end
      end
    end
  end
  if not best then return {status='outside_approx',evidence='river_node_corridor'} end
  local dz=best.h-z
  return {status=dz<0 and 'above_approx' or dz<=best.depth and 'submerged_approx' or 'below_volume_approx',
    evidence='river_node_linear_approximation',surfaceZ=best.h,depthM=dz}
end
-- No result tables, observation copies or curve projections when all a
-- solver needs is the highest proven submerged surface. If needCurrent is
-- true, one scan also finds the unique River and calculates its velocity.
-- Return: surfaceZ, vx, vy, vz, currentStatus. A nil surface means no
-- verified submerged surface; unknown water is never fabricated as wet.
function M.samplePhysics(x,y,z,needCurrent,phase,amplitude,needSlope)
  if type(x)~='number' or type(y)~='number' or type(z)~='number' or
    x~=x or y~=y or z~=z or abs(x)==math.huge or abs(y)==math.huge or abs(z)==math.huge then
    return nil,0,0,0,'unavailable'
  end
  local surface,base,waveIndex,slopeX,slopeY,bound
  local candidate,riverCount=nil,0
  for i=1,#objects do
    local r=objects[i]
    local class=r.class
    local height,contains=nil,false
    local waveBound=amplitude and amplitude>0 and r.waveBound*amplitude or 0
    if class=='WaterPlane' then
      local p=r.position
      if p and z<=p[3]+waveBound then height=p[3];contains=true end
    else
      local submerged=fastSubmerged(r,x,y,z)
      -- A crest may extend above the native mean surface. Only retry the
      -- native volume test just BELOW that surface, never at an unrelated XY
      -- or when the original probe is below the finite water volume.
      if submerged==false and waveBound>0 then
        local h=class=='WaterBlock' and r.position and r.position[3] or fastHeight(r,x,y)
        if h and z>h and z<=h+waveBound and fastSubmerged(r,x,y,h-.001)==true then
          height=fastHeight(r,x,y) or h;contains=true
        end
      end
      if not contains and submerged~=false then
        if submerged==true then
          height=fastHeight(r,x,y)
          if not height and class=='WaterBlock' and r.position then
            height=r.position[3]
          end
          contains=true
        elseif class=='WaterBlock' then
          local p,s,m=r.position,r.scale,r.rotation
          if p and s and s[1]>0 and s[2]>0 and s[3]>0 and not r.rotationUnknown then
            local dx,dy=x-p[1],y-p[2]
            local valid=true
            if m then
              if abs(m[3])>0.0001 or abs(m[6])>0.0001 or
                abs(m[7])>0.0001 or abs(m[8])>0.0001 then valid=false
              else dx,dy=m[1]*dx+m[4]*dy,m[2]*dx+m[5]*dy end
            end
            if valid and abs(dx)<=s[1]*.5 and abs(dy)<=s[2]*.5 and
                z<=p[3]+waveBound and p[3]-z<=s[3] then
              height=p[3];contains=true
            end
          end
        elseif r.nodes then
          -- The native River volume API is unavailable. Use precisely the
          -- same linear node corridor as the detailed evidence interface.
          local nodes=r.nodes
          local bestDist2,approxHeight,depth=nil,nil,nil
          for j=1,#nodes-1 do
            local a,b=nodes[j],nodes[j+1]
            local dx,dy=b.x-a.x,b.y-a.y
            local ls=dx*dx+dy*dy
            if ls>0 then
              local t=max(0,min(1,((x-a.x)*dx+(y-a.y)*dy)/ls))
              local nx,ny=a.x+dx*t,a.y+dy*t
              local d2=(x-nx)^2+(y-ny)^2
              local width=a.width+(b.width-a.width)*t
              if d2<=(width*.5)^2 and (not bestDist2 or d2<bestDist2) then
                bestDist2=d2;approxHeight=a.z+(b.z-a.z)*t
                depth=a.depth+(b.depth-a.depth)*t
              end
            end
          end
          if approxHeight and z<=approxHeight+waveBound and approxHeight-z<=depth then
            height=approxHeight;contains=true
          end
        else
          -- No native volume or node geometry means that surface height
          -- alone is unverified. Preserve detailed query semantics.
          -- River with unknown containment is still a current candidate.
          if needCurrent and class=='River' then
            local h=fastHeight(r,x,y)
            if not h or z<=h then contains=true end
          end
        end
      end
    end
    if height and contains then
      local animated,gx,gy=height,0,0
      if waveBound>0 then
        local offset
        offset,gx,gy=evaluateWave(r,x,y,phase,amplitude,needSlope)
        animated=height+offset
      end
      -- Slope consumers sample an extended local patch at the hull centre;
      -- the individual hull elements still clip their own immersion.
      if (waveBound==0 or z<=animated or needSlope) and (not surface or animated>surface) then
        surface,base,slopeX,slopeY,bound=animated,height,gx,gy,waveBound
        waveIndex=waveBound>0 and i or nil
      end
    end
    if needCurrent and class=='River' and contains then
      riverCount=riverCount+1;candidate=r
    end
  end
  if not phase then
    if not needCurrent then return surface end
    if riverCount>1 then return surface,0,0,0,'ambiguous' end
    if not candidate then return surface,0,0,0,'outside' end
    local vx,vy,vz,status=riverVelocity(candidate,x,y)
    return surface,vx or 0,vy or 0,vz or 0,status
  end
  local vx,vy,vz,status=0,0,0,'outside'
  if riverCount>1 then status='ambiguous'
  elseif candidate then vx,vy,vz,status=riverVelocity(candidate,x,y) end
  return surface,vx or 0,vy or 0,vz or 0,status,slopeX or 0,slopeY or 0,base,waveIndex,bound or 0
end
function M.sample(x,y,z)
  local out={status=state.status,point={x,y,z},matches={},unknown={},objects=#objects}
  if type(x)~='number' or type(y)~='number' or type(z)~='number' then
    out.status='no_manual_car';return out
  end
  for _,r in ipairs(objects) do
    local result={class=r.class,name=r.name,material=r.properties.material}
    local submerged=nativeSubmerged(r.object,x,y,z)
    local height=nativeHeight(r.object,x,y)
    if r.class=='WaterPlane' then
      local surface=r.position and r.position[3]
      if surface then
        result.status=z<=surface and 'submerged' or 'above'
        result.surfaceZ=surface;result.depthM=surface-z
        result.evidence='waterplane_position'
      else result.status='unverified';result.evidence='missing_plane_position' end
    elseif submerged==true then
      result.status='submerged';result.evidence='native_water_volume'
      result.surfaceZ=height or (r.class=='WaterBlock' and r.position and r.position[3] or nil)
      if result.surfaceZ then result.depthM=result.surfaceZ-z end
    elseif r.class=='WaterBlock' then
      local fallback=blockPoint(r,x,y,z)
      for key,val in pairs(fallback) do result[key]=val end
      if submerged==false then
        -- Engine volume query takes priority over approximate transforms.
        result.status='outside';result.evidence='native_water_volume'
      end
    else
      local n=r.nodes
      if n then
        local approx=riverPoint(n,x,y,z)
        for key,val in pairs(approx)do result[key]=val end
        if submerged==false then result.status='outside';result.evidence='native_water_volume' end
      elseif height then
        -- Native surface proves water at XY, not the river's bottom containment.
        result.status=z>height and 'above' or 'surface_below_unverified_depth'
        result.surfaceZ=height;result.depthM=height-z
        result.evidence='native_river_surface_only'
        if submerged==false then result.status='outside';result.evidence='native_water_volume' end
      else
        result.status=submerged==false and 'outside' or 'unverified'
        result.evidence=submerged==false and 'native_water_volume' or 'river_volume_api_unavailable'
      end
    end
    if r.class=='River' and result.status~='outside' and result.status~='outside_approx' and
      result.status~='above' and result.status~='above_approx' and
      result.status~='below_volume' and result.status~='below_volume_approx' then
      result.flow=riverFlow(r,x,y)
    end
    if result.status=='unverified' or result.status=='surface_below_unverified_depth' then
      out.unknown[#out.unknown+1]=result
    elseif result.status~='outside' and result.status~='outside_approx' and
      result.status~='above' and result.status~='above_approx' and
      result.status~='below_volume' and result.status~='below_volume_approx' then
      out.matches[#out.matches+1]=result
    end
  end
  return out
end
function M.snapshot()
  if cachedSnapshot then return cachedSnapshot end
  local result={status=state.status,errors=state.errors,counts=state.counts,objects={}}
  for _,r in ipairs(objects) do
    result.objects[#result.objects+1]={name=r.name,class=r.class,position=r.position,
      scale=r.scale,properties=r.properties,riverNodes=r.nodes and #r.nodes or nil,
      flowMagnitudeMps=numeric(r.properties.FlowMagnitudePhysics),
      flowDirectionReadable=r.curve~=nil,waveStatus=r.waveStatus,
      overallWaveMagnitude=r.overallWaveMagnitude,waveAmplitudeBoundM=r.waveBound,waveCoefficients=r.waves}
  end
  cachedSnapshot=result
  return result
end
-- Expose pure geometric helpers for regression fixtures only.
M.blockPoint=blockPoint
M.riverPoint=riverPoint
function M.getStatus() return state.status end
return M
