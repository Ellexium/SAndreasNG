-- Observed extrema of the 164 automobile-format records in user-supplied SAhandling.cfg.
-- Excludes rows whose modelFlags explicitly classify them as bikes, aircraft or boats.
-- Includes only fields read by the EnvTraffic GELua automobile physics or its buoyancy.
local M={}
M.groups={'Body','Transmission','Grip','Brakes','Steering','Handling flags','Suspension'}
M.fields={
  {id='mass',label='Mass',tooltip='Vehicle mass in kilograms.',group='Body',min=100,max=25500,decimals=0},
  {id='turnMass',label='Turn mass / rotational inertia',tooltip='Resistance to rotation. Higher values reduce rotational responsiveness.',group='Body',min=24.1,max=250000,decimals=1},
  {id='dragMult',label='Air drag',tooltip='Air resistance affecting speed and acceleration.',group='Body',min=1,max=20,decimals=2},
  {id='centreOfMass.y',label='Centre of mass Y',tooltip='Forward/backward centre of mass. Positive moves forward, negative moves backward.',group='Body',min=-0.8,max=0.5,decimals=3},
  {id='centreOfMass.z',label='Centre of mass Z',tooltip='Vertical centre of mass. Lower values improve stability.',group='Body',min=-0.6,max=0.3,decimals=3},
  {id='tractionMultiplier',label='Traction multiplier',tooltip='Overall tyre grip.',group='Grip',min=0.05,max=2.5,decimals=3},
  {id='tractionLoss',label='Traction loss',tooltip='Grip retained during skidding. Higher values reduce traction loss.',group='Grip',min=0.65,max=1,decimals=3},
  {id='tractionBias',label='Front traction bias',tooltip='Front/rear tyre grip distribution. Higher values favour the front.',group='Grip',min=0.35,max=0.6,decimals=3},
  {id='numGears',label='Number of gears',tooltip='Number of forward gears.',group='Transmission',min=1,max=5,decimals=0,integer=true},
  {id='maxVelocity',label='Maximum velocity (km/h)',tooltip='Target maximum forward speed.',group='Transmission',min=60,max=240,decimals=2},
  {id='engineAcceleration',label='Engine acceleration',tooltip='Engine acceleration strength.',group='Transmission',min=2,max=50,decimals=2},
  {id='engineInertia',label='Engine inertia',tooltip='Engine response to acceleration changes. Higher values produce slower responses.',group='Transmission',min=5,max=150,decimals=2},
  {id='brakeDeceleration',label='Brake deceleration',tooltip='Overall decelerative force.',group='Brakes',min=1,max=15,decimals=3},
  {id='brakeBias',label='Front brake bias',tooltip='Front/rear braking force distribution. Higher values favour the front.',group='Brakes',min=0.2,max=0.8,decimals=3},
  {id='steeringLock',label='Steering lock (degrees)',tooltip='Maximum steering angle.',group='Steering',min=25,max=50,decimals=2},
  {id='suspensionForce',label='Suspension spring force',tooltip='Suspension stiffness.',group='Suspension',min=0.4,max=3,decimals=3},
  {id='suspensionDamping',label='Suspension damping',tooltip='Resistance to suspension oscillation.',group='Suspension',min=0.02,max=0.3,decimals=4},
  {id='suspensionUpperLimit',label='Suspension upper travel',tooltip='Maximum upward suspension travel.',group='Suspension',min=0,max=0.47,decimals=3},
  {id='suspensionLowerLimit',label='Suspension lower travel',tooltip='Maximum downward suspension travel.',group='Suspension',min=-1,max=0,decimals=3},
  {id='suspensionBias',label='Front suspension bias',tooltip='Front/rear suspension force distribution. Higher values favour the front.',group='Suspension',min=0.25,max=0.6,decimals=3},
  {id='suspensionAntiDive',label='Suspension anti-dive',tooltip='Resistance to body pitching under braking and acceleration.',group='Suspension',min=0,max=0.6,decimals=3},
  {id='percentSubmerged',label='Percent submerged / buoyancy',group='Water',min=50,max=110,decimals=0,integer=true},
}
-- Only behaviorally effective handlingFlags that occur in the supplied source and are consumed by the solver.
M.flags={
  {id='oneGBoost',label='1G boost',group='Handling flags',bit=0},
  {id='twoGBoost',label='2G boost',group='Handling flags',bit=1},
  {id='steerRearWheels',label='Rear wheel steering',group='Handling flags',bit=5,tooltip='STEER_REARWHEELS (0x20): Rear wheels steer instead of front wheels.'},
  {id='handbrakeRearWheelSteer',label='Handbrake rear steering',group='Handling flags',bit=6,tooltip='HB_REARWHEEL_STEER (0x40): Rear wheels countersteer while holding the handbrake, in addition to front steering.'},
  {id='processRearWheelsFirst',label='Process rear wheels first',group='Handling flags',bit=23},
  {id='useMaxSpeedLimit',label='Use maximum speed limit',group='Handling flags',bit=24},
}
M.drives={{id='F',label='Front wheel drive'},{id='R',label='Rear wheel drive'},{id='4',label='Four wheel drive'}}
M.drivetrainTooltip='Wheels receiving engine power.'
M.fieldById={}
for _,field in ipairs(M.fields) do M.fieldById[field.id]=field end
M.flagById={}
for _,flag in ipairs(M.flags) do M.flagById[flag.id]=flag end
return M
