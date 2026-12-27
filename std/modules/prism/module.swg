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
(`.gltf`, `.glb`), Universal Scene Description (`.usd`, `.usda`, `.usdc`, `.usdz`), Wavefront OBJ
(`.obj`), STL (`.stl`), PLY (`.ply`), 3MF (`.3mf`), Autodesk FBX (`.fbx`), COLLADA (`.dae`, `.zae`),
3D Studio (`.3ds`), ZBrush GoZ (`.goz`), Autodesk Maya (`.ma`, `.mb`) and Blender (`.blend`) are
built in. [[Prism.Scene.registerImporter]] adds a format the same way `std/pixel` adds an image codec.

USD imports the composed stage: sublayers, references, payloads, variants and instances, then
meshes, subdivision surfaces brought to their limit, curves, basic shapes, `UsdPreviewSurface` and
common MaterialX surfaces with their UDIM tiles, material variants, lights, dome lights, cameras,
skeletons, blend shapes, and the animation of transforms, visibility, mesh points, lights, cameras
and materials.
[[Prism.Usd.Importer]] lists what a scene keeps, and [[Prism.Scene.ignoredExtensions]] what it left
out. [[Prism.Usd.save]] writes a scene of any origin as a USD text, binary or package file.

OBJ, STL and PLY leave out faces without area and cut polygons of any shape into triangles. Vertex
and facet colors are read as sRGB. Colored and textured parts get a material that is no metal. A
mesh without normals is shaded flat. A cloud of colored points is drawn as points, and one without
colors as a small lit tetrahedron on each point, sized from the spacing of the cloud, since points
of one color would show no relief.

STL imports binary and ASCII files with one unshared vertex per corner. Each `solid` of a text file
becomes a named mesh. The facet normal is kept when it agrees with the winding, which decides the
front side. Binary facet colors follow the VisCAM and Magics conventions.

PLY imports ASCII and binary files of either byte order: polygons, triangle strips, range scans and
points, with normals, colors and texture coordinates. Faces can carry their own colors, texture
coordinates and texture or material number, and `comment TextureFile` names an image next to the
model. A `range_grid` becomes a surface, open where the depth jumps. Vertices with a position that
is not finite are left out. A Gaussian splat file shows the colored centres of its splats.

OBJ imports each object as a named mesh, or each group when the file names no object. Smoothing
groups give the normals the file does not have. Its points and lines stay with the object and the
material they follow, and a file that draws nothing shows its vertices. Prism
converts OBJ texture coordinates to its top-origin convention.

MTL materials keep the geometry usable: a library, a map or a value that cannot be read is left
out. Libraries and maps are found without regard to case, inside the model directory only.

| Statement | Effect |
| --- | --- |
| `Kd`, `Ks`, `Ke` | Base, specular and emitted colors |
| `Ns`, `Ni` | Roughness from the Phong exponent, index of refraction |
| `d`, `Tr`, `Tf`, `illum` | Opacity, or transmission with the glass models 6 and 7 |
| `Pr`, `Pm`, `Ps`, `Pc`, `Pcr`, `aniso`, `anisor` | Roughness, metalness, sheen, clear coat, anisotropy |
| `map_Kd`, `map_Ks`, `map_Ke` | Color textures |
| `map_d` | Opacity, from the alpha of the image when it has some, else its luminance |
| `norm`, `map_Kn` | Tangent-space normals |
| `bump`, `map_bump` | Heights converted to normals, or normals when the image holds some |
| `map_Pr`, `map_Pm`, `map_Ns` | Roughness and metalness, packed into one image |
| `map_ORM`, `map_RMA` | Occlusion, roughness and metalness in one image |
| `map_Ps`, `map_Pc`, `map_Pcr` | Sheen and clear coat |

A map can set its scale (`-s`), offset (`-o`), wrapping (`-clamp`), strength of the relief (`-bm`)
and source channel (`-imfchan`: `r`, `g`, `b`, `m` for alpha, or `l` for luminance).

3MF imports the build of a package: objects, nested components that share their meshes, and the
parts of the production extension. Each facet keeps its own normal. Base materials, color groups,
composite materials, textures and multiproperties of the materials extension are read, with their
metallic, specular and translucent display properties. Transparent layers of textures and colors
are drawn over each other. Beam lattices are drawn as closed cones with their caps and balls, cut by
their clipping mesh, or as their representation mesh. Objects of type `other` are hidden. A package
that requires another extension is refused; an optional one is skipped and listed in
[[Prism.Scene.ignoredExtensions]].

