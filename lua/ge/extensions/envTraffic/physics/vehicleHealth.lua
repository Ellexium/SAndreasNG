-- Health records live on the authoritative per-vehicle registry entry.
-- Collision/explosion systems own damage qualification; this module owns HP arithmetic.
local M={}
local settings=require('envTraffic/config/healthSettings')
local max=math.max
function M.init(record)
  record.health=settings.get().maximum
  record.healthDisabled=false
  record.healthWasDisabled=nil
  record.lastHealthCollisionAt=nil
  record.waterLocked=false
  record.explosionLocked=false
end
function M.damage(record,amount,disable)
  local cfg=settings.get()
  if cfg.enabled<0.5 or amount<=0 then return 0 end
  local before=record.health
  record.health=max(0,before-amount)
  if record.health<=cfg.disableAt and not record.healthDisabled then
    record.healthWasDisabled=record.disabled==true
    record.healthDisabled=true
    disable()
  end
  return before-record.health
end
-- Explicit inspector HP adjustment, independent of damage eligibility/cooldown.
function M.set(record,value,disable,enable)
  local cfg=settings.get()
  record.health=math.max(0,math.min(cfg.maximum,value))
  if record.health<=cfg.disableAt then
    if not record.healthDisabled then
      record.healthWasDisabled=record.disabled==true
      record.healthDisabled=true
      disable()
    end
  elseif record.healthDisabled then
    record.healthDisabled=false
    if not record.healthWasDisabled and not (record.waterLocked or record.explosionLocked or record.fuelEmpty) then
      enable()
    end
    record.healthWasDisabled=nil
  end
  return record.health
end
function M.gun(record,disable)
  local cfg=settings.get()
  if cfg.gunEnabled<0.5 then return 0 end
  return M.damage(record,cfg.gunDamage*(record.isTank and cfg.tankGunMultiplier or 1),disable)
end
function M.collision(record,speed,mass,kind,clock,disable)
  local cfg=settings.get()
  if cfg.enabled<0.5 or cfg.collisionEnabled<0.5 or speed<=cfg.collisionMinSpeed then return 0 end
  if record.lastHealthCollisionAt and clock-record.lastHealthCollisionAt<cfg.collisionCooldown then return 0 end
  local reference=math.max(cfg.collisionReferenceSpeed,cfg.collisionMinSpeed+0.1)
  local energy=(speed*speed-cfg.collisionMinSpeed*cfg.collisionMinSpeed)/
    (reference*reference-cfg.collisionMinSpeed*cfg.collisionMinSpeed)
  local massScale=math.max(.5,math.min(2,math.sqrt(math.max(1,mass or 1500)/1500)))
  local amount=math.min(cfg.collisionMaxDamage,energy*cfg.collisionReferenceDamage*massScale*(cfg[kind] or 1)*(record.isTank and cfg.tankCollisionMultiplier or 1))
  if amount<=0 then return 0 end
  record.lastHealthCollisionAt=clock
  return M.damage(record,amount,disable)
end
function M.explosion(record,blast,dist,kind,disable)
  local cfg=settings.get()
  if cfg.enabled<0.5 or cfg.explosionEnabled<0.5 or blast.damageRadius<=0 or dist>=blast.damageRadius then return 0 end
  local multiplier=(cfg[kind] or 1)*(record.isTank and cfg.tankExplosionMultiplier or 1)
  local amount=cfg.explosionDamage*(1-dist/blast.damageRadius)^cfg.explosionFalloff*multiplier
  return M.damage(record,amount,disable)
end
return M
