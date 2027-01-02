#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

const EditorPackages = Prism.SceneFormat{name: "Unreal editor packages", extensions: ".umap;.uasset;.uproject"}

// Node and instance indices of the reader are signed and unsigned 32 bit numbers.
private const MaximumSceneNodes     = cast(u64, Swag.S32.Max)
private const MaximumSceneInstances = Swag.U32.Max

// Actor packages from which a map shows its first window of actors before it is complete. Those of a
// smaller map are all placed about as soon.
const FirstSceneActors = 4 * ActorWindow

// Attachments are followed by recursion, so a damaged chain must stop before the stack does.
private const MaximumComponentDepth = 1024_u32

struct OpenedScene
{
    scene:                Prism.Scene
    missing:              u32
    substituteMeshes:     u32
    missingMaterials:     u32
    approximateMaterials: u32
    omittedComponents:    u32     // Visible components the import could not place.
    skyAppearance:         SkyAppearance
    colorGrade:           ColorGrade
    report:               ImportReport
}

private struct SceneReader
{
    result:          OpenedScene
    mounts:          ProjectMounts
    loaded:          HashTable!{String, s32}
    blueprintMeshes: HashTable!{String, BlueprintMesh}
    unavailableBlueprints: HashSet!{String}
    variants:        HashTable!{String, u32}
    shadowlessMaterials: HashTable!{u32, u32}
    decallessMaterials:  HashTable!{u32, u32}
    materialLibrary: MaterialLibrary
    sequenceCollections: Array!{SequenceCollectionClip}
    lighting:        LightingReader
    tracesShadows:   bool                         // Local lights trace their shadows, which pass the components out of the traced scene.
    surfaces:        MapSurfaces
    attachments:     ActorAttachments
    meshSlots:       Array!{Array!{u32}}
    lightmapUvSets:  Array!{s32}
    unresolved:      HashSet!{String}
    mapStack:        Array!{String}
    mapsLoaded:      u32
    instances:       u32
    galleryX:        f32
    lastAssetError:  String
    batches:         [2] ActorBatch               // The packages read ahead: one is read while the scene places the other.
    placing:         u64 = 2                      // Position in `batches` of the one the scene places, or 2 outside of them.
    progress:        maybe *ImportProgress        // Where the import reports how far it has come.
    first:           maybe FirstScene             // Who still waits for the first actors, or null.
}

#[Swag.EnumFlags]
enum ComponentProperty: u16
{
    None        = 0
    Mesh        = 1 << 0
    Materials   = 1 << 1
    Translation = 1 << 2
    Rotation    = 1 << 3
    Scale       = 1 << 4
    Visibility  = 1 << 5
    CastShadow  = 1 << 6
    Decals      = 1 << 7
    Traced      = 1 << 8
}

struct Component
{
    written:     ComponentProperty
    mesh:        s32
    parent:      s32
    translation: Vector3
    rotation:    Vector3
    scale:       Vector3 = {1, 1, 1}
    visible:     bool    = true
    castShadow:  bool    = true
    decals:      bool    = true     // Whether the decals of the level are projected onto it.
    traced:      bool    = true     // Whether the rays that Unreal traces can hit it.
    overrides:   Array!{s32}
    primitive:   Array!{f32}        // Custom primitive data that the materials read.
    paint:       String             // Reference of the texture painted on the mesh.
}

impl Component
{
    mtd inheritPlacement(template: *const Component)
    {
        if not (.written & .Translation)
        {
            .translation = template.translation
        }

        if not (.written & .Rotation)
        {
            .rotation = template.rotation
        }

        if not (.written & .Scale)
        {
            .scale = template.scale
        }

        if not (.written & .Visibility)
        {
            .visible = template.visible
        }

        if not (.written & .CastShadow)
        {
            .castShadow = template.castShadow
        }

        if not (.written & .Decals)
        {
            .decals = template.decals
        }

        if not (.written & .Traced)
        {
            .traced = template.traced
        }

        if not .primitive.count
        {
            .primitive = template.primitive
        }
    }
}

private struct BlueprintMesh
{
    placement:         Component
    mesh:              u32 = Prism.NoMesh
    meshWithMaterials: u32 = Prism.NoMesh
    instances:         Array!{Transform3}     // Placements of an instanced component,
    instanceSeed:      u32                    // the seed of their random values,
    instanceEnd:       f32                    // and the distance that hides them, or 0.
}

// Takes a scene out of its argument.
alias FirstScene = func||(*OpenedScene)

// Opens the editor scene or mesh without starting any process.
//
// `progress` receives the advance of the import. For a map of many actors, `first` receives once,
// on this thread, a scene of the first ones, long before the function returns the complete scene.
func load(fileName: string, progress: maybe *ImportProgress = null, first: maybe FirstScene = null)->OpenedScene fail
{
    let path      = try Path.absolute(fileName)
    let folder    = Path.directoryName(path) orelse "."
    let extension = Path.lowercaseExtension(path)
    var reader    = SceneReader{mounts: try ProjectMounts.open(folder, extension == ".uproject"), progress: progress, first: first}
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
        try reader.addProject(Path.fileNameWithoutExtension(path) orelse "")
    }

    return try reader.finish(path)
}

