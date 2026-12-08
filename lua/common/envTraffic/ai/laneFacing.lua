-- Opposing headings within 45 degrees of head-on, in the road plane.
return function(a,b)
  local dot=a.x*b.x+a.y*b.y
  return dot<0 and 2*dot*dot>=(a.x*a.x+a.y*a.y)*(b.x*b.x+b.y*b.y)
end
