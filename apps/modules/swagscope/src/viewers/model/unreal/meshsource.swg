#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const MaximumMeshSourceBytes = 64 * 1024 * 1024_u64

private struct MeshSourceRecord
{
    RelativeFilename: String
    FileMD5:          String
}

// Reads an original source file from beside the package, using the checksum stored by Unreal.
// The preview uses its geometry and keeps material references from the Unreal static mesh.
func readMeshSource(package: *const Package, object: ObjectExport)->ImportedMesh fail
{
    let reference = try package.objectReference(object, "AssetImportData")
    if reference <= 0 or cast(u64, reference) > package.exports.count
    {
        fail UnsupportedFormatError{"The Unreal static mesh has no local asset import data."}
    }

    let source = package.exports[cast(u64, reference - 1)]
    let kind   = package.className(source)
    if kind != "InterchangeAssetImportData" and kind != "FbxStaticMeshImportData"
    {
        fail UnsupportedFormatError{"Unsupported Unreal static mesh import data."}
    }

    var archive = try package.objectData(source)
    let json    = try archive.text()
    let bytes   = cast([..] const u8, json.toString())
    var reader: Serialization.Read.Json
    let index = try reader.indexValues(bytes, 64)
    if index.count < 2 or index[0].kind != .Array or index[1].kind != .Object
    {
        fail InvalidFormatError{"Invalid Unreal static mesh source metadata."}
    }

    for element in index.toSlice()[2 to] where element.parent == 0
    {
        fail UnsupportedFormatError{"The Unreal static mesh has multiple source files."}
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let record = try decoder.readAll!{MeshSourceRecord}(bytes[index[1].start until index[1].end])
    defer Memory.delete(record)
    // Keep only the leaf. The editor's recorded directory may be on another computer.
    let original  = record.RelativeFilename.toString()
    let separator = Utf8.lastIndexOfAny(original, ['/'_rune, '\\'_rune])
    let name      = separator == Swag.U64.Max ? original : original[separator + 1 to]
    if not Path.isValidFileName(name) or Utf8.contains(name, ':'_rune) or
       not Path.hasExtension(name, ".fbx") or record.FileMD5.count != 32
    {
        fail UnsupportedFormatError{"The Unreal static mesh has no adjacent FBX source with a checksum."}
    }

    let path  = Path.combine(Path.directoryName(package.path) orelse ".", name)
    let info  = try File.info(path)
    if not info.size or info.size > MaximumMeshSourceBytes or
       info.attributes & (.Directory | .Device | .ReparsePoint)
    {
        fail UnsupportedFormatError{"The Unreal static mesh source is not a supported local file."}
    }

    let data  = try File.readAllBytes(path, MaximumMeshSourceBytes)
    let check = Hash.Md5.toString(Hash.Md5.compute(data.toSlice()))
    if Latin1.compare(record.FileMD5.toString(), check.toString(), ignoreCase: true) != 0
    {
        fail InvalidFormatError{"The FBX does not match the stored Unreal source checksum."}
    }

    var fbx:      Prism.Fbx.Importer
    let importer: Prism.ISceneImporter = ref fbx
    var scene = try importer.load(data.toSlice(), null, {
        maxInputBytes:  MaximumMeshSourceBytes,
        maxVertices:    MaximumMeshElements,
        maxIndices:     MaximumMeshElements * 3,
        maxNodes:       4096,
        maxInstances:   0,
        maxImagePixels: 1_048_576,
        maxImageBytes:  4_194_304})
    try checkCancellation()

    var nodeIndex = Swag.U64.Max
    for node, index in scene.nodes where node.mesh != Prism.NoMesh
    {
        if nodeIndex != Swag.U64.Max or node.skin != Prism.NoSkin or not node.instances.isEmpty()
        {
            fail UnsupportedFormatError{"The Unreal mesh source needs one rigid FBX mesh."}
        }

        nodeIndex = index
    }

    if nodeIndex == Swag.U64.Max or not scene.triangleCount()
    {
        fail UnsupportedFormatError{"The Unreal mesh source has no visible FBX mesh."}
    }

    let transforms = scene.worldTransforms()
    let world      = transforms[nodeIndex]
    let handedness = world.determinant()
    if not Math.isFinite(handedness) or handedness == 0
    {
        fail InvalidFormatError{"The Unreal mesh source has an invalid FBX transform."}
    }

    let normals  = world.inverted().transposed()
    var imported = ImportedMesh{geometry: .OriginalFbx, materials: try readStaticMaterialSlots(package, object)}
    imported.mesh.name = String.from(package.name(object.nameIndex))
    for ref primitive in scene.meshes[scene.nodes[nodeIndex].mesh].primitives
    {
        try checkCancellation()
        if not primitive.targets.isEmpty() or not primitive.influences.isEmpty()
        {
            fail UnsupportedFormatError{"The Unreal mesh source has deformable FBX geometry."}
        }

        let slotName = primitive.material < scene.materials.count ? scene.materials[primitive.material].name.toString() : ""
        var slot     = imported.materials.count <= 1 ? 0_u32 : Swag.U32.Max
        for material, index in imported.materials where slotName.count and material.imported == slotName
        {
            slot = cast(u32, index)
            break
        }

        if slot == Swag.U32.Max
        {
            for material, index in imported.materials where slotName.count and material.name == slotName
            {
                slot = cast(u32, index)
                break
            }
        }

        for ref position in primitive.positions
        {
            let point = world.transformPoint(deref position)
            if not point.isFinite()
            {
                fail InvalidFormatError{"The FBX transform puts an Unreal source vertex outside the finite range."}
            }

            deref position = point
        }

        for ref normal in primitive.normals
        {
            deref normal = normals.transformDirection(deref normal).normalizedOrZero()
        }

        if handedness < 0
        {
            for triangle in primitive.triangleCount()
            {
                let offset = triangle * 3
                let swap   = primitive.indices[offset + 1]
                primitive.indices[offset + 1] = primitive.indices[offset + 2]
                primitive.indices[offset + 2] = swap
            }
        }

        primitive.material = Prism.NoMaterial
        primitive.variants.clear()
        primitive.tangents.clear()
        imported.slots.add(slot)
        imported.mesh.primitives.add(#move deref primitive)
    }

    return #move imported
}
