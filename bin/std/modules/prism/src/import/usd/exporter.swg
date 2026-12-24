#global namespace Usd

using Core, Core.Math

// A file format of the USD family.
public enum FileFormat
{
    Text        // Readable text, `.usda`.
    Crate       // Compact binary, `.usdc`.
    Package     // A crate layer and its textures in one uncompressed archive, `.usdz`.
}

// Chooses what the USD exporter writes for the parts of a [[Prism.Scene]] that leave it a choice.
public struct ExportOptions
{
    public
    {
        metersPerUnit:      f64 = 1      // Meters in one unit of the scene, positive. It is recorded; no coordinate changes.
        timeCodesPerSecond: f64 = 60     // USD time codes per second, positive. Cubic spline keyframes are sampled at every code.
        animation:          u32 = 0      // Index in [[Prism.Scene.animations]] of the clip to write, or [[Prism.NoAnimation]] for none.
    }
}

// Encodes `scene` as a USD file in memory.
//
// USD holds one timeline, so a file holds one clip, the one [[Prism.Usd.ExportOptions.animation]]
// selects. Encode once per clip to keep all the clips of a scene. The default prim `/Scene` holds one `Xform` per node, except for the joints of a skin
// that carry nothing else: they are in its `Skeleton`. Names become USD identifiers, and the
// original stays in `displayName`. Geometry that several nodes place is stored once. The instances
// of a node become a `PointInstancer`.
//
// The clip animates nodes, lights, cameras and materials, in both networks of a material that has
// two. An attribute that is not in proportion to its property, such as a focal length, is sampled
// at every time code. Encoding fails with [[Core.Errors.UnsupportedFormatError]], and names the
// property, when the clip changes the range of a light, which has no USD attribute. Export such a scene with another clip or [[Prism.NoAnimation]].
//
// Materials become `UsdPreviewSurface` networks. That surface has no sheen, iridescence,
// anisotropy, volume, dispersion, diffuse transmission, specular tint, clearcoat normal or
// transmission texture, cannot multiply an opacity texture by the alpha of the base color texture,
// and shows vertex colors only when the base color is plain white. A
// material that uses one of these, at any time of the clip, also gets an OpenPBR network of MaterialX nodes, which
// [[Prism.Usd.Importer]] and the renderers that know MaterialX prefer. For the others, a
// transmitting surface becomes a transparent one, whose opacity is what it does not transmit.
// OpenPBR has its own models of sheen and of volumes, so another renderer shows these close to
// Prism, not equal; `prism:` attributes on the material keep what it has no input for. Unlit
// materials become emissive ones. An opacity texture that multiplies the alpha of the base color
// texture of one is baked with it into a new image, as large as the larger of the two. Encoding fails
// with [[Core.Errors.UnsupportedFormatError]], and names the material, when the two textures have
// different coordinate sets, transforms or wrap modes, or when the clip moves their coordinates.
//
// Material variants become the variants of a set named `materials` on the default prim, which
// selects its variant `default`: the scene without a variant.
//
// Tangents, texture filters, light ranges, the second face of area lights, the infinite far plane
// or free aspect ratio of a camera, and meshes, lights and cameras that no node places are left
// out.
//
// The environment of the scene becomes a dome light, whose panorama is an OpenEXR image.
//
// Images are encoded as PNG, or as OpenEXR when they are floating-point; one the importer left in
// its file is copied when it is a PNG, JPEG or OpenEXR image.
//
// Only a package can hold textures: `Text` and `Crate` fail with
// [[Core.Errors.UnsupportedFormatError]] for a scene whose materials read some, or that has an
// environment. Use
// [[Prism.Usd.save]], which writes them beside the layer. Encoding also fails when an index or an
// array length of the scene is inconsistent, when a primitive is still in its files
// ([[Prism.ImportOptions.deferMeshBuffers]]), and with [[Prism.ImportCancelledError]] when the work
// running it is asked to stop.
//
// ```swag
// let scene = try Prism.Scene.load("chair.glb")
// let bytes = try Prism.Usd.encode(scene, .Package)
// ```
public func encode(scene: Scene, format: FileFormat, options: ExportOptions = {})->Array!{u8} fail
{
    if format == .Package
    {
        var files = try encodeFiles(scene, "scene.usdc", "textures", .Crate, options)
        return try writePackage(files.toSlice())
    }

    var files = try encodeFiles(scene, "", "textures", format, options)
    if files.count > 1
    {
        fail unsupportedError("USD % data cannot hold the % textures of the scene; encode a package or save to a file",
                              format,
                              files.count - 1)
    }

    return #move files[0].bytes
}

