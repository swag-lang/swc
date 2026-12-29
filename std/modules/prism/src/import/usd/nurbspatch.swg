#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

private const CancellationVertex = 65536_u64

private func readAxis(prim: *const Prim, path, direction: string, code: f64)->NurbsAxis fail
{
    func numbers(prim: *const Prim, direction, name: string, code: f64)->maybe *const Value
    {
        var fullName = String.from(direction)
        fullName.append(name)
        return prim.property(fullName)?.valueAt(code)
    }

    var result: #returntype
    let count = numbers(prim, direction, "VertexCount", code)
    let order = numbers(prim, direction, "Order", code)
    if count == null or order == null
    {
        fail invalidError("USD patch % has no point count or no order along %", path, direction)
    }

    result.count = cast(u32, Math.clamp(count.number(0), 0, Swag.S32.Max))
    result.order = cast(u32, Math.clamp(order.number(0), 0, Swag.S32.Max))
    if let knots = numbers(prim, direction, "Knots", code)
    {
        result.knots.reserve(knots.count())
        for index in knots.count()
        {
            result.knots.add(knots.number(index))
        }
    }

    if not result.isValid()
    {
        fail invalidError("USD patch % has knots along % that do not go with its order and its points", path, direction)
    }

    if let range = numbers(prim, direction, "Range", code) where range.count() == 1
    {
        let ends = range.floats()
        if ends.count == 2 and Math.isFinite(ends[0]) and Math.isFinite(ends[1])
        {
            result.first = ends[0]
            result.last  = ends[1]
        }
    }

    return result
}

