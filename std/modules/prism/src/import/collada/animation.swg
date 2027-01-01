#global namespace Collada

using Core, Core.Math, Prism.Usd

// Numbers in all the curves of a document.
private const MinCurveValues = 64_u64 * 1024 * 1024
private func maxCurveValues()->u64 => hostLimit(MinCurveValues, 4)

// Evaluations of curves for all the clips of a scene, and numbers of their keyframes.
private const MinWork = 256_u64 * 1024 * 1024
private func maxWork()->u64 => hostLimit(MinWork, 4)

// Times a segment can be halved to follow a curve.
private const MaxHalvings = 6_u32

// An animated element, and what a curve gives it.
private struct Track
{
    channel: u32     // `channel` element.
    element: u32     // Element whose numbers change.
    owner:   u32     // Node, effect, light, camera or source that holds it.
    curve:   u32     // Index in `AnimationSet.curves`.
    first:   u32     // First number that changes.
    width:   u32
}

// The tracks that change one element.
private struct TrackGroup
{
    element: u32
    rest:    Array!{f32}
    tracks:  Array!{u32}     // Indices in `AnimationSet.tracks`.
}

// One property among the numbers of an animated object.
private struct PathSpan
{
    path:  AnimationPath
    first: u32
    count: u32
}

// The keyframes of an object being baked.
private struct Bake
{
    groups: Array!{TrackGroup}
    owner:  u32
    entry:  u32     // Index in `MaterialLibrary.entries`, for an effect.
    target: u32     // Scene material, for an effect.
    times:  Array!{f32}
    values: Array!{f32}     // `width` numbers per time.
    width:  u64
}

// The animations of a document.
struct AnimationSet
{
    document: *Document
    tracks:   Array!{Track}
    curves:   Array!{Curve}

    private
    {
        curveOf: HashTable!{u32, u32}     // Index in `curves` of each `sampler` element.
        total:   u64     // Numbers in `curves`.
        work:    u64
        builder: maybe *SceneBuilder
    }
}

impl AnimationSet
{
    // Reads every channel of the document whose target the scene can hold.
    func read(document: *Document)->AnimationSet fail
    {
        var result = AnimationSet{document: document}
        for index in cast(u32, document.count()) where document.name(index) == "channel"
        {
            let owner = document.parent(index)
            if owner != NoElement and document.name(owner) == "animation"
            {
                try result.addChannel(index)
            }
        }

        return result
    }

    // Lists the elements that an animation changes: nodes, effects, lights, cameras and sources.
    mtd const owners()->HashTable!{u32, bool}
    {
        var result: #returntype
        for track in .tracks
        {
            if not result.contains(track.owner)
            {
                result.add(track.owner, true)
            }
        }

        return result
    }