FBX imports binary files of either byte order and ASCII files, of versions 6.0 to 7.7: the model
hierarchy with its pivots, polygon meshes with their smoothing groups and tangents, lines, Lambert, Phong
and common physically based materials, embedded or neighboring textures, skins, blend shapes with
their shapes in between, animation stacks with their layers and repeated curves, cameras and
lights. NURBS surfaces become polygons. Of the levels of detail of a group, those the file shows stay
visible, or the first one. [[Prism.Fbx.Importer]] lists what is left out.

COLLADA imports documents of versions 1.4 and 1.5: the node hierarchy, polygon meshes and splines,
common materials with their textures, skins, morph targets, cameras, lights and animation clips.
[[Prism.Collada.Importer]] lists what is left out.

3D Studio files import their meshes with their smoothing groups, materials and maps, the object
hierarchy with its pivots, cameras, lights and keyframes. [[Prism.ThreeDs.Importer]] lists what is left
out.

ZBrush GoZ imports one transferred sculpt mesh with its per-corner texture coordinates and
polypaint. Each polygroup becomes a primitive with a material that names the group. The importer
reads neighboring color and normal maps and uses scalar displacement maps for parallax relief.
Unavailable transfers of those maps are listed with their slot and path in
[[Prism.Scene.ignoredExtensions]]. Export a tool or subtool through GoZ to read it in Prism.

Maya imports polygon geometry, transforms, joints, cameras, and punctual and area lights from
ASCII (`.ma`) and binary (`.mb`) scenes. Binary scenes use the `FOR4` or `FOR8` container. Mesh
surfaces retain their first UV set, along with ASCII vertex colors, supported material assignments
and texture maps. Linear skin clusters retain joint weights and bind matrices and can use the
stored original mesh in the deformer's history. Time-driven AnimCurves connected to transforms,
joints, visibility and supported camera and light properties become a clip on the scene timeline.
Direct polygon cubes, planes and cylinders with single-segment triangle-fan caps can supply
geometry to an otherwise uncached mesh. Bake IK, constraints, procedural animation and
unsupported deformers, construction history and external references into the keys or geometry
used at import.

Blender imports polygon meshes, shared mesh data, the object hierarchy, vertex colors, smoothing,
render UVs, per-face material assignments and relative shape keys from `.blend` files. It also
imports perspective and orthographic cameras, point, spot, sun and area lights, directly linked
Principled shader parameters and supported packed or external image textures. Normal maps
generate a tangent frame on the imported UVs. The saved view
layer's default viewport visibility selects the visible objects. Hidden parents still transform
their visible children. Objects parented to bones follow their poses. Armature modifiers that use
vertex groups bind meshes to their pose bones. Legacy and slotted Actions provide clips
for object transforms, pose bone transforms and relative shape key weights, timed by the scene's
frame rate. The source Actions of NLA strips import as separate clips. Bake constraints, drivers
and NLA timeline effects into Actions for playback outside Blender. Apply procedural geometry
and other modifiers when their result needs to be part of the imported mesh. Files can be raw
or compressed with Zstandard or gzip.

Points and lines sit beside the triangles of a mesh, in [[Prism.Mesh.marks]]. Each
[[Prism.MarkSet]] is drawn with one material and optional colors, at a size in pixels or in scene
units. Marks follow the node of their mesh, its visibility and its material variants, and are
picked like surfaces. They are not lit, cast no shadow and do not show in ray-traced reflections. The curves
of OBJ and FBX files are left out and counted in [[Prism.Scene.skippedPrimitives]].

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

glTF, FBX and COLLADA animations, skins and morph targets import with the scene. A clip also animates the
visibility of nodes and the properties of materials, lights and cameras that
[[Prism.AnimationPath]] lists. [[Prism.View.setAnimation]] poses
the scene of a view with [[Prism.AnimationPlayer]]s, advanced by their owner:

```swag
var player = Prism.AnimationPlayer{clip: 0}
player.advance(elapsedSeconds, scene.animations[0].duration())
let players: [1] Prism.AnimationPlayer = [player]
view.setAnimation(players)
```

[[Prism.SceneCameras]] keeps the cameras of a scene, perspective and orthographic, with the clips
that move them or change their optics. An [[Prism.OrbitCamera]] whose `halfHeight` is positive shows
an orthographic view.

[[Prism.View.setVariant]] shows the scene with the materials of one of its [[Prism.Scene.variants]].

To pose many copies of a scene in one [[Prism.RenderWorld]], build one [[Prism.AnimationRig]] from
it, one [[Prism.AnimationInstance]] per copy, and evaluate them with an [[Prism.Animator]], which
splits the work into task-graph jobs. A posed node moves everything it places, its mesh
instances and its light alike. Skinning and morphing run in the vertex shader.

