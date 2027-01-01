#global namespace ThreeMf

using Core, Core.Math, Swag

private const RelationshipsNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
private const ModelRelationship      = "http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"
private const RelationshipsPart      = "_rels/.rels"

// Components nested in each other. Readers of the scene follow its hierarchy recursively.
private const MaxComponentDepth = 128_u32

private const MinMaterials = 65536_u64
private func maxMaterials()->u64 => hostLimit(MinMaterials, 1024)

// Triangles built between two checks for cancellation.
private const CancellationTriangles = 65536_u64

// Builds the scene from the model parts, which are read when something places their objects.
private struct Builder
{
    scene:          Scene
    package:        ZipPackage
    options:        ImportOptions
    budget:         u64     // Bytes the import can still read.
    models:         Array!{Model}
    modelIndices:   HashTable!{String, u32}     // Index in `models` of each part read.
    imageIndices:   HashTable!{String, u32}     // Index in the scene of each image decoded.
    opacities:      HashTable!{u32, bool}       // Whether each image examined is opaque.
    colorMaterial:  u32 = NoMaterial            // Material that shows vertex colors alone.
    coverMaterial:  u32 = NoMaterial            // The same, blended by the alpha of the colors.
    outputVertices: u64
    outputIndices:  u64
}

// Beams or balls built between two checks for cancellation.
private const CancellationBeams = 1024_u64

// A mesh being built, whose primitives gather the triangles that draw alike.
private struct MeshParts
{
    mesh:    Mesh
    indices: HashTable!{u64, u32}     // Primitive of each look.
    lastKey: u64 = Swag.U64.Max
    last:    u32     // Primitive of `lastKey`.
}

private impl MeshParts
{
    // Returns the primitive of the triangles that draw as `look`, valid until the next one is added.
    mtd partOf(look: Look)->*Primitive
    {
        let key = (cast(u64, look.material) << 2) | (look.hasColors ? 2 : 0) | (look.hasTexCoords ? 1 : 0)
        if key != .lastKey
        {
            .lastKey = key
            if let found = .indices.tryFind(key)
            {
                .last = found.value
            }
            else
            {
                .last = cast(u32, .mesh.primitives.count)
                .indices.add(key, .last)
                .mesh.primitives.add(Primitive{material: look.material})
                if look.hasTexCoords
                {
                    .mesh.primitives[.last].texCoordSets.add({})
                }
            }
        }

        return ref .mesh.primitives[.last]
    }

    // Removes the primitives that clipping left without a triangle. No other is added afterwards.
    mtd dropEmpty()
    {
        for index in reversed(.mesh.primitives.count) where .mesh.primitives[index].indices.isEmpty()
        {
            .mesh.primitives.removeAtOrdered(index)
        }
    }
}

// The property group of one triangle or beam, with the property of each corner.
private struct Surface
{
    group:      maybe *PropertyGroup
    properties: [3] u32
}

private impl Surface
{
    // Returns how many times the surface is drawn: once, and once for each layer over it.
    mtd const lookCount()->u64 => 1 + (.group ? .group.overlays.count : 0)
    mtd const lookAt(step: u64, bottom: Look)->Look => step == 0 ? bottom : .group!.overlays[step - 1]
}

// Finds the 3D model part through the package relationships.
private func findModelPart(package: *const ZipPackage, budget: *u64)->String fail
{
    let bytes = try package.read(RelationshipsPart, budget)
    var xml   = try XmlReader.open(bytes.toSlice(), RelationshipsPart)
    discard try xml.next()
    let depth = xml.depth()
    while try xml.nextChild(depth)
    {
        if xml.isElement(RelationshipsNamespace, "Relationship") and
           (xml.attribute("Type") orelse "") == ModelRelationship and
           (xml.attribute("TargetMode") orelse "Internal") == "Internal"
        {
            return partName(xml.attribute("Target") orelse "")
        }
    }

    fail invalidError("3MF package has no relationship to a 3D model")
}

