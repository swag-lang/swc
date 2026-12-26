# Apply a color look

Load a `.cube` table with [[Prism.ColorLut.load]] and upload it with [[Prism.Renderer.setColorLut]].
Set [[Prism.RenderSettings.colorLutIntensity]] between zero and one to blend from the tone-mapped
scene to the graded scene. The table consumes encoded SDR sRGB after tone mapping and precedes
film grain, dithering and screen overlays.

A view that exposes [[Prism.ViewCommands.SetColorLut]] can load its look and adjust the blend
with the following commands. A path with spaces goes in double quotes.

```text
prism.view.colorLut.set path: "Cadrans.cube"
prism.view.render.set render.colorLutIntensity: 0.85
```

The file contains a single 3D cube with 2 to 65 samples per axis and an input domain from 0 to 1.
Use `prism.view.colorLut.set path: ""` to release the table from the view.