    private mtd addChannel(channel: u32) fail
    {
        let document = .document
        let address  = try .resolve(document.attribute(channel, "target"))
        let sampler  = document.target(channel, "source", "sampler")
        if address.element == NoElement or sampler == NoElement
        {
            return
        }

        if not .curveOf.contains(sampler)
        {
            try checkImportCancellation("COLLADA")
            var curve = try Curve.read(document, sampler)
            .total += curve.values.count
            if .total > maxCurveValues()
            {
                fail limitError("COLLADA animations exceed the limit of % values", maxCurveValues())
            }

            .curveOf.add(sampler, cast(u32, .curves.count))
            .curves.add(#move curve)
        }

        let curve = .curveOf[sampler]
        let width = .curves[curve].width
        let rest  = catch document.floats(address.element)
        {
            return
        }
        if .curves[curve].times.isEmpty() or
           address.first + width > rest.count or
           (address.isOne and width != 1)
        {
            return
        }

        .tracks.add({channel, address.element, address.owner, curve, address.first, cast(u32, width)})
    }

    // Follows the address of an animated value: `node/rotateX.ANGLE`, `node/matrix(3)(0)`.
    private mtd const resolve(address: string)->struct {element, owner, first: u32, isOne: bool} fail
    {
        const Members: [?] struct {name: string, index: u32} = [
            {"X", 0}, {"Y", 1}, {"Z", 2}, {"W", 3}, {"R", 0}, {"G", 1}, {"B", 2}, {"A", 3},
            {"U", 0}, {"V", 1}, {"S", 0}, {"T", 1}, {"P", 2}, {"Q", 3}, {"ANGLE", 3}, {"TIME", 0}]
        let document = .document
        var result: #returntype
        result.element = NoElement
        var path   = address
        var member = ""
        let slash  = Utf8.lastIndexOf(address, '/')
        let from   = slash == Swag.U64.Max ? 0_u64 : slash
        for index in from until address.count where address[index] == '.' or address[index] == '('
        {
            // The identifier of an element alone can hold a dot.
            if slash == Swag.U64.Max and address[index] == '.'
            {
                continue
            }

            path   = address[until index]
            member = address[index to]
            break
        }

        var element = NoElement
        var start   = 0_u64
        for end in path.count + 1 where end == path.count or path[end] == '/'
        {
            let part = path[start until end]
            element = start == 0 ? document.find(part) : document.findSid(element, part)
            start   = end + 1
            if element == NoElement
            {
                return result
            }
        }

        // A parameter holds its value in an element of its own.
        for
        {
            let children = document.children(element)
            if children.isEmpty()
            {
                break
            }

            element = NoElement
            for child in children
            {
                let name = document.name(child)
                if name == "color" or Utf8.startsWith(name, "float")
                {
                    element = child
                    break
                }
            }

            if element == NoElement
            {
                return result
            }
        }

        result.owner = element
        for
        {
            let name = document.name(result.owner)
            if name == "node" or
               name == "effect" or
               name == "light" or
               name == "camera" or
               name == "source"
            {
                break
            }

            result.owner = document.parent(result.owner)
            if result.owner == NoElement
            {
                return result
            }
        }

        if Utf8.startsWith(member, ".")
        {
            let name = member[1 to]

            // A skew starts with its angle.
            var isKnown = name == "ANGLE" and document.name(element) == "skew"
            if not isKnown
            {
                for known in Members where known.name == name
                {
                    result.first = known.index
                    isKnown      = true
                    break
                }
            }

            result.isOne = isKnown
            if not isKnown and document.child(result.owner, name) == NoElement
            {
                return result
            }
        }
        else if member.count
        {
            // One index in a list, or the column then the row of a matrix.
            let first = plainInteger(member, 1)
            var row   = 0_s64
            if first.end == 0 or
               first.end >= member.count or
               member[first.end] != ')' or
               first.value < 0 or
               first.value > Swag.S32.Max
            {
                return result
            }

            if first.end + 1 < member.count
            {
                let second = plainInteger(member, first.end + 2)
                if second.end == 0 or second.value < 0 or second.value > 3
                {
                    return result
                }

                row = second.value
            }

            result.first = cast(u32, first.value + row * 4)
            result.isOne = true
        }

        result.element = element
        return result
    }

    // Converts the animations to clips: one for each `animation_clip`, and one for the animations that
    // no clip plays.
    mtd bake(builder: *SceneBuilder) fail
        where ends any Document.overrides
    {
        let document = .document
        .builder = builder
        defer .builder = null
        var isPlayed: Array!{bool}
        isPlayed.resize(.tracks.count)
        for library in document.children(document.root(), "library_animation_clips")
        {
            for clip in document.children(library, "animation_clip")
            {
                var sources: HashTable!{u32, bool}
                for instance in document.children(clip, "instance_animation")
                {
                    let source = document.target(instance, "url", "animation")
                    if source != NoElement and not sources.contains(source)
                    {
                        sources.add(source, true)
                    }
                }

                var selected: Array!{u32}
                for track, index in .tracks
                {
                    try .charge(1)
                    var element = track.channel
                    while element != NoElement and not sources.contains(element)
                    {
                        element = document.parent(element)
                    }

                    if element != NoElement
                    {
                        selected.add(cast(u32, index))
                        isPlayed[index] = true
                    }
                }

                let start = catch StrConv.toF32(document.attribute(clip, "start")) orelse 0
                let end   = catch StrConv.toF32(document.attribute(clip, "end")) orelse 0
                let isCut = end > start and Math.isFinite(start) and Math.isFinite(end)
                try .addClip(document.label(clip), selected.toSlice(), start, isCut ? end : 0, isCut)
            }
        }

        var left: Array!{u32}
        for played, index in isPlayed where not played
        {
            left.add(cast(u32, index))
        }

        var name = ""
        for library in document.children(document.root(), "library_animations") where name.count == 0
        {
            name = document.label(library)
        }

        try .addClip(name, left.toSlice(), 0, 0, false)
        document.overrides.clear()
    }

    private mtd charge(count: u64) fail
    {
        .work += count
        if .work > maxWork()
        {
            fail limitError("COLLADA animations exceed the limit of % baked values", maxWork())
        }
    }

    // Adds the clip that plays the tracks `selected`, from `start` to `end` when `isCut`, else from
    // the first key to the last.
    private mtd addClip(name: string, selected: [..] const u32, start, end: f32, isCut: bool) fail
    {
        if selected.count == 0
        {
            return
        }

        // Group the tracks by what they move, in the order of the file.
        var ownerOf: HashTable!{u32, u32}
        var bakes:   Array!{Bake}
        var groupOf: HashTable!{u32, u32}
        var first = start
        for index in selected
        {
            let track = .tracks[index]
            first = isCut ? first : Math.min(first, .curves[track.curve].times.front())
            if not ownerOf.contains(track.owner)
            {
                ownerOf.add(track.owner, cast(u32, bakes.count))
                bakes.add({owner: track.owner})
            }

            let bake = ref bakes[ownerOf[track.owner]]
            if not groupOf.contains(track.element)
            {
                groupOf.add(track.element, cast(u32, bake.groups.count))
                bake.groups.add({element: track.element, rest: try .document.floats(track.element)})
            }

            bake.groups[groupOf[track.element]].tracks.add(index)
        }

        let builder = unwrap .builder
        var clip    = Animation{name: name}
        for ref bake in bakes
        {
            try checkImportCancellation("COLLADA")

            // One effect can show with different textures.
            if .document.name(bake.owner) == "effect"
            {
                for material in builder.materials.materialsOf(bake.owner)
                {
                    bake.entry  = material.entry
                    bake.target = material.index
                    try .bakeObject(bake, first, end, isCut)
                    try .addChannels(ref clip, bake, first)
                }

                continue
            }

            if not .targetsOf(bake).isEmpty()
            {
                try .bakeObject(bake, first, end, isCut)
                try .addChannels(ref clip, bake, first)
            }
        }

        if not clip.channels.isEmpty()
        {
            builder.scene.animations.add(#move clip)
        }
    }

    // Returns the scene objects that the channels of `bake` drive.
    private mtd const targetsOf(bake: *const Bake)->Array!{u32}
    {
        let builder = unwrap .builder
        var result: #returntype
        switch .document.name(bake.owner)
        {
        case "effect":
            result.add(bake.target)

        case "source":
            for morph in builder.morphs where morph.weights == bake.owner
            {
                result.add(morph.node)
            }

        default:
            if let known = builder.placed.tryFind(bake.owner)
            {
                result = known.value
            }
        }

        return result
    }

    private mtd const pathsOf(bake: *const Bake)->Array!{PathSpan}
    {
        const NodePaths:     [?] AnimationPath = [.Translation, .Rotation, .Scale]
        const MaterialPaths: [?] AnimationPath = [.BaseColor, .Emissive, .SpecularColor, .Roughness, .Ior]
        const LightPaths:    [?] AnimationPath = [.LightColor, .LightIntensity, .InnerConeAngle, .OuterConeAngle]
        const CameraPaths:   [?] AnimationPath = [.VerticalFov, .CameraAspect, .NearPlane, .FarPlane, .XMagnify, .YMagnify]
        var paths:  [..] const AnimationPath = NodePaths
        var result: #returntype
        switch .document.name(bake.owner)
        {
        case "effect":
            paths = MaterialPaths

        case "light":
            paths = LightPaths

        case "camera":
            paths = CameraPaths

        case "source":
            result.add(PathSpan{.Weights, 0, cast(u32, .targetCount(bake.owner))})
            return result

        default:
            break
        }

        var next = 0_u32
        for path in paths
        {
            result.add({path, next, path.components()})
            next += path.components()
        }

        return result
    }

    private mtd const targetCount(source: u32)->u64
    {
        let builder = unwrap .builder
        for morph in builder.morphs where morph.weights == source
        {
            return morph.count
        }

        return 0
    }

    // Returns the numbers of the object with what the document holds now.
    private mtd const convert(bake: *const Bake)->Array!{f32} fail
    {
        let document = .document
        let builder  = unwrap .builder
        var result: #returntype
        switch document.name(bake.owner)
        {
        case "node":
            let placement   = (try transformOf(document, bake.owner)).decomposed().placement
            let translation = placement.translationVector()
            let rotation    = placement.rotation.toQuaternion()
            let scale       = placement.scaleVector()
            result = [translation.x, translation.y, translation.z, rotation.x, rotation.y, rotation.z, rotation.w, scale.x, scale.y, scale.z]

        case "effect":
            let entry  = ref builder.materials.entries[bake.entry]
            let effect = try Effect.read(document, entry.element)
            var moved  = entry.effect
            moved.emission          = effect.emission
            moved.diffuse           = effect.diffuse
            moved.specular          = effect.specular
            moved.shininess         = effect.shininess
            moved.transparency      = effect.transparency
            moved.indexOfRefraction = effect.indexOfRefraction
            moved.transparent.value = effect.transparent.value
            let material = moved.toMaterial(builder.scene.materials[bake.target].textures, true)
            result = [material.baseColor.x, material.baseColor.y, material.baseColor.z, material.baseColor.w,
                      material.emissive.x, material.emissive.y, material.emissive.z,
                      material.specular.color.x, material.specular.color.y, material.specular.color.z,
                      material.roughness, material.ior]

        case "light":
            var light: Light
            discard try readLight(document, bake.owner, builder.space.meters, ref light)
            result = [light.color.x, light.color.y, light.color.z, light.intensity, light.innerConeAngle.radians, light.outerConeAngle.radians]

        case "camera":
            let camera = try cameraOf(document, bake.owner, builder.space.meters)
            result = [camera.verticalFov.radians, camera.aspect, camera.nearPlane, camera.farPlane, camera.xMagnify, camera.yMagnify]

        default:
            result = try MorphBinding.weightsOf(document, bake.owner, .targetCount(bake.owner))
        }

        return result
    }

    // Returns the numbers of the object at `time`, in the segments of its curves that hold `from`.
    private mtd sample(bake: *Bake, from, time: f32)->Array!{f32} fail
    {
        for ref group in bake.groups
        {
            var values   = group.rest
            let isMatrix = .document.name(group.element) == "matrix"
            for index in group.tracks
            {
                let track = .tracks[index]
                .curves[track.curve].evaluate(from, time, isMatrix and track.width == 16, values[track.first until track.first + track.width])
            }

            try .charge(group.tracks.count + values.count)
            .document.overrides[group.element] = #move values
        }

        return try .convert(bake)
    }

    private mtd addKey(bake: *Bake, time: f32, values: Array!{f32}) fail
    {
        try .charge(values.count)
        bake.times.add(time)
        bake.values.add(values.toSlice())
        bake.width = values.count
    }

    // Samples the object at every key of its curves, and between them where it does not move along a
    // straight line.
    private mtd bakeObject(bake: *Bake, first, stop: f32, isCut: bool) fail
    {
        var keys: Array!{f32}
        bake.times.clear()
        bake.values.clear()
        for ref group in bake.groups
        {
            for index in group.tracks
            {
                let curve = ref .curves[.tracks[index].curve]
                try .charge(curve.times.count)
                for time in curve.times where not isCut or (time > first and time < stop)
                {
                    keys.add(time)
                }
            }
        }

        if isCut
        {
            keys.add(first)
            keys.add(stop)
        }

        keys.sort()
        var count = 0_u64
        for time in keys where count == 0 or time > keys[count - 1]
        {
            keys[count] = time
            count       += 1
        }

        keys.count = count
        var before = try .sample(bake, keys[0], keys[0])
        for index in 1 until count
        {
            let from  = keys[index - 1]
            let end   = keys[index]
            let after = try .sample(bake, from, end)
            try .addKey(bake, from, before)
            try .refine(bake, from, from, before, end, after)

            // A value that jumps at a key holds until just before it.
            before = try .sample(bake, end, end)
            let last = end - Math.max(Math.abs(end) * 2e-7, 1e-6)
            if before != after and last > from
            {
                try .addKey(bake, last, after)
            }
        }

        try .addKey(bake, keys[count - 1], before)
        .document.overrides.clear()
    }

    // Returns how many pieces the segment that starts at `from` needs before it can be measured: a
    // rotation looks still over a whole turn.
    private mtd const pieceCount(bake: *const Bake, from: f32)->u32
    {
        const MaxPieces = 1024_f32
        var result = 1_f32
        for ref group in bake.groups
        {
            let isTurn = .document.name(group.element) == "rotate"
            for index in group.tracks
            {
                let track = .tracks[index]
                let curve = ref .curves[track.curve]
                let key   = curve.keyAt(from)
                if key + 1 == curve.times.count or curve.modes[key] == .Step
                {
                    continue
                }

                result = Math.max(result, curve.modes[key] == .Bezier ? 2 : 1)
                if isTurn and track.first + track.width == 4
                {
                    let last = track.width - 1
                    let turn = curve.values[(key + 1) * track.width + last] - curve.values[key * track.width + last]
                    result = Math.max(result, Math.min(Math.ceil(Math.abs(turn) / 90), MaxPieces))
                }
            }
        }

        return cast(u32, result)
    }

    // Adds the keys between two times of one segment that a straight line needs to follow the object.
    private mtd refine(bake: *Bake, segment, start: f32, before: Array!{f32}, end: f32, after: Array!{f32}) fail
    {
        let pieces = .pieceCount(bake, segment)
        var from   = start
        var value  = before
        for piece in 1 to pieces
        {
            let time = piece == pieces ? end : start + (end - start) * cast(f32, piece) / cast(f32, pieces)
            if time <= from
            {
                continue
            }

            let next = piece == pieces ? after : try .sample(bake, segment, time)
            try .halve(bake, segment, from, value, time, next, 0)
            if piece != pieces
            {
                try .addKey(bake, time, next)
            }

            from  = time
            value = next
        }
    }

    private mtd halve(bake: *Bake, segment, start: f32, before: Array!{f32}, end: f32, after: Array!{f32}, depth: u32) fail
    {
        let middle = start + (end - start) / 2
        if depth == MaxHalvings or middle <= start or middle >= end
        {
            return
        }

        let half  = try .sample(bake, segment, middle)
        let spans = .pathsOf(bake)
        if isStraight(spans, before, after, half, 0.5)
        {
            // An even curve crosses its chord in the middle.
            let quarter = try .sample(bake, segment, start + (end - start) / 4)
            if isStraight(spans, before, after, quarter, 0.25)
            {
                return
            }
        }

        try .halve(bake, segment, start, before, middle, half, depth + 1)
        try .addKey(bake, middle, half)
        try .halve(bake, segment, middle, half, end, after, depth + 1)
    }

    // Adds a channel for each property of the object that leaves its value at rest.
    private mtd addChannels(clip: *Animation, bake: *const Bake, start: f32) fail
    {
        let builder = unwrap .builder
        let rest    = try .convert(bake)
        let targets = .targetsOf(bake)
        for span in .pathsOf(bake)
        {
            var isMoving = false
            var isStill  = true
            for value, index in bake.values where index % bake.width >= span.first and index % bake.width < span.first + span.count
            {
                isMoving = isMoving or value != rest[index % bake.width]
                isStill  = isStill and value == bake.values[index % bake.width]
            }

            if not isMoving or span.count == 0
            {
                continue
            }

            var sampler = AnimationSampler{components: span.count}
            var previous: Quaternion
            for time, index in bake.times
            {
                if index and isStill
                {
                    break
                }

                // Times that differ in the file can meet once they start from zero.
                let shifted = Math.max(time - start, 0)
                if index and shifted <= sampler.times.back()
                {
                    continue
                }

                let first  = index * bake.width + span.first
                let values = bake.values[first until first + span.count]
                sampler.times.add(shifted)
                if span.path != .Rotation
                {
                    sampler.values.add(values)
                    continue
                }

                // Keep the shortest way from one rotation to the next.
                var rotation = Quaternion{values[0], values[1], values[2], values[3]}
                if index and rotation.dot(previous) < 0
                {
                    rotation = {-rotation.x, -rotation.y, -rotation.z, -rotation.w}
                }

                previous = rotation
                sampler.values.add([rotation.x, rotation.y, rotation.z, rotation.w])
            }

            try .charge(sampler.values.count)
            let index = cast(u32, clip.samplers.count)
            clip.samplers.add(#move sampler)
            for target in targets
            {
                clip.channels.add({target: target, path: span.path, sampler: index})
                if span.path == .BaseColor and
                   builder.scene.materials[target].alphaMode == .Opaque and
                   .fades(bake, span)
                {
                    builder.scene.materials[target].alphaMode = .Blend
                }
            }
        }
    }

    // Reports whether the opacity of a material changes.
    private mtd const fades(bake: *const Bake, span: PathSpan)->bool
    {
        for value, index in bake.values where index % bake.width == span.first + 3 and value < 1
        {
            return true
        }

        return false
    }
}

// Reports whether `middle` is what a straight line from `before` to `after` gives at `factor`.
private func isStraight(spans: Array!{PathSpan}, before, after, middle: Array!{f32}, factor: f32)->bool
{
    const Tolerance = 5e-4_f32
    for span in spans
    {
        if span.path == .Rotation
        {
            let first = span.first
            let start = Quaternion{before[first], before[first + 1], before[first + 2], before[first + 3]}
            let end   = Quaternion{after[first], after[first + 1], after[first + 2], after[first + 3]}
            let half  = Quaternion{middle[first], middle[first + 1], middle[first + 2], middle[first + 3]}
            if 1 - Math.abs(Quaternion.slerp(start, end, factor).dot(half)) > 1e-6
            {
                return false
            }

            continue
        }

        var largest = 0_f32
        for index in span.first until span.first + span.count
        {
            largest = Math.max(largest, Math.max(Math.abs(before[index]), Math.abs(after[index])))
        }

        for index in span.first until span.first + span.count
        {
            let line = before[index] + (after[index] - before[index]) * factor
            if Math.abs(middle[index] - line) > largest * Tolerance + 1e-6
            {
                return false
            }
        }
    }

    return true
}