[[Prism.EnvironmentBaker]] prefilters an equirectangular HDR image, such as a Radiance `.hdr`
file decoded by [[Pixel.Image]], into an [[Prism.Environment]] for image-based lighting: a
specular cube by roughness, spherical harmonics for diffuse light, and a split-sum BRDF table.
Shaders evaluate it after the Khronos glTF Sample Viewer.
The renderer lights every scene this way: with a procedural neutral studio by default, or with
the image given to [[Prism.Renderer.setEnvironment]]. Baked environments are kept on disk, keyed
by their image, their options, the device and the filter shaders, so that a later run uploads
them instead of baking them again ([[Prism.RendererOptions]]); a worker writes them, and the
local budget of the cook cache evicts the least recently used. Its materials follow the Sample Viewer
too, from the metallic-roughness core to every ratified `KHR_materials_*` extension. Each
combination of features has its own shaders. Interactive views build these in the background.

glTF coordinates are right-handed, Y up, and measured in meters. OBJ leaves axes and units to the
exporter, so its coordinates are preserved as authored, as are those of STL and PLY. 3MF declares
both: it is converted from Z up and its unit to Y up and meters. FBX declares its axes and unit too,
and is converted the same way, as does COLLADA. 3D Studio files have Z up and no unit: they
are turned to Y up at their own size. Colors in materials are linear. A
[[Prism.View]] owns its graphics context and must be used from one thread at a time. Importers and
backends report malformed input and driver failures through `fail`.

## Choose a backend

Both backends live under `src/device/<api>/`, and each keeps the raw machinery of its API in a
folder of its own, so the device layer is the one place that names a graphics API:

- `device/vulkan/` is the Vulkan 1.3 backend. Its native bindings are in
  `device/vulkan/api/` ([[Prism.Vulkan]]). Its shaders are written in Swag, and the compiler `swc`, which
  Prism holds, turns them into SPIR-V.
- `device/cpu/` is the software backend. It runs on [[Prism.SoftGpu]], in `device/cpu/softgpu/`,
  with no driver and no GPU.

[[Pixel]] follows the same layout for its 2D backends: `src/device/cpu/` and `src/device/ogl/`,
with the OpenGL bindings in `src/device/ogl/api/`.

## Vulkan bindings

[[Prism.Vulkan]] is the canonical Vulkan binding surface that Prism's Vulkan device backend is
written on, kept in `src/device/vulkan/api/` so that only the backend names it.

