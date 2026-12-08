-- The vehicle extension hook runs after electrics' second pass and before UI streams.
-- Keep the carrier HUD as the sole telemetry owner; no native stream interception.
local hud=require('controller/envTrafficControlCarrier/hud')
return {updateGFX=hud.apply}
