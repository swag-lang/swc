# Prism sky, atmosphere and clouds

Solar lighting, atmospheric scattering, aerial perspective and weather. Local volumetric fog
lives in [post-processing](std.prism.postprocess.md).

[Prism backlog](std.prism.md)

### std.prism.atmosphere.001 — Make solar ownership and tint predictable across lighting paths

- Tags: #design #doc #gpu #rendering #3d
- Next: Compare solarLightSlot in solarsky.swg with lightgrid.swg, rayscene.swg and
  waterpass.swg. Test zero, one and two authored directionals, reverse insertion order and
  rotate the environment. Specify how to select the primary source and how an existing scene
  keeps its bearing.
- Evidence: help/04-atmospheric-lighting.md describes additional lights. The solar source
  replaces the first live directional when present. Its tint also scales the dome. Zero
  environmentIntensity leaves direct sun active.
- Done when: Document and test which sources survive, which colors tint the dome and beam, and
  how to select an HDR environment or disable all environment lighting. Raster, traced light,
  shadows, fog and water agree for each case.
- Related: std.prism.032, std.prism.atmosphere.003

### std.prism.atmosphere.002 — Bound solar environment work during continuous time changes

- Tags: #optim #memory #gpu #rendering #3d
- Next: Instrument bakeSolarEnvironment in renderer.environment.swg and bakeImage in
  lighting/environment.swg. Update direct light each frame. Reuse panorama, cubes and
  descriptors across frames in flight. Compare indirect updates at 1, 5, 15 and 60 Hz with
  angular and radiance error triggers. Blend successive states and refresh on time jumps.
  Prepare and bake without running a cook on the frame caller. Preserve the current or neutral
  environment while work waits for memory or the device, publish completed resources safely
  across frames, and cancel obsolete work without joining it on the render path.
- Evidence: Exact f32 changes trigger an uncached bake including specular, sheen and irradiance.
  At 60 Hz even 60 seconds of real time from 06:00 yield 3,600 distinct hours. A 128 × 64
  RGBA32F upload each time would total 450 MiB.
- Evidence: `prepareFrameEnvironment` also invokes the studio bake directly on the frame path.
  The baker can convert pixels, read the cache and submit GPU filtering and cache readback there;
  moving its mutable device calls to an arbitrary worker would violate device ownership.
- Done when: Steady time causes no repeat bake. Continuous motion avoids per-frame texture
  creation after warmup. Report p95 CPU and GPU cost, irradiance error and highlight lag against
  every-frame updates. Test two views, sunset, a tint edit and allocation failure with retry.
- Related: std.prism.validation.025, std.prism.atmosphere.005

### std.prism.atmosphere.003 — Resolve the solar disk without duplicating direct energy

- Tags: #feature #gpu #rendering #3d
- Next: Draw a disk using the angular radius in SolarSky and the pixel footprint. Apply
  atmospheric transmission, horizon clipping and depth occlusion. Specify which view, reflection
  and lighting paths include the disk and exclude duplicate energy from the prefiltered dome.
- Evidence: The panorama omits the disk. Its 2.81° angular sampling cannot resolve the roughly
  0.53° direct source.
- Done when: Measure angular diameter and integrated linear radiance at 720p through 4K. Pan
  across a ridge at sunrise and check a mirror, rough sphere and lake for a single aligned
  highlight. Enabling disk visibility alone leaves diffuse direct irradiance unchanged.
- Related: std.prism.atmosphere.001, std.prism.atmosphere.004, std.prism.validation.024

### std.prism.atmosphere.004 — Couple sky scattering and solar extinction to one atmosphere