private impl SceneReader
{
    // Resolves what depends on every actor, and takes the scene of the map or asset `path`.
    mtd finish(path: string)->OpenedScene fail
    {
        try checkCancellation()
        .report(.Finishing)
        .surfaces.finish(ref .result.scene)
        if .result.scene.meshes.isEmpty() and .result.scene.waterSurfaces.isEmpty()
        {
            if not .lastAssetError.isEmpty()
            {
                fail UnsupportedFormatError{Errors.mkString(.lastAssetError)}
            }

            fail UnsupportedFormatError{"The Unreal package has no supported placed geometry."}
        }

        .result.missing                  = cast(u32, .unresolved.count)
        .result.missingMaterials         = cast(u32, .materialLibrary.missingMaterials.count)
        .result.approximateMaterials     = cast(u32, .materialLibrary.incomplete.count)
        .result.report.file              = String.from(Path.fileName(path) orelse path)
        .result.report.levels            = .mapsLoaded
        .result.report.instances         = .instances
        .result.report.inlineTextureBytes = .materialLibrary.textureBytes
        .result.report.materialShaders    = .result.scene.materialShaders.count
        .result.report.missingTextures    = .materialLibrary.missingTextures.count

        for file in .result.scene.imageFiles where not file.path.isEmpty()
        {
            .result.report.streamedImages += 1
            .result.report.streamedImageBytes += file.size
        }

        for ref mesh in .result.scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                .result.report.inlineVertices   += primitive.positions.count
                .result.report.streamedVertices += primitive.deferred.vertexCount
            }
        }

        .result.colorGrade = try .lighting.readColorGrade(ref .mounts, ref .result.report, .mapsLoaded > 0)
        if .mapsLoaded
        {
            .lighting.finishMetering(ref .result.scene, ref .result.colorGrade)
        }

        try applySequenceCollections(ref .result.scene, ref .sequenceCollections,
                                     .materialLibrary.collectionUses.toSlice(), ref .result.report)
        .lighting.settleLayerSkies()
        if .lighting.skyLights > 1
        {
            removeAmbiguousSkyTracks(ref .result.scene, ref .result.report)
        }
        .result.report.finish(#move .materialLibrary.report)

        var skyIntensity = .lighting.skyIntensity
        let hasBakedSky = .lighting.bakedSky.isValid()
        if skyIntensity > 0 or .lighting.atmosphere.present or hasBakedSky
        {
            try .lighting.addDaylight(ref .result.scene)
        }
        if .lighting.skyCube.isValid() and not .result.scene.environment.isValid()
        {
            // Nothing shows this cubemap: the level has no sky of its own, and stays black behind its surfaces.
            .result.scene.environment = #move .lighting.skyCube
            .result.skyAppearance     = {present: true, luminance: {}}
        }
        else if .result.scene.environment.isValid()
        {
            if hasBakedSky
            {
                .result.skyAppearance.present = true
            }
            else if .lighting.atmosphere.present and not .lighting.sky.present
            {
                .result.skyAppearance = .lighting.atmosphere
            }

            if .result.skyAppearance.present
            {
                skyIntensity = Math.max(0, skyIntensity)
            }
        }

        if skyIntensity >= 0
        {
            .result.scene.environmentIntensity = skyIntensity
        }

        .result.scene.generateTangents()
        return #move .result
    }

    mtd addProject(project: string) fail
    {
        let startup = try projectStartupMap(ref .mounts)
        if not startup.isEmpty()
        {
            try .addMap(startup)
            return
        }

        // Template projects often keep the engine's default map and ship
        // unrelated starter maps alongside the project's own root level.
        let rootMap = Path.combine(.mounts.game, Format.toString("%.umap", project))
        if File.exists(rootMap)
        {
            try .addMap(rootMap)
            return
        }

        let maps = try Directory.enumerate(.mounts.game, {matchExtension: ".umap", recurse: true, wantDirectories: false})
        if maps.count == 1
        {
            try .addMap(maps[0].fullName)
            return
        }

        if maps.count > 1
        {
            fail UnsupportedFormatError{"This Unreal project has several maps. Open the desired .umap file."}
        }

        var files = try Directory.enumerate(.mounts.game, {matchExtension: ".uasset", recurse: true, wantDirectories: false})
        files.sort(func(a, b)->s32 => Latin1.compare(a.fullName, b.fullName))
        for file in files
        {
            try checkCancellation()
            if .result.scene.nodes.count >= MaximumSceneNodes
            {
                .result.report.add(.mounts.game, .Mesh, .Unavailable, "The Unreal gallery reached its node limit.")
                break
            }

            catch .addAsset(file.fullName, gallery: true) as error
            {
                .lastAssetError = String.from(Errors.message(error))
            }
        }
    }

    mtd addAsset(path: string, gallery: bool) fail
    {
        let package = try loadAssetFile(ref .mounts, path)
        for object, index in package.exports where package.className(object) == "StaticMesh" or
                                                   package.className(object) == "SkeletalMesh"
        {
            if .result.scene.nodes.count >= MaximumSceneNodes
            {
                fail OverflowError{"The Unreal gallery reached its node limit."}
            }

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

    mtd addMap(path: string, parent = -1_s32, transform = Transform3.Identity) fail
    {
        try checkCancellation()
        for active in .mapStack where Path.equals(active.toString(), path)
        {
            fail InvalidFormatError{"Cyclic Unreal sublevel reference."}
        }

        .mapStack.add(String.from(path))
        defer .mapStack.removeBack()
        .mapsLoaded += 1

        var levels: Array!{MapLevel}
        var rootNode = parent
        scope
        {
            let package = try Package.load(path)
            if .mapStack.count == 1
            {
                .lighting.extendedExposure = extendedExposure(.mounts.game, package.version != 0)
                .lighting.projectLook = projectLook(.mounts.game)
                .tracesShadows = projectTracesShadows(.mounts.game)
                .result.scene.rayVisibility = projectRayVisibility(.mounts.game)
                catch
                {
                    .result.report.partition = try PartitionSettings.read(ref package)
                } as error
                {
                    .result.report.add(path, .Sublevel, .Unavailable, Errors.message(error))
                }
            }
            else
            {
                rootNode = try .addLevelNode(path, parent, transform)
            }

            try .addComponents(ref package, rootNode, ref levels)
        }

        try .addExternalActors(path, rootNode, ref levels)
        try .attachments.finish(ref .result.scene, ref .result.report)
        .attachments = {}
        for level in levels
        {
            try checkCancellation()
            catch
            {
                let file = try projectAsset(ref .mounts, level.asset, extension: "umap")
                try .addMap(file, level.parent, level.transform)
            } as error
            {
                try checkCancellation()
                let issue = Format.toString("Unreal sublevel %", level.asset)
                .result.scene.ignoredExtensions.add(issue)
                .lastAssetError = Format.toString("%: %", issue, Errors.message(error))
                .result.report.add(level.asset, .Sublevel, .Unavailable, Errors.message(error))
            }
        }
    }

    mtd addLevelNode(path: string, parent: s32, transform: Transform3)->s32 fail
    {
        if .result.scene.nodes.count >= MaximumSceneNodes
        {
            fail OverflowError{"Unreal scene exceeds the preview node limit."}
        }

        let index = cast(u32, .result.scene.nodes.count)
        var node = Prism.Node{name: String.from(Path.fileNameWithoutExtension(path) orelse path),
                              translation: transform.position, rotation: transform.rotation,
                              scale: transform.scale}
        .result.scene.nodes.add(#move node)
        if parent < 0
        {
            .result.scene.roots.add(index)
        }
        else
        {
            .result.scene.nodes[cast(u64, parent)].children.add(index)
        }

        return cast(s32, index)
    }

    mtd collectMapLevels(package: *const Package, nodeIndices: *Array!{s32}, rootNode: s32, levels: *Array!{MapLevel}) fail
    {
        var softPaths: Array!{String}
        var pathsRead = false
        for object in package.exports where not (object.flags & 0x30)
        {
            let kind = package.className(object)
            if kind != "LevelInstance" and not isStreamingLevel(kind)
            {
                continue
            }

            try checkCancellation()
            catch
            {
                if not pathsRead
                {
                    pathsRead = true
                    softPaths = try package.readSoftPackagePaths()
                }

                var level = try readMapLevel(package, object, softPaths.toSlice())
                if isContentReference(level.asset)
                {
                    level.parent = rootNode
                    if kind == "LevelInstance"
                    {
                        let placement = try package.objectReference(object, "RootComponent")
                        if placement <= 0 or cast(u64, placement) > package.exports.count
                        {
                            fail UnsupportedFormatError{"The Unreal level instance has no local root component."}
                        }

                        // The component can be attached to another local actor. A sublevel
                        // of this instance inherits that hierarchy just like other components.
                        level.parent = try .addComponent(package, nodeIndices, cast(u64, placement - 1), rootNode, 0)
                    }

                    levels.add(#move level)
                }
            } as error
            {
                try checkCancellation()
                let name = package.name(object.nameIndex)
                .result.report.add(name, .Sublevel, .Unavailable, Errors.message(error))
                .lastAssetError = String.from(Errors.message(error))
            }
        }
    }

    mtd addExternalActors(path: string, rootNode: s32, levels: *Array!{MapLevel}) fail
    {
        // World Partition and One File Per Actor put each actor in an editor package.
        let content = findContentRoot(Path.directoryName(path) orelse ".")
        let prefix  = content.toString()
        if path.count > prefix.count + 1 and
           Utf8.startsWith(path, prefix) and
           Path.isDirectorySeparator(path[prefix.count])
        {
            let relative = path[prefix.count + 1 to]
            let stem     = relative[until relative.count - 5]
            let actors   = Path.combine(Path.combine(content, "__ExternalActors__"), stem)
            if Directory.exists(actors)
            {
                let files = try listActorFiles(actors)
                if let progress = .progress
                {
                    progress.total.store(progress.total.load() + cast(u32, files.count))
                }

                try .addActorFiles(files.toSlice(), rootNode, levels)
            }
        }
    }

    // Places the actors of `files` in their order. The workers read each batch of packages, and the new
    // meshes it places, while the scene places the batch before.
    mtd addActorFiles(files: [..] const String, rootNode: s32, levels: *Array!{MapLevel}) fail
    {
        var prefetch = ActorPrefetch{mounts: .mounts, progress: .progress}
        for asset, _ in .loaded
        {
            discard prefetch.requested.add(asset)
        }

        defer
        {
            .placing = 2
            for ref batch in .batches
            {
                deref batch = {}
            }
        }

        var reading: Swag.TaskGroup
        for step in (files.count + ActorWindow - 1) / ActorWindow + 1
        {
            let first = step * ActorWindow
            if first < files.count
            {
                let part = files[first until Math.min(first + ActorWindow, files.count)]
                let next = ref .batches[step % 2]
                reading.spawn(func|ref prefetch, next, part|() { prefetch.read(next, part) })
            }

            if step
            {
                .placing = (step - 1) % 2
                .report(.Actors)
                try .addActors(ref .batches[.placing], rootNode, levels)
                if files.count >= FirstSceneActors
                {
                    .publishFirst()
                }
            }

            .report(.Meshes)
            try reading.join()
            try checkCancellation()
        }
    }

    // Hands over a scene of the actors placed so far, and leaves the import as it is. It holds no
    // light or sky that a later actor brings.
    mtd publishFirst()
    {
        let publish = .first
        .first = null
        if not publish or .result.scene.meshes.isEmpty()
        {
            return
        }

        catch
        {
            var partial = SceneReader{
                result:              .result,
                mounts:              .mounts,
                materialLibrary:     .materialLibrary,
                sequenceCollections: .sequenceCollections,
                lighting:            .lighting,
                surfaces:            .surfaces,
                attachments:         .attachments,
                unresolved:          .unresolved,
                mapsLoaded:          .mapsLoaded,
                instances:           .instances}
            try partial.attachments.finish(ref partial.result.scene, ref partial.result.report)
            var scene = try partial.finish(.mapStack[0])
            publish(ref scene)
        }
        {
            // The complete scene reports what fails.
            return
        }
    }

    mtd addActors(batch: *ActorBatch, rootNode: s32, levels: *Array!{MapLevel}) fail
    {
        for ref actor in batch.actors
        {
            .result.report.externalActors += 1
            try checkCancellation()
            catch
            {
                if not actor.problem.isEmpty()
                {
                    fail InvalidFormatError{Errors.mkString(actor.problem)}
                }

                try .addComponents(ref actor.package, rootNode, levels)
            } as error
            {
                try checkCancellation()
                .lastAssetError = String.from(Errors.message(error))
                .unresolved.add(actor.path)
                .result.report.add(actor.path, .ExternalActor, .Unavailable, .lastAssetError)
            }

            if let progress = .progress
            {
                discard progress.actors.add(1)
            }
        }
    }

    mtd const report(stage: ImportStage)
    {
        if let progress = .progress
        {
            progress.stage.store(cast(u32, stage))
        }
    }

    mtd addComponents(package: *const Package, rootNode: s32, levels: *Array!{MapLevel}) fail
    {
        var nodeIndices: Array!{s32}
        nodeIndices.resize(package.exports.count)
        Slice.fill(nodeIndices.toSlice(), -1)
        var landscape: LandscapeReader
        for object, index in package.exports where not (object.flags & 0x30)
        {
            try checkCancellation()
            let kind = package.className(object)
            if kind == "StaticMeshComponent" or kind == "SkeletalMeshComponent" or lightComponentKind(kind) != .None
            {
                let node = catch .addComponent(package, ref nodeIndices, index, rootNode, 0) as error
                {
                    try checkCancellation()
                    .lastAssetError = String.from(Errors.message(error))
                    .result.omittedComponents += 1
                    .result.report.add(package.name(object.nameIndex), .Component, .Unavailable, .lastAssetError)
                    continue
                }
                let mesh = .result.scene.nodes[cast(u64, node)].mesh
                if kind == "StaticMeshComponent" and mesh != Prism.NoMesh
                {
                    let rendered = ref .result.scene.meshes[mesh]
                    if isWaterPlane(package, object)
                    {
                        .surfaces.addWater(cast(u32, node), rendered.bounds(), false)
                    }
                    else if usesWaterMaterial(ref .result.scene, rendered)
                    {
                        let reference = catch package.objectReference(object, "StaticMesh") orelse 0
                        if package.importPath(reference) == "/Engine/BasicShapes/Plane"
                        {
                            .surfaces.addWater(cast(u32, node), rendered.bounds(), false, requireAligned: true)
                        }
                    }
                }
            }
            else if isMapCamera(kind)
            {
                catch
                {
                    var camera = try readMapCamera(package, object, .lighting.extendedExposure)
                    let node   = try .addComponent(package, ref nodeIndices, index, rootNode, 0)
                    if .result.scene.nodes.count < MaximumSceneNodes
                    {
                        let scene = ref .result.scene
                        if scene.openingCamera == Prism.NoCamera and try activatesForFirstPlayer(package, object)
                        {
                            scene.openingCamera = cast(u32, scene.cameras.count)
                        }

                        attachMapCamera(scene, cast(u32, node), #move camera)
                        try .lighting.readCameraLook(package, object, cast(u32, scene.nodes.count - 1))
                    }
                } as error
                {
                    try checkCancellation()
                    .result.report.add(package.name(object.nameIndex), .Component, .Unavailable, Errors.message(error))
                }
            }
            else if kind == "HDRIBackdrop_C" and package.importPath(object.classIndex) == "/HDRIBackdrop/Blueprints/HDRIBackdrop"
            {
                catch .lighting.readHdriBackdrop(ref .mounts, package, object) as error
                {
                    try checkCancellation()
                    .result.report.add(package.name(object.nameIndex), .Lighting, .Unavailable, Errors.message(error))
                }
            }
            else if kind == "DataLayerInstanceWithAsset"
            {
                let layer = try readDataLayer(package, object)
                if not layer.active
                {
                    .lighting.idleLayers.add(layer.asset)
                }
            }
            else if kind == "UsdStageActor"
            {
                catch .placeUsdStage(package, object, ref nodeIndices, rootNode) as error
                {
                    try checkCancellation()
                    .lastAssetError = String.from(Errors.message(error))
                    .result.report.add(package.name(object.nameIndex), .Sublevel, .Unavailable, .lastAssetError)
                }
            }
            else if kind == "SkyLightComponent" or
                    kind == "SkyAtmosphereComponent" or
                    kind == "ExponentialHeightFogComponent" or
                    kind == "PostProcessVolume" or
                    (kind == "BP_Sky_Sphere_C" and package.importPath(object.classIndex) == "/Engine/EngineSky/BP_Sky_Sphere")
            {
                var skyLayers: Array!{String}
                let skyCube      = .lighting.skyCube
                let skyIntensity = .lighting.skyIntensity
                let skyLights    = .lighting.skyLights
                if kind == "SkyLightComponent"
                {
                    if object.outer > 0 and cast(u64, object.outer) <= package.exports.count
                    {
                        skyLayers = catch readDataLayers(package, package.exports[cast(u64, object.outer - 1)], (try package.readSoftPackagePaths()).toSlice()) orelse {}
                    }

                    if not skyLayers.isEmpty()
                    {
                        .lighting.skyCube      = {}
                        .lighting.skyIntensity = -1
                        .lighting.skyLights    = 0
                    }

                    catch .lighting.readSkyCube(ref .mounts, package, object) as error
                    {
                        try checkCancellation()
                        .result.report.add(package.name(object.nameIndex), .Lighting, .Unavailable, Errors.message(error))
                    }
                }

                try .lighting.readSceneLighting(ref .result.scene, package, object, kind)
                if not skyLayers.isEmpty()
                {
                    .lighting.deferSky(skyLayers, skyCube, skyIntensity, skyLights)
                }

                if kind == "PostProcessVolume"
                {
                    let brush = try package.objectReference(object, "BrushComponent")
                    if brush > 0 and cast(u64, brush) <= package.exports.count
                    {
                        let index = cast(u64, brush - 1)
                        let node  = try .addComponent(package, ref nodeIndices, index, rootNode, 0)
                        try .lighting.readLocalVolume(package, object, package.exports[index], cast(u32, node))
                    }
                }
            }
            else if kind == "VolumetricCloudComponent"
            {
                var component: Component
                try readComponent(package, object, ref component)
                if component.visible
                {
                    var material = try package.objectReference(object, "Material")
                    if not material
                    {
                        material = try package.objectReference(object, "MaterialLifetimePtr")
                    }
                    let source = package.importPath(material)
                    let asset = source.isEmpty() ? package.name(object.nameIndex) : source.toString()
                    .result.report.add(asset, .Lighting, .Approximate, "The preview does not render this Unreal volumetric cloud layer.")
                }
            }
            else if kind == "LandscapeComponent" or
                    kind == "DecalComponent" or
                    kind == "WaterBodyOceanComponent" or
                    isInstancedMesh(kind)
            {
                catch
                {
                    let node = cast(u32, try .addComponent(package, ref nodeIndices, index, rootNode, 0))
                    try .placeMapComponent(package, object, kind, node, ref landscape)
                } as error
                {
                    try checkCancellation()
                    .lastAssetError = String.from(Errors.message(error))
                    .result.omittedComponents += 1
                    .result.report.add(package.name(object.nameIndex), .Component, .Unavailable, .lastAssetError)
                }
            }
        }

        try readMapSequences(ref .result.scene, ref .lighting, ref .mounts, package, nodeIndices.toSlice(),
                             ref .result.report, MaximumSceneNodes, ref .sequenceCollections)

        catch readMapBuiltLighting(ref .result.scene, ref .mounts, package, nodeIndices.toSlice(), .lightmapUvSets.toSlice(), ref .lighting.bakedLights) as error
        {
            try checkCancellation()
            .lastAssetError = String.from(Errors.message(error))
            .result.report.add(package.path, .Lighting, .Unavailable, .lastAssetError)
        }

        try .collectMapLevels(package, ref nodeIndices, rootNode, levels)
    }

    mtd placeUsdStage(package: *const Package, actor: ObjectExport, nodeIndices: *Array!{s32}, rootNode: s32) fail
    {
        let path = try readUsdStagePath(ref .mounts, package, actor)
        var stage = try Prism.Scene.load(path, {deferImageFiles: true, deferMeshBuffers: true})
        try checkCancellation()
        var instances = 0_u64
        for ref node in stage.nodes
        {
            instances += node.instances.count
        }
        if instances > MaximumSceneInstances - .instances
        {
            fail OverflowError{"The embedded USD stage exceeds the Unreal scene instance limit."}
        }

        let component = try package.objectReference(actor, "RootComponent")
        var parent = rootNode
        if component > 0 and cast(u64, component) <= package.exports.count
        {
            parent = try .addComponent(package, nodeIndices, cast(u64, component - 1), rootNode, 0)
        }

        if stage.nodes.count > MaximumSceneNodes - .result.scene.nodes.count
        {
            fail OverflowError{"The embedded USD stage exceeds the Unreal scene node limit."}
        }

        let first = .result.scene.meshes.count
        appendUsdStage(ref .result.scene, ref stage, parent)
        .instances += cast(u32, instances)
        .meshSlots.resize(.result.scene.meshes.count)
        .lightmapUvSets.resize(.result.scene.meshes.count)
        Slice.fill(.lightmapUvSets.toSlice()[first to], -1)
    }

    mtd placeMapComponent(package: *const Package, object: ObjectExport, kind: string, node: u32, landscape: *LandscapeReader) fail
    {
        switch kind
        {
        case "LandscapeComponent":
            let reference = try landscapeMaterialReference(package, object)
            let material  = .materialLibrary.material(ref .result.scene, ref .mounts, package, reference)
            var surface   = try landscape.readMesh(package, object, ref .mounts, material, reference, ref .materialLibrary, ref .result.scene)
            .result.scene.nodes[node].mesh = try .recordMesh(#move surface.mesh, [0_u32])
            if not surface.collisionReason.isEmpty()
            {
                let name = Format.toString("% [%] in %", package.name(object.nameIndex), node, Path.fileName(package.path) orelse package.path)
                let detail = Format.toString("Used the editor collision heights. %", surface.collisionReason)
                .result.report.add(name, .Component, .CollisionGeometry, detail)
            }

            if not surface.paintReason.isEmpty()
            {
                let name = Format.toString("% [%] in %", package.name(object.nameIndex), node, Path.fileName(package.path) orelse "")
                .result.report.add(name, .Component, .Approximate, surface.paintReason)
            }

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

            // A component that a Blueprint creates saves only what differs from its template there.
            let template = try .blueprintMesh(package, object)
            var seed      = template.instanceSeed
            var inherited = false
            target.instanceEndDistance = template.instanceEnd
            var instances = try readMeshInstances(package, object, MaximumSceneInstances - .instances, ref target.instanceEndDistance, ref seed, ref inherited)
            if inherited
            {
                if template.instances.count > MaximumSceneInstances - .instances
                {
                    fail OverflowError{"The Unreal Blueprint exceeds the scene instance limit."}
                }

                instances = template.instances
            }

            if not instances.isEmpty()
            {
                .instances       += cast(u32, instances.count)
                target.mesh      = mesh
                target.instanceRandom = instanceRandomValues(seed, instances.count)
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
                let blueprint = try Package.load(try projectAsset(ref .mounts, path))
                let template  = blueprintComponent(ref blueprint, package.name(object.nameIndex), "DecalComponent")
                if template >= 0
                {
                    let defaults = blueprint.exports[cast(u64, template)]
                    try readComponent(ref blueprint, defaults, ref placement)
                    try readDecal(ref blueprint, defaults, ref source)
                    material = .materialLibrary.material(ref .result.scene, ref .mounts, ref blueprint, source.material)
                    source.materialSet = false
                }
            }
        }

        try readDecal(package, object, ref source)
        if source.materialSet
        {
            material = .materialLibrary.material(ref .result.scene, ref .mounts, package, source.material)
        }

        if material != Prism.NoMaterial
        {
            try readComponent(package, object, ref placement)
            let target = ref .result.scene.nodes[node]
            target.translation = placement.translation
            target.rotation    = unrealRotation(placement.rotation)
            target.scale       = placement.scale
            target.visible     = placement.visible
            if let facing = .materialLibrary.decalFacings.tryFind(material)
            {
                source.facing = facing.value
            }

            .surfaces.addDecal(node, material, source)
        }
        else if .result.scene.nodes[node].visible
        {
            .result.omittedComponents += 1
        }
    }

    mtd addComponent(package: *const Package, nodeIndices: *Array!{s32}, index: u64,
                     rootNode: s32, depth: u32)->s32 fail
    {
        if index >= package.exports.count or
           depth >= MaximumComponentDepth or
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
        let className = package.className(object)
        let kind      = lightComponentKind(className)
        var source    = LightSource{}
        var component = Component{}
        if kind != .None
        {
            source    = try .lighting.readLight(ref .mounts, package, object, kind)
            component = source.component
        }
        else
        {
            try readComponent(package, object, ref component)
        }

        let parent = component.parent > 0 ?
                     try .addComponent(package, nodeIndices, cast(u64, component.parent - 1), rootNode, depth + 1) :
                     rootNode
        var mesh   = try .placedMesh(package, object, className, ref component)
        let shadowless = not component.castShadow or (.tracesShadows and not component.traced)
        if mesh != Prism.NoMesh and (shadowless or not component.decals or component.primitive.count or not component.paint.isEmpty())
        {
            mesh = try .applyOverrides(package, mesh, [], shadowless: shadowless, decalless: not component.decals,
                                       inputs: {component.primitive.toSlice(), component.paint.toString()})
        }

        var node   = Prism.Node{name: String.from(package.name(object.nameIndex)), mesh: mesh, visible: component.visible,
                                translation: component.translation, rotation: unrealRotation(component.rotation), scale: component.scale}
        if .result.scene.nodes.count >= MaximumSceneNodes
        {
            fail OverflowError{"The Unreal component hierarchy reached its node limit."}
        }

        let nodeIndex = cast(u32, .result.scene.nodes.count)
        .result.scene.nodes.add(#move node)
        var parentKey: String
        if component.parent < 0
        {
            catch
            {
                let asset = package.importPath(component.parent)
                let path  = try projectAsset(ref .mounts, asset, extension: "umap")
                if Path.equals(path, .mapStack.backPtr().toString())
                {
                    parentKey = levelComponentKey(package, component.parent)
                }
            }
            {
                try checkCancellation()
            }
        }

        .attachments.remember(levelComponentKey(package, cast(s32, index + 1)), nodeIndex)
        if parentKey.isEmpty()
        {
            .attachments.attach(ref .result.scene, nodeIndex, parent)
        }
        else
        {
            .attachments.pending.add({key: parentKey, node: nodeIndex, root: parent})
        }

        if kind != .None
        {
            try .lighting.addLight(ref .result.scene, nodeIndex, source)
        }

        nodeIndices[index] = cast(s32, nodeIndex)
        return cast(s32, nodeIndex)
    }

    mtd placedMesh(package: *const Package, object: ObjectExport, className: string, component: *Component)->u32 fail
    {
        if className == "StaticMeshComponent" and .lighting.hdriBackdrop and
           blueprintPath(package, object) == "/HDRIBackdrop/Blueprints/HDRIBackdrop"
        {
            return Prism.NoMesh
        }

        let inheritsMesh = (className == "StaticMeshComponent" or isInstancedMesh(className)) and not (component.written & .Mesh)
        if not inheritsMesh
        {
            if className == "StaticMeshComponent" and try .captureSkyDome(package, component)
            {
                return Prism.NoMesh
            }

            let mesh = try .componentMesh(package, component.mesh, skeletal: className == "SkeletalMeshComponent", painted: not component.paint.isEmpty())
            return try .applyOverrides(package, mesh, component.overrides.toSlice())
        }

        let template = try .blueprintMesh(package, object)
        component.inheritPlacement(ref template.placement)
        if component.written & .Materials
        {
            return try .applyOverrides(package, template.mesh, component.overrides.toSlice())
        }

        return template.meshWithMaterials
    }

    mtd captureSkyDome(package: *const Package, component: *const Component)->bool fail
    {
        if .lighting.bakedSky.isValid() or not component.visible or component.overrides.count != 1 or
           package.importPath(component.mesh) != "/Engine/EngineSky/SM_SkySphere"
        {
            return false
        }

        var panorama = catch readSkyPanorama(ref .mounts, package, component.overrides[0])
        {
            try checkCancellation()
            return false
        }
        if not panorama.isValid()
        {
            return false
        }

        .lighting.bakedSky = #move panorama
        return true
    }

    mtd blueprintMesh(package: *const Package, object: ObjectExport)->BlueprintMesh fail
    {
        let path = blueprintPath(package, object)
        if path.isEmpty() or .unavailableBlueprints.contains(path)
        {
            return {}
        }

        let name = package.name(object.nameIndex)
        let key  = Format.toString("%:%", path, name)
        if let cached = .blueprintMeshes.tryFind(key)
        {
            return cached.value
        }

        let blueprint = catch .loadBlueprint(path) as error
        {
            try checkCancellation()
            .unavailableBlueprints.add(path)
            .lastAssetError = String.from(Errors.message(error))
            .result.report.add(path, .Blueprint, .Unavailable, .lastAssetError)
            return {}
        }

        var result: BlueprintMesh
        catch
        {
            let kind  = package.className(object)
            let index = blueprintComponent(ref blueprint, name, kind)
            if index >= 0
            {
                let export = blueprint.exports[cast(u64, index)]
                var template: Component
                try readComponent(ref blueprint, export, ref template)
                result.placement = {translation: template.translation, rotation: template.rotation,
                                    scale: template.scale, visible: template.visible, castShadow: template.castShadow,
                                    decals: template.decals, traced: template.traced, primitive: template.primitive}
                // Mesh and slot references belong to the Blueprint, while attachments belong to the map.
                result.mesh              = try .componentMesh(ref blueprint, template.mesh)
                result.meshWithMaterials = try .applyOverrides(ref blueprint, result.mesh, template.overrides.toSlice())
                if isInstancedMesh(kind)
                {
                    result.instances = try readMeshInstances(ref blueprint, export, MaximumSceneInstances, ref result.instanceEnd, ref result.instanceSeed)
                }
            }
        } as error
        {
            try checkCancellation()
            .result.report.add(key, .Blueprint, .Unavailable, Errors.message(error))
            .lastAssetError = String.from(Errors.message(error))
            result.meshWithMaterials = result.mesh
        }

        .blueprintMeshes[key] = result
        return #move result
    }

    mtd loadBlueprint(path: string)->Package fail
    {
        let file = try projectAsset(ref .mounts, path)
        if not File.exists(file)
        {
            fail UnsupportedFormatError{"The local Unreal Blueprint package is missing."}
        }

        return try loadAssetFile(ref .mounts, file)
    }

    // The paint of a component is placed by coordinates that the build of its mesh can generate. Only
    // the painted placements carry them.
    mtd paintedMesh(key: string)->u32 fail
    {
        let name = Format.toString("%#painted", key)
        if let cached = .loaded.tryFind(name)
        {
            return cached.value < 0 ? Prism.NoMesh : cast(u32, cached.value)
        }

        var meshIndex: s32 = -1
        catch
        {
            let asset = try loadMountedAsset(ref .mounts, key)
            for object, index in asset.exports where asset.className(object) == "StaticMesh"
            {
                let layout = try readLightmapLayoutSettings(ref asset, object)
                if layout.generate and layout.destination > 0
                {
                    meshIndex = cast(s32, try .placeMesh(ref asset, try readMesh(ref asset, index, painted: true), key))
                }

                break
            }
        }
        {
            // The mesh is placed without them.
            try checkCancellation()
        }

        .loaded[name] = meshIndex
        return meshIndex < 0 ? Prism.NoMesh : cast(u32, meshIndex)
    }

    mtd componentMesh(package: *const Package, reference: s32, skeletal = false, painted = false)->u32 fail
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
        if painted and not skeletal
        {
            let mesh = try .paintedMesh(key)
            if mesh != Prism.NoMesh
            {
                return mesh
            }
        }

        if let cached = .loaded.tryFind(key)
        {
            return cached.value < 0 ? Prism.NoMesh : cast(u32, cached.value)
        }

        var path:    String
        var problem: String
        catch
        {
            path = try projectAsset(ref .mounts, key)
        } as error
        {
            problem = String.from(Errors.message(error))
        }

        var meshIndex: s32 = -1
        if not path.isEmpty() and File.exists(path)
        {
            catch
            {
                if .placing < .batches.count and .batches[.placing].meshIndex.contains(key)
                {
                    let batch    = ref .batches[.placing]
                    let prepared = ref batch.meshes[batch.meshIndex[key]]
                    if prepared.ready and prepared.skeletal == skeletal
                    {
                        prepared.ready = false
                        meshIndex = cast(s32, try .placeMesh(ref prepared.package, #move prepared.mesh, key))
                        .loaded[Format.toString("%#%", prepared.package.path, prepared.index)] = meshIndex
                        .loaded[String.from(key)] = meshIndex
                        return cast(u32, meshIndex)
                    }
                }

                let asset = try loadAssetFile(ref .mounts, path)
                let expected = skeletal ? "SkeletalMesh" : "StaticMesh"
                for object, index in asset.exports where asset.className(object) == expected
                {
                    let resolved = Format.toString("%#%", asset.path, index)
                    if let cached = .loaded.tryFind(resolved)
                    {
                        meshIndex = cached.value
                    }
                    else
                    {
                        meshIndex = cast(s32, try .addMesh(ref asset, index, key))
                        .loaded[resolved] = meshIndex
                    }

                    break
                }

                if meshIndex < 0
                {
                    problem = Format.toString("The Unreal package has no % export.", expected)
                }
            } as error
            {
                try checkCancellation()
                problem = String.from(Errors.message(error))
            }
        }
        else
        {
            var substitute = stockMesh(key)
            if not substitute.primitives.isEmpty()
            {
                meshIndex = cast(s32, try .recordMesh(#move substitute, [0_u32]))
                .result.substituteMeshes += 1
                .result.report.add(key, .Mesh, .StockGeometry, "Used the Scope stock shape because the engine package is unavailable.")
            }
            else if not path.isEmpty()
            {
                problem = String.from("The local Unreal mesh package is missing.")
            }
        }

        .loaded[String.from(key)] = meshIndex
        if meshIndex < 0
        {
            .unresolved.add(key)
            .result.report.add(key, .Mesh, .Unavailable, problem)
            .lastAssetError = Format.toString("%: %", key, problem)
            return Prism.NoMesh
        }

        return cast(u32, meshIndex)
    }

    // CastShadow and bReceivesDecals belong to the component. Other placements of the same
    // material keep it, so a copy carries the flags.
    mtd placedMaterial(source: u32, shadowless, decalless: bool)->u32
    {
        var material = source
        if shadowless
        {
            material = .flaggedMaterial(ref .shadowlessMaterials, material,
                                        func(look: *Prism.Material) { look.shadowless = true }, func(look: *const Prism.Material) => look.shadowless)
        }

        if decalless
        {
            material = .flaggedMaterial(ref .decallessMaterials, material,
                                        func(look: *Prism.Material) { look.ignoresDecals = true }, func(look: *const Prism.Material) => look.ignoresDecals)
        }

        return material
    }

    mtd flaggedMaterial(copies: *HashTable!{u32, u32}, source: u32, flag: func(*Prism.Material), hasFlag: func(*const Prism.Material)->bool)->u32
    {
        let scene = ref .result.scene
        if source < scene.materials.count and hasFlag(ref scene.materials[source])
        {
            return source
        }

        if let found = copies.tryFind(source)
        {
            return found.value
        }

        var copy: Prism.Material
        if source < scene.materials.count
        {
            copy = scene.materials[source]
        }

        flag(ref copy)
        let index = cast(u32, scene.materials.count)
        scene.materials.add(#move copy)
        copies[source] = index
        let uses = ref .materialLibrary.collectionUses
        for i in uses.count where uses[i].material == source
        {
            let binding = uses[i].binding
            uses.add({material: index, binding: binding})
        }

        return index
    }

    mtd applyOverrides(package: *const Package, mesh: u32, references: [..] const s32, shadowless = false, decalless = false,
                       inputs: ComponentInputs = {})->u32 fail
    {
        if mesh == Prism.NoMesh or (not references.count and not shadowless and not decalless and inputs.isEmpty())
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
            let slot          = references.count ? slots[index] : 0_u32
            let reference     = slot < references.count ? references[slot] : 0_s32
            let overrideIndex = .materialLibrary.material(ref .result.scene, ref .mounts, package, reference)
            let surface       = overrideIndex != Prism.NoMaterial ? overrideIndex : primitive.material
            let placed        = .materialLibrary.componentMaterial(ref .result.scene, ref .mounts, surface, inputs)
            let material      = .placedMaterial(placed, shadowless, decalless)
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

    mtd addMesh(package: *const Package, index: u64, asset = "")->u32 fail
    {
        return try .placeMesh(package, try readMesh(package, index), asset)
    }

    // Adds a mesh read from `package`, with its materials, and reports how it was obtained.
    mtd placeMesh(package: *const Package, imported: #move ImportedMesh, asset = "")->u32 fail
    {
        for ref primitive, part in imported.mesh.primitives
        {
            let slot = imported.slots[part]
            if slot < imported.materials.count
            {
                primitive.material = .materialLibrary.material(ref .result.scene, ref .mounts, package, imported.materials[slot].reference)
            }
        }

        let mesh = try .recordMesh(#move imported.mesh, imported.slots.toSlice(), imported.lightmapUv)
        let key = asset.count ? asset : package.path.toString()
        switch #complete imported.geometry
        {
        case .Editor:
            if not imported.geometryReason.isEmpty()
            {
                let detail = Format.toString("Used another editor mesh description. %", imported.geometryReason)
                .result.report.add(key, .Mesh, .Approximate, detail)
            }

        case .OriginalFbx:
            .result.substituteMeshes += 1
            let detail = Format.toString("Used the original FBX matched against Unreal's recorded checksum. %", imported.geometryReason)
            .result.report.add(key, .Mesh, .SourceGeometry, detail)

        case .Collision:
            .result.substituteMeshes += 1
            let detail = Format.toString("Previewed the saved collision shapes. %", imported.geometryReason)
            .result.report.add(key, .Mesh, .CollisionGeometry, detail)

        case .ReferencePose:
            .result.report.add(key, .Mesh, .ReferencePose, "Read the skeletal editor mesh in its saved reference pose.")
        }

        return mesh
    }

    mtd recordMesh(mesh: #move Prism.Mesh, slots: [..] const u32, lightmapUv: s32 = -1)->u32 fail
    {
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
        case "StaticMesh", "SkeletalMesh", "SkinnedAsset":
            result.mesh = try value.number!{s32}()
            result.written |= .Mesh

        case "OverrideMaterials":
            result.written |= .Materials
            let count = try value.elements()
            result.overrides.clear()
            for _ in count
            {
                result.overrides.add(try value.number!{s32}())
            }

        case "AttachParent":
            result.parent = try value.number!{s32}()

        case "RelativeLocation":
            let v = try readVector(ref value)
            result.translation = {v.x * 0.01, v.z * 0.01, v.y * 0.01}
            result.written    |= .Translation

        case "RelativeRotation":
            result.rotation = try readVector(ref value)
            result.written |= .Rotation

        case "RelativeScale3D":
            let v = try readVector(ref value)
            result.scale    = {v.x, v.z, v.y}
            result.written |= .Scale

        case "bVisible":
            result.visible  = property.truth
            result.written |= .Visibility

        case "CastShadow":
            result.castShadow = property.truth
            result.written |= .CastShadow

        case "CustomPrimitiveData":
            var entry = Property{}
            while try package.readProperty(ref value, ref entry)
            {
                if package.name(entry.nameIndex) == "Data"
                {
                    var data = Archive{bytes: entry.data}
                    result.primitive.clear()
                    for _ in try data.elements(4)
                    {
                        result.primitive.add(try finiteFloat(ref data))
                    }
                }
            }

        // Written by the editor, which paints a mesh into a texture of its component.
        case "MeshPaintTexture":
            let texture  = try value.number!{s32}()
            result.paint = texture > 0 ? Format.toString("%#%", package.path, texture) : package.importPath(texture)

        case "bReceivesDecals":
            result.decals   = property.truth
            result.written |= .Decals

        case "bVisibleInRayTracing":
            result.traced   = property.truth
            result.written |= .Traced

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

// Lists the actor packages under `folder` in a stable order.
//
// Admission into the inline budgets depends on first use, so the order must not depend on the
// filesystem or on the checkout. A map spreads its actors over thousands of folders, so the workers
// list those of one depth together.
func listActorFiles(folder: string)->Array!{String} fail
{
    struct ActorFolder
    {
        path:    String
        files:   Array!{String}
        folders: Array!{u64}     // Subfolders, by name.
    }

    var tree: Array!{ActorFolder}
    tree.add({path: String.from(folder)})
    var first = 0_u64
    while first < tree.count
    {
        let level = tree.toSlice()[first to]
        var found: Array!{Array!{File.FileInfo}}
        found.resize(level.count)
        let entries = found.toSlice()
        try parallel for |level, entries| index in level.count
        {
            try checkCancellation()
            entries[index] = try Directory.enumerate(level[index].path, {skipAttributes: .Hidden | .ReparsePoint})
            entries[index].sort(func(a, b)->s32 => Latin1.compare(a.fullName, b.fullName))
        }

        let end = tree.count
        for ref files, index in found
        {
            for ref file in files
            {
                if file.isDirectory()
                {
                    tree[first + index].folders.add(tree.count)
                    tree.add({path: #move file.fullName})
                }
                else if Path.hasExtension(file.fullName, ".uasset")
                {
                    tree[first + index].files.add(#move file.fullName)
                }
            }
        }

        first = end
    }

    // The files of a folder come first, then its subfolders from the last to the first.
    var result:  Array!{String}
    var pending: Array!{u64}
    pending.add(0)
    while not pending.isEmpty()
    {
        let current = ref tree[pending.popBack()]
        for ref file in current.files
        {
            result.add(#move file)
        }

        pending.add(current.folders.toSlice())
    }

    return #move result
}
