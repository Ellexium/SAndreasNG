# SAndreasNG

SAndreasNG is a custom vehicle simulation and traffic system for BeamNG.drive that implements various aspects of Grand Theft Auto: San Andreas' vehicle physics and gameplay within BeamNG's game engine.

Rather than converting the vehicles into traditional JBeam vehicles, the mod implements its own vehicle physics systems in GELua (Game Engine Lua), with the vehicles themselves being constructed from their individual meshes, collision geometry, handling data and other properties.

While the project initially focused on ambient traffic, it has since expanded to include manually controllable vehicles, helicopters, airplanes, boats, vehicle customization, managed AI and integration with various native BeamNG systems.

## Showcase video

[Watch the SAndreasNG showcase on YouTube](https://youtu.be/i-OcR2I5Ljg)

## Screenshots

<p align="center">
  <img src="docs/images/airplane-sunset.jpg" alt="Airplane flying along the coast at sunset" width="49%">
  <img src="docs/images/rhino-tank.jpg" alt="Rhino tank on a road" width="49%">
  <br>
  <img src="docs/images/night-traffic.jpg" alt="Dense nighttime traffic" width="49%">
  <img src="docs/images/seaplane.jpg" alt="Seaplane spraying water" width="49%">
</p>

## Contents

- [Why implement a separate vehicle physics system?](#why-implement-a-separate-vehicle-physics-system)
- [How does the traffic system work?](#how-does-the-traffic-system-work)
- [Helicopters, airplanes and boats](#helicopters-airplanes-and-boats)
- [Vehicle weaponry](#vehicle-weaponry)
- [Vehicle customization](#vehicle-customization)
- [Helicopter pursuits](#helicopter-pursuits)
- [But does it inherit San Andreas’s arcade handling?](#but-does-it-inherit-san-andreass-arcade-handling)
- [FAQ](#faq)
- [Other notes](#other-notes)
- [Support and future development](#support-and-future-development)
- [Credits](#credits)

## Why implement a separate vehicle physics system?

![Collision physics debug visualization](docs/images/collision-physics.png)

BeamNG's vehicles are simulated using a relatively computationally expensive soft-body physics system. While this allows for detailed deformation and mechanical simulation, it also makes simulating large quantities of vehicles quite demanding.

Over the course of development, I’ve become aware of existing mods and projects that attempt to address this through simplified JBeams and other optimizations to BeamNG's conventional vehicle simulation. While SAndreasNG originally started as an experiment to see how many traffic vehicles could co-exist in BeamNG with a different simulation system, its scope gradually expanded into exploring alternative physics implementations, introducing new vehicle types and adding gameplay elements that would otherwise be difficult to implement within the conventional vehicle framework.

## How does the traffic system work?

![Traffic circulating through a road network at night](docs/images/traffic-system.jpg)

The traffic system is an independently created system that maintains a configurable pool of vehicles that can be distributed around the player.

The total vehicle pool capacity and the number of actively circulating vehicles can be adjusted independently. Vehicles can be drawn from different installed vehicle packs, allowing the composition of the traffic to be customized.

The traffic AI handles various aspects of driving, including route following, intersection navigation, overtaking, obstacle avoidance and reactions to surrounding vehicles.

Considerable effort has gone into reducing the amount of work performed on vehicles that are far away from the player or outside the camera's view. Different systems operate under different distance, visibility and activity requirements.

## Helicopters, airplanes and boats

![Boat and helicopter on water](docs/images/aircraft-and-boats.jpg)

The mod also implements separate physics systems for helicopters, fixed-wing aircraft and watercraft.

Much like the land vehicles, these make use of their respective handling data from San Andreas.

Helicopters and airplanes have functional flight controls, articulated components, engine sounds and aircraft-specific damage systems. Boats interact with the water through their own buoyancy and movement calculations.

## Vehicle weaponry

![Armed aircraft in flight](docs/images/vehicle-weaponry.jpg)

Vehicles that were equipped with weapons in San Andreas also have functional weapon systems in SAndreasNG, including tank cannons, aircraft-mounted machine guns and missiles.

These systems operate within BeamNG's environment and interact with BeamNG's collision, damage and component detachment systems. Impacts can produce localized damage, physical reactions, explosions and destruction effects rather than simply subtracting from a vehicle's health.

Considerable effort also went into implementing projectile physics, weapon mounting positions, firing effects, spatial audio and explosion particle systems.

The weaponry is also utilized by the helicopter pursuit AI, allowing armed helicopters to engage the player during pursuits.

## Vehicle customization

![Customized purple car](docs/images/vehicle-customization.jpg)

Vehicles can be customized through the Vehicle Manager, with the available modifications depending on the vehicle itself and its associated assets.

This includes vehicle colors, wheels, body modifications, handling and other supported components.

## Helicopter pursuits

![Police helicopter tracking a vehicle](docs/images/helicopter-pursuit.png)

The mod includes a Helicopter Pursuit Manager, accessible through the Mods tab.

An AI piloted helicopter can be assigned to either follow or pursue the player, with its target automatically following the player across vehicle changes and walking mode.

There is also an optional aerial tracking camera that allows the player to continue driving their vehicle while viewing it from the perspective of the helicopter.

## But does it inherit San Andreas’s arcade handling?

![Police car cornering](docs/images/vehicle-handling.jpg)

In terms of handling feel, the vehicles sit somewhere between GTA San Andreas and GTA IV. Interestingly, the process of translating and approximating San Andreas' physics within BeamNG has inadvertently resulted in a more grounded, weighty and somewhat realistic driving (and flying) experience than the original game. Vehicles have a more pronounced sense of mass, inertia, weight transfer and suspension movement, while still retaining much of the responsiveness and accessibility that characterized San Andreas' handling. The result is something that feels familiar without necessarily feeling like a direct recreation of either game.

## FAQ

### Can I use the mod alongside regular BeamNG vehicles?

Yes. The two types of vehicles are designed to coexist and interact with one another.

### Where do I access the mod?

The main controls can be found under SAndreasNG in BeamNG's Mods tab. This provides access to the Vehicle Manager, Traffic Manager and Helicopter Pursuit Manager.

<img src="docs/images/mods-menu.png" alt="SAndreasNG controls in the BeamNG Mods tab" width="420">

### Why GTA San Andreas of all games?

The project originally started as an experiment to see how many traffic vehicles could be simulated in BeamNG without the computational expense of its conventional soft-body physics.

San Andreas was a game I grew up playing, making it a natural choice from a personal standpoint. From a technical standpoint, much of the game's internal executable code has already been reverse-engineered and documented, making its underlying vehicle physics relatively accessible for study.

This also provided a useful foundation for expanding beyond land vehicles, particularly when researching and implementing the aerodynamics of helicopters and airplanes, as well as the hydrodynamics and buoyancy of watercraft.

### Was AI used during development?

Yes. Over the course of the several continuous months of development, AI was used for different purposes such as implementation, research, debugging and optimization.

While AI assisted with writing code and translating esoteric math, the technical direction, architectural decisions, design philosophy, reverse engineering and intended behavior of the various systems were driven by me throughout development.

## Other notes

- This is a beta release of a fairly extensive project, and there will inevitably be bugs and edge cases that I haven't encountered during development.
- Not all native BeamNG activities are necessarily compatible with the mod.
- The handling is based on various reconstructed aspects of San Andreas' vehicle physics, but isn't intended to be a completely identical reproduction of the original game.

## Support and future development

This is primarily a personal project that I've decided to share publicly. As such, I don't intend to provide extensive support or commit to a particular update schedule.

Feedback, suggestions and bug reports are still welcome, and I'll take them into consideration. Whether I address them will largely depend on my available time, energy and interest in continuing development.

Please keep in mind that not every reported issue or requested feature will necessarily be addressed.

## Credits

- **1Matzh:** Testing, Feedback and Bug Fixes
- **Rockstar North / Rockstar Games:** Original Grand Theft Auto: San Andreas vehicle models, textures, audio and associated game assets.
- **F, Bruno_93, Baton4ik24, zxc2.0, Schnitzel.Nazi, Alec and zyrowh:** Their work on adapting and improving the original San Andreas vehicle models for Improved Vehicle Features (ImVehFt), which provided a foundation for many of the lighting systems used for cars in SAndreasNG.
- **Ellexium:** Project direction, vehicle conversion infrastructure, physics reconstruction, gameplay systems, engine integration

## Downloads

![Downloads](https://img.shields.io/github/downloads/Ellexium/SAndreasNG/total?style=flat-square&logo=github&v=2)
