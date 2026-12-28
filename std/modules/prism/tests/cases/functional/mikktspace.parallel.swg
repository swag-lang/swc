#global private

using Core, Core.Math

// Compares the tangents several threads compute together with those of one thread, bit for bit.
// `lanes` is asked for directly: the pool can hold any number of workers, and even none.

const Lanes = 4_u64

// What the triangles of a surface hold besides a plain grid.
enum Defects
{
    None
    Mirrored       // Every fifth column has its coordinates mirrored.
    Unmapped       // Some vertices repeat the coordinates of others, so that faces have no direction.
    Degenerate     // Some triangles use one vertex twice.
    Loose          // No two triangles share a vertex, and equal ones must be welded.
    Undirected     // Every face lacks a direction.
    Collapsed      // Every triangle is degenerate.
    Broken         // Some positions are infinite or not numbers.
}

// Returns a bumpy grid of `size` squares per side with the given `defects`.
func surface(size: u32, defects: Defects, isFlat = false)->Primitive
{
    var result: #returntype
    let side = size + 1
    result.texCoordSets.resize(1)
    for index in side * side
    {
        let x        = cast(f32, index % side)
        let y        = cast(f32, index / side)
        var position = Vector3{x, y, Math.sin(x * 0.7) * Math.cos(y * 0.4)}
        var texCoord = Vector2{x * 0.125, y * 0.25}
        switch defects
        {
        case .Mirrored:                      texCoord.x = index % side % 10 < 5 ? texCoord.x : 1 - texCoord.x
        case .Unmapped where index % 7 == 0: texCoord = {0.5, 0.5}
        case .Undirected:                    texCoord = {}
        case .Collapsed:                     position = {}
        case .Broken where index % 97 == 0:  position.z = index % 2 ? Swag.F32.Inf : Swag.F32.NaN
        default:                             break
        }

        result.positions.add(position)
        result.texCoordSets[0].add(texCoord)
        if not isFlat
        {
            result.normals.add((Vector3{Math.cos(x * 0.7), 0.1, 2}).normalized())
        }
    }

    for index in size * size
    {
        let first = index / size * side + index % size
        result.indices.add([first, first + 1, first + side + 1])
        result.indices.add([first, first + side + 1, first + side])
        if defects == .Degenerate and index % 11 == 0
        {
            result.indices.add([first, first + 1, first])
        }
    }

    if defects != .Loose
    {
        return result
    }

    var loose: #returntype
    loose.texCoordSets.resize(1)
    for index, corner in result.indices
    {
        loose.positions.add(result.positions[index])
        loose.texCoordSets[0].add(result.texCoords()[index])
        loose.indices.add(cast(u32, corner))
        if not isFlat
        {
            loose.normals.add(result.normals[index])
        }
    }

    return loose
}

// Returns whether the elements of `a` and `b` hold the same bits, a NaN included.
func hasSameBits!{T}(a, b: Array!{T})->bool
{
    let size = a.count * #sizeof(T)
    return a.count == b.count and (not size or Memory.compare(unwrap a.buffer, unwrap b.buffer, size) == 0)
}

func requireSame(a, b: *const Primitive, exceptPositions = false)
{
    Swag.require(hasSameBits(a.tangents, b.tangents))
    Swag.require(hasSameBits(a.indices, b.indices))
    Swag.require(exceptPositions or hasSameBits(a.positions, b.positions))
    Swag.require(hasSameBits(a.normals, b.normals))
    Swag.require(hasSameBits(a.texCoordSets[0], b.texCoordSets[0]))
}

func normalMapped()->Material
{
    var result: #returntype
    result.setTexture(.Normal, {texture: 0})
    return result
}

