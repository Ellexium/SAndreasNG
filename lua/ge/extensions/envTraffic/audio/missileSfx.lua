local M={}
local CAPACITY=40
local GROUP_DISTANCE_SQ=18*18
local LAUNCH_WINDOW=.18
local LAUNCH_HOLD=2
local ROOTS={'/sounds/envtraffic/missile/','/art/sounds/envtraffic/missile/'}
local slots={}
local recentLaunches={}
local ready=false
local available=false
local time=0

local function locate(file)
  for i=1,#ROOTS do
    local path=ROOTS[i]..file
    if FS:fileExists(path) then return path end
  end
end

local function makeVoice(name,path,looping,i)
  local voice=assert(createObject('SFXEmitter'),'Missile SFXEmitter unavailable')
  voice.canSave=false
  voice:setField('fileName',0,path)
  voice:setField('playOnAdd',0,'0')
  voice:setField('isLooping',0,looping and '1' or '0')
  voice:setField('is3D',0,'1')
  voice:setField('isStreaming',0,'0')
  voice:setField('referenceDistance',0,'8')
  voice:setField('maxDistance',0,'250')
  voice:registerObject('EnvTrafficMissile'..name..'_'..i)
  return voice
end

function M.prepare()
  if ready then return end
  ready=true
  local launch=locate('launch_missile_sound_069.wav')
  local whoosh=locate('continuous_whoosh_sound_027.wav')
  if not launch or not whoosh then
    log('W','EnvTrafficMissileSfx','Missile launch/whoosh WAV missing from sounds/envtraffic/missile')
    return
  end
  for i=1,CAPACITY do
    slots[i]={launch=makeVoice('Launch',launch,false,i),loop=makeVoice('Whoosh',whoosh,true,i),busy=false,playing=false,launchUntil=-1}
  end
  available=true
end

function M.acquire()
  M.prepare()
  if not available then return nil end
  for i=1,CAPACITY do
    local slot=slots[i]
    if not slot.busy then
      slot.busy=true
      return slot
    end
  end
  return nil
end

function M.launch(slot,pos)
  if not slot then return end
  for i=#recentLaunches,1,-1 do
    local previous=recentLaunches[i]
    if time-previous.time>LAUNCH_WINDOW then
      table.remove(recentLaunches,i)
    else
      local dx,dy,dz=pos.x-previous.x,pos.y-previous.y,pos.z-previous.z
      if dx*dx+dy*dy+dz*dz<=GROUP_DISTANCE_SQ then return end
    end
  end
  if slot.launchUntil>time then slot.launch:stop() end
  slot.launch:setPosition(vec3(pos.x,pos.y,pos.z))
  slot.launch:play()
  slot.launchUntil=time+LAUNCH_HOLD
  recentLaunches[#recentLaunches+1]={time=time,x=pos.x,y=pos.y,z=pos.z}
end

-- Only a group representative emits a loop; grouping follows moving projectiles.
function M.update(dt,bodies)
  if not available then return end
  time=time+dt
  local leaders={}
  for i=1,#bodies do
    local b=bodies[i]
    if b.missile and b.sound then
      local pos=b.state.pos
      local grouped=false
      for j=1,#leaders do
        local other=leaders[j].state.pos
        local dx,dy,dz=pos.x-other.x,pos.y-other.y,pos.z-other.z
        if dx*dx+dy*dy+dz*dz<=GROUP_DISTANCE_SQ then
          grouped=true
          break
        end
      end
      local slot=b.sound
      if grouped then
        if slot.playing then slot.loop:stop();slot.playing=false end
      else
        leaders[#leaders+1]=b
        slot.loop:setPosition(vec3(pos.x,pos.y,pos.z))
        if not slot.playing then slot.loop:play();slot.playing=true end
      end
    end
  end
end

function M.release(slot)
  if not slot then return end
  if slot.playing then slot.loop:stop();slot.playing=false end
  -- The one-shot belongs to the pooled voice, not the projectile lifetime.
  slot.busy=false
end

function M.clear()
  for i=1,#slots do
    local slot=slots[i]
    slot.launch:stop()
    slot.loop:stop()
    slot.launch:delete()
    slot.loop:delete()
  end
  slots={}
  recentLaunches={}
  available=false
  ready=false
  time=0
end
return M
