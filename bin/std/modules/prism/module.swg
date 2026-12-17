/*
Prism renders 3D scenes in real time. It is to 3D what [Pixel](std.pixel.html) is to 2D: a scene model, importers, a
renderer, and the GPU abstraction under them.

The module is split in two by one rule. The device layer, under `src/device/<api>/`, is the
only code that talks to a graphics API. Each backend implements the portable [[Prism.IDevice]]
contract. Everything else is portable and sees only that contract: the [[Prism.Scene]] model,
the importers, the [[Prism.Renderer]], and the [[Prism.View]] that renders on its own thread.
Vulkan 1.3 is the one backend.

A renderer never reads the authored scene while it draws. [[Prism.RenderWorld.extract]] copies
what a frame needs into flat arrays of instances with stable handles, and the renderer draws that
world: it culls it against the view, sorts the draws by state, and runs a small graph of passes
that renders linear HDR light, then tone maps it for display ([[Prism.RenderSettings]]).

Use [[Prism.Renderer.renderViews]] to draw the same world from several cameras in one batch.
Each view has its own render settings and histories. Sampled outputs can feed another
view or share one display through [[Prism.Renderer.composeViews]].

A renderer and a view start at the `High` level of [[Prism.RenderSettings.setQuality]]. Each level
turns on every technique its frame-time budget allows, and a technique that the scene or the
device has no use for costs nothing: volumetric fog runs only where a medium exists, a
[[Prism.VolumetricFogSettings.density]] or a [[Prism.FogVolume]]; emissive lighting traces only
where a surface emits; the traced passes and the GPU culling run only on a device that supports
them. The public [[Prism.VolumetricFogSettings]] can tune the height profile, detail, scattering
directionality and history blend for a scene.

The `Reference` level is the one that is about what a frame shows rather than what it costs: it
keeps only the direct light, with no history and no clock, so that a frame depends on the scene
and the camera alone. Tests, goldens and captures that compare frames ask for it with
`Prism.Renderer.create(device, {quality: .Reference})` or `settings.setQuality(.Reference)`.

## Show a glTF scene

```swag
var scene = try Prism.Scene.load("model.glb")
var camera: Prism.OrbitCamera
camera.fit(scene.bounds())
camera.orbit(Math.Angle.fromDegrees(30), Math.Angle.fromDegrees(-20))

let view = try Prism.View.open(shaderFallbacks: false)
defer Prism.View.close(view)
view.setScene(#move scene)
let frame = try view.render(camera, 640, 480, {0.1, 0.1, 0.12, 1})
try frame.save("model.png")
```

For an interactive viewer, use [[Prism.View.start]] to open the renderer while the source is
imported, then hand over the scene and request frames as they are needed.

Keep the frame on screen available for picks by passing its serial to
[[Prism.View.setPresentedFrame]]. When a tool needs the object or depth under the pointer, call
[[Prism.View.requestPick]] with the pixel coordinates and that serial. Keep the pick serial and poll
[[Prism.View.takePick]] from the client loop. The result gives the instance, its world-space
point and its device depth when a surface was hit. Use [[Prism.View.cancelPick]] when the tool
no longer needs the answer.

[[Prism.Scene.load]] picks an importer from the file content, then from its extension. glTF 2.0
(`.gltf`, `.glb`), Wavefront OBJ (`.obj`), STL (`.stl`) and PLY (`.ply`) are built in. [[Prism.Scene.registerImporter]] adds a
format the same way `std/pixel` adds an image codec.

STL imports binary and ASCII triangle meshes with one unshared vertex per corner and the facet
normals. PLY imports ASCII and binary meshes of either byte order, with shared vertices, normals,
vertex colors and texture coordinates, and fans polygons into triangles; a PLY without faces (a
point cloud) is drawn as a small tetrahedron on each point, sized from the spacing of the cloud,
because a scene holds triangles only.

OBJ imports polygon geometry, normals, texture coordinates, and MTL materials. Prism converts OBJ
texture coordinates to its top-origin convention. MTL supports diffuse (`map_Kd`), specular color
(`map_Ks`), emissive (`map_Ke`), opacity (`map_d`), tangent-space normal (`norm` or `map_Kn`),
and height (`bump` or `map_bump`) maps. Each map can set scale (`-s`), offset (`-o`), and
wrapping (`-clamp`). Opacity multiplies the material's dissolve and the diffuse texture's alpha
in raster passes. Opacity and height read luminance by default, or a channel selected by
`-imfchan` (`r`, `g`, `b`, `m` for alpha, or `l` for luminance). A height map is converted to
tangent-space normals when there is no available normal map. Both accept strength (`-bm`).
Texture paths are relative to the MTL library and stay within the model directory. Missing or
unreadable maps leave the material's color and scalar factors available.

## Show the settings of a view

[[Prism.RenderOptions]] lists every render setting for a [[Gui.Properties]] grid, with a quality
preset first, and [[Prism.ViewOptions]] edits the settings of one live view. Prism builds the
rows; the application places them in its own options, a panel or a dialog. A setting marked
[[Prism.AppliesOnLoad]] never reloads the scene: its row says it applies to the next one.

```swag
var options: Prism.ViewOptions
options.bind(view, Prism.RenderOptions.preset(.High))
grid.addStruct(options, "Renderer")
```

## Animate a scene

glTF animations, skins and morph targets import with the scene. [[Prism.View.setAnimation]] poses
the scene of a view with [[Prism.AnimationPlayer]]s, advanced by their owner:

```swag
var player = Prism.AnimationPlayer{clip: 0}
player.advance(elapsedSeconds, scene.animations[0].duration())
let players: [1] Prism.AnimationPlayer = [player]
view.setAnimation(players)
```

To pose many copies of a scene in one [[Prism.RenderWorld]], build one [[Prism.AnimationRig]] from
it, one [[Prism.AnimationInstance]] per copy, and evaluate them with an [[Prism.Animator]], which
splits the work into task-graph jobs. A posed node moves everything it places, its mesh
instances and its light alike. Skinning and morphing run in the vertex shader.

[[Prism.EnvironmentBaker]] prefilters an equirectangular HDR image, such as a Radiance `.hdr`
file decoded by [[Pixel.Image]], into an [[Prism.Environment]] for image-based lighting: a
specular cube by roughness, spherical harmonics for diffuse light, and a split-sum BRDF table.
Shaders evaluate it with [[Prism.Environment.glslSource]], after the Khronos glTF Sample Viewer.
The renderer lights every scene this way: with a procedural neutral studio by default, or with
the image given to [[Prism.Renderer.setEnvironment]]. Baked environments are kept on disk, keyed
by their image, their options, the device and the filter shaders, so that a later run uploads
them instead of baking them again ([[Prism.RendererOptions]]); a worker writes them, and the
local budget of the cook cache evicts the least recently used. Its materials follow the Sample Viewer
too, from the metallic-roughness core to every ratified `KHR_materials_*` extension. Each
combination of features has its own shaders. Interactive views build these in the background.

glTF coordinates are right-handed, Y up, and measured in meters. OBJ leaves axes and units to the
exporter, so its coordinates are preserved as authored. Colors in materials are linear. A
[[Prism.View]] owns its graphics context and must be used from one thread at a time. Importers and
backends report malformed input and driver failures through `fail`.
*/

#import("assets")
#import("core")
#import("gui")
#import("pixel")
#import("softgpu")
#import("truetype")
#import("vulkan")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Prism"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/bin/std/modules/prism"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.prism"
    cfg.genDoc.titleContent = "Prism"
    cfg.genDoc.titleToc     = "Prism documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