impl SceneReader
{
    // Reads the NURBS surface `prim`, drawn whole when curves trim it. Its primvars follow its points.
    //
    // `clip` receives the weights of the targets of a patch whose points are animated.
    mtd readPatch(prim: u32, clip: *AnimationSampler)->Array!{Primitive} fail
        where ends any SceneBuilder.scene.ignoredExtensions
        where ends clip
        where waits
    {
        var result: #returntype
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        let path    = builder.stage.pathOf(prim)
        let code    = builder.timeStart
        let points  = try pointsOf(element, path, code)
        if points.isEmpty()
        {
            return result
        }

        var patch: NurbsSurface
        patch.u = try readAxis(element, path, "u", code)
        patch.v = try readAxis(element, path, "v", code)
        if points.count != cast(u64, patch.u.count) * patch.v.count
        {
            fail invalidError("USD patch % has % points for % by %", path, points.count, patch.u.count, patch.v.count)
        }

        if let weights = element.property("pointWeights")?.valueAt(code) where weights.count() == points.count
        {
            patch.weights = weights.floats()
        }

        if let curves = element.property("trimCurve:counts")?.valueAt(code) where curves.count() != 0
        {
            builder.ignore("UsdGeomNurbsPatch.trimCurve")
        }

        let vertexRoom = builder.options.maxVertices - Math.min(builder.vertexCount, builder.options.maxVertices)
        let indexRoom  = builder.options.maxIndices - Math.min(builder.indexCount, builder.options.maxIndices)
        if not patch.prepare(Math.min(vertexRoom, indexRoom / 6))
        {
            fail limitError("USD patch % needs more points than the limits allow", path)
        }

        try placePatch(ref patch, points.toSlice(), path)

        // The other interpolations have no element here that this domain could count.
        let domain    = PrimvarDomain{1, points.count, Swag.U64.Max, Swag.U64.Max}
        let bound     = try .materials.materialFor(prim)
        let isFlipped = element.tokenAt("orientation", code, "rightHanded") == "leftHanded"
        let side      = isFlipped ? -1_f32 : 1_f32
        var primitive: Primitive
        for ref normal in patch.normals
        {
            deref normal *= side
        }

        primitive.normals = patch.normals

        if bound.material == NoMaterial or bound.readsDisplayColor
        {
            let colors    = builder.primvar("displayColor", 3, domain)
            let opacities = builder.primvar("displayOpacity", 1, domain)
            if colors.isPresent() or opacities.isPresent()
            {
                let hues   = try spread(ref patch, colors)
                let alphas = try spread(ref patch, opacities)
                for index in patch.positions.count
                {
                    let at    = index * colors.width
                    var color = Vector4{1, 1, 1, alphas.isEmpty() ? 1 : alphas[index * opacities.width]}
                    if not hues.isEmpty()
                    {
                        color = {hues[at], hues[at + 1], hues[at + 2], color.w}
                    }

                    primitive.colors.add(color)
                }
            }
        }

        for name in .texCoordNames(prim, bound)
        {
            let set    = builder.primvar(name.toString(), 2, domain)
            let values = try spread(ref patch, set)
            var coordinates: Array!{Vector2}
            for index in patch.positions.count
            {
                // The origin of V moves to the top.
                let at = index * set.width
                coordinates.add(values.isEmpty() ? Vector2{0, 1} : Vector2{values[at], 1 - values[at + 1]})
            }

            primitive.texCoordSets.add(#move coordinates)
        }

        var corners: Array!{u32}
        var ends:    Array!{u32}
        patch.addFaces(ref corners, ref ends)
        var first = 0_u32
        for end in ends
        {
            for corner in first + 2 until end
            {
                primitive.indices.add(corners[first])
                primitive.indices.add(corners[isFlipped ? corner : corner - 1])
                primitive.indices.add(corners[isFlipped ? corner - 1 : corner])
            }

            first = end
        }

        if primitive.indices.isEmpty()
        {
            return result
        }

        primitive.positions = #move patch.positions
        let influences = try readInfluences(builder, prim, points.count)
        if influences.isPresent()
        {
            // Each point of the grid leans on the joints of the control points it mixes. Bound what
            // listing them takes: up to 256 terms per point at the highest orders.
            let terms = cast(u64, patch.u.order) * patch.v.order
            if primitive.positions.count > Math.min(builder.options.maxVertices, Swag.U32.Max / 16) * 16 / terms
            {
                fail limitError("USD patch % is too dense to be skinned within the limit of % vertices", path, builder.options.maxVertices)
            }

            var stencils = Stencils.create(points.count, primitive.positions.count)
            var pointOf:  Array!{u32}
            var controls: Array!{u32}
            var shares:   Array!{f32}
            for vertex in primitive.positions.count
            {
                if vertex % CancellationVertex == CancellationVertex - 1
                {
                    try checkImportCancellation("USD")
                }

                controls.clear()
                shares.clear()
                patch.sharesOf(vertex, ref controls, ref shares)
                for control, term in controls
                {
                    stencils.add(control, shares[term])
                }

                stencils.endRow()
                pointOf.add(cast(u32, vertex))
            }

            try influences.mixed(ref stencils).deal(builder, prim, ref primitive, pointOf.toSlice())
        }

        var frames = try readShapeFrames(builder, prim, points.toSlice(), primitive.positions.count)
        if frames.codes.isEmpty()
        {
            frames = try readFramesOf(builder, prim, points.toSlice(), primitive.positions.count)
        }

        for ref offsets in frames.offsets
        {
            for ref offset, index in offsets
            {
                deref offset += points[index]
            }

            try placePatch(ref patch, offsets.toSlice(), path)
            for ref normal in patch.normals
            {
                deref normal *= side
            }

            primitive.targets.add(targetTo(primitive.positions.toSlice(), primitive.normals.toSlice(), patch.positions.toSlice(), patch.normals.toSlice()))
        }

        deref clip = #move frames.clip
        try .finishPrimitive(prim, bound, ref primitive)
        result.add(#move primitive)
        return result
    }
}

private func placePatch(patch: *NurbsSurface, points: [..] const Vector3, path: string) fail
{
    try patch.place(points, "USD")
    for position, index in patch.positions where not position.isFinite()
    {
        fail invalidError("USD patch % reaches a place that is not finite at point %", path, index)
    }
}

// Returns the values of `primvar` at each point of the grid of `patch`, empty when it has none.
private func spread(patch: *const NurbsSurface, primvar: Primvar)->Array!{f32} fail
{
    var values: Array!{f32}
    if not primvar.isPresent()
    {
        return values
    }

    try checkImportCancellation("USD")
    if primvar.reach != .Vertex
    {
        for _ in patch.positions.count
        {
            values.add(primvar.item(0))
        }

        return values
    }

    if primvar.indices.isEmpty()
    {
        return patch.evaluate(primvar.values.toSlice(), primvar.width)
    }

    for index in cast(u64, patch.u.count) * patch.v.count
    {
        values.add(primvar.item(index))
    }

    return patch.evaluate(values.toSlice(), primvar.width)
}
