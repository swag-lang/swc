#global namespace Usd

using Core, Core.Math

private const CancellationPoint = 65536_u64

impl SceneReader
{
    // Reads the point cloud `prim`. Its points have a width and are lit, so each becomes a small
    // tetrahedron as wide as the point, or sized from the spacing of the cloud when it has no
    // widths. The normal of a corner points away from the center.
    //
    // `clip` receives the weights of the targets of a cloud whose points or widths are animated.
    mtd readPoints(prim: u32, clip: *AnimationSampler)->Array!{Primitive} fail
        where ends any SceneBuilder.scene.ignoredExtensions
    {
        var result: #returntype
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        let path    = builder.stage.pathOf(prim)
        let points  = try pointsOf(element, path, builder.timeStart)
        if points.isEmpty()
        {
            return result
        }

        try .checkBudget(prim, points.count * 4, points.count * 12)
        let domain    = PrimvarDomain{1, points.count, points.count, points.count}
        let bound     = try .materials.materialFor(prim)
        let usesColor = bound.material == NoMaterial or bound.readsDisplayColor
        let colors    = usesColor ? builder.primvar("displayColor", 3, domain) : Primvar{}
        let opacities = usesColor ? builder.primvar("displayOpacity", 1, domain) : Primvar{}

        let corners:   [4] Vector3 = [{1, 1, 1}, {1, -1, -1}, {-1, 1, -1}, {-1, -1, 1}]
        let faces:     [12] u32    = [0, 1, 2, 0, 3, 1, 0, 2, 3, 1, 3, 2]
        let spacing                = spacingOf(points.toSlice())
        let radii                  = pointRadii(builder, prim, domain, builder.timeStart, spacing)
        var primitive: Primitive
        primitive.positions.reserve(points.count * 4)
        primitive.normals.reserve(points.count * 4)
        primitive.indices.reserve(points.count * 12)
        for point, index in points
        {
            if index % CancellationPoint == CancellationPoint - 1
            {
                try checkImportCancellation("USD")
            }

            let first = cast(u32, index * 4)
            for corner in corners
            {
                let direction = corner.normalized()
                primitive.positions.add(point + direction * radii[index])
                primitive.normals.add(direction)
                if colors.isPresent() or opacities.isPresent()
                {
                    let alpha = opacities.isPresent() ? opacities.at(0, index, index)[0] : 1
                    var color = Vector4{1, 1, 1, alpha}
                    if colors.isPresent()
                    {
                        let numbers = colors.at(0, index, index)
                        color = {numbers[0], numbers[1], numbers[2], alpha}
                    }

                    primitive.colors.add(color)
                }
            }

            for face in faces
            {
                primitive.indices.add(first + face)
            }
        }

        let influences = try readInfluences(builder, prim, points.count)
        if influences.isPresent()
        {
            var pointOf: Array!{u32}
            pointOf.reserve(primitive.positions.count)
            for vertex in primitive.positions.count
            {
                pointOf.add(cast(u32, vertex / 4))
            }

            try influences.deal(builder, prim, ref primitive, pointOf.toSlice())
        }

        let inputs = builder.pointInputs(prim, "widths")
        var frames = try readShapeFrames(builder, prim, points.toSlice(), primitive.positions.count)
        if frames.codes.isEmpty()
        {
            frames = try readFramesOf(builder, prim, points.toSlice(), primitive.positions.count, inputs)
        }

        for ref offsets, frame in frames.offsets
        {
            try checkImportCancellation("USD")
            let grown = pointRadii(builder, prim, domain, frames.codes[frame], spacing)
            var target: MorphTarget
            target.positions.reserve(primitive.positions.count)
            for offset, index in offsets
            {
                for vertex in index * 4 until index * 4 + 4
                {
                    target.positions.add(offset + primitive.normals[vertex] * (grown[index] - radii[index]))
                }
            }

            primitive.targets.add(#move target)
        }

        deref clip = #move frames.clip
        try .finishPrimitive(prim, bound, ref primitive)
        result.add(#move primitive)
        return result
    }
}

// Returns the radius of each point of the cloud `prim` at time code `code`, `fallback` for a cloud
// without widths.
private func pointRadii(builder: *const SceneBuilder, prim: u32, domain: PrimvarDomain, code: f64, fallback: f32)->Array!{f32}
{
    var result: #returntype
    let widths = builder.pointValuesAt(ref builder.stage.prims[prim], "widths", 1, domain, code)
    result.reserve(domain.points)
    for index in domain.points
    {
        result.add(widths.isPresent() ? Math.abs(widths.at(0, index, index)[0]) * 0.5 : fallback)
    }

    return result
}

// Returns the radius of a mark that keeps the points of a cloud apart at any distance.
private func spacingOf(points: [..] const Vector3)->f32
{
    var low  = points[0]
    var high = low
    for point in points
    {
        low  = Vector3.min(low, deref point)
        high = Vector3.max(high, deref point)
    }

    let diagonal = (high - low).length()
    if diagonal == 0
    {
        return 0.01
    }

    let spacing = diagonal / Math.pow(cast(f32, points.count), 1.0 / 3.0)
    return Math.clamp(spacing * 0.35, diagonal * 0.0005, diagonal * 0.02)
}
