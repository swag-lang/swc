#global namespace Usd

using Core, Core.Math

// Writes meshes: one `Mesh` prim per primitive, since the primitives of a mesh have vertices of
// their own. Geometry that several nodes place is written once, as a class they reference.
impl SceneWriter
{
    // Places the mesh of node `index`, rigid or morphed, under `parent`, and returns the prim that
    // holds it.
    mtd placeMesh(parent, index: u32)->u32
    {
        let node = ref .scene.nodes[index]
        let mesh = ref .scene.meshes[node.mesh]
        if mesh.targetCount()
        {
            return .writeMorphedMesh(parent, index)
        }

        return .placeGeometry(parent, node.mesh, NoSkin, "")
    }

    // Writes the geometry of mesh `meshIndex` under `parent`, or a reference to it when it is
    // placed again, and returns its prim. `targetNames` prefixes the names of the morph targets.
    mtd placeGeometry(parent, meshIndex, skin: u32, targetNames: string)->u32
    {
        let mesh  = ref .scene.meshes[meshIndex]
        let entry = .geometryOf(meshIndex, skin)

        // The meshes of one skeleton share its morph weights by name, so each needs its own names.
        let isShared = entry.uses > 1 and (skin == NoSkin or not mesh.targetCount())
        if not isShared
        {
            if mesh.primitives.count == 1
            {
                let result = .addPrim(parent, mesh.name, "Mesh", "Mesh")
                .writePrimitive(result, mesh.primitives[0], skin, targetNames)
                return result
            }

            let result = .addPrim(parent, mesh.name, "Mesh", "Xform")
            .writePrimitives(result, mesh, skin, targetNames)
            return result
        }

        if entry.prototype.isEmpty()
        {
            let prototype = .addPrototype(mesh.name)
            .writePrimitives(prototype, mesh, skin, targetNames)
            entry.prototype = .layer.pathOf(prototype)
        }

        let result = .addPrim(parent, mesh.name, "Mesh", "Xform")
        let prim   = ref .layer.prims[result]
        prim.references.prepended.add(Reference{primPath: entry.prototype})

        // Deformed copies differ from one another, so only rigid ones can share their descendants.
        if skin == NoSkin and not mesh.targetCount()
        {
            prim.metadata.add(Field{"instanceable", scalarValue!{bool}(.Bool, true)})
        }

        return result
    }

    // Appends an empty prim named after `name` to the class that holds the shared geometry.
    mtd addPrototype(name: string)->u32
    {
        if .prototypes == NoPrim
        {
            .prototypes = .layer.addPrim(.root, PrototypesPrimName, "Scope", .Class)
        }

        return .addPrim(.prototypes, name, "Mesh", "Xform")
    }

    // Writes the primitives of `mesh` under `parent`, named after their material when there are
    // several to tell apart.
    private mtd writePrimitives(parent: u32, mesh: Mesh, skin: u32, targetNames: string)
    {
        for ref primitive in mesh.primitives
        {
            var name = mesh.name
            if mesh.primitives.count > 1
            {
                name = primitive.material == NoMaterial ? String{} : .scene.materials[primitive.material].name
            }

            .writePrimitive(.addPrim(parent, name, "Mesh", "Mesh"), primitive, skin, targetNames)
        }
    }

