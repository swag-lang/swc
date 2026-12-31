#global public
#global namespace ThreeDs

using Core, Core.Math, Prism.Usd

/*
Imports 3D Studio scenes, the built-in [[Prism.ISceneImporter]] for `.3ds` files.

The importer reads the meshes, with their smoothing groups and texture coordinates; the materials,
with their colors, highlights, transparency and glow, and the maps next to the file for color, opacity,
relief, highlights, shininess, glow and spherical reflections, the second texture being drawn over the first; omni and spot lights; cameras; and the keyframes. A mesh that the
keyframer places starts from its pivot, under the object that carries it. One it does not place
stays where the file has it.

Keyframes of positions, rotations, scales, visibility, light colors and cones, camera angles and the
targets that cameras and lights look at become one clip, thirty frames per second. Its splines are
sampled at every frame. Rotations turn evenly from one key to the next. Without the clip, the scene
is as at its first frame, while the vertices of the file are as at the frame it was saved on.

[[Prism.Scene.ignoredExtensions]] names what the scene lacks: automatic reflection maps, the
masks of the maps, a second texture placed apart from the first, morph animation, backgrounds, fog,
ambient light, the master scale, matte objects, procedural mesh data, light options, the material
and map effects without a counterpart, undefined materials, unreadable or unplaced textures, and
objects without a face or sharing a placed name.

A root node takes the scene from Z up to Y up. The format states no unit, so sizes are those of the
file.

A chunk that exceeds the one around it, a vertex or a face out of range, or nodes that form a cycle
report `InvalidFormatError`; a file beyond an [[Prism.ImportOptions]] limit reports `OverflowError`.
A map that is missing, unreadable or outside the directory of the file leaves the material its colors.
*/
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Autodesk 3D Studio", ".3ds"}

    mtd impl matches(head: [..] const u8)->bool
    {
        // The main chunk, then its version, the editor or the keyframer.
        if head.count < 8 or head[0] != 0x4D or head[1] != 0x4D
        {
            return false
        }

        let first = cast(u16, head[6]) | cast(u16, head[7]) << 8
        return first == 0x0002 or first == 0x3D3D or first == 0xB000
    }

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("3DS input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
        }

        var document: Document
        try document.read(bytes)
        if document.meshes.isEmpty() and document.lights.isEmpty() and document.cameras.isEmpty()
        {
            fail invalidError("3DS file contains no object")
        }

        var limits = options
        limits.maxVertices = Math.min(options.maxVertices, cast(u64, Swag.U32.Max - 1))
        limits.maxIndices  = Math.min(options.maxIndices, cast(u64, Swag.U32.Max - 1))
        var scene: Scene
        var budget  = Budget{limits.maxVertices, limits.maxIndices}
        var builder = SceneBuilder{document: ref document,
                                   options: limits,
                                   scene: ref scene,
                                   budget: ref budget,
                                   materials: {document: ref document,
                                               scene: ref scene,
                                               files: {baseDirectory: baseDirectory orelse ""},
                                               images: {options: limits, loadedBytes: bytes.count},
                                               hasFiles: baseDirectory != null}}
        try builder.run()

        // Loading textures stops early when cancelled, leaving the materials incomplete.
        try checkImportCancellation("3DS")
        scene.generateTangents()
        var vertices = 0_u64
        for ref mesh in scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                vertices += primitive.positions.count
            }
        }

        if vertices > limits.maxVertices
        {
            fail limitError("3DS tangents exceed the limit of % output vertices", limits.maxVertices)
        }

        return scene
    }
}
