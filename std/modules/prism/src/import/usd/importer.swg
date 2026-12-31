#global namespace Usd

using Core, Core.Math

// Builds the scene of the composed stage `stage`, reading its textures from `source`. `variants`
// are the other looks of the stage.
func buildScene(stage: Layer, source: IAssetSource, options: ImportOptions, variants: [..] const MaterialVariant = [])->Scene fail
{
    var builder = SceneBuilder{stage: ref stage, source: source, options: options, variants: variants}
    for ref variant in variants
    {
        builder.scene.variants.add(variant.name)
    }

    builder.indexChildren()
    builder.primNodes.resize(stage.prims.count)
    builder.primNodes.fill(NoNode)

    // Numbers of the layer that make no sense leave the defaults of OpenUSD.
    func setting(stage: *const Layer, name: string, fallback: f64)->f64
    {
        let value  = stage.field(name)
        let number = value != null ? value.number(0) : 0
        return number > 0 and Math.isFinite(cast(f32, number)) ? number : fallback
    }

    let framesPerSecond = setting(ref stage, "framesPerSecond", 24)
    builder.timeScale     = 1 / setting(ref stage, "timeCodesPerSecond", framesPerSecond)
    builder.metersPerUnit = setting(ref stage, "metersPerUnit", builder.metersPerUnit)
    if let start = stage.field("startTimeCode") where Math.isFinite(start.number(0))
    {
        builder.timeStart = start.number(0)
    }

    var reader = SceneReader.create(ref builder)
    try reader.run()
    reportSplines(ref builder)
    builder.publishAnimation()
    try finishSkeletons(ref builder)
    return #move builder.scene
}

// Lists the spline animation of the stage, which no channel holds. Time samples are stronger than
// a spline, as in OpenUSD.
private func reportSplines(builder: *SceneBuilder)
{
    for ref prim in builder.stage.prims
    {
        for ref property in prim.properties where property.sampleCount() == 0
        {
            let spline = findField(property.metadata.toSlice(), "spline")
            if spline != null and spline.type == .Spline
            {
                builder.ignore("USD spline animation")
                return
            }
        }
    }
}

// Reads the root layer `bytes` and resolves its arcs. The layer goes with this function: the
// scene is built from the composed stage alone, which would otherwise sit beside it.
private func composeRoot(bytes: [..] const u8, identifier: string, source: IAssetSource, limits: ReadLimits)->Composition fail
{
    let root = try readLayer(bytes, identifier, limits)
    return try compose(root, source, limits)
}

// Builds the scene of `composition`, which lists the files that could not be read with the prim
// types it cannot hold.
private func importStage(composition: Composition, source: IAssetSource, options: ImportOptions)->Scene fail
{
    var result      = try buildScene(composition.layer, source, options, composition.variants.toSlice())
    for message in composition.missing
    {
        result.ignoredExtensions.add(deref message)
    }

    return result
}

