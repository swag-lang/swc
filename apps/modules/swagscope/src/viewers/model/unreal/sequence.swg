#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

private const MaximumSequenceEntries = 65536_u32

struct SequenceRange
{
    start, end: s32
}

struct SequenceCurve
{
    sampler:      Prism.AnimationSampler
    defaultValue: f32
    hasDefault:   bool
}

private struct SequenceBinding
{
    parent: Guid128
    object: String
}

private struct SequenceObjectPath
{
    asset, subobject: String
}

private struct SequenceReader
{
    asset:   *const Package
    map:     *const Package
    mounts:  *ProjectMounts
    report:  *ImportReport
    label:   String
    range:   SequenceRange
    seconds: f64
    paths:   Array!{SequenceObjectPath}
    bindings: HashTable!{Guid128, SequenceBinding}
    components: HashTable!{String, s32}
    actors:     HashTable!{String, s32}
    skyLights:  HashTable!{String, s32}
}

func readMapSequences(scene: *Prism.Scene, lighting: *LightingReader, mounts: *ProjectMounts,
                      map: *const Package, nodes: [..] const s32, report: *ImportReport, maximumNodes: u64,
                      collectionClips: *Array!{SequenceCollectionClip}) fail
{
    for actor in map.exports where map.className(actor) == "LevelSequenceActor" and not (actor.flags & 0x30)
    {
        try checkCancellation()
        var label = Format.toString("% in %", map.name(actor.nameIndex), map.path)
        catch
        {
            let reference = try map.objectReference(actor, "LevelSequenceAsset")
            if not reference
            {
                continue
            }

            let path = map.importPath(reference)
            if path.isEmpty()
            {
                fail UnsupportedFormatError{"The Level Sequence does not refer to an external asset package."}
            }

            label = path
            let asset = try loadMountedAsset(mounts, path)
            var reader = SequenceReader{asset: ref asset, map: map, mounts: mounts, report: report, label: label}
            try reader.addClip(scene, lighting, nodes, maximumNodes, collectionClips)
        } as error
        {
            try checkCancellation()
            report.add(label, .Animation, .Unavailable, Errors.message(error))
        }
    }
}