The bindings cover Vulkan 1.0 to 1.3 and the extensions an engine needs: the surface and
swapchain extensions (Win32, XCB, Xlib, Wayland), portability enumeration, dynamic rendering,
synchronization2, timeline semaphores, descriptor indexing, push descriptors, buffer device
addresses, maintenance4 and maintenance5, mesh shaders, acceleration structures and ray queries
(declarations only), external memory and semaphore extensions for file descriptors and Win32
handles, debug utils, and depth clip control, which lets pipelines take OpenGL clip coordinates.
They are
generated by `tools/std/vulkan/generate-bindings.py` from the [Khronos registry](https://registry.khronos.org/vulkan/)
`vk.xml`, pinned by tag and hash, and follow it: `Vk*` types, `VK_*` constants and enum values,
and one `PFN_vk*` function type per command keep their registry names, widths and pointer
shapes. Handles are distinct types, enums and flag bits are Swag enums, and every structure
with an `sType` starts with the right value, so a default-initialized structure is ready to fill.
Declarations are filed by the core version or extension vendor that introduces them.

Vulkan is loaded at run time. [[Prism.Vulkan.Loader.load]] opens the system loader
(`libvulkan.so.1` on Linux, `vulkan-1.dll` on Windows) and resolves the commands that need no
instance. [[Prism.Vulkan.Loader.loadInstance]] and [[Prism.Vulkan.Loader.loadDevice]] then resolve one
[[Prism.Vulkan.InstanceTable]] per instance and one [[Prism.Vulkan.DeviceTable]] per device: device commands
come from `vkGetDeviceProcAddr` and call the driver directly, without the loader trampoline.
Commands of Vulkan 1.0 to 1.3 are always present in a table, and loading fails without them;
extension commands are nullable and are null when the extension is not enabled.
[[Prism.Vulkan.Loader.process]] returns the one loader of the process, loaded by its first call, for
programs that open several instances or devices.

```swag
using Prism.Vulkan

let loader = try Vulkan.Loader.load()
with var application: VkApplicationInfo
{
    .apiVersion = VK_API_VERSION_1_3
}

var createInfo: VkInstanceCreateInfo
createInfo.pApplicationInfo = ref application
var instance: VkInstance
try Vulkan.check(loader.globalTable.vkCreateInstance(ref createInfo, null, ref instance))
let vki = try loader.loadInstance(instance)
defer vki.vkDestroyInstance(instance, null)
let devices = try Vulkan.enumerate!{VkPhysicalDevice}(func|enumerateDevices = vki.vkEnumeratePhysicalDevices, instance|(count: *u32, items: maybe [*] VkPhysicalDevice)->VkResult => enumerateDevices(instance, count, items))
```

[[Prism.Vulkan.Shader.Reflection]] reads what a SPIR-V module declares. [[Prism.Vulkan.PipelineLayout.create]]
turns a [[Prism.Vulkan.Shader.Layout]] into descriptor set layouts and a pipeline layout, and
[[Prism.Vulkan.descriptorType]] and [[Prism.Vulkan.shaderStages]] translate its resource kinds and stages.

Commands report errors through their `VkResult`; [[Prism.Vulkan.check]] turns an error code into a
[[Prism.Vulkan.ResultError]]. Ownership follows the Vulkan specification: every created object must be
destroyed by the caller before its parent, and the [[Prism.Vulkan.Loader]] must outlive every table.

## SoftGpu

[[Prism.SoftGpu]] is a software GPU: a SPIR-V interpreter, a sampler, a rasterizer and an output merger
written in Swag.

It runs shaders without a graphics driver. A caller gives it SPIR-V,
binds buffers, textures and samplers through [[Prism.SoftGpu.Spirv.IBindings]], then executes compute
dispatches and draws. It uses [[Core.Math]] for floating-point operations and runs entirely on the
CPU.

## Stream and cook assets

The asset pipeline lives here, beside the renderer that uses it most, and talks to no graphics
API: [[Prism.Streaming]] and [[Prism.Cook]] stay free of the device layer, so a tool, a server or
a future engine that cooks other kinds of assets plugs its own resource kinds in.

- [[Prism.Streaming]] schedules reads. [[Prism.Streaming.Loader]] takes requests for byte
  ranges of named resources, each with a priority, dependencies, a coalescing key and an optional
  decode function, reads them in batches through an [[Prism.Streaming.ISource]]
  ([[Prism.Streaming.FileSource]] on `io_uring` or I/O threads,
  [[Prism.Streaming.MemorySource]]), decodes them on worker threads and delivers them through
  [[Prism.Streaming.Loader.pump]] on the thread the owner chooses.
- [[Prism.Streaming.Pack]] is the cooked container, the storage counterpart of a source: one
  versioned file of named resources cut in chunks that are each compressed and checked alone, so
  that any range is read and decompressed chunk by chunk.
  [[Prism.Streaming.Pack.Writer]] writes one, [[Prism.Streaming.Pack.Index]] reads its tables
  and [[Prism.Streaming.Pack.Source]] serves it to a loader. The guide below describes the
  format.
- [[Prism.Cook]] derives packs from sources. [[Prism.Cook.Cache]] finds a result by a key
  that hashes the content of its inputs in local, baked and shared tiers, and
  [[Prism.Cook.Graph]] cooks a hierarchy of assets, dependencies first, each key once.
  [[Prism.ShaderCache]] cooks the shaders in Swag into SPIR-V the same way.

```swag
var memory: Prism.Streaming.MemorySource
memory.add("greeting", "hello")
var loader = Prism.Streaming.Loader.create({manual: true})
let request = loader.request({source: ref memory, resource: "greeting", size: 5})
var delivered: Array!{Prism.Streaming.Request}
loader.pump(ref delivered)
Swag.assert(loader.state(request) == .Ready and cast(string, loader.data(request)) == "hello")
loader.release(request)
```

A loader, a pack source and a cook cache must not move once they are in use. Reads and cooks
report missing files, damaged packs and failed decodes through `fail` or through the failed state
of their request; a damaged or foreign cooked result is a miss, never an error.
*/

#import("core")
#import("compiler")
#import("gui")
#import("pixel")
#import("truetype")

#static if #os == Swag.TargetOs.Linux
{
    #import("linux")
}
#static if #os == Swag.TargetOs.Windows
{
    #import("win32")
}

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Prism"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/std/modules/prism"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.prism"
    cfg.genDoc.titleContent = "Prism"
    cfg.genDoc.titleToc     = "Prism documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