private impl Builder
{
    mtd build() fail
    {
        let rootPath = try findModelPart(ref .package, ref .budget)
        discard try .modelIndex(rootPath)

        // The build of the root model is the only one that places objects.
        let items = #move .models[0].items
        if items.isEmpty()
        {
            fail invalidError("3MF model \"%\" has a build without items", rootPath)
        }

        // 3MF is Z up and gives its unit. The scene is Y up and in meters.
        let unit = .models[0].unit
        try .checkPlacements(items.toSlice())
        with var root: Node
        {
            .hasMatrix      = true
            .matrix         = Matrix4x4.createIdentity()
            .matrix.m[0, 0] = unit
            .matrix.m[1, 1] = 0
            .matrix.m[1, 2] = -unit
            .matrix.m[2, 1] = unit
            .matrix.m[2, 2] = 0
        }

        .scene.nodes.add(#move root)
        .scene.roots.add(0)
        var children: Array!{u32}
        for item in items
        {
            children.add(try .place(item, 0, 0))
        }

        .scene.nodes[0].children = #move children
        if .outputIndices == 0
        {
            fail invalidError("3MF model \"%\" places no triangle", rootPath)
        }
    }

    // Count the expanded tree before allocating nodes. A small chain of shared components
    // can represent more placements than a scene index can address.
    mtd checkPlacements(items: [..] const Placement) fail
    {
        let limit = Math.min(.options.maxNodes, cast(u64, Swag.U32.Max))
        if not limit
        {
            fail limitError("3MF scene exceeds the limit of % nodes", limit)
        }

        var remaining = limit - 1     // Root node.
        for item in items
        {
            try .countPlacement(item, 0, 0, ref remaining)
        }
    }

    mtd countPlacement(placement: Placement, parent, depth: u32, remaining: *u64) fail
    {
        try checkImportCancellation("3MF")
        if depth == MaxComponentDepth
        {
            fail limitError("3MF components exceed the limit of % nested objects", MaxComponentDepth)
        }

        let modelIndex  = try .placementModel(placement, parent)
        let objectIndex = try .models[modelIndex].objectIndex(placement.object)
        let cached      = .models[modelIndex].objects[objectIndex].nodeCount
        if deref remaining < Math.max(cached, 1)
        {
            fail limitError("3MF scene exceeds the limit of % nodes", Math.min(.options.maxNodes, cast(u64, Swag.U32.Max)))
        }

        if cached
        {
            deref remaining -= cached
            return
        }

        if .models[modelIndex].objects[objectIndex].isCounting
        {
            fail invalidError("3MF object % of model \"%\" contains itself through its components", placement.object, .models[modelIndex].path)
        }

        // Loading another part can move models, so keep indices across recursive calls.
        let before = deref remaining
        deref remaining -= 1
        .models[modelIndex].objects[objectIndex].isCounting = true
        for index in .models[modelIndex].objects[objectIndex].components.count
        {
            let component = .models[modelIndex].objects[objectIndex].components[index]
            try .countPlacement(component, modelIndex, depth + 1, remaining)
        }

        .models[modelIndex].objects[objectIndex].isCounting = false
        .models[modelIndex].objects[objectIndex].nodeCount  = before - deref remaining
    }

    // Returns the index in `models` of the part `path`, read at its first use.
    mtd modelIndex(path: string)->u32 fail
    {
        let key = partKey(path)
        if let found = .modelIndices.tryFind(key)
        {
            return found.value
        }

        let bytes = try .package.read(path, ref .budget)
        .models.add(try readModel(bytes.toSlice(), path, .options, ref .scene.ignoredExtensions))
        let index = cast(u32, .models.count - 1)
        .modelIndices.add(key, index)
        return index
    }

    mtd placementModel(placement: Placement, parent: u32)->u32 fail
    {
        var modelIndex = parent
        if not placement.path.isEmpty()
        {
            // Only the root model may reach other parts, which keeps parts free of cycles.
            if parent != 0
            {
                fail invalidError("3MF model \"%\" refers to the part \"%\", but only the root model can name parts",
                                  .models[parent].path,
                                  placement.path)
            }

            modelIndex = try .modelIndex(placement.path)
        }

        return modelIndex
    }

    mtd place(placement: Placement, parent, depth: u32)->u32 fail
    {
        try checkImportCancellation("3MF")

        // A shared subtree can occur deeper than the path used to count it.
        if depth == MaxComponentDepth
        {
            fail limitError("3MF components exceed the limit of % nested objects", MaxComponentDepth)
        }

        let modelIndex  = try .placementModel(placement, parent)
        let objectIndex = try .models[modelIndex].objectIndex(placement.object)
        let nodeIndex   = cast(u32, .scene.nodes.count)
        with var node: Node
        {
            .name      = me.models[modelIndex].objects[objectIndex].name
            .hasMatrix = placement.hasTransform
            .matrix    = placement.transform

            // An object keeps the unit of its own part, below a transform in the unit of `parent`.
            let ratio = me.models[modelIndex].unit / me.models[parent].unit
            if ratio != 1
            {
                let scale = Matrix4x4.createScale({ratio, ratio, ratio})
                .matrix    = .hasMatrix ? scale.multiplied(.matrix) : scale
                .hasMatrix = true
            }
        }

        .scene.nodes.add(#move node)
        if .models[modelIndex].objects[objectIndex].isComposite
        {
            try .placeComponents(nodeIndex, modelIndex, objectIndex, depth)
        }
        else
        {
            let mesh = try .meshOf(modelIndex, objectIndex)
            .scene.nodes[nodeIndex].mesh    = mesh
            .scene.nodes[nodeIndex].visible = not .models[modelIndex].objects[objectIndex].isHidden
        }

        return nodeIndex
    }

    mtd placeComponents(nodeIndex, modelIndex, objectIndex, depth: u32) fail
    {
        var children: Array!{u32}
        for index in .models[modelIndex].objects[objectIndex].components.count
        {
            let component = .models[modelIndex].objects[objectIndex].components[index]
            children.add(try .place(component, modelIndex, depth + 1))
        }

        .scene.nodes[nodeIndex].children = #move children
    }
}

// Meshes.
private impl Builder
{
    // Returns the scene mesh of an object, built at its first use and shared by its placements,
    // or `NoMesh` when the object has no triangle nor beam.
    mtd meshOf(modelIndex, objectIndex: u32)->u32 fail
    {
        let model  = ref .models[modelIndex]
        let object = ref model.objects[objectIndex]
        if not object.isBuilt
        {
            object.isBuilt = true
            var mesh = try .buildMesh(model, object)
            if not mesh.primitives.isEmpty()
            {
                object.mesh = cast(u32, .scene.meshes.count)
                .scene.meshes.add(#move mesh)
            }

            // The scene owns the geometry from now on.
            if not object.isKept
            {
                object.positions = {}
                object.triangles = {}
                object.lattice   = {}
            }
        }

        return object.mesh
    }

    // Groups the triangles and the beams of `object` in one primitive per look.
    mtd buildMesh(model: *Model, object: *Object)->Mesh fail
    {
        var parts: MeshParts
        parts.mesh.name = object.name
        try .checkVertices(model, object)
        try .addTriangles(ref parts, model, object)
        if object.lattice.representation != NoResource
        {
            let shown = ref model.objects[try model.objectIndex(object.lattice.representation)]
            try .checkVertices(model, shown)
            try .addTriangles(ref parts, model, shown)
        }
        else if not object.lattice.beams.isEmpty()
        {
            try .addLattice(ref parts, model, object)
        }

        return #move parts.mesh
    }

    // Checks every vertex that `object` names, before anything measures or builds it.
    mtd const checkVertices(model: *const Model, object: *const Object) fail
    {
        func check(model: *const Model, object: *const Object, vertex: u32, user: string) fail
        {
            if vertex >= object.positions.count
            {
                fail invalidError("3MF object % of model \"%\" has a % that names the missing vertex %", object.id, model.path, user, vertex)
            }
        }

        for triangle in object.triangles
        {
            for vertex in triangle.vertices
            {
                try check(model, object, vertex, "triangle")
            }
        }

        for beam in object.lattice.beams
        {
            for vertex in beam.vertices
            {
                try check(model, object, vertex, "beam")
            }
        }

        for ball in object.lattice.balls
        {
            try check(model, object, ball.vertex, "ball")
        }
    }

    // A 3MF mesh describes the facets of a solid and has no normals, so each triangle keeps its
    // own three vertices and its facet normal, as in STL.
    mtd addTriangles(parts: *MeshParts, model: *Model, object: *Object) fail
    {
        for triangle, index in object.triangles
        {
            if index % CancellationTriangles == CancellationTriangles - 1
            {
                try checkImportCancellation("3MF")
            }

            let isOwn     = triangle.properties[0] != NoProperty
            let inherited = [object.property, object.property, object.property]
            let surface   = try .surfaceOf(model, object, isOwn ? triangle.group : object.group, isOwn ? triangle.properties : inherited, isOwn)
            let bottom    = try .lookOf(model, object, surface)
            let a         = object.positions[triangle.vertices[0]]
            let b         = object.positions[triangle.vertices[1]]
            let c         = object.positions[triangle.vertices[2]]
            let normal    = unitFaceNormal(a, b, c)
            for step in surface.lookCount()
            {
                try .reserveOutput({3, 3})
                let look      = surface.lookAt(step, bottom)
                let primitive = parts.partOf(look)
                for corner in 3
                {
                    primitive.indices.add(cast(u32, primitive.positions.count))
                    primitive.positions.add(object.positions[triangle.vertices[corner]])
                    primitive.normals.add(normal)
                    try .addCorners(primitive, model, surface, look, corner)
                }
            }
        }
    }

    mtd addLattice(parts: *MeshParts, model: *Model, object: *Object) fail
    {
        let lattice = ref object.lattice
        var shapes: Array!{BeamShape}
        var shown:  Array!{u32}     // Beam of each shape.
        for beam, index in lattice.beams
        {
            let ends   = [object.positions[beam.vertices[0]], object.positions[beam.vertices[1]]]
            let length = (ends[1] - ends[0]).length()
            if not Math.isFinite(length)
            {
                fail invalidError("3MF object % of model \"%\" has a beam that overflows the supported coordinate range", object.id, model.path)
            }

            if length > 0 and length >= lattice.minLength
            {
                shapes.add({ends, beam.radii, beam.caps})
                shown.add(cast(u32, index))
            }
        }

        // Reserve the whole lattice first: it is worth many times the bytes that declare it.
        let balls = lattice.shownBalls(object.positions.count)
        let fit   = BeamTessellator.fit(shapes.toSlice(), balls.count)
        if lattice.clipMode != .None
        {
            try .checkOutput(fit.size)
            try .addClippedLattice(parts, model, object, shapes, shown, balls, fit.tessellator)
            return
        }

        try .reserveOutput(fit.size)
        for shape, index in shapes
        {
            if index % CancellationBeams == CancellationBeams - 1
            {
                try checkImportCancellation("3MF")
            }

            let beam    = lattice.beams[shown[index]]
            let ends    = [beam.properties[0], beam.properties[1], beam.properties[1]]
            let surface = try .surfaceOf(model, object, beam.group, ends, isOwn: false)
            let bottom  = try .lookOf(model, object, surface)
            for step in surface.lookCount()
            {
                if step
                {
                    try .reserveOutput(fit.tessellator.beamSize(shape))
                }

                let look      = surface.lookAt(step, bottom)
                let primitive = parts.partOf(look)
                let first     = primitive.positions.count
                let second    = fit.tessellator.addBeam(primitive, shape)
                try .addCorners(primitive, model, surface, look, 0, second - first)
                try .addCorners(primitive, model, surface, look, 1, primitive.positions.count - second)
            }
        }

        for ball, index in balls
        {
            if index % CancellationBeams == CancellationBeams - 1
            {
                try checkImportCancellation("3MF")
            }

            let surface = try .surfaceOf(model, object, ball.group, [ball.property, ball.property, ball.property], isOwn: false)
            let bottom  = try .lookOf(model, object, surface)
            for step in surface.lookCount()
            {
                if step
                {
                    try .reserveOutput(fit.tessellator.ballSize())
                }

                let look      = surface.lookAt(step, bottom)
                let primitive = parts.partOf(look)
                let first     = primitive.positions.count
                fit.tessellator.addBall(primitive, object.positions[ball.vertex], ball.radius)
                try .addCorners(primitive, model, surface, look, 0, primitive.positions.count - first)
            }
        }
    }

    // Adds the part of a lattice that its clipping mesh keeps. A shape cut open is closed by the
    // clipping mesh.
    mtd addClippedLattice(parts: *MeshParts, model: *Model, object: *Object, shapes: Array!{BeamShape}, shown: Array!{u32}, balls: Array!{Ball}, tessellator: BeamTessellator) fail
    {
        let lattice = ref object.lattice
        let mesh    = ref model.objects[try model.objectIndex(lattice.clipMesh)]
        try .checkVertices(model, mesh)
        var solid = ClipSolid.create(mesh.positions.toSlice(), mesh.triangles.toSlice(), lattice.clipMode, Math.min(.options.maxVertices, Swag.U32.Max))
        var planes: Array!{ClipPlane}
        for shape, index in shapes
        {
            try checkImportCancellation("3MF")
            let beam    = lattice.beams[shown[index]]
            let ends    = [beam.properties[0], beam.properties[1], beam.properties[1]]
            let surface = try .surfaceOf(model, object, beam.group, ends, isOwn: false)
            let bottom  = try .lookOf(model, object, surface)
            for step in surface.lookCount()
            {
                let look = surface.lookAt(step, bottom)
                var whole: Primitive
                whole.texCoordSets.resize(look.hasTexCoords ? 1 : 0)
                let second = tessellator.addBeam(ref whole, shape)
                try .addCorners(ref whole, model, surface, look, 0, second)
                try .addCorners(ref whole, model, surface, look, 1, whole.positions.count - second)
                let primitive = parts.partOf(look)
                try .reserveOutput(try solid.clip(primitive, ref whole, look))

                let along = shape.ends[1] - shape.ends[0]
                let axis  = axisOf(ref whole, second, shape.ends[0], along / along.lengthSquared())
                tessellator.listBeamPlanes(shape, ref planes)
                try .reserveOutput(try solid.close(primitive, planes.toSlice(), whole.bounds(), axis, look))
                for end in 2_u32 where shape.caps[end] != .Butt
                {
                    for isInner in [false, true] where not isInner or shape.hasInnerCap(end)
                    {
                        tessellator.listCapPlanes(shape, end, isInner, ref planes)
                        try .reserveOutput(try solid.close(primitive, planes.toSlice(), whole.bounds(), axis, look))
                    }
                }
            }
        }

        for ball in balls where ball.radius > 0
        {
            try checkImportCancellation("3MF")
            let surface = try .surfaceOf(model, object, ball.group, [ball.property, ball.property, ball.property], isOwn: false)
            let bottom  = try .lookOf(model, object, surface)
            let center  = object.positions[ball.vertex]
            for step in surface.lookCount()
            {
                let look = surface.lookAt(step, bottom)
                var whole: Primitive
                whole.texCoordSets.resize(look.hasTexCoords ? 1 : 0)
                tessellator.addBall(ref whole, center, ball.radius)
                try .addCorners(ref whole, model, surface, look, 0, whole.positions.count)
                let primitive = parts.partOf(look)
                try .reserveOutput(try solid.clip(primitive, ref whole, look))
                let axis = axisOf(ref whole, 0, center, {})
                for isForward in [false, true]
                {
                    tessellator.listBallPlanes(center, ball.radius, isForward, ref planes)
                    try .reserveOutput(try solid.close(primitive, planes.toSlice(), whole.bounds(), axis, look))
                }
            }
        }

        parts.dropEmpty()
    }

    // Returns what a shape has along its axis. Its second end starts at the vertex `second`.
    func axisOf(shape: *const Primitive, second: u64, origin, direction: Vector3)->ClipAxis
    {
        var result: #returntype = {origin: origin, direction: direction}
        for vertex, end in [0_u64, second]
        {
            if not shape.colors.isEmpty()
            {
                result.colors[end] = shape.colors[vertex]
            }

            if not shape.texCoordSets.isEmpty()
            {
                result.texCoords[end] = shape.texCoordSets[0][vertex]
            }
        }

        return result
    }

    // Counts geometry about to be built, and fails when it exceeds a limit.
    mtd reserveOutput(size: SurfaceSize) fail
    {
        try .checkOutput(size)
        .outputVertices += size.vertices
        .outputIndices  += size.indices
    }

    mtd const checkOutput(size: SurfaceSize) fail
    {
        let maxVertices = Math.min(.options.maxVertices, Swag.U32.Max)
        if .outputVertices + size.vertices > maxVertices
        {
            fail limitError("3MF scene exceeds the limit of % output vertices", maxVertices)
        }

        if .outputIndices + size.indices > .options.maxIndices
        {
            fail limitError("3MF scene exceeds the limit of % triangle indices", .options.maxIndices)
        }
    }

    // Gives the last `count` vertices of `primitive` what corner `corner` of `surface` holds.
    mtd const addCorners(primitive: *Primitive, model: *Model, surface: Surface, look: Look, corner: u32, count: u64 = 1) fail
    {
        if not surface.group or (not look.hasColors and not look.hasTexCoords)
        {
            return
        }

        let value = try .cornerOf(model, surface.group, look, surface.properties[corner])
        for _ in count
        {
            if look.hasColors
            {
                primitive.colors.add(value.color)
            }

            if look.hasTexCoords
            {
                primitive.texCoordSets[0].add(value.texCoord)
            }
        }
    }

    // Returns the group `id` with the properties of three corners, or nothing when `id` is
    // `NoResource`, which a triangle that names properties of its own cannot leave out.
    mtd const surfaceOf(model: *Model, object: *const Object, id: u32, properties: [3] u32, isOwn: bool)->Surface fail
    {
        if id == NoResource
        {
            if isOwn
            {
                fail invalidError("3MF object % of model \"%\" has a triangle whose property has no group", object.id, model.path)
            }

            return {}
        }

        let group = try model.groupOf(id)
        let count = group.count()
        for property in properties where property >= count
        {
            fail invalidError("3MF object % of model \"%\" names the missing property % of group %", object.id, model.path, property, id)
        }

        return {group: group, properties: properties}
    }

    // Returns how far light travels on average through the solid `object`, in its units: four times
    // its volume over its area, which holds for any convex solid.
    mtd const thicknessOf(object: *const Object)->f32
    {
        var volume: f64
        var area:   f64
        for triangle in object.triangles
        {
            let a      = object.positions[triangle.vertices[0]]
            let b      = object.positions[triangle.vertices[1]]
            let c      = object.positions[triangle.vertices[2]]
            let normal = (b - a).cross(c - a)
            volume += a.dot(b.cross(c)) / 6
            area   += normal.length() / 2
        }

        volume = Math.abs(volume)
        for beam in object.lattice.beams
        {
            let length = (object.positions[beam.vertices[1]] - object.positions[beam.vertices[0]]).length()
            let r0     = beam.radii[0]
            let r1     = beam.radii[1]
            volume += Math.ConstF32.Pi / 3 * length * (r0 * r0 + r0 * r1 + r1 * r1)
            area   += Math.ConstF32.Pi * length * (r0 + r1)
        }

        let result = cast(f32, 4 * volume / area)
        return area > 0 and Math.isFinite(result) ? result : 0
    }
}

// Materials.
private impl Builder
{
    // Returns how a surface draws. Base materials and members with display properties have one look
    // each, which the first corner names. Other groups have a single one.
    mtd lookOf(model: *Model, object: *Object, surface: Surface)->Look fail
    {
        let group = surface.group
        if not group
        {
            return {}
        }

        let index = surface.properties[0]
        if group.kind == .Base or group.kind == .Colors
        {
            let display = .displayOf(model, group, index)
            if group.kind == .Base or display
            {
                return {material: try .memberMaterial(object, group, index, display)}
            }
        }

        if not group.look.isResolved
        {
            switch #complete group.kind
            {
            case .Base:
                unreachable

            case .Colors:
                group.look.material  = try .vertexColorMaterial()
                group.look.hasColors = true

            case .TexCoords:
                group.look.material     = try .textureGroupMaterial(model, group)
                group.look.hasTexCoords = true

            case .Multi:
                group.look = try .resolveLayers(model, group)
            }

            group.look.isResolved = true
        }

        return group.kind == .Multi ? try .layeredLook(model, object, group, index) : group.look
    }

    // Returns the display properties of member `index` of a group of colors, or null.
    //
    // A reference to others than properties of this kind is recorded once, then forgotten.
    mtd displayOf(model: *Model, group: *PropertyGroup, index: u32)->maybe *DisplayProperty
    {
        let id = group.displayPlace(index)
        if deref id == NoResource
        {
            return null
        }

        let found = model.displayOf(deref id, index)
        if found and found.isTextured() == (group.kind == .TexCoords)
        {
            return found
        }

        .ignoreDisplay()
        deref id = NoResource
        return null
    }

    mtd ignoreDisplay()
    {
        ignoreFeature(ref .scene.ignoredExtensions, Format.toString("%/displaypropertiesid", MaterialsNamespace))
    }

    // Returns the material of one member of a group of colors.
    mtd memberMaterial(object: *Object, group: *PropertyGroup, index: u32, display: maybe *const DisplayProperty)->u32 fail
    {
        if display and display.kind == .Translucent
        {
            return try .translucentMaterial(object, group, index, display)
        }

        let place = group.materialPlace(index, group.count())
        if deref place == NoMaterial
        {
            with var material: Material
            {
                .metallic  = 0
                .baseColor = group.colors[index]
                if group.kind == .Base
                {
                    .name      = group.names[index]
                    .alphaMode = .baseColor.w < 1 ? .Blend : .Opaque
                }
                else
                {
                    .baseColor.w = 1
                }

                if display
                {
                    display.applyTo(ref material, 0)
                    if .name.isEmpty()
                    {
                        .name = display.name
                    }
                }
            }

            deref place = try .addMaterial(#move material)
        }

        return deref place
    }

    // Returns the material of a translucent member in `object`, whose thickness it holds. Its color
    // comes from the light it takes, not from its display color.
    mtd translucentMaterial(object: *Object, group: *const PropertyGroup, index: u32, display: *const DisplayProperty)->u32 fail
    {
        let key = (cast(u64, group.id) << 32) | index
        if let found = object.glasses.tryFind(key)
        {
            return found.value
        }

        if object.thickness < 0
        {
            object.thickness = .thicknessOf(object)
        }

        var material: Material
        material.name = display.name
        if group.kind == .Base and not group.names[index].isEmpty()
        {
            material.name = group.names[index]
        }

        display.applyTo(ref material, object.thickness)
        let result = try .addMaterial(#move material)
        object.glasses.add(key, result)
        return result
    }

    // Returns how member `index` of a multiproperties group draws: as the group does, with the
    // display properties of its first layer, as the extension recommends.
    //
    // What shows over a translucent layer covers it like paint, so the surface stays opaque.
    mtd layeredLook(model: *Model, object: *Object, group: *PropertyGroup, index: u32)->Look fail
    {
        var result = group.look
        let first  = try model.groupOf(group.layers[0])
        if first.kind == .TexCoords
        {
            return result
        }

        let member  = try .layerMember(model, group, index, 0)
        let display = .displayOf(model, first, member)
        if not display
        {
            return result
        }

        if display.kind == .Translucent
        {
            if group.look.isPainted
            {
                .ignoreDisplay()
                return result
            }

            return {material: try .translucentMaterial(object, first, member, display)}
        }

        let place = group.materialPlace(member, first.count())
        if deref place == NoMaterial
        {
            var material = .scene.materials[result.material]
            material.name = display.name
            display.applyTo(ref material, 0)
            deref place = try .addMaterial(#move material)
        }

        result.material = deref place
        return result
    }

    // Returns the property that member `index` of a multiproperties group reads in the layer `layer`.
    mtd const layerMember(model: *Model, group: *const PropertyGroup, index: u32, layer: u64)->u32 fail
    {
        let result = group.indices[cast(u64, index) * group.layers.count + layer]
        if result >= (try model.groupOf(group.layers[layer])).count()
        {
            fail invalidError("3MF model \"%\" has multiproperties that name the missing property % of group %", model.path, result, group.layers[layer])
        }

        return result
    }

    // Chooses what a multiproperties group shows, and lists the surfaces that cover it in `overlays`.
    //
    // A scene material reads one base color texture multiplied by vertex colors. The first surface
    // starts at the highest layer that hides those below it, and takes the colors over it until a
    // texture. From there, each layer mixed through its alpha is a surface of its own, blended over
    // the others at the same place. A layer that multiplies applies to every surface below it, which
    // is exact for colors. A texture can only multiply a first surface that has none: any other is left
    // out and recorded.
    mtd resolveLayers(model: *Model, group: *PropertyGroup)->Look fail
    {
        for id in group.layers where (try model.groupOf(id)).kind == .Multi
        {
            fail invalidError("3MF model \"%\" has multiproperties that contain multiproperties", model.path)
        }

        var result = Look{hasColors: true, lastLayer: cast(u32, group.layers.count)}
        for layer in reversed(group.layers.count) where layer and not group.multiplies[layer]
        {
            if try .hidesAll(model, try model.groupOf(group.layers[layer]))
            {
                result.firstLayer = cast(u32, layer)
                break
            }
        }

        for layer in result.firstLayer until cast(u32, group.layers.count)
        {
            let source    = try model.groupOf(group.layers[layer])
            let isTexture = source.kind == .TexCoords
            let isFirst   = layer == result.firstLayer
            let isMixed   = not isFirst and not group.multiplies[layer]
            if isTexture and not isMixed
            {
                if result.textureLayer != NoProperty or not group.overlays.isEmpty()
                {
                    ignoreFeature(ref .scene.ignoredExtensions, Format.toString("%/multiproperties", MaterialsNamespace))
                    continue
                }

                result.material     = try .textureGroupMaterial(model, source)
                result.textureLayer = layer
                result.hasTexCoords = true
            }
            else if isMixed and (isTexture or result.textureLayer != NoProperty or not group.overlays.isEmpty())
            {
                if group.overlays.isEmpty()
                {
                    result.lastLayer = layer
                }

                group.overlays.add({material: isTexture ? try .coverTexture(model, source) : try .coverColors(),
                                    firstLayer: layer,
                                    lastLayer: layer,
                                    textureLayer: isTexture ? layer : NoProperty,
                                    hasColors: true,
                                    hasTexCoords: isTexture,
                                    isOverlay: true})
            }
        }

        if result.textureLayer == NoProperty
        {
            result.material = try .vertexColorMaterial()
        }

        result.isPainted = result.textureLayer != NoProperty or not group.overlays.isEmpty()
        for id in group.layers.toSlice()[1 until group.layers.count] where (try model.groupOf(id)).kind != .TexCoords
        {
            result.isPainted = true
        }

        return result
    }

    // Reports whether a layer of `group` hides those below it wherever it is.
    mtd hidesAll(model: *Model, group: *PropertyGroup)->bool fail
    {
        if group.kind == .TexCoords
        {
            discard try .textureGroupMaterial(model, group)
            return .isOpaque((try model.textureOf(group.texture)).image)
        }

        for color in group.colors where color.w < 1
        {
            return false
        }

        return true
    }

    // Returns the material of a texture blended by its alpha.
    mtd coverTexture(model: *Model, group: *PropertyGroup)->u32 fail
    {
        var material = .scene.materials[try .textureGroupMaterial(model, group)]
        material.alphaMode = .Blend
        return try .addMaterial(#move material)
    }

    mtd coverColors()->u32 fail
    {
        if .coverMaterial == NoMaterial
        {
            .coverMaterial = try .addMaterial({metallic: 0, alphaMode: .Blend})
        }

        return .coverMaterial
    }

    // Returns the color and texture coordinate of the member `index` of `group`.
    mtd const cornerOf(model: *Model, group: *const PropertyGroup, look: Look, index: u32)->struct {color: Vector4, texCoord: Vector2} fail
    {
        var result: #returntype
        result.color = {1, 1, 1, 1}
        switch #complete group.kind
        {
        case .Base:
            unreachable

        case .Colors:
            result.color = group.colors[index]

        case .TexCoords:
            result.texCoord = group.texCoords[index]

        case .Multi:
            for layer in look.firstLayer until cast(u32, group.layers.count)
            {
                let source   = try model.groupOf(group.layers[layer])
                let property = try .layerMember(model, group, index, layer)
                if source.kind == .TexCoords
                {
                    if layer == look.textureLayer
                    {
                        result.texCoord = source.texCoords[property]
                    }

                    continue
                }

                let color = source.colors[property]
                let below = result.color
                if layer == look.firstLayer
                {
                    result.color = color
                }
                else if group.multiplies[layer]
                {
                    result.color = {below.x * color.x, below.y * color.y, below.z * color.z, below.w}
                }
                else if layer < look.lastLayer
                {
                    result.color = below * (1 - color.w) + color * color.w
                }
            }
        }

        // The alpha of a color only weighs the layer it is in.
        if not look.isOverlay
        {
            result.color.w = 1
        }

        return result
    }

    // Adds a material, a dielectric unless display properties made it a metal.
    mtd addMaterial(material: #move Material)->u32 fail
    {
        if .scene.materials.count == maxMaterials()
        {
            fail limitError("3MF scene exceeds the limit of % materials", maxMaterials())
        }

        .scene.materials.add(#move material)
        return cast(u32, .scene.materials.count - 1)
    }

    mtd vertexColorMaterial()->u32 fail
    {
        if .colorMaterial == NoMaterial
        {
            .colorMaterial = try .addMaterial({metallic: 0})
        }

        return .colorMaterial
    }

    // Returns the material that shows the texture `id` of `model`.
    mtd textureMaterial(model: *Model, id: u32)->u32 fail
    {
        let source = try model.textureOf(id)
        if source.material == NoMaterial
        {
            source.image   = try .imageIndex(source.path)
            source.sampler = .samplerIndex(source.filtering)
            var material: Material
            material.metallic = 0
            material.setTexture(.BaseColor, .textureOf(source.image, source.sampler))
            source.material = try .addMaterial(#move material)
        }

        return source.material
    }

    mtd samplerIndex(sampler: Sampler)->u32
    {
        for candidate, index in .scene.samplers where deref candidate == sampler
        {
            return cast(u32, index)
        }

        .scene.samplers.add(sampler)
        return cast(u32, .scene.samplers.count - 1)
    }

    mtd textureOf(image, sampler: u32)->TextureRef
    {
        for texture, index in .scene.textures where texture.image == image and texture.sampler == sampler
        {
            return {texture: cast(u32, index)}
        }

        .scene.textures.add({image: image, sampler: sampler})
        return {texture: cast(u32, .scene.textures.count - 1)}
    }

    // Returns the material that shows the image of a group of texture coordinates, with its display
    // properties. Every image reads the coordinates, the tiling and the filter of that one.
    mtd textureGroupMaterial(model: *Model, group: *PropertyGroup)->u32 fail
    {
        let plain   = try .textureMaterial(model, group.texture)
        let display = .displayOf(model, group, 0)
        if not display
        {
            return plain
        }

        let place = group.materialPlace(0, 1)
        if deref place == NoMaterial
        {
            let sampler  = (try model.textureOf(group.texture)).sampler
            var material = .scene.materials[plain]
            material.name        = display.name
            material.baseColor   = display.baseColor
            material.baseColor.w = 1
            display.applyTo(ref material, 0)
            if display.kind == .SpecularTexture
            {
                let reflectance = try model.textureOf(display.textures[0])
                material.setTexture(.SpecularColor, .textureOf(try .imageIndex(reflectance.path), sampler))
                material.roughness = 1
            }

            if display.packed == NoImage
            {
                display.packed = try .packDisplay(model, display)
            }

            material.setTexture(.MetallicRoughness, .textureOf(display.packed, sampler))
            deref place = try .addMaterial(#move material)
        }

        return deref place
    }

    // Returns the scene image that holds the metalness and the roughness of textured properties.
    //
    // One image for both values gives each its own channel. Two give their red one.
    mtd packDisplay(model: *Model, display: *const DisplayProperty)->u32 fail
    {
        let isMetallic = display.kind == .MetallicTexture
        let isShared   = display.textures[0] == display.textures[1]
        let second     = try .decodeImage((try model.textureOf(display.textures[1])).path)
        var first: Pixel.Image
        if isMetallic and not isShared
        {
            first = try .decodeImage((try model.textureOf(display.textures[0])).path)
        }

        var metalness = ScalarSource{image: isShared ? ref second : ref first, channel: isShared ? .Green : .Red}
        var roughness = ScalarSource{image: ref second, channel: .Red}
        if not isMetallic
        {
            // The complement of the glossiness times its factor. Nothing is metallic.
            metalness = {image: ref first, channel: .Red}
            roughness = {image: ref second, channel: isShared ? .Alpha : .Red, curve: {1, -display.roughness}}
        }

        var image = packMetallicRoughness(metalness, roughness, .decodeOptions(.options.maxInputBytes))
        try checkImportCancellation("3MF")
        if not image.isValid()
        {
            fail limitError("3MF textures exceed the limit of % pixels or % once combined", .options.maxImagePixels, Format.byteSize(.options.maxImageBytes))
        }

        .scene.images.add(#move image)
        return cast(u32, .scene.images.count - 1)
    }

    // Returns the scene image of the part `path`, decoded at its first use.
    mtd imageIndex(path: string)->u32 fail
    {
        let key = partKey(path)
        if let found = .imageIndices.tryFind(key)
        {
            return found.value
        }

        let index = cast(u32, .scene.images.count)
        .scene.images.add(try .decodeImage(path))
        .imageIndices.add(key, index)
        return index
    }

    mtd decodeImage(path: string)->Pixel.Image fail
    {
        let bytes = try .package.read(path, ref .budget)
        return catch decodeTexels(path, bytes.toSlice(), .decodeOptions(bytes.count)) as e
        {
            fail invalidError("3MF texture \"%\" cannot be decoded: %", path, Errors.message(e))
        }
    }

    mtd const decodeOptions(inputBytes: u64)->Pixel.DecodeOptions
    {
        return {maxInputBytes: inputBytes, maxPixels: .options.maxImagePixels, maxDecodedBytes: .options.maxImageBytes}
    }

    // Returns whether the scene image `index` covers what is below it.
    //
    // Its pixels are read once, however many groups layer the image.
    mtd isOpaque(index: u32)->bool
    {
        if let known = .opacities.tryFind(index)
        {
            return known.value
        }

        let result = hasOpaquePixels(ref .scene.images[index])
        .opacities.add(index, result)
        return result
    }

    func hasOpaquePixels(image: *const Pixel.Image)->bool
    {
        for y in image.height
        {
            for x in image.width where image.pixelColor(cast(s32, x), cast(s32, y)).a != 255
            {
                return false
            }
        }

        return true
    }
}

// Imports 3D Manufacturing Format packages.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"3MF - 3D Manufacturing Format", ".3mf"}

    // The ZIP signature is shared with office documents, archives and other scene formats, and the
    // part that tells them apart can be anywhere in the file; the registry selects by extension.
    mtd impl matches(_: [..] const u8)->bool => false

    mtd impl load(bytes: [..] const u8, _: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("3MF input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
        }

        with var builder: Builder
        {
            .package = try ZipPackage.open(bytes)
            .options = options
            .budget  = options.maxInputBytes - bytes.count
        }

        try builder.build()
        return #move builder.scene
    }
}