#test
{
    // One primitive cut between threads.
    for defects in Defects
    {
        // A square root refuses what is not a number when its safety check is on.
        #static if #safety(Swag.SafetyWhat.Math)
        {
            if defects == .Broken
            {
                continue
            }
        }

        for isFlat in [false, true]
        {
            let source = surface(100, defects, isFlat)
            var serial = source
            var shared = source
            Swag.require(serial.makeTangents(0, 1))
            Swag.require(shared.makeTangents(0, Lanes))
            Swag.require(serial.tangents.count == serial.positions.count)
            if isFlat and (defects == .None or defects == .Mirrored)
            {
                // The faces around a vertex part it.
                Swag.require(serial.tangents.count > source.positions.count)
            }

            requireSame(ref serial, ref shared)
        }
    }
}

#test
{
    // Primitives of a scene computed side by side, with one that all the threads share.
    var scene: Scene
    scene.materials.add(normalMapped())
    for index in 40_u32
    {
        var mesh: Mesh
        mesh.primitives.add(surface(index == 17 ? 180 : 12 + index, index % 2 ? Defects.Loose : Defects.Unmapped, index % 3 == 0))
        mesh.primitives[0].material = 0
        scene.meshes.add(#move mesh)
    }

    var expected = scene.meshes
    scene.generateTangents()
    for ref mesh, index in expected
    {
        Swag.require(mesh.primitives[0].makeTangents(0, 1))
        requireSame(ref mesh.primitives[0], ref scene.meshes[index].primitives[0])
    }
}

#test
{
    // Work asked to stop leaves the primitives as they were.
    var scene: Scene
    scene.materials.add(normalMapped())
    for _ in 3
    {
        var mesh: Mesh
        mesh.primitives.add(surface(100, .None))
        mesh.primitives[0].material = 0
        scene.meshes.add(#move mesh)
    }

    var group: Swag.TaskGroup
    group.cancel()
    group.spawn(func|ref scene|() { scene.generateTangents() })
    group.wait()
    for mesh in scene.meshes
    {
        Swag.require(mesh.primitives[0].tangents.isEmpty())
    }
}

#test
{
    // The tangents of all the objects of a file count against its limit of vertices, whichever
    // thread computes them, and the exact count is accepted.
    var text = String.from("mtllib brushed.mtl\n")
    const Objects = 30_u64
    const Side    = 40_u64
    for object in Objects
    {
        text.append(Format.toString("o object%\nusemtl brushed\n", object))
        for index in Side * Side
        {
            text.append(Format.toString("v % % %\nvt % %\nvn 0 0 1\n",
                                        index % Side,
                                        index / Side,
                                        object,
                                        index % Side == 20 ? 0_u64 : index % Side,
                                        index / Side))
        }

        for index in (Side - 1) * (Side - 1)
        {
            let first = object * Side * Side + index / (Side - 1) * Side + index % (Side - 1) + 1
            text.append(Format.toString("f %/%/% %/%/% %/%/% %/%/%\n", first, first, first, first + 1, first + 1, first + 1, first + Side + 1, first + Side + 1, first + Side + 1, first + Side, first + Side, first + Side))
        }
    }

    let folder = makeTestPath("tangents")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    let model = Path.combine(folder, "model.obj")
    discard expect File.writeAllText(Path.combine(folder, "brushed.mtl"), "newmtl brushed\naniso 0.5\n")
    discard expect File.writeAllText(model, text)

    let scene = expect Scene.load(model)
    Swag.require(scene.meshes.count == Objects)
    var vertices: u64
    for mesh in scene.meshes
    {
        Swag.require(mesh.primitives[0].tangents.count == mesh.primitives[0].positions.count)
        requireSame(ref mesh.primitives[0], ref scene.meshes[0].primitives[0], exceptPositions: true)
        vertices += mesh.primitives[0].positions.count
    }

    Swag.require(vertices > Objects * Side * Side)
    Swag.require((expect Scene.load(model, {maxVertices: vertices})).meshes.count == Objects)
    discard catch Scene.load(model, {maxVertices: vertices - 1}) as error
    {
        Swag.require(Utf8.contains(Errors.message(error), "tangents"))
        return
    }

    Swag.require(false)
}
