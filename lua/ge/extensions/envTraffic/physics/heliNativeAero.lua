-- V181 GTA:SA 1.0 US aircraft resistance translation.
-- Sources: CVehicle::FlyingControl 0x6D986E-0x6D98A1, 0x6DA900-0x6DADB5;
-- CPhysical::ApplyAirResistance 0x544D29-0x544D41 (0.99/frame).
-- Reproduces the *retention-factor algebra*, not the entire GTA engine's
-- force application / integrator. Native timestep is 50 Hz; the separate
-- airplane air-resistance approximation uses a 30 FPS reference.
local M={}
local max,min=math.max,math.min
local function clamp(x,lo,hi) return max(lo,min(hi,x)) end
M.GAME_TIMESTEP_PER_SECOND=50
M.BASELINE_FPS=30
-- Helicopter movement: all components of original move speed are multiplied
-- by pow(fMoveRes, ms_fTimeStep); 0x6D9874, 0x6D9892, 0x6D989B.
function M.moveFactor(h,dt)
  local base=clamp(h.moveRes,0.000001,1.1)
  return base^(max(0,dt)*M.GAME_TIMESTEP_PER_SECOND)
end
-- GTA velocity components are measured per game frame (1/50 s), while the
-- EnvTraffic rigid body stores angular velocity in radians per second.
local function angularFactor(turnRes,speedRes,omega,ts,air)
  local k=clamp(turnRes,0.000001,2)
  local turnPow=k^ts
  -- Native speed resistance raises the quotient again to ts (0x6DAA0B).
  local gtaOmega=omega/M.GAME_TIMESTEP_PER_SECOND
  local retention=speedRes>0 and
    (turnPow/(1+speedRes*gtaOmega*gtaOmega))^ts or turnPow
  return clamp(retention*air,0,1)
end
-- Handling fields are numeric at the aircraft parser boundary. Keep the
-- range clamps here because raw turn resistance may exceed native limits.
-- Compute the common 0.99-per-render-frame drag once for all three axes.
function M.angularFactors(h,omega,dt,out)
  local elapsed=max(0,dt)
  local ts=elapsed*M.GAME_TIMESTEP_PER_SECOND
  local air=0.99^(elapsed*M.BASELINE_FPS)
  out.x=angularFactor(h.turnResX,h.speedResX,omega.x,ts,air)
  out.y=angularFactor(h.turnResY,h.speedResY,omega.y,ts,air)
  out.z=angularFactor(h.turnResZ,h.speedResZ,omega.z,ts,air)
  return out
end
-- This module remains the shared aircraft resistance implementation.
return M
