# Atmospheric lighting

`RenderSettings.solarSky` supplies atmospheric dome illumination and one direct solar source. It
is enabled by default with the terrestrial profile at local noon. The procedural sun lights scene
surfaces and participates in shadows and global illumination; Prism does not draw a solar disk.

Choose a scattering profile and tint the direct source with linear RGB values:

```swag
renderer.settings.solarSky.atmosphere = .Hazy
renderer.settings.solarSky.sunColor = {1, 0.65, 0.3}
renderer.settings.solarSky.hour = 17.5
```

`SolarAtmosphere.Clear`, `.Terrestrial`, and `.Hazy` vary the Perez sky distribution with
atmospheric turbidity. The sun color tints its direct illumination. Directional scene lights are
additional direct sources; their `Light.color` sets each source's linear RGB color. Prism keeps
the four brightest directional sources for raster lighting, shadows, and global illumination.
