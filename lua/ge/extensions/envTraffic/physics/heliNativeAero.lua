-- V181 GTA:SA 1.0 US aircraft resistance translation.
-- Sources: CVehicle::FlyingControl 0x6D986E-0x6D98A1, 0x6DA900-0x6DADB5;
-- CPhysical::ApplyAirResistance 0x544D29-0x544D41 (0.99/frame).
-- Reproduces the *retention-factor algebra*, not the entire GTA engine's
-- force application / integrator, and is normalized to 30 game FPS.
local M={}
local max,min=math.max,math.min
local function clamp(x,lo,hi) return max(lo,min(hi,x)) end
M.GAME_TIMESTEP_PER_SECOND=50
M.BASELINE_FPS=30
-- Helicopter movement: all components of original move speed are multiplied
-- by pow(fMoveRes, ms_fTimeStep); 0x6D9874, 0x6D9892, 0x6D989B.
function M.moveFactor(h,dt)
  local base=clamp(tonumber(h.moveRes) or 1,0.000001,1.1)
  return base^(max(0,dt)*M.GAME_TIMESTEP_PER_SECOND)
end
-- GTA velocity components are measured per game frame (1/50 s), while the
-- EnvTraffic rigid body stores angular velocity in radians per second.
function M.angularFactor(h,axis,omegaRadiansPerSec,dt)
  local ts=max(0,dt)*M.GAME_TIMESTEP_PER_SECOND
  local k=clamp(tonumber(h['turnRes'..axis]) or 1,0.000001,2)
  local speedRes=max(0,tonumber(h['speedRes'..axis]) or 0)
  local gtaOmega=(tonumber(omegaRadiansPerSec) or 0)/M.GAME_TIMESTEP_PER_SECOND
  local turnPow=k^ts
  -- At 0x6DAA0B the speed-resistance path raises the quotient AGAIN to ts.
  -- Without a speedRes term the native code uses the original turnPow.
  local resistance= speedRes>0 and
    (turnPow/(1+speedRes*gtaOmega*gtaOmega))^ts or turnPow
  -- 0x544D29 CPhysical applies a separate 0.99-per-render-frame angular drag.
  -- Match original GTA at 30fps independent of this fixed-step solver's tick.
  local air=0.99^(max(0,dt)*M.BASELINE_FPS)
  return clamp(resistance*air,0,1)
end
-- Rotation response can retain the original native frame shape, but full
-- aerodynamic impulses depend on unsupplied constants and GTA body geometry.
function M.angularFactors(h,omega,dt,out)
  out=out or {}
  out.x=M.angularFactor(h,'X',omega.x,dt)
  out.y=M.angularFactor(h,'Y',omega.y,dt)
  out.z=M.angularFactor(h,'Z',omega.z,dt)
  return out
end
-- The +0x84C calculation is handled by heliPhysics in its sole solver path.
-- Constants 0.006 / 0.997 / 0.08 / 0.4 and the +0x590 guard are recovered.
-- This module remains the shared aircraft resistance implementation.
return M
