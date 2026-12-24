-- Measure enclosed openings on the exterior half of a wheel, in its YZ plane.
-- Preparation only: a projected coverage raster excludes the exterior silhouette
-- by flood-filling from its padded border. Inward-facing triangles and geometry behind
-- the wheel centre are not part of the outer face. No texture/material interpretation.
local M={}
local N=128
local half=N/2-2
local floor,ceil,min,max,sqrt=math.floor,math.ceil,math.min,math.max,math.sqrt
function M.radius(sections,offset,radius,outward)
  local covered={}
  local scale=half/radius
  local cx,cy,cz=offset.x,offset.y,offset.z
  for _,s in ipairs(sections) do
    local verts,faces,normals=s.verts,s.faces,s.normals
    local projected={}
    for i,v in ipairs(verts) do
      projected[i]={x=(v.x-cx)*outward,y=(v.y-cy)*scale+N/2,z=(v.z-cz)*scale+N/2}
    end
    for i=1,#faces,3 do
      local a,b,c=projected[faces[i].v+1],projected[faces[i+1].v+1],projected[faces[i+2].v+1]
      if max(a.x,b.x,c.x)>=0 then
        local by,bz=b.y-a.y,b.z-a.z
        local dy,dz=c.y-a.y,c.z-a.z
        local det=by*dz-bz*dy
        local nx=normals[faces[i].n+1].x+normals[faces[i+1].n+1].x+normals[faces[i+2].n+1].x
        if math.abs(det)>1e-10 and nx*outward>0 then
          local y0=max(0,ceil(min(a.y,b.y,c.y)-0.5))
          local y1=min(N-1,floor(max(a.y,b.y,c.y)-0.5))
          local z0=max(0,ceil(min(a.z,b.z,c.z)-0.5))
          local z1=min(N-1,floor(max(a.z,b.z,c.z)-0.5))
          for z=z0,z1 do
            local qz=z+0.5-a.z
            for y=y0,y1 do
              local idx=z*N+y+1
              if not covered[idx] then
                local qy=y+0.5-a.y
                local u=(qy*dz-qz*dy)/det
                local v=(by*qz-bz*qy)/det
                if u>=-1e-8 and v>=-1e-8 and u+v<=1+1e-8 and
                    a.x+u*(b.x-a.x)+v*(c.x-a.x)>=0 then
                  covered[idx]=true
                end
              end
            end
          end
        end
      end
    end
  end
  -- The two-cell margin is outside the measured tire. Eight-connected flood
  -- prevents an exterior diagonal gap from being mistaken for a spoke window.
  local queue={1}
  covered[1]=true
  local head,tail=1,1
  while head<=tail do
    local idx=queue[head]-1
    head=head+1
    local y,z=idx%N,floor(idx/N)
    for nz=max(0,z-1),min(N-1,z+1) do
      for ny=max(0,y-1),min(N-1,y+1) do
        local nextIdx=nz*N+ny+1
        if not covered[nextIdx] then
          covered[nextIdx]=true
          tail=tail+1;queue[tail]=nextIdx
        end
      end
    end
  end
  local farthest=0
  for z=0,N-1 do
    for y=0,N-1 do
      if not covered[z*N+y+1] then
        -- Outer corner, not centre, gives a conservative one-cell fill margin.
        local dy,dz=math.abs(y+0.5-N/2)+0.5,math.abs(z+0.5-N/2)+0.5
        farthest=max(farthest,dy*dy+dz*dz)
      end
    end
  end
  return min(radius,sqrt(farthest)/scale)
end
return M
