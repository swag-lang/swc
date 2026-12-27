#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

const EditorPackages = Prism.SceneFormat{name: "Unreal editor packages", extensions: ".umap;.uasset;.uproject"}

private const MaximumSceneNodes     = 65536_u64
private const MaximumSceneVertices  = 3_000_000_u64
private const MaximumSceneInstances = 1_000_000_u32

struct OpenedScene
{
    scene:                Prism.Scene
    missing:              u32
    substituteMeshes:     u32
    missingMaterials:     u32
    approximateMaterials: u32
    skyIntensity:         f32 = -1
}

private struct SceneReader
{
    result:          OpenedScene
    root:            String
    loaded:          HashTable!{String, s32}
    variants:        HashTable!{String, u32}
    materialLibrary: MaterialLibrary
    lighting:        LightingReader
    surfaces:        MapSurfaces
    meshSlots:       Array!{Array!{u32}}
    lightmapUvSets:  Array!{s32}
    unresolved:      HashSet!{String}
    vertices:        u64
    instances:       u32
    galleryX:        f32
    lastAssetError:  String
}

struct Component
{
    mesh:        s32
    parent:      s32
    translation: Vector3
    rotation:    Vector3
    scale:       Vector3 = {1, 1, 1}
    visible:     bool    = true
    overrides:   Array!{s32}
}

// Opens the editor scene or mesh without starting any process.
func load(fileName: string)->OpenedScene fail
{
    let path      = try Path.absolute(fileName)
    let folder    = Path.directoryName(path) orelse "."
    let extension = Path.lowercaseExtension(path)
    var reader    = SceneReader{root: findContentRoot(folder)}
    if extension != ".uasset"
    {
        reader.materialLibrary.sideLimit = 2048
    }

    if extension == ".umap"
    {
        try reader.addMap(path)
    }
    else if extension == ".uasset"
    {
        try reader.addAsset(path, gallery: false)
    }
    else
    {
        let content = Path.combine(folder, "Content")
        if Directory.exists(content)
        {
            reader.root = content
        }

        try reader.addProject()
    }

    try checkCancellation()
    reader.surfaces.finish(ref reader.result.scene)
    if reader.result.scene.meshes.isEmpty() and reader.result.scene.waterSurfaces.isEmpty()
    {
        if not reader.lastAssetError.isEmpty()
        {
            fail UnsupportedFormatError{Errors.mkString(reader.lastAssetError)}
        }

        fail UnsupportedFormatError{"The Unreal package has no supported placed geometry."}
    }

    reader.result.missing              = cast(u32, reader.unresolved.count)
    reader.result.missingMaterials     = cast(u32, reader.materialLibrary.missing.count)
    reader.result.approximateMaterials = cast(u32, reader.materialLibrary.incomplete.count)
    reader.result.skyIntensity         = reader.lighting.skyIntensity
    if reader.result.skyIntensity > 0
    {
        try reader.lighting.addDaylight(ref reader.result.scene)
    }

    reader.result.scene.generateTangents()
    return #move reader.result
}

private func findContentRoot(folder: string)->String
{
    var current = String.from(folder)
    while not current.isEmpty()
    {
        if Latin1.compare(Path.fileName(current) orelse "", "Content", ignoreCase: true) == 0
        {
            return #move current
        }

        let parent = Path.directoryName(current) orelse ""
        if not parent.count or parent == current
        {
            break
        }

        current = String.from(parent)
    }

    return String.from(folder)
}

private impl SceneReader
{
    mtd addProject() fail
    {
        let maps = try Directory.enumerate(.root, {matchExtension: ".umap", recurse: true, wantDirectories: false})
        if maps.count == 1
        {
            try .addMap(maps[0].fullName)
            return
        }

        if maps.count > 1
        {
            fail UnsupportedFormatError{"This Unreal project has several maps. Open the desired .umap file."}
        }

        let files = try Directory.enumerate(.root, {matchExtension: ".uasset", recurse: true, wantDirectories: false})
        for file in files
        {
            try checkCancellation()
            catch .addAsset(file.fullName, gallery: true) as error
            {
                .lastAssetError = String.from(Errors.message(error))
            }
        }
    }