private impl SequenceReader
{
    mtd addClip(scene: *Prism.Scene, lighting: *LightingReader, nodes: [..] const s32, maximumNodes: u64,
                collectionClips: *Array!{SequenceCollectionClip}) fail
    {
        let assetName = Path.fileNameWithoutExtension(.asset.path) orelse ""
        for sequence in .asset.exports where sequence.outer == 0 and .asset.className(sequence) == "LevelSequence" and
                                            .asset.name(sequence.nameIndex) == assetName
        {
            let movie = try sequenceExport(.asset, try .asset.objectReference(sequence, "MovieScene"), "MovieScene")
            var reader = try .asset.objectData(movie)
            try .asset.beginObjectProperties(ref reader)
            var property: Property
            var objects: [..] const u8 = []
            var globalTracks: [..] const u8 = []
            while try .asset.readProperty(ref reader, ref property)
            {
                var field = Archive{bytes: property.data}
                switch .asset.name(property.nameIndex)
                {
                case "TickResolution": .seconds = try sequenceSeconds(.asset, ref field)
                case "PlaybackRange":  .range = try sequenceRange(ref field)
                case "Possessables":   try .readPossessables(ref field)
                case "ObjectBindings": objects = property.data
                case "Tracks":         globalTracks = property.data
                default: break
                }
            }

            if .seconds <= 0 or .range.end <= .range.start
            {
                fail UnsupportedFormatError{"The Level Sequence needs a bounded playback range and positive tick rate."}
            }

            .paths = try readSequencePaths(.asset)
            reader = try .asset.objectData(sequence)
            try .asset.beginObjectProperties(ref reader)
            while try .asset.readProperty(ref reader, ref property)
            {
                if .asset.name(property.nameIndex) == "BindingReferences"
                {
                    try .readReferences({bytes: property.data})
                }
            }

            for node, index in nodes where node >= 0 and lightComponentKind(.map.className(.map.exports[index])) != .None
            {
                let key = levelComponentKey(.map, cast(s32, index + 1))
                if not key.isEmpty()
                {
                    .components[key] = .components.contains(key) ? -1 : cast(s32, index)
                }
            }

            for object, index in .map.exports where object.outer > 0 and cast(u64, object.outer) <= .map.exports.count
            {
                let outer = .map.exports[cast(u64, object.outer - 1)]
                if .map.name(outer.nameIndex) == "PersistentLevel" and not outer.number
                {
                    let key = levelComponentKey(.map, cast(s32, index + 1))
                    .actors[key] = .actors.contains(key) ? -1 : cast(s32, index)
                }
            }

            for object, index in .map.exports where .map.className(object) == "SkyLightComponent" and not (object.flags & 0x30)
            {
                let key = levelComponentKey(.map, cast(s32, index + 1))
                if not key.isEmpty()
                {
                    .skyLights[key] = .skyLights.contains(key) ? -1 : cast(s32, index)
                }
            }

            var clip = Prism.Animation{name: String.from(assetName)}
            if objects.count
            {
                try .readTracks(scene, lighting, nodes, objects, ref clip, maximumNodes)
            }

            if globalTracks.count
            {
                var pending = SequenceCollectionClip{label: .label, index: cast(u32, scene.animations.count)}
                try .readGlobalTracks({bytes: globalTracks}, ref pending.parameters)
                if not pending.parameters.isEmpty()
                {
                    collectionClips.add(#move pending)
                    scene.animations.add(#move clip)
                    return
                }
            }

            if not clip.channels.isEmpty()
            {
                scene.animations.add(#move clip)
            }

            return
        }

        fail InvalidFormatError{"No Level Sequence export matches the asset name."}
    }

    mtd readGlobalTracks(reader: Archive, parameters: *Array!{SequenceCollectionParameter}) fail
    {
        var input = reader
        let count = try input.count(MaximumSequenceEntries)
        for _ in count
        {
            try checkCancellation()
            let reference = try input.number!{s32}()
            var kind: string = ""
            catch
            {
                let track = try sequenceExport(.asset, reference)
                kind = .asset.className(track)
                if kind != "MovieSceneMaterialParameterCollectionTrack"
                {
                    fail UnsupportedFormatError{"This global Sequencer track type is not imported."}
                }

                let collection = .asset.importPath(try .asset.objectReference(track, "MPC"))
                if not isContentReference(collection)
                {
                    fail InvalidFormatError{"The global track lacks a material collection reference."}
                }

                let section = try sequenceTrackSection(.asset, track, "MovieSceneParameterSection")
                var curves = try readSequenceCollection(.asset, section, collection, .range, .seconds)
                for ref curve in curves
                {
                    parameters.add(#move deref curve)
                }
            } as error
            {
                try checkCancellation()
                .report.add(.label, .Animation, .Approximate, Format.toString("%: %", kind, Errors.message(error)))
            }
        }
    }

    mtd readPossessables(reader: *Archive) fail
    {
        let count = try .asset.beginStructArray(reader, MaximumSequenceEntries)
        for _ in count
        {
            var id, parent: Guid128
            var property: Property
            while try .asset.readProperty(reader, ref property)
            {
                switch .asset.name(property.nameIndex)
                {
                case "Guid":       id = try sequenceGuid(property.data)
                case "ParentGuid": parent = try sequenceGuid(property.data)
                default: break
                }
            }

            if id != (Guid128{})
            {
                .bindings[id] = {parent: parent}
            }
        }
    }

    mtd readReferences(reader: Archive) fail
    {
        var input = reader
        var property: Property
        while try .asset.readProperty(ref input, ref property)
        {
            if .asset.name(property.nameIndex) != "SortedReferences"
            {
                continue
            }

            var rows = Archive{bytes: property.data}
            let count = try .asset.beginStructArray(ref rows, MaximumSequenceEntries)
            var seen: HashSet!{Guid128}
            for _ in count
            {
                var id: Guid128
                var path: String
                var custom = false
                while try .asset.readProperty(ref rows, ref property)
                {
                    switch .asset.name(property.nameIndex)
                    {
                    case "ID":            id = try sequenceGuid(property.data)
                    case "Locator":       path = try .readLocator({bytes: property.data})
                    case "CustomBinding": var value = Archive{bytes: property.data}
                                          custom = (try value.number!{s32}()) != 0
                    default: break
                    }
                }

                if let binding = .bindings.tryFind(id)
                {
                    binding.value.object = custom or seen.contains(id) ? String{} : #move path
                    seen.add(id)
                }
            }
        }
    }

    mtd readLocator(reader: Archive)->String fail
    {
        var input = reader
        var property: Property
        while try .asset.readProperty(ref input, ref property)
        {
            if .asset.name(property.nameIndex) != "Fragments"
            {
                continue
            }

            // One fragment serializes its type name, then the payload's tagged fields.
            var fragment = Archive{bytes: property.data}
            if (try fragment.count(MaximumSequenceEntries)) != 1
            {
                return {}
            }

            let kind = try .asset.readNumberedName(ref fragment)
            while try .asset.readProperty(ref fragment, ref property)
            {
                var value = Archive{bytes: property.data}
                let name = .asset.name(property.nameIndex)
                if kind == "subobj" and name == "PathWithinContext"
                {
                    let subobject = try value.text()
                    if not Utf8.contains(subobject, '.'_rune) and not Utf8.contains(subobject, ':'_rune)
                    {
                        return subobject
                    }
                }
                else if kind == "actor" and name == "Path" and value.bytes.count == 4
                {
                    let index = try value.number!{u32}()
                    if index < .paths.count
                    {
                        let path = ref .paths[index]
                        let relative = path.subobject.toString()
                        const prefix = "PersistentLevel."
                        if Utf8.startsWith(relative, prefix) and relative.count > prefix.count
                        {
                            let actor = relative[prefix.count until relative.count]
                            if not Utf8.contains(actor, '.'_rune) and not Utf8.contains(actor, ':'_rune)
                            {
                                let mapFile = catch projectAsset(.mounts, path.asset, extension: "umap") orelse ""
                                if Path.equals(mapFile, .map.path)
                                {
                                    return String.from(actor)
                                }
                            }
                        }
                    }
                }
            }
        }

        return {}
    }

    mtd readTracks(scene: *Prism.Scene, lighting: *LightingReader, nodes: [..] const s32, bytes: [..] const u8,
                   clip: *Prism.Animation, maximumNodes: u64) fail
    {
        var reader = Archive{bytes: bytes}
        let count = try .asset.beginStructArray(ref reader, MaximumSequenceEntries)
        for _ in count
        {
            try checkCancellation()
            var id: Guid128
            var tracks = Archive{bytes: []}
            var property: Property
            while try .asset.readProperty(ref reader, ref property)
            {
                switch .asset.name(property.nameIndex)
                {
                case "ObjectGuid": id = try sequenceGuid(property.data)
                case "Tracks":     tracks.bytes = property.data
                default: break
                }
            }

            if not tracks.bytes.count
            {
                continue
            }

            let trackCount = try tracks.count(MaximumSequenceEntries)
            for _ in trackCount
            {
                let reference = try tracks.number!{s32}()
                var kind: string = ""
                catch
                {
                    let track = try sequenceExport(.asset, reference)
                    kind = .asset.className(track)
                    if kind == "MovieScene3DTransformTrack"
                    {
                        try .addTransformTrack(lighting, nodes, clip, id, track)
                    }
                    else
                    {
                        try .addLightTrack(scene, lighting, nodes, clip, id, track, kind, maximumNodes)
                    }
                } as error
                {
                    try checkCancellation()
                    .report.add(.label, .Animation, .Approximate, Format.toString("%: %", kind, Errors.message(error)))
                }
            }
        }
    }

    mtd addTransformTrack(lighting: *LightingReader, nodes: [..] const s32, clip: *Prism.Animation,
                          id: Guid128, track: ObjectExport) fail
    {
        let binding = .bindings.tryFind(id)
        if not binding or binding.value.object.isEmpty()
        {
            fail UnsupportedFormatError{"No supported object locator resolves the transform binding."}
        }

        let name = String.toLower(binding.value.object, .Unicode)
        var index: u64
        if binding.value.parent == (Guid128{})
        {
            let actor = .actors.tryFind(name)
            if not actor or actor.value < 0
            {
                fail UnsupportedFormatError{"The transform does not bind to a unique actor in the imported level."}
            }

            let root = try .map.objectReference(.map.exports[cast(u64, actor.value)], "RootComponent")
            if root <= 0 or cast(u64, root) > nodes.count
            {
                fail UnsupportedFormatError{"The actor's root component is not a local export."}
            }
            index = cast(u64, root - 1)
        }
        else
        {
            let owner = .bindings.tryFind(binding.value.parent)
            if not owner or owner.value.object.isEmpty() or owner.value.parent != (Guid128{})
            {
                fail UnsupportedFormatError{"No supported actor locator resolves the transform component."}
            }

            let key = String.toLower(Format.toString("%:%", name, owner.value.object), .Unicode)
            let component = .components.tryFind(key)
            if not component or component.value < 0
            {
                fail UnsupportedFormatError{"The transform does not bind to a unique imported component."}
            }
            index = cast(u64, component.value)
        }

        if nodes[index] < 0
        {
            fail UnsupportedFormatError{"The transform component has no imported scene node."}
        }

        let node = cast(u32, nodes[index])
        for channel in clip.channels where channel.moves(node)
        {
            fail UnsupportedFormatError{"Multiple tracks animate the same transform."}
        }

        let object = .map.exports[index]
        let kind = lightComponentKind(.map.className(object))
        var component: Component
        if kind != .None
        {
            var source = try lighting.readLight(.mounts, .map, object, kind)
            component = #move source.component
        }
        else
        {
            try readComponent(.map, object, ref component)
        }

        let section = try sequenceTrackSection(.asset, track, "MovieScene3DTransformSection")
        var samplers = try sequenceTransform(.asset, section, .range, .seconds, ref component)
        let paths = [Prism.AnimationPath.Translation, Prism.AnimationPath.Rotation, Prism.AnimationPath.Scale]
        for ref sampler, axis in samplers where not sampler.times.isEmpty()
        {
            clip.channels.add({target: node, path: paths[axis], sampler: cast(u32, clip.samplers.count)})
            clip.samplers.add(#move deref sampler)
        }
    }

    mtd addLightTrack(scene: *Prism.Scene, lighting: *LightingReader, nodes: [..] const s32, clip: *Prism.Animation,
                      id: Guid128, track: ObjectExport, kind: string, maximumNodes: u64) fail
    {
        if kind != "MovieSceneFloatTrack" and kind != "MovieSceneColorTrack"
        {
            fail UnsupportedFormatError{"This Sequencer track type is not imported."}
        }

        let binding = .bindings.tryFind(id)
        if not binding or binding.value.object.isEmpty()
        {
            fail UnsupportedFormatError{"No supported object locator resolves the track binding."}
        }

        let owner = .bindings.tryFind(binding.value.parent)
        if not owner or owner.value.object.isEmpty() or owner.value.parent != (Guid128{})
        {
            fail UnsupportedFormatError{"No supported actor locator resolves the component binding."}
        }

        let key = String.toLower(Format.toString("%:%", binding.value.object, owner.value.object), .Unicode)
        if let sky = .skyLights.tryFind(key)
        {
            if kind != "MovieSceneFloatTrack" or sky.value < 0 or
               (try skyLightIntensity(.map, .map.exports[cast(u64, sky.value)])) < 0
            {
                fail UnsupportedFormatError{"The SkyLight track needs one visible environment and a scalar intensity."}
            }

            try .addSkyTrack(clip, track)
            return
        }

        let entry = .components.tryFind(key)
        if not entry or entry.value < 0
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("The sequence target % is not an imported light component.", key))}
        }

        let index = cast(u64, entry.value)
        let component = cast(u32, nodes[index])
        let object = .map.exports[index]
        let source = try lighting.readLight(.mounts, .map, object, lightComponentKind(.map.className(object)))
        if not source.component.visible
        {
            fail UnsupportedFormatError{"The sequence target is hidden in the saved map."}
        }

        let path = kind == "MovieSceneFloatTrack" ? Prism.AnimationPath.LightIntensity : Prism.AnimationPath.LightColor
        let floatTrack = path == .LightIntensity
        let section = try sequenceTrackSection(.asset, track, floatTrack ? "MovieSceneFloatSection" : "MovieSceneColorSection",
                                               floatTrack ? "Intensity" : "LightColor")
        var sampler = try .lightSampler(section, path, ref source)

        var light = Prism.NoLight
        for child in scene.nodes[component].children where scene.nodes[child].light != Prism.NoLight
        {
            light = scene.nodes[child].light
            break
        }

        if light == Prism.NoLight
        {
            if scene.nodes.count >= maximumNodes
            {
                fail OverflowError{"The animated light would exceed the Unreal scene node limit."}
            }

            light = cast(u32, scene.lights.count)
            try lighting.addLight(scene, component, source, keepUnlit: true)
        }

        for channel in clip.channels where channel.drives(light, path)
        {
            fail UnsupportedFormatError{"Multiple tracks animate the same light property."}
        }

        clip.channels.add({target: light, path: path, sampler: cast(u32, clip.samplers.count)})
        clip.samplers.add(#move sampler)
    }

    mtd addSkyTrack(clip: *Prism.Animation, track: ObjectExport) fail
    {
        let path = Prism.AnimationPath.EnvironmentIntensity
        for channel in clip.channels where channel.path == path
        {
            fail UnsupportedFormatError{"Multiple tracks animate the environment intensity."}
        }

        let section = try sequenceTrackSection(.asset, track, "MovieSceneFloatSection", "Intensity")
        var sampler = try .lightSampler(section, path)
        clip.channels.add({target: 0, path: path, sampler: cast(u32, clip.samplers.count)})
        clip.samplers.add(#move sampler)
    }

    mtd lightSampler(section: ObjectExport, path: Prism.AnimationPath, source: maybe *const LightSource = null)->Prism.AnimationSampler fail
    {
        var reader = try .asset.objectData(section)
        try .asset.beginObjectProperties(ref reader)
        var property: Property
        var curves: [3] Prism.AnimationSampler
        var coversPlayback = false
        while try .asset.readProperty(ref reader, ref property)
        {
            var field = Archive{bytes: property.data}
            switch .asset.name(property.nameIndex)
            {
            case "SectionRange":
                let range = try sequenceRange(ref field)
                coversPlayback = range.start <= .range.start and range.end >= .range.end

            case "bIsActive", "BlendType", "Easing":
                try validateSequenceSection(.asset, property)

            case "FloatCurve", "RedCurve", "GreenCurve", "BlueCurve":
                let name = .asset.name(property.nameIndex)
                let index = name == "GreenCurve" ? 1 : (name == "BlueCurve" ? 2 : 0)
                curves[index] = try readSequenceFloatCurve(ref field, .range, .seconds)

            default: break
            }
        }

        if not coversPlayback or curves[0].times.isEmpty()
        {
            fail UnsupportedFormatError{"The keyed section does not provide a curve over the playback range."}
        }

        if path != .LightColor
        {
            if source and not linearLightIntensity(source)
            {
                fail UnsupportedFormatError{"The light uses logarithmic exposure units."}
            }

            let stride = curves[0].interpolation == .CubicSpline ? 3_u64 : 1_u64
            for index in curves[0].times.count
            {
                if curves[0].values[index * stride + (stride == 3 ? 1 : 0)] < 0
                {
                    fail UnsupportedFormatError{"The light intensity curve contains a negative key."}
                }
            }

            // Tangents are signed derivatives and use the same linear photometric conversion.
            if source
            {
                let scale = try lightIntensity(source, 1)
                for ref value in curves[0].values
                {
                    deref value *= scale
                    if not Math.isFinite(deref value)
                    {
                        fail InvalidFormatError{"A converted light curve contains a nonfinite value."}
                    }
                }
            }

            return #move curves[0]
        }

        for ref curve in curves[1 until 3] where curve.interpolation != curves[0].interpolation or
                                          not Slice.equals(curve.times.toSlice(), curves[0].times.toSlice())
        {
            fail UnsupportedFormatError{"The light color channels use different key times or interpolations."}
        }

        var result = Prism.AnimationSampler{components: 3, interpolation: curves[0].interpolation}
        for index in curves[0].values.count
        {
            result.values.add(curves[0].values[index])
            result.values.add(curves[1].values[index])
            result.values.add(curves[2].values[index])
        }

        result.times = #move curves[0].times
        return #move result
    }
}

// A Prism scene has one environment. Multiple visible Unreal SkyLights need their own capture
// selection before an individual component can drive that environment.
func removeAmbiguousSkyTracks(scene: *Prism.Scene, report: *ImportReport)
{
    var index = scene.animations.count
    while index
    {
        index -= 1
        let clip = ref scene.animations[index]
        for channel, channelIndex in clip.channels where channel.path == .EnvironmentIntensity
        {
            let sampler = channel.sampler
            clip.channels.removeAtOrdered(channelIndex)
            clip.samplers.removeAtOrdered(sampler)
            for ref kept in clip.channels where kept.sampler > sampler
            {
                kept.sampler -= 1
            }

            report.add(clip.name, .Animation, .Approximate, "Cannot select a capture for an animated SkyLight among multiple visible SkyLights.")
            break
        }

        if clip.channels.isEmpty()
        {
            scene.animations.removeAtOrdered(index)
        }
    }
}

private func sequenceExport(package: *const Package, reference: s32, kind = "")->ObjectExport fail
{
    if reference <= 0 or cast(u64, reference) > package.exports.count
    {
        fail InvalidFormatError{"Invalid Unreal sequence export reference."}
    }

    let result = package.exports[cast(u64, reference - 1)]
    if kind.count and package.className(result) != kind
    {
        fail InvalidFormatError{"Unexpected Unreal sequence export type."}
    }

    return result
}

private func sequenceGuid(bytes: [..] const u8)->Guid128 fail
{
    if bytes.count != #sizeof(Guid128)
    {
        fail InvalidFormatError{"Invalid Unreal sequence binding GUID."}
    }

    return Guid128.fromBytes(bytes)
}

private func readSequencePaths(package: *const Package)->Array!{SequenceObjectPath} fail
{
    var result: Array!{SequenceObjectPath}
    var reader = Archive{bytes: package.bytes(), offset: package.softPathOffset}
    for _ in package.softPathCount
    {
        var path = try package.readNumberedName(ref reader)
        discard try package.readNumberedName(ref reader)
        var subobject = try reader.text(terminated: package.version < 1016)
        result.add({asset: #move path, subobject: #move subobject})
    }

    return #move result
}

private func sequenceSeconds(package: *const Package, reader: *Archive)->f64 fail
{
    var numerator = 60000_s32
    var denominator = 1_s32
    var property: Property
    while try package.readProperty(reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "Numerator":   numerator = try field.number!{s32}()
        case "Denominator": denominator = try field.number!{s32}()
        default: break
        }
    }

    if numerator <= 0 or denominator <= 0
    {
        fail InvalidFormatError{"Invalid Unreal sequence tick rate."}
    }

    return cast(f64, denominator) / cast(f64, numerator)
}

func sequenceRange(reader: *Archive)->SequenceRange fail
{
    let lower = try reader.number!{u8}()
    let start = try reader.number!{s32}()
    let upper = try reader.number!{u8}()
    let end = try reader.number!{s32}()
    if lower != 1 or upper != 0 or reader.offset != reader.bytes.count
    {
        fail UnsupportedFormatError{"Expected a closed-open range of Unreal sequence frames."}
    }

    return {start, end}
}

private func sequenceTrackSection(package: *const Package, track: ObjectExport, sectionKind: string, expected = "")->ObjectExport fail
{
    var reader = try package.objectData(track)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var reference: s32
    var matches = not expected.count
    while try package.readProperty(ref reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "bIsEvalDisabled":
            if property.truth
            {
                fail UnsupportedFormatError{"The Unreal track is disabled."}
            }

        case "PropertyBinding":
            if not expected.count
            {
                continue
            }
            var item: Property
            while try package.readProperty(ref field, ref item)
            {
                if package.name(item.nameIndex) == "PropertyPath"
                {
                    var value = Archive{bytes: item.data}
                    matches = (try package.readNumberedName(ref value)) == expected
                }
            }

        case "Sections":
            if (try field.count(MaximumSequenceEntries)) != 1
            {
                fail UnsupportedFormatError{"The track needs exactly one keyed section."}
            }
            reference = try field.number!{s32}()

        default: break
        }
    }

    if not matches
    {
        fail UnsupportedFormatError{"The track does not bind to a supported light property."}
    }

    return try sequenceExport(package, reference, sectionKind)
}

func validateSequenceSection(package: *const Package, property: Property) fail
{
    switch package.name(property.nameIndex)
    {
    case "bIsActive":
        if not property.truth
        {
            fail UnsupportedFormatError{"The keyed section is inactive."}
        }

    case "BlendType":
        fail UnsupportedFormatError{"Keyed section blending is not supported."}

    case "Easing":
        var reader = Archive{bytes: property.data}
        var easing: Property
        while try package.readProperty(ref reader, ref easing)
        {
            let name = package.name(easing.nameIndex)
            if name != "EaseIn" and name != "EaseOut"
            {
                fail UnsupportedFormatError{"Eased keyed sections are not supported."}
            }
        }

    default: break
    }
}

func readSequenceFloatCurve(reader: *Archive, range: SequenceRange, seconds: f64)->Prism.AnimationSampler fail
{
    var curve = try readSequenceCurve(reader, range, seconds, allowCubic: true)
    return #move curve.sampler
}

func readSequenceCurve(reader: *Archive, range: SequenceRange, seconds: f64, wide = false, allowDefault = false, allowCubic = false)->SequenceCurve fail
{
    let before = try reader.number!{u8}()
    let after  = try reader.number!{u8}()
    let stride = try reader.number!{u32}()
    if stride != 4
    {
        fail UnsupportedFormatError{"Unsupported Unreal keyframe time layout."}
    }

    let count = try reader.count(MaximumSequenceEntries)
    if not count and not allowDefault
    {
        fail UnsupportedFormatError{"A Sequencer curve has no keys."}
    }

    var result = Prism.AnimationSampler{components: 1}
    let duration = cast(f32, (cast(f64, range.end) - cast(f64, range.start)) * seconds)
    for _ in count
    {
        let tick = try reader.number!{s32}()
        let time = cast(f32, (cast(f64, tick) - cast(f64, range.start)) * seconds)
        if tick < range.start or tick > range.end or (not result.times.isEmpty() and time <= result.times.back())
        {
            fail UnsupportedFormatError{"Unreal sequence keys are unordered or outside the playback range."}
        }
        result.times.add(time)
    }

    if count and ((result.times[0] > 0 and before != 4) or (result.times.back() < duration and after != 4))
    {
        fail UnsupportedFormatError{"The Unreal curve extrapolation is not constant."}
    }

    if (try reader.number!{u32}()) != (wide ? 32_u32 : 28_u32) or (try reader.count(MaximumSequenceEntries)) != count
    {
        fail UnsupportedFormatError{"Unsupported Unreal numeric keyframe layout."}
    }

    var keys: Array!{SequenceFloatKey}
    for _ in count
    {
        let value = try readSequenceNumber(reader, wide)
        let arrive = try reader.float32()
        let leave = try reader.float32()
        try reader.skip(8)     // Tangent weights, used only by weighted cubic segments.
        let weights = try reader.number!{u8}()
        try reader.skip(3)     // Tangent padding.
        let mode = try reader.number!{u8}()
        try reader.skip(3)     // Tangent mode and key padding.
        keys.add({value, arrive, leave, weights, mode})
    }

    if count
    {
        try appendSequenceKeys(ref result, keys.toSlice(), seconds, allowCubic, duration)
    }

    // Key frame numbers are in the movie scene tick resolution. This rate is channel metadata.
    let rawDefault = try readSequenceNumber(reader, wide)
    let hasDefault = (try reader.number!{u32}()) != 0
    let numerator = try reader.number!{s32}()
    let denominator = try reader.number!{s32}()
    if numerator <= 0 or denominator <= 0
    {
        fail UnsupportedFormatError{"Invalid rate in the Unreal curve metadata."}
    }

    return {sampler: #move result, defaultValue: rawDefault, hasDefault: hasDefault}
}

private struct SequenceFloatKey
{
    value, arrive, leave: f32
    weights, mode: u8
}

private func appendSequenceKeys(sampler: *Prism.AnimationSampler, keys: [..] const SequenceFloatKey, seconds: f64,
                                allowCubic: bool, duration: f32) fail
{
    let mode = keys[0].mode
    if keys.count > 1
    {
        for key in keys[until keys.count - 1] where key.mode != mode
        {
            fail UnsupportedFormatError{"Mixed Unreal sequence key interpolation is not supported."}
        }

        switch mode
        {
        case 0:
            if keys[keys.count - 1].mode == 2
            {
                fail UnsupportedFormatError{"A linear-to-cubic boundary depends on Unreal's sequence interpolation setting."}
            }

        case 1:
            sampler.interpolation = .Step

        case 2:
            if not allowCubic
            {
                fail UnsupportedFormatError{"The track cannot yet reproduce a cubic transform curve."}
            }
            sampler.interpolation = .CubicSpline

        default:
            fail UnsupportedFormatError{"Unknown Unreal sequence key interpolation."}
        }
    }

    let holdEnd = sampler.times.back() < duration
    for key, index in keys
    {
        if sampler.interpolation == .CubicSpline
        {
            if (index > 0 and (key.weights & 1) != 0) or (index + 1 < keys.count and (key.weights & 2) != 0) or key.weights > 3
            {
                fail UnsupportedFormatError{"Weighted Unreal cubic tangents are not supported."}
            }

            let arrive = index == 0 ? 0_f32 : cast(f32, cast(f64, key.arrive) / seconds)
            let leave  = index + 1 == keys.count ? 0_f32 : cast(f32, cast(f64, key.leave) / seconds)
            if not Math.isFinite(arrive) or not Math.isFinite(leave)
            {
                fail InvalidFormatError{"An Unreal sequence tangent is nonfinite."}
            }

            sampler.values.add([arrive, key.value, leave])
        }
        else
        {
            sampler.values.add(key.value)
        }
    }

    // Prism derives clip length from the last key. Hold the final value through the section end.
    if holdEnd
    {
        sampler.times.add(duration)
        let value = keys[keys.count - 1].value
        if sampler.interpolation == .CubicSpline
        {
            sampler.values.add([0_f32, value, 0_f32])
        }
        else
        {
            sampler.values.add(value)
        }
    }
}

private func readSequenceNumber(reader: *Archive, wide: bool)->f32 fail
{
    let value = wide ? cast(f32, try reader.float64()) : try reader.float32()
    if not Math.isFinite(value)
    {
        fail InvalidFormatError{"An Unreal sequence channel contains a nonfinite value."}
    }

    return value
}
