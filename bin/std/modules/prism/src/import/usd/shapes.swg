#global namespace Usd

using Core, Core.Math

private const Segments = 32_u32     // Sides of a round shape around its axis.
private const Arcs     = 8_u32      // Steps of a quarter turn from the equator to a pole.

// A circle of a surface of revolution: its radius, its height on the axis, and the normal there.
private struct Ring
{
    radius:       f32
    height:       f32
    normalRadius: f32
    normalHeight: f32
    v:            f32     // Second texture coordinate, from 0 at the bottom.
}

// Builds the primitive of a parametric gprim, in the space where its axis is Z.
private struct ShapeBuilder
{
    primitive: Primitive
}

private impl ShapeBuilder
{
    mtd addVertex(position, normal: Vector3, u, v: f32)
    {
        .primitive.positions.add(position)
        .primitive.normals.add(normal)
        .primitive.texCoordSets[0].add({u, 1 - v})
    }

    mtd addTriangle(a, b, c: u32)
    {
        .primitive.indices.add(a)
        .primitive.indices.add(b)
        .primitive.indices.add(c)
    }

    // Turns the profile `rings`, from the bottom to the top, around the axis.
    mtd addRevolution(rings: [..] const Ring)
    {
        let first  = cast(u32, .primitive.positions.count)
        let stride = Segments + 1
        for ring in rings
        {
            for segment in Segments + 1
            {
                // The seam comes back to the same place exactly.
                let u      = cast(f32, segment) / cast(f32, Segments)
                let angle  = cast(f32, segment % Segments) * (Math.ConstF32.TwoPi / cast(f32, Segments))
                let cosine = Math.cos(angle)
                let sine   = Math.sin(angle)
                .addVertex({cosine * ring.radius, sine * ring.radius, ring.height},
                           {cosine * ring.normalRadius, sine * ring.normalRadius, ring.normalHeight},
                           u,
                           ring.v)
            }
        }

        for index in 1 until cast(u32, rings.count)
        {
            let low  = first + (index - 1) * stride
            let high = low + stride
            for segment in Segments
            {
                // A ring without radius is a pole, where one side of the quad vanishes.
                if rings[index - 1].radius != 0
                {
                    .addTriangle(low + segment, low + segment + 1, high + segment + 1)
                }

                if rings[index].radius != 0
                {
                    .addTriangle(low + segment, high + segment + 1, high + segment)
                }
            }
        }
    }

    // Closes a shape with a disk facing up, or down for a `side` of -1.
    mtd addCap(radius, height, side: f32)
    {
        if radius == 0
        {
            return
        }

        let first = cast(u32, .primitive.positions.count)
        for segment in Segments
        {
            let angle  = cast(f32, segment) * (Math.ConstF32.TwoPi / cast(f32, Segments))
            let cosine = Math.cos(angle)
            let sine   = Math.sin(angle)
            .addVertex({cosine * radius, sine * radius, height},
                       {0, 0, side},
                       0.5 + cosine * 0.5,
                       0.5 + sine * side * 0.5)
        }

        for segment in 1 until Segments - 1
        {
            let next = first + segment + 1
            .addTriangle(first, side > 0 ? next - 1 : next, side > 0 ? next : next - 1)
        }
    }

    // Adds a rectangle around `center`; `right` and `up` reach its sides and turn toward its front.
    mtd addQuad(center, right, up: Vector3)
    {
        let first  = cast(u32, .primitive.positions.count)
        let normal = right.cross(up).normalizedOrZero()
        .addVertex(center - right - up, normal, 0, 0)
        .addVertex(center + right - up, normal, 1, 0)
        .addVertex(center + right + up, normal, 1, 1)
        .addVertex(center - right + up, normal, 0, 1)
        .addTriangle(first, first + 1, first + 2)
        .addTriangle(first, first + 2, first + 3)
    }

    // Brings the Z axis of the shape to `axis`, keeping its orientation.
    mtd orient(axis: string)
    {
        if axis != "X" and axis != "Y"
        {
            return
        }

        func turned(vector: Vector3, toX: bool)->Vector3
        {
            return toX ? {vector.z, vector.x, vector.y} : {vector.y, vector.z, vector.x}
        }

        for ref position in .primitive.positions
        {
            deref position = turned(deref position, axis == "X")
        }

        for ref normal in .primitive.normals
        {
            deref normal = turned(deref normal, axis == "X")
        }
    }
}