- Tags: #feature #gpu #rendering #3d
- Next: Implement a reference altitude profile with explicit world scale, planet radius, ground
  albedo, Rayleigh scattering, aerosol extinction and phase, and ozone absorption. Tabulate
  transmittance and multiple scattering following
  [Hillaire](https://github.com/sebh/UnrealEngineSkyAtmosphere). Track table dependencies
  independently of camera motion.
- Evidence: At noon the Preetham zenith Y before RGB conversion rises from about 0.363 to 1.600
  between Clear and Hazy. The previous direct beam was the same in both profiles.
- Evidence: The direct solar source now uses the change in Preetham aerosol optical depth from
  the terrestrial profile at 610, 550 and 460 nm. It keeps the existing optical air mass and
  applies the preset without baking an additional texture. At 08:00 Hazy transmits about 57%
  of terrestrial red light and 45% of blue. The Vulkan regression isolates the direct beam and
  checks morning and noon. In matched 832 by 468 Prism captures the lit paving changes from
  mean RGB (155, 135, 105) to (119, 99, 70) with Hazy. The dome capture remains the same, and
  the complete terrestrial control matches pixel for pixel.
- Cost: Four paired single-worker Lavapipe runs at 640 by 360 alternate Clear and Hazy
  every frame, with 96 warmed frames per version. The median GPU frame time is 176.68 to
  178.21 ms and median wall time in the render call is 212.06 to 211.46 ms. The differences
  are smaller than the variation across run pairs.
- Done when: The beam and diffuse dome respond to aerosol changes and altitude. Match a common
  physical reference within recorded tolerances for clear and hazy air. Tangent rays and zero
  density remain finite. A camera move alone does not rebuild global tables.
- Related: std.prism.validation.026, std.prism.atmosphere.005

### std.prism.atmosphere.005 — Render altitude-dependent sky and aerial perspective per view

- Tags: #feature #gpu #rendering #3d
- Next: Build a sky-view table and a camera volume of RGB transmission and in-scattered radiance
  from the global atmosphere. Compare depth spacing and horizon resolution against integrated
  rays. Sample by physical ray length for surfaces and use the atmosphere boundary for
  background pixels.
- Evidence: The lower half of SolarSky.image dims horizon colors toward the ground. Its
  direction-only panorama contains no distance to a visible surface.
- Done when: The same distant ridge converges to the horizon radiance as optical depth grows.
  Camera ascent from sea level through mountains, wide fields of view, orthographic projection
  and simultaneous views show no seams or history leakage. Report table bytes and update times.
- Related: std.prism.atmosphere.004, std.prism.validation.026, std.prism.postprocess.020

### std.prism.atmosphere.006 — Carry daylight through twilight and the night boundary

- Tags: #feature #design #gpu #rendering #3d
- Next: Introduce an explicit solar direction below the horizon alongside the legacy clock.
  Specify latitude, season, time wrapping and bearing. Sample solar elevations from +6° to −18°
  in both directions. Define separate night illumination, star visibility and lunar source
  controls with an unlit fallback.
- Evidence: The clock clamps finite hours to 6 through 18 at a fixed 20° latitude. The dome
  remains luminous at both limits.
- Done when: A full cycle and a midnight wrap preserve continuous sky radiance and orientation.
  Direct sunlight vanishes behind the planet. Exposure, shadows and indirect caches follow
  source changes without stale noon light. Legacy daytime scenes keep their documented behavior.
- Related: std.prism.atmosphere.001, std.prism.atmosphere.002, std.prism.atmosphere.004

### std.prism.atmosphere.007 — Drive economical cloud layers from stable world weather

- Tags: #feature #gpu #rendering #3d
- Next: Define a seeded weather map for coverage, cloud type, base height, thickness and wind.
  Render curved distant layers and thin cirrus using world coordinates split across origin
  shifts. Share weather and time between views and the volume renderer.
- Evidence: The daylight dome has no weather field. Local fog shapes and particle media have
  finite per-view limits.
- Done when: Clear coverage reproduces the clear sky with cloud work skipped. Broken and
  overcast skies move by the configured wind across tile boundaries and origin shifts. Record
  sampling, storage and update costs as world extent grows at fixed visible coverage.
- Related: std.prism.atmosphere.008, std.prism.validation.028

### std.prism.atmosphere.008 — Trace bounded cloud density from ground level through flight

- Tags: #feature #optim #gpu #rendering #3d
- Next: Intersect view rays with a curved cloud shell and clip intervals against opaque depth
  and ground. Combine weather, vertical profiles, filtered base noise and detail erosion.
  Compare conservative empty-space skipping, adaptive steps and transmission termination against
  dense fixed stepping.
- Evidence: At 4K with full coverage and 48 primary steps, quarter resolution per axis implies
  24.88 million steps versus 99.53 million at half resolution before skips and lighting.
- Done when: Capture views below, inside and above the shell including tangent rays, thin edges
  and a foreground ridge. Record skipped intervals, density reads, steps and error against the
  dense reference. No missed occupied interval or cloud through opaque geometry survives the
  tests.
- Related: std.prism.atmosphere.007, std.prism.validation.028

### std.prism.atmosphere.009 — Light cloud interiors and backlit edges consistently

- Tags: #feature #gpu #rendering #3d
- Next: Compare short marches toward the sun with cached optical depth. Test a two-lobe phase
  function and an approximation of higher scattering orders using sky and ground illumination.
  Integrate premultiplied radiance and transmission along the same intervals.
- Done when: Compare linear radiance against converged reference rays for a thin slab, dense
  cumulus, stacked layers and a backlit edge. Check zero extinction, pure absorption, dark bases
  and grazing sun. Record secondary samples and GPU time for each approximation.
- Related: std.prism.atmosphere.004, std.prism.atmosphere.008, std.prism.validation.028

### std.prism.atmosphere.010 — Reconstruct moving clouds without silhouette trails

- Tags: #feature #optim #gpu #rendering #3d
- Next: Store radiance, transmission and representative depth at reduced resolution. Reproject
  with camera motion and wind advection. Reject invalid history on depth changes, weather edits,
  cuts and shell crossings. Compare depth-aware reconstruction with
  [HDRP](https://github.com/Unity-Technologies/Graphics/blob/master/Packages/com.unity.render-pipelines.high-definition/Runtime/Lighting/VolumetricClouds/VolumetricClouds.compute).
- Done when: Quarter and half resolution per axis have measured reconstruction cost, temporal
  residuals and edge leakage against full resolution. Test fast pans behind foliage, changes in
  render scale, disocclusion and paused wind. A cut produces the same result as a fresh view at
  the same sample phase.
- Related: std.prism.atmosphere.008, std.prism.validation.028

### std.prism.atmosphere.011 — Share moving cloud shadows across direct lighting receivers

- Tags: #feature #gpu #rendering #3d
- Next: Project solar transmission into a stabilized world-space map. Compare resolution,
  coverage and refresh cadence against light-ray integration at low and high solar elevations.
  Feed the same attenuation to terrain, vegetation, water and local fog lighting.
- Done when: A moving cloud crosses a ridge, canopy, lake and shaft at matching positions and
  times. Check map borders, origin changes and grazing angles. Clear weather returns unit
  transmission. Measure update cost separately from receiver sampling.
- Related: std.prism.atmosphere.007, std.prism.atmosphere.009, std.prism.postprocess.019

### std.prism.atmosphere.012 — Keep cloudy sky, ambient lighting and reflections in step

- Tags: #feature #gpu #rendering #3d
- Next: Feed weather-dependent radiance into diffuse sky lighting, probe misses and filtered
  reflections. Separate direct cloud shadows from the diffuse response. Compare amortized cube
  updates against a synchronous reference during an advancing front and an abrupt weather
  change.
- Done when: Measure sky luminance, diffuse response, lag and reflected energy for a white card,
  rough sphere, glass pane and lake. Clear, broken and overcast lighting match the reference
  within published tolerances. Two cameras share weather without sharing view-dependent history.
- Related: std.prism.atmosphere.002, std.prism.atmosphere.011,
  std.prism.validation.028