// Saves `scene` to `fileName`, as [[Prism.Usd.encode]] encodes it.
//
// The extension selects the format: `.usda` text, `.usdc` or `.usd` crate, `.usdz` package. Any
// other fails with [[Core.Errors.UnsupportedFormatError]]. Except in a package, textures go to a
// directory beside the file, named after it: `chair.usda` reads `chair_textures/wood.png`. Files of
// that directory with the same names are replaced, and others are kept.
//
// Every file is written in full under a temporary name, then renamed, the layer last. A failure
// while encoding or writing leaves the files that were there before.
public func save(scene: Scene, fileName: string, options: ExportOptions = {}) fail
{
    let extension = Path.lowercaseExtension(fileName)
    var files: Array!{PackageFile}
    if extension == ".usdz"
    {
        files.add(PackageFile{Path.fileName(fileName) orelse "", try encode(scene, .Package, options)})
    }
    else if extension == ".usda" or extension == ".usdc" or extension == ".usd"
    {
        let format = extension == ".usda" ? FileFormat.Text : FileFormat.Crate
        let name   = Path.fileName(fileName) orelse ""
        let stem   = Path.fileNameWithoutExtension(fileName) orelse ""
        let folder = Format.toString("%_textures", stem)
        files = try encodeFiles(scene, name, folder, format, options)
    }
    else
    {
        fail unsupportedError("USD files have the extension .usda, .usdc, .usd or .usdz, not \"%\"", extension)
    }

    try writeFiles(files.toSlice(), Path.directoryName(fileName) orelse "")
}

// Converts `scene` to its layer, named `layerName`, followed by the textures it reads in
// `textureDirectory`.
private func encodeFiles(scene: Scene,
                         layerName,
                         textureDirectory: string,
                         format: FileFormat,
                         options: ExportOptions)->Array!{PackageFile} fail
{
    var writer = SceneWriter{scene: ref scene, options: options, textureDirectory: textureDirectory}
    try writer.write()

    var document: PackageFile
    document.path = layerName
    if format == .Text
    {
        document.bytes.add((try writeText(writer.layer)).toSlice())
    }
    else
    {
        document.bytes = try writeCrate(writer.layer)
    }

    var result: #returntype
    result.add(#move document)
    for ref texture in writer.textures
    {
        result.add(#move deref texture)
    }

    return result
}

// Writes `files` under `directory`, then renames them into place, the first one last: it refers to
// the others.
private func writeFiles(files: [..] const PackageFile, directory: string) fail
{
    let unique = Guid128.random()
    var temporaries: Array!{String}
    defer
    {
        // Those renamed are gone already.
        for temporary in temporaries
        {
            discard catch File.delete(deref temporary)
        }
    }

    for ref file in files
    {
        let target = Path.combine(directory, file.path)
        let parent = Path.directoryName(target) orelse ""
        if parent.count and not Directory.exists(parent)
        {
            try Directory.create(parent)
        }

        temporaries.add(Format.toString("%.%.tmp", target, unique))
        discard try File.writeAllBytes(temporaries.back(), file.bytes.toSlice())
    }

    for index in files.count
    {
        let last = files.count - 1 - index
        try File.move(Path.combine(directory, files[last].path), temporaries[last])
    }
}
