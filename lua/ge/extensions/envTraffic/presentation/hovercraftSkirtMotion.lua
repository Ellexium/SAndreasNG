-- R03/R04: recovered local affine coefficients. No physics authority.
local M={}
local native=require('envTraffic/physics/vortexNative')
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
function M.reset(m)
  m.upX,m.upY,m.rightZ,m.forwardZ,m.upZ=0,0,0,0,1
end
function M.new(g)
  if g.wheelCount~=4 then return nil end
  local w=g.wheels
  -- Catalog order FL, RL, FR, RR. COL height and support spans are
  -- host substitutes for the original geometry fields; model origin Z=0.
  local width=math.abs((w[3].x+w[4].x-w[1].x-w[2].x)*.5)
  local length=math.abs((w[1].y+w[3].y-w[2].y-w[4].y)*.5)
  local height=g.upper[3]-g.lower[3]
  if width<=0 or length<=0 or height<=0 then return nil end
  local m={width=width,length=length,height=height}
  M.reset(m)
  return m
end
function M.step(m,s,h,dt)
  -- DAE axes are opposite host right/forward. Native velocity is m/20ms.
  native.skirt(m,dt*50,-dot(s.vel,s.right)*.02,-dot(s.vel,s.forward)*.02,
    h[1].height,h[2].height,h[3].height,h[4].height,m.width,m.length,0,m.height)
end
local function write(m,actor,s,r,f,u)
  local matrix=m.matrix
  local c=m.rightColumn
  c.x,c.y,c.z=r.x+u.x*m.rightZ,r.y+u.y*m.rightZ,r.z+u.z*m.rightZ
  matrix:setColumn(0,c)
  c=m.forwardColumn
  c.x,c.y,c.z=f.x+u.x*m.forwardZ,f.y+u.y*m.forwardZ,f.z+u.z*m.forwardZ
  matrix:setColumn(1,c)
  c=m.upColumn
  c.x,c.y,c.z=r.x*m.upX+f.x*m.upY+u.x*m.upZ,r.y*m.upX+f.y*m.upY+u.y*m.upZ,r.z*m.upX+f.z*m.upY+u.z*m.upZ
  matrix:setColumn(2,c)
  c=m.positionColumn
  c.x,c.y,c.z=s.pos.x,s.pos.y,s.pos.z
  matrix:setColumn(3,c)
  actor:setTransform(matrix)
end
function M.submit(m,actor,s,r,f,u)
  if not m.matrix then
    -- Engine boundary experiment: acceptance does not prove shear survives.
    local ok,err=pcall(function() 
      m.matrix=MatrixF(true)
      m.rightColumn,m.forwardColumn,m.upColumn,m.positionColumn=vec3(0,0,0),vec3(0,0,0),vec3(0,0,0),vec3(0,0,0)
      write(m,actor,s,r,f,u) end)
    if not ok then
      log('W','envTraffic','Hovercraft affine submission unavailable: '..tostring(err))
      return false
    end
  else
    write(m,actor,s,r,f,u)
  end
  return true
end
return M