    mtd addAsset(path: string, gallery: bool) fail
    {
        var package = try Package.load(path)
        for object, index in package.exports where package.className(object) == "StaticMesh"
        {
            let meshIndex = try .addMesh(ref package, index)
            var node      = Prism.Node{name: String.from(package.name(object.nameIndex)), mesh: meshIndex}
            if gallery
            {
                let bounds = .result.scene.meshes[meshIndex].bounds()
                node.translation = {.galleryX - bounds.min.x, -bounds.min.y, 0}
                .galleryX        += (bounds.max.x - bounds.min.x) * 1.2 + 0.25
            }

            .result.scene.roots.add(cast(u32, .result.scene.nodes.count))
            .result.scene.nodes.add(#move node)
        }
    }

    mtd addMap(path: string) fail
    {
        let package = try Package.load(path)
        .lighting.extendedExposure = extendedExposure(.root, package.version != 0)
        try .addComponents(ref package)

        // World Partition and One File Per Actor put each actor in an editor package.
        let prefix = .root.toString()
        if path.count > prefix.count + 1 and
           Utf8.startsWith(path, prefix) and
           Path.isDirectorySeparator(path[prefix.count])
        {
            let relative = path[prefix.count + 1 to]
            let stem     = relative[until relative.count - 5]
            let actors   = Path.combine(Path.combine(.root, "__ExternalActors__"), stem)
            if Directory.exists(actors)
            {
                let files = try Directory.enumerate(actors, {matchExtension: ".uasset", recurse: true, wantDirectories: false})
                for file in files
                {
                    try checkCancellation()
                    catch
                    {
                        let actor = try Package.load(file.fullName)
                        try .addComponents(ref actor)
                    } as error
                    {
                        .lastAssetError = String.from(Errors.message(error))
                        .unresolved.add(file.fullName)
                    }
                }
            }
        }
    }

    mtd addComponents(package: *const Package) fail
    {
        var nodeIndices: Array!{s32}
        nodeIndices.resize(package.exports.count)
        Slice.fill(nodeIndices.toSlice(), -1)
        var landscape: LandscapeReader
        for object, index in package.exports where not (object.flags & 0x30)
        {
            try checkCancellation()
            let kind = package.className(object)
            if kind == "StaticMeshComponent" or lightComponentKind(kind) != .None
            {
                let node = try .addComponent(package, ref nodeIndices, index, 0)
                if kind == "StaticMeshComponent" and isWaterPlane(package, object)
                {
                    catch .placeWaterPlane(package, object, cast(u32, node)) as error
                    {
                        .lastAssetError = String.from(Errors.message(error))
                    }
                }
            }
            else if kind == "CameraComponent"
            {
                catch
                {
                    var camera = try readMapCamera(package, object)
                    let node   = try .addComponent(package, ref nodeIndices, index, 0)
                    if .result.scene.nodes.count < MaximumSceneNodes
                    {
                        attachMapCamera(ref .result.scene, cast(u32, node), #move camera)
                    }
                }
                {
                    // A camera with unsupported optics must not discard the placed geometry.
                    try checkCancellation()
                }
            }
            else if kind == "SkyLightComponent" or
                    kind == "ExponentialHeightFogComponent" or
                    kind == "PostProcessVolume" or
                    (kind == "BP_Sky_Sphere_C" and package.importPath(object.classIndex) == "/Engine/EngineSky/BP_Sky_Sphere")
            {
                try .lighting.readSceneLighting(ref .result.scene, package, object, kind)
            }
            else if kind == "LandscapeComponent" or
                    kind == "DecalComponent" or
                    kind == "WaterBodyOceanComponent" or
                    isInstancedMesh(kind)
            {
                catch
                {
                    let node = cast(u32, try .addComponent(package, ref nodeIndices, index, 0))
                    try .placeMapComponent(package, object, kind, node, ref landscape)
                } as error
                {
                    .lastAssetError = String.from(Errors.message(error))
                    .result.scene.skippedPrimitives += 1
                }
            }
        }

        catch readMapBuiltLighting(ref .result.scene, .root, package, nodeIndices.toSlice(), .lightmapUvSets.toSlice(), ref .lighting.bakedLights) as error
        {
            try checkCancellation()
            .lastAssetError = String.from(Errors.message(error))
        }
    }

    mtd placeMapComponent(package: *const Package, object: ObjectExport, kind: string, node: u32, landscape: *LandscapeReader) fail
    {
        switch kind
        {
        case "LandscapeComponent":
            let material = .materialLibrary.material(ref .result.scene, .root, package, try landscapeMaterialReference(package, object))
            var mesh     = try landscape.readMesh(package, object, .root, material)
            .result.scene.nodes[node].mesh = try .recordMesh(#move mesh, [0_u32])

        case "DecalComponent":
            try .placeDecal(package, object, node)

        case "WaterBodyOceanComponent":
            .surfaces.addWater(node, {}, true)

        default:
            let target = ref .result.scene.nodes[node]
            let mesh   = target.mesh
            target.mesh = Prism.NoMesh
            if mesh == Prism.NoMesh
            {
                return
            }

            var instances = try readMeshInstances(package, object, MaximumSceneInstances - .instances)
            if not instances.isEmpty()
            {
                .instances       += cast(u32, instances.count)
                target.mesh      = mesh
                target.instances = #move instances
            }
        }
    }

    mtd placeDecal(package: *const Package, object: ObjectExport, node: u32) fail
    {
        var source:    DecalSource
        var placement: Component
        var material = Prism.NoMaterial
        let path     = blueprintPath(package, object)
        if not path.isEmpty()
        {
            catch
            {
                let blueprint = try Package.load(try projectAsset(.root, path))
                let template  = blueprintComponent(ref blueprint, package.name(object.nameIndex), "DecalComponent")
                if template >= 0
                {
                    let defaults = blueprint.exports[cast(u64, template)]
                    try readComponent(ref blueprint, defaults, ref placement)
                    try readDecal(ref blueprint, defaults, ref source)
                    material = .materialLibrary.material(ref .result.scene, .root, ref blueprint, source.material)
                    source.materialSet = false
                }
            }
        }

        try readDecal(package, object, ref source)
        if source.materialSet
        {
            material = .materialLibrary.material(ref .result.scene, .root, package, source.material)
        }

        if material != Prism.NoMaterial
        {
            try readComponent(package, object, ref placement)
            let target = ref .result.scene.nodes[node]
            target.translation = placement.translation
            target.rotation    = unrealRotation(placement.rotation)
            target.scale       = placement.scale
            target.visible     = placement.visible
            .surfaces.addDecal(node, material, source)
        }
        else if .result.scene.nodes[node].visible
        {
            .result.scene.skippedPrimitives += 1
        }
    }

    mtd placeWaterPlane(package: *const Package, object: ObjectExport, node: u32) fail
    {
        var mesh = .result.scene.nodes[node].mesh
        if mesh == Prism.NoMesh
        {
            let blueprint = try Package.load(try projectAsset(.root, blueprintPath(package, object)))
            let template  = blueprintComponent(ref blueprint, package.name(object.nameIndex), "StaticMeshComponent")
            if template < 0
            {
                return
            }

            let reference = try blueprint.objectReference(blueprint.exports[cast(u64, template)], "StaticMesh")
            mesh = try .componentMesh(ref blueprint, reference)
        }

        if mesh != Prism.NoMesh
        {
            .result.scene.nodes[node].mesh = mesh
            .surfaces.addWater(node, .result.scene.meshes[mesh].bounds(), false)
        }
    }

    mtd addComponent(package: *const Package, nodeIndices: *Array!{s32}, index: u64, depth: u32)->s32 fail
    {
        if index >= package.exports.count or
           depth >= 128 or
           .result.scene.nodes.count >= MaximumSceneNodes
        {
            fail InvalidFormatError{"Invalid Unreal component hierarchy or scene node limit reached."}
        }

        let cached = nodeIndices[index]
        if cached >= 0
        {
            return cached
        }

        if cached == -2
        {
            fail InvalidFormatError{"Cyclic Unreal component attachments."}
        }

        nodeIndices[index] = -2
        defer #fail nodeIndices[index] = -1
        let object    = package.exports[index]
        let kind      = lightComponentKind(package.className(object))
        var source    = LightSource{}
        var component = Component{}
        if kind != .None
        {
            source    = try .lighting.readLight(.root, package, object, kind)
            component = source.component
        }
        else
        {
            try readComponent(package, object, ref component)
        }

        let parent = component.parent > 0 ? try .addComponent(package, nodeIndices, cast(u64, component.parent - 1), depth + 1) : -1
        let mesh   = try .applyOverrides(package, try .componentMesh(package, component.mesh), component.overrides.toSlice())
        var node   = Prism.Node{name: String.from(package.name(object.nameIndex)), mesh: mesh, visible: component.visible,
                                translation: component.translation, rotation: unrealRotation(component.rotation), scale: component.scale}
        let nodeIndex = cast(u32, .result.scene.nodes.count)
        .result.scene.nodes.add(#move node)
        if parent < 0
        {
            .result.scene.roots.add(nodeIndex)
        }
        else
        {
            .result.scene.nodes[cast(u64, parent)].children.add(nodeIndex)
        }

        if kind != .None
        {
            try .lighting.addLight(ref .result.scene, nodeIndex, source)
        }

        nodeIndices[index] = cast(s32, nodeIndex)
        return cast(s32, nodeIndex)
    }

    mtd componentMesh(package: *const Package, reference: s32)->u32 fail
    {
        if reference == 0
        {
            return Prism.NoMesh
        }

        if reference > 0 and cast(u64, reference) <= package.exports.count
        {
            return try .addMesh(package, cast(u64, reference - 1))
        }

        let imported = package.importPath(reference)
        if imported.isEmpty()
        {
            return Prism.NoMesh
        }

        let key = imported.toString()
        if let cached = .loaded.tryFind(key)
        {
            return cached.value < 0 ? Prism.NoMesh : cast(u32, cached.value)
        }

        var path: String
        catch
        {
            path = try projectAsset(.root, key)
        } as error
        {
            .lastAssetError = String.from(Errors.message(error))
        }

        var meshIndex: s32 = -1
        if not path.isEmpty() and File.exists(path)
        {
            catch
            {
                let asset = try Package.load(path)
                for object, index in asset.exports where asset.className(object) == "StaticMesh"
                {
                    meshIndex = cast(s32, try .addMesh(ref asset, index))
                    break
                }
            } as error
            {
                .lastAssetError = String.from(Errors.message(error))
            }
        }
        else
        {
            var substitute = stockMesh(key)
            if not substitute.primitives.isEmpty()
            {
                meshIndex = cast(s32, try .recordMesh(#move substitute, [0_u32]))
                .result.substituteMeshes += 1
            }
            else if not path.isEmpty()
            {
                .lastAssetError = Format.toString("Unreal mesh package is missing for %.", key)
            }
        }

        .loaded[String.from(key)] = meshIndex
        if meshIndex < 0
        {
            .unresolved.add(key)
            return Prism.NoMesh
        }

        return cast(u32, meshIndex)
    }

    mtd applyOverrides(package: *const Package, mesh: u32, references: [..] const s32)->u32 fail
    {
        if mesh == Prism.NoMesh or not references.count
        {
            return mesh
        }

        let slots    = ref .meshSlots[mesh]
        let original = ref .result.scene.meshes[mesh]
        var materials: Array!{u32}
        var key      = Format.toString("%", mesh)
        var changed  = false
        for primitive, index in original.primitives
        {
            let slot          = slots[index]
            let reference     = slot < references.count ? references[slot] : 0_s32
            let overrideIndex = .materialLibrary.material(ref .result.scene, .root, package, reference)
            let material      = overrideIndex != Prism.NoMaterial ? overrideIndex : primitive.material
            changed = changed or material != primitive.material
            materials.add(material)
            key += Format.toString("/%", material)
        }

        if not changed
        {
            return mesh
        }

        if let variant = .variants.tryFind(key)
        {
            return variant.value
        }

        var copy = deref original
        for ref primitive, index in copy.primitives
        {
            primitive.material = materials[index]
        }

        let index = try .recordMesh(#move copy, slots.toSlice(), .lightmapUvSets[mesh])
        .variants[key] = index
        return index
    }

    mtd addMesh(package: *const Package, index: u64)->u32 fail
    {
        var imported = try readMesh(package, index)
        for ref primitive, part in imported.mesh.primitives
        {
            let slot = imported.slots[part]
            if slot < imported.materials.count
            {
                primitive.material = .materialLibrary.material(ref .result.scene, .root, package, imported.materials[slot].reference)
            }
        }

        return try .recordMesh(#move imported.mesh, imported.slots.toSlice(), imported.lightmapUv)
    }

    mtd recordMesh(mesh: #move Prism.Mesh, slots: [..] const u32, lightmapUv: s32 = -1)->u32 fail
    {
        var count = 0_u64
        for ref primitive in mesh.primitives
        {
            count += primitive.positions.count
        }

        if count > MaximumSceneVertices - .vertices
        {
            fail OverflowError{"Unreal scene exceeds the preview vertex limit."}
        }

        .vertices += count
        let meshIndex = cast(u32, .result.scene.meshes.count)
        .result.scene.meshes.add(#move mesh)
        .lightmapUvSets.add(lightmapUv)
        var copy: Array!{u32}
        copy.add(slots)
        .meshSlots.add(#move copy)
        return meshIndex
    }
}

func readComponent(package: *const Package, object: ObjectExport, result: *Component) fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "StaticMesh":
            result.mesh = try value.number!{s32}()

        case "OverrideMaterials":
            let count = try value.count(4096)
            result.overrides.clear()
            for count
            {
                result.overrides.add(try value.number!{s32}())
            }

        case "AttachParent":
            result.parent = try value.number!{s32}()

        case "RelativeLocation":
            let v = try readVector(ref value)
            result.translation = {v.x * 0.01, v.z * 0.01, v.y * 0.01}

        case "RelativeRotation":
            result.rotation = try readVector(ref value)

        case "RelativeScale3D":
            let v = try readVector(ref value)
            result.scale = {v.x, v.z, v.y}

        case "bVisible":
            result.visible = property.truth

        default:
            break
        }
    }
}

func readVector(reader: *Archive)->Vector3 fail
{
    var values: [3] f32
    let double = reader.bytes.count == 24
    for ref value in values
    {
        deref value = double ? cast(f32, try reader.float64()) : try reader.float32()
        if not Math.isFinite(deref value)
        {
            fail InvalidFormatError{"Non-finite Unreal component transform."}
        }
    }

    return {values[0], values[1], values[2]}
}

func unrealRotation(rotation: Vector3)->Quaternion
{
    let pitch = Angle.fromDegrees(rotation.x * 0.5).radians
    let yaw   = Angle.fromDegrees(rotation.y * 0.5).radians
    let roll  = Angle.fromDegrees(rotation.z * 0.5).radians
    let sp    = Math.sin(pitch)
    let cp    = Math.cos(pitch)
    let sy    = Math.sin(yaw)
    let cy    = Math.cos(yaw)
    let sr    = Math.sin(roll)
    let cr    = Math.cos(roll)
    return {sr * cp * cy - cr * sp * sy, sr * sp * cy - cr * cp * sy,
            cr * sp * cy + sr * cp * sy, cr * cp * cy + sr * sp * sy}
}

func checkCancellation() fail
{
    if Swag.isCancelled()
    {
        fail Prism.ImportCancelledError{"Unreal import cancelled."}
    }
}