    private mtd writePrimitive(index: u32, primitive: Primitive, skin: u32, targetNames: string)
    {
        let vertexCount = primitive.positions.count
        let prim        = ref .layer.prims[index]

        var counts: Array!{s32}
        counts.resize(primitive.triangleCount())
        counts.fill(3)
        prim.author("faceVertexCounts", "int[]", arrayValue!{s32}(.Int, counts.toSlice()))
        prim.author("faceVertexIndices", "int[]", arrayValue!{u32}(.Int, primitive.indices.toSlice()))
        prim.author("points", "point3f[]", arrayValue!{Vector3}(.Vec3f, primitive.positions.toSlice()))
        prim.authorToken("subdivisionScheme", "none", uniform: true)
        if vertexCount
        {
            prim.author("extent", "float3[]", boundsValue(primitive.bounds()))
        }

        if not primitive.normals.isEmpty()
        {
            let normals = prim.author("normals", "normal3f[]", arrayValue!{Vector3}(.Vec3f, primitive.normals.toSlice()))
            normals.addMetadata("interpolation", Value.ofToken("vertex"))
        }

        for ref set, setIndex in primitive.texCoordSets where not set.isEmpty()
        {
            // The first row of a USD texture is at V one, where Prism has it at zero.
            var flipped: Array!{Vector2}
            flipped.reserve(vertexCount)
            for texCoord in set
            {
                flipped.add({texCoord.x, 1 - texCoord.y})
            }

            addPrimvar(prim, texCoordName(cast(u32, setIndex)), "texCoord2f[]", arrayValue!{Vector2}(.Vec2f, flipped.toSlice()))
        }

        writeColors(prim, primitive)
        if skin != NoSkin
        {
            .writeInfluences(prim, primitive)
        }

        if primitive.material != NoMaterial
        {
            if .scene.materials[primitive.material].doubleSided
            {
                prim.author("doubleSided", "bool", scalarValue!{bool}(.Bool, true)).uniform = true
            }

            prim.applySchema("MaterialBindingAPI")
            prim.authorRelationship("material:binding", [.materialPaths[primitive.material]])
        }

        // Morph targets are child prims, which moves the prims: `prim` is not valid beyond.
        .writeMorphTargets(index, primitive, targetNames)
    }

    // Writes the instances of node `index` as one `PointInstancer` whose prototype is its child.
    mtd writeInstancer(parent, index: u32)
    {
        let node      = ref .scene.nodes[index]
        let mesh      = ref .scene.meshes[node.mesh]
        let instancer = .addPrim(parent, mesh.name, "Instances", "PointInstancer")
        let prototype = .placeMesh(instancer, index)

        var indices:      Array!{s32}
        var positions:    Array!{Vector3}
        var orientations: Array!{Quaternion}
        var halves:       Array!{u16}
        var scales:       Array!{Vector3}
        var extent:       Bounds
        let bounds = mesh.bounds()
        for ref instance in node.instances
        {
            let rotation = instance.rotation.normalized()
            indices.add(0)
            positions.add(instance.position)
            orientations.add(rotation)
            scales.add(instance.scale)
            for component in [rotation.x, rotation.y, rotation.z, rotation.w]
            {
                halves.add(floatToHalf(component))
            }

            extent.add(bounds.transformed(instance.toMatrix4x4()))
        }

        let path = .layer.pathOf(prototype)
        let prim = ref .layer.prims[instancer]
        prim.authorRelationship("prototypes", [path])
        prim.author("protoIndices", "int[]", arrayValue!{s32}(.Int, indices.toSlice()))
        prim.author("positions", "point3f[]", arrayValue!{Vector3}(.Vec3f, positions.toSlice()))

        // `orientationsf` is exact and wins where it is known; older readers know the halves only.
        prim.author("orientations", "quath[]", arrayValue!{u16}(.Quath, halves.toSlice()))
        prim.author("orientationsf", "quatf[]", arrayValue!{Quaternion}(.Quatf, orientations.toSlice()))
        prim.author("scales", "float3[]", arrayValue!{Vector3}(.Vec3f, scales.toSlice()))
        if not extent.isEmpty()
        {
            prim.author("extent", "float3[]", boundsValue(extent))
        }
    }
}

// Returns the primvar of texture coordinate set `set`, without its namespace: `st` for the first,
// the name viewers expect.
func texCoordName(set: u32)->String => set ? Format.toString("st%", set) : String.from("st")

// Appends a primvar with one value per vertex.
private func addPrimvar(prim: *Prim, name, typeName: string, value: Value)
{
    let primvar = prim.author(Format.toString("primvars:%", name), typeName, value)
    primvar.addMetadata("interpolation", Value.ofToken("vertex"))
}

private func writeColors(prim: *Prim, primitive: Primitive)
{
    if primitive.colors.isEmpty()
    {
        return
    }

    var colors:    Array!{Vector3}
    var opacities: Array!{f32}
    var isOpaque = true
    for color in primitive.colors
    {
        colors.add({color.x, color.y, color.z})
        opacities.add(color.w)
        isOpaque = isOpaque and color.w == 1
    }

    addPrimvar(prim, "displayColor", "color3f[]", arrayValue!{Vector3}(.Vec3f, colors.toSlice()))
    if not isOpaque
    {
        addPrimvar(prim, "displayOpacity", "float[]", arrayValue!{f32}(.Float, opacities.toSlice()))
    }
}
