-- Observe BeamNG-owned command fields. The HUD must never write these fields.
-- Vehicle-specific lighting is reported through separate electrics outputs.
local M={}
local initialized=false
local headlights,foglights,signals,horn,lightbar,ignition
local function active(v) return v==true or (tonumber(v) or 0)>0 end
local function read(e)
  local left=active(e.signal_left_input)
  local right=active(e.signal_right_input)
  local hazards=active(e.hazard_enabled) or (left and right)
  return (tonumber(e.lights) or 0)>0,
    active(e.fog_lights),hazards and 2 or left and -1 or right and 1 or 0,
    active(e.horn) and 1 or 0,active(e.lightbar) and 1 or 0,tonumber(e.ignitionLevel)
end
function M.reset() initialized=false end
function M.align(e)
  headlights,foglights,signals,horn,lightbar,ignition=read(e)
  initialized=true
end
function M.sample(e,send)
  local h,f,s,n,l,i=read(e)
  if initialized then
    -- BeamNG cycles off/low/high. A low-to-high transition does not turn headlights off.
    if h~=headlights then
      send('headlightsState',h and 1 or 0)
    end
    if f~=foglights then send('foglightsToggle',1) end
    if s~=signals then
      -- Interpret each transition as a driver button event. The carrier may
      -- have been left signaling in the previous car, so its absolute state
      -- must never become the next car's indicator state.
      local side
      if (s==2 or signals==2) then side='Hazards'
      elseif s==-1 or signals==-1 and s==0 then side='Left'
      elseif s==1 or signals==1 and s==0 then side='Right'
      end
      if side then send('signalToggle'..side,1) end
    end
    if n~=horn then send('horn',n) end
    if l~=lightbar then send('lightbar',l) end
    if i~=nil and i~=ignition then
      send('ignitionState',i>=2 and 1 or 0)
    end
  end
  headlights,foglights,signals,horn,lightbar,ignition=h,f,s,n,l,i
  initialized=true
end
return M