/*
Imports Universal Scene Description stages, the built-in [[Prism.ISceneImporter]] for `.usda` text,
`.usdc` binary and `.usdz` package files, and for `.usd` files of either content. The encoding is
told by content.

The stage is composed first: sublayers, references, payloads, inherits, specializes, variants with
their authored selections, relocates, and instances, which share their meshes. Asset paths and
variant selections can be expressions of the `expressionVariables`, and value clips give their
samples to the attributes. The files it refers to must be
inside the base directory. One that cannot be read leaves its prims out and a message in
[[Prism.Scene.ignoredExtensions]], which also names each texture that cannot be read and each bound
material the stage does not define.

The scene then holds the stage at its `startTimeCode`:

- The hierarchy, in meters with Y up. A stage with other units or with Z up hangs from a node that
  converts it; one that gives no `metersPerUnit` is in centimeters, as OpenUSD reads it. Invisible
  prims are hidden nodes; guides, proxies and inactive prims are left out.
- Meshes, with a primitive per material subset; concave faces, holes, indexed primvars of every
  interpolation, normals, texture coordinates and display colors.
- Subdivision surfaces, Catmull-Clark, Loop and bilinear, brought to their limit with 16 quads for each
  one of the control mesh, or fewer when they are dense; with creases, corners, and joints and blend
  shapes. Their authored normals are left aside, as OpenUSD asks.
- The parametric shapes, tessellated, and point clouds, as one small tetrahedron per point.
- NURBS patches, tessellated and drawn whole when they are trimmed, and the surface of tetrahedral
  meshes.
- Basis, NURBS and Hermite curves, as tubes, or as ribbons when they have normals. Hair with too many of them is
  drawn with fewer and wider ones, listed as `UsdGeomBasisCurves density`.
- Point instancers, as nodes with instances. The instances of a skinned prototype share its pose; the
  lights, the cameras and the animated transforms of a prototype are left out, and listed. When the
  places, turns or scales of the instances change over time, each instance is a node that the clip moves,
  up to 16384 of them. Instances that change number or prototype stay as they start, and are listed.
- Distant, sphere, rect, disk and cylinder lights, in photometric units, and cameras.
- Dome lights, added up in [[Prism.Scene.environment]]. Their animation is listed.
- Skinning moves every gprim: a sample of curves or patches mixes the joints of the points it mixes. A
  solid has no point, so only joints that hold it whole move it; influences for each vertex leave it in
  its rest pose, and are listed.
- Blend shapes move meshes, point clouds, curves and patches, which keep their normal offsets only for
  meshes. The animated points of a gprim with blend shapes are listed, as are the shapes of a solid.
- Skeletons, blend shapes with their inbetweens, and materials with their UDIM tiles. The
  `UsdPreviewSurface` network of a material is read, unless its MaterialX network says more, at any
  time, and holds only known nodes.
- The variant sets that only choose materials, as [[Prism.Scene.variants]]. The materials the stage
  selects are the ones without a variant; a selected variant named `default` is not listed. Any
  other variant set stays with its selection, and is listed in [[Prism.Scene.ignoredExtensions]].
- The animation of transforms, visibility, skeletons, blend shapes and the points of gprims, as one clip. A
  transform stack that is not a translation, a rotation and a scale is sampled, and loses its shear
  if it has one. The points of a mesh become morph targets, one per sample, as do the widths of points
  and curves and the tangents and normals of curves. The size of a solid, the faces of a mesh and the
  primvars that change over time stay as they start, and are listed.
- In the same clip, the time samples of lights, cameras and constant shader inputs, converted as the
  values at rest are: an exposure becomes an intensity, a focal length a field of view. Keyframes
  are added where the conversion bends, and what USD holds is held. The kind of a light, the
  projection of a camera, the images of a material, their tiles and the turn of their coordinates do
  not change; their time samples are listed in [[Prism.Scene.ignoredExtensions]]. The size of a light
  does not follow an animated scale.

Spline animation, primvars read by a shader other than the display color, per-instance primvars of a
point instancer, the texture of a rect light, the focus and IES of a light and its diffuse and specular
multipliers have no place in the scene either, and are listed.

Volumes and the other prim types without a counterpart are listed once in
[[Prism.Scene.ignoredExtensions]], by their schema, as in `UsdVolVolume`.

Prims that are not nodes, as shaders, and decoded values are bounded too: 16 prims for each node of
[[Prism.ImportOptions.maxNodes]] and 65536 more, and 4 times [[Prism.ImportOptions.maxInputBytes]]
and 64 MB more of values.

A malformed file reports `InvalidFormatError`, a feature that cannot be read `UnsupportedFormatError`,
and a document beyond an [[Prism.ImportOptions]] limit `OverflowError`. Every message names the
faulty element, as in `USD mesh /World/Body has a vertex index 9 at corner 3 beyond its 8 points`.
*/
public struct Importer {}

public impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"USD - Universal Scene Description", ".usd;.usda;.usdc;.usdz"}

    // A package is a ZIP archive, whose first file is the root layer of the document.
    mtd impl matches(head: [..] const u8)->bool
    {
        const NameLength = 26_u64
        const Name       = 30_u64
        if isText(head) or isCrate(head)
        {
            return true
        }

        if not isPackage(head) or head.count < Name
        {
            return false
        }

        let end   = Name + Math.make16(head[NameLength + 1], head[NameLength])
        let first = head[Name until Math.min(end, head.count)]
        return Utf8.endsWith(first, ".usda") or
               Utf8.endsWith(first, ".usdc") or
               Utf8.endsWith(first, ".usd")
    }

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("USD input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
        }

        let limits = ReadLimits.ofImport(options)
        if isPackage(bytes)
        {
            var source = try PackageSource.open(bytes)
            let name   = source.package.defaultLayer()
            let member = try source.package.read(name)
            if member == null
            {
                fail invalidError("USD package has no root layer")
            }

            let composition = try composeRoot(member, name, ref source, limits)
            return try importStage(composition, ref source, options)
        }

        var source     = FileSource.create(baseDirectory, options.maxInputBytes, bytes.count)
        let identifier = Path.fileName(options.documentPath.count ? options.documentPath : null) orelse "document"
        let composition = try composeRoot(bytes, identifier, ref source, limits)
        return try importStage(composition, ref source, options)
    }
}