impl SceneReader
{
    // Tessellates the cube, sphere, cylinder, cone, capsule or plane `prim`, with outward normals
    // and texture coordinates.
    mtd readShape(prim: u32)->Array!{Primitive} fail
    {
        let builder  = .builder
        let element  = ref builder.stage.prims[prim]
        let typeName = element.typeName.toString()
        let code     = builder.timeStart
        let axis     = element.tokenAt("axis", code, "Z")

        // Sizes are lengths: their sign has no meaning.
        func size(element: *const Prim, name: string, code, fallback: f64)->f32
        {
            return cast(f32, Math.abs(element.numberAt(name, code, fallback)))
        }

        var shape: ShapeBuilder
        shape.primitive.texCoordSets.add(Array!{Vector2}{})
        switch typeName
        {
        case "Cube":
            let half = size(element, "size", code, 2) * 0.5
            let x    = Vector3{half, 0, 0}
            let y    = Vector3{0, half, 0}
            let z    = Vector3{0, 0, half}
            shape.addQuad(x, y, z)
            shape.addQuad(x * -1, y * -1, z)
            shape.addQuad(y, x * -1, z)
            shape.addQuad(y * -1, x, z)
            shape.addQuad(z, x, y)
            shape.addQuad(z * -1, x * -1, y)

        case "Plane":
            let width  = size(element, "width", code, 2) * 0.5
            let length = size(element, "length", code, 2) * 0.5
            switch axis
            {
            case "X": shape.addQuad({}, {0, 0, -width}, {0, length, 0})
            case "Y": shape.addQuad({}, {width, 0, 0}, {0, 0, -length})
            default:  shape.addQuad({}, {width, 0, 0}, {0, length, 0})
            }

        case "Sphere":
            let radius = size(element, "radius", code, 1)
            var rings: Array!{Ring}
            addArc(ref rings, radius, 0, -1, 1, 0, 1)
            shape.addRevolution(rings.toSlice())

        case "Capsule", "Capsule_1":
            let bottom = typeName == "Capsule" ? size(element, "radius", code, 0.5) : size(element, "radiusBottom", code, 0.5)
            let top    = typeName == "Capsule" ? bottom : size(element, "radiusTop", code, 0.5)
            let half   = size(element, "height", code, 1) * 0.5
            var rings: Array!{Ring}

            // The side is tangent to both spheres, which it meets off their equators when their
            // radii differ; a sphere inside the other leaves no side.
            let slope = half > 0 ? Math.clamp((bottom - top) / (half * 2), -1_f32, 1_f32) : 0
            addArc(ref rings, bottom, -half, -1, slope, 0, 1.0 / 3.0)
            addArc(ref rings, top, half, slope, 1, 2.0 / 3.0, 1)
            shape.addRevolution(rings.toSlice())
            shape.orient(axis)

        default:
            var bottom = size(element, "radius", code, 1)
            var top    = typeName == "Cone" ? 0_f32 : bottom
            if typeName == "Cylinder_1"
            {
                bottom = size(element, "radiusBottom", code, 1)
                top    = size(element, "radiusTop", code, 1)
            }

            let height         = size(element, "height", code, 2)
            let slant          = Vector2{height, bottom - top}.normalizedOrZero()
            let side: [2] Ring = [{radius: bottom, height: height * -0.5, normalRadius: slant.x, normalHeight: slant.y, v: 0},
                                  {radius: top, height: height * 0.5, normalRadius: slant.x, normalHeight: slant.y, v: 1}]
            shape.addRevolution(side)
            shape.addCap(bottom, height * -0.5, -1)
            shape.addCap(top, height * 0.5, 1)
            shape.orient(axis)
        }

        for position in shape.primitive.positions where not position.isFinite()
        {
            fail invalidError("USD prim % has a size beyond single precision", builder.stage.pathOf(prim))
        }

        // The same coordinates serve every set of the material.
        let bound = try .materials.materialFor(prim)
        for 1 until bound.texCoordNames.count
        {
            let coordinates = shape.primitive.texCoordSets[0]
            shape.primitive.texCoordSets.add(coordinates)
        }

        // The sides of a shape are not faces of a primvar: only a color for all of it applies.
        if bound.material == NoMaterial or bound.readsDisplayColor
        {
            let domain    = PrimvarDomain{1, 1, 1, 1}
            let colors    = builder.primvar("displayColor", 3, domain)
            let opacities = builder.primvar("displayOpacity", 1, domain)
            if colors.isPresent() or opacities.isPresent()
            {
                let color = colors.isPresent() ? Vector3{colors.at(0, 0, 0)[0], colors.at(0, 0, 0)[1], colors.at(0, 0, 0)[2]} : Vector3.One
                let alpha = opacities.isPresent() ? opacities.at(0, 0, 0)[0] : 1
                for shape.primitive.positions.count
                {
                    shape.primitive.colors.add({color.x, color.y, color.z, alpha})
                }
            }
        }

        try .finishPrimitive(prim, bound, ref shape.primitive)
        var result: #returntype
        result.add(#move shape.primitive)
        return result
    }
}

// Appends the rings of a sphere centered on the axis at `center`, between two heights given as
// sines of the latitude.
private func addArc(rings: *Array!{Ring}, radius, center, low, high, vLow, vHigh: f32)
{
    let start = Math.asin(low)
    let end   = Math.asin(high)
    let steps = Math.max(cast(u32, Math.ceil((end - start) / (Math.ConstF32.Pi / 2) * cast(f32, Arcs) - 0.001)), 1)
    for step in steps + 1
    {
        let factor   = cast(f32, step) / cast(f32, steps)
        let latitude = Math.lerp(start, end, factor)
        let isPole   = (step == 0 and low == -1) or (step == steps and high == 1)
        let cosine   = isPole ? 0 : Math.cos(latitude)
        let sine     = Math.sin(latitude)
        rings.add({cosine * radius, center + sine * radius, cosine, sine, Math.lerp(vLow, vHigh, factor)})
    }
}
