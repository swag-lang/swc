#global private

using Core, Core.Math

const Cube = """int[] faceVertexCounts = [4, 4, 4, 4, 4, 4]
                int[] faceVertexIndices = [0, 3, 2, 1, 4, 5, 6, 7, 0, 1, 5, 4, 1, 2, 6, 5, 2, 3, 7, 6, 3, 0, 4, 7]
                point3f[] points = [(-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1), (-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)]"""

const Quad = """int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]"""

// Four unit squares around the origin.
const Grid = """int[] faceVertexCounts = [4, 4, 4, 4]
                int[] faceVertexIndices = [0, 1, 4, 3, 1, 2, 5, 4, 3, 4, 7, 6, 4, 5, 8, 7]
                point3f[] points = [(-1, -1, 0), (0, -1, 0), (1, -1, 0), (-1, 0, 0), (0, 0, 0), (1, 0, 0), (-1, 1, 0), (0, 1, 0), (1, 1, 0)]"""

func sceneOf(parts: [..] const string, options: ImportOptions = {})->Scene
{
    var body: String
    for part in parts
    {
        body += part
        body += "\n"
    }

    return expect sceneOfUsda(Format.toString("def Mesh \"Body\" { % }", body), options: options)
}

func primitiveOf(parts: [..] const string)->Primitive
{
    let scene = sceneOf(parts)
    Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives.count == 1)
    return scene.meshes[0].primitives[0]
}

// Returns how many vertices of `primitive` are at `position`, with the normal `normal` when it is
// not zero.
func countAt(primitive: *const Primitive, position: Vector3, normal: Vector3 = {})->u32
{
    var result = 0_u32
    for vertex, index in primitive.positions where isNear(vertex, position, 1e-4)
    {
        if normal.isZero() or isNear(primitive.normals[index], normal, 1e-3)
        {
            result += 1
        }
    }

    return result
}

// The limit of a cube, by the masks of Halstead, Kass and DeRose: each corner comes halfway to the
// center, and the middle of each face to 68/81 of its height.
#test
{
    let cube = primitiveOf([Cube])
    Swag.require(cube.triangleCount() == 192 and cube.positions.count == 98 and facesOutward(ref cube))

    let diagonal = 1 / Math.sqrt(3.0_f32)
    Swag.require(countAt(ref cube, {0.5, 0.5, 0.5}, {diagonal, diagonal, diagonal}) == 1)
    Swag.require(countAt(ref cube, {0, 0, 68.0 / 81}, {0, 0, 1}) == 1)

    let left = primitiveOf([Cube, "uniform token orientation = \"leftHanded\""])
    Swag.require(facesOutward(ref left) and countAt(ref left, {0, 0, 68.0 / 81}, {0, 0, -1}) == 1)
}

// A sharp crease keeps the curve of its edges, with a normal for each side. A sharpness that wears
// off leaves the surface smooth, but nearer to its edge.
#test
{
    const Rim = "int[] creaseIndices = [4, 5, 6, 7, 4]\nint[] creaseLengths = [5]"
    let sharp = primitiveOf([Cube, Rim, "float[] creaseSharpnesses = [10]"])
    Swag.require(countAt(ref sharp, {2.0 / 3, 2.0 / 3, 1}) == 2)
    Swag.require(countAt(ref sharp, {2.0 / 3, 2.0 / 3, 1}, {0, 0, 1}) == 1 and countAt(ref sharp, {0, 0, 1}, {0, 0, 1}) == 1)

    // One value for the crease or one per edge say the same.
    let each = primitiveOf([Cube, Rim, "float[] creaseSharpnesses = [10, 10, 10, 10]"])
    Swag.require(each.positions.toSlice() == sharp.positions.toSlice())

    let worn = primitiveOf([Cube, Rim, "float[] creaseSharpnesses = [1]"])
    Swag.require(worn.positions.count == 98 and
                 countAt(ref worn, {0, 0, 1}) == 1 and
                 countAt(ref worn, {2.0 / 3, 2.0 / 3, 1}) == 0)

    let corner = primitiveOf([Cube, "int[] cornerIndices = [6]\nfloat[] cornerSharpnesses = [10]"])
    Swag.require(countAt(ref corner, {1, 1, 1}) == 1 and countAt(ref corner, {-0.5, -0.5, -0.5}) == 1)

    // What names nothing of the mesh changes nothing.
    let stray = primitiveOf([Cube, """int[] cornerIndices = [-1, 99]
                                      float[] cornerSharpnesses = [3]
                                      int[] creaseIndices = [0, 6, 0, 99, -4, 1, 2]
                                      int[] creaseLengths = [2, 1, 0, 2, 50, -3]
                                      float[] creaseSharpnesses = [10]"""])
    Swag.require(stray.positions.toSlice() == primitiveOf([Cube]).positions.toSlice())
}

// `interpolateBoundary` holds the corners of a sheet, lets them go round, or leaves its rim open.
#test
{
    let held = primitiveOf([Quad])
    Swag.require(countAt(ref held, {0, 0, 0}, {0, 0, 1}) == 1 and held.triangleCount() == 32)

    let loose = primitiveOf([Quad, "token interpolateBoundary = \"edgeOnly\""])
    Swag.require(countAt(ref loose, {1.0 / 6, 1.0 / 6, 0}, {0, 0, 1}) == 1)

    let open = sceneOf([Quad, "token interpolateBoundary = \"none\""])
    Swag.require(open.meshes.isEmpty())
}

// An octahedron under Loop, each point at 1 - 4w of its place with w = 1 / (4 + 3 / (8 b)) and
// b = (5/8 - (3/8)^2) / 4. Other faces than triangles are drawn as they are, and listed.
#test
{
    let octahedron = primitiveOf(["""int[] faceVertexCounts = [3, 3, 3, 3, 3, 3, 3, 3]
                                     int[] faceVertexIndices = [0, 2, 4, 2, 1, 4, 1, 3, 4, 3, 0, 4, 2, 0, 5, 1, 2, 5, 3, 1, 5, 0, 3, 5]
                                     point3f[] points = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]
                                     uniform token subdivisionScheme = "loop" """])
    Swag.require(octahedron.triangleCount() == 128 and
                 octahedron.positions.count == 66 and
                 facesOutward(ref octahedron))
    Swag.require(countAt(ref octahedron, {0, 0, 0.436364}, {0, 0, 1}) == 1)

    let cube = sceneOf([Cube, "uniform token subdivisionScheme = \"loop\""])
    Swag.require(cube.meshes[0].primitives[0].triangleCount() == 12 and cube.ignoredExtensions.count == 1)
}

// A bilinear mesh is refined only where a face is not flat, onto the patch between its edges.
#test
{
    const Bilinear = "uniform token subdivisionScheme = \"bilinear\""
    Swag.require(primitiveOf([Cube, Bilinear]).triangleCount() == 12)

    let saddle = primitiveOf(["""int[] faceVertexCounts = [4]
                                 int[] faceVertexIndices = [0, 1, 2, 3]
                                 point3f[] points = [(0, 0, 1), (1, 0, 0), (1, 1, 1), (0, 1, 0)]""", Bilinear])
    Swag.require(saddle.triangleCount() == 32)
    for point in saddle.positions
    {
        Swag.require(Math.abs(point.z - (1 - point.x - point.y + 2 * point.x * point.y)) < 1e-5)
    }
}

// Texture coordinates follow the surface, straighten where `faceVaryingLinearInterpolation` says
// so, and stay cut at a seam.
#test
{
    // The value in the middle is off by 0.36 in U; a smooth sheet keeps 16/36 of it.
    func middleOf(rule: string)->f32
    {
        let grid = primitiveOf([Grid,
                                Format.toString("token faceVaryingLinearInterpolation = \"%\"", rule),
                                """texCoord2f[] primvars:st = [(0, 0), (1, 0), (2, 0), (0, 1), (1.36, 1), (2, 1), (0, 2), (1, 2), (2, 2)] ( interpolation = "faceVarying" )
                                   int[] primvars:st:indices = [0, 1, 4, 3, 1, 2, 5, 4, 3, 4, 7, 6, 4, 5, 8, 7]"""])
        Swag.require(grid.positions.count == 81)
        for position, vertex in grid.positions where isNear(position, {})
        {
            return grid.texCoords()[vertex].x
        }

        Swag.panic("the middle of the grid is gone", #curlocation)
    }

    for rule in ["none", "cornersOnly", "cornersPlus1", "cornersPlus2", "boundaries"]
    {
        Swag.require(Math.abs(middleOf(rule) - 1.16) < 1e-4)
    }

    Swag.require(Math.abs(middleOf("all") - 1.36) < 1e-5)

    // Two islands that meet along x = 0.
    let seam = primitiveOf([Grid,
                            """texCoord2f[] primvars:st = [(0, 0), (1, 0), (0, 1), (1, 1), (0, 2), (1, 2), (5, 0), (6, 0), (5, 1), (6, 1), (5, 2), (6, 2)] ( interpolation = "faceVarying" )
                               int[] primvars:st:indices = [0, 1, 3, 2, 6, 7, 9, 8, 2, 3, 5, 4, 8, 9, 11, 10]"""])
    Swag.require(seam.positions.count == 90 and countAt(ref seam, {0, 0, 0}) == 2)
    for coordinates, vertex in seam.texCoords()
    {
        let position = seam.positions[vertex]
        let isLeft   = coordinates.x < 3
        Swag.require(isLeft ? position.x < 1e-5 : position.x > -1e-5)
        Swag.require(Math.abs(coordinates.x - (isLeft ? 1 : 5) - position.x) < 0.1)
        Swag.require(position.x != 0 or coordinates.x == (isLeft ? 1 : 5))
    }
}

// `vertex` colors follow the surface, `varying` ones the edges, and `uniform` ones their face.
#test
{
    func middleOf(colors: string)->f32
    {
        let grid = primitiveOf([Grid, colors])
        for position, vertex in grid.positions where isNear(position, {})
        {
            return grid.colors[vertex].x
        }

        Swag.panic("the middle of the grid is gone", #curlocation)
    }

    const Peak = "color3f[] primvars:displayColor = [(0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0), (1, 1, 1), (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0)]"
    Swag.require(Math.abs(middleOf(Format.toString("% ( interpolation = \"vertex\" )", Peak)) - 16.0 / 36) < 1e-5)
    Swag.require(middleOf(Format.toString("% ( interpolation = \"varying\" )", Peak)) == 1)

    let faces = primitiveOf([Grid, "color3f[] primvars:displayColor = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)] ( interpolation = \"uniform\" )"])
    Swag.require(faces.positions.count == 4 * 25)
    for color, vertex in faces.colors where deref color == Vector4{0, 0, 1, 1}
    {
        Swag.require(faces.positions[vertex].x < 1e-5 and faces.positions[vertex].y > -1e-5)
    }
}

// Holes and material subsets of the control mesh cover the faces made from theirs.
#test
{
    let scene      = sceneOf([Cube, """int[] holeIndices = [0]
                                  def GeomSubset "Top"
                                  {
                                      uniform token familyName = "materialBind"
                                      int[] indices = [1, 0]
                                  }"""])
    let primitives = ref scene.meshes[0].primitives
    Swag.require(primitives.count == 2 and
                 primitives[0].triangleCount() == 128 and
                 primitives[1].triangleCount() == 32)
    for position in primitives[1].positions
    {
        Swag.require(position.z > 0.4)
    }
}

// Joints and blend shapes reach the points between those of the control mesh.
#test
{
    let scene     = expect sceneOfUsda(Format.toString("""def SkelRoot "Root"
    {
        def Skeleton "Skel"
        {
            uniform token[] joints = ["A", "B"]
            uniform matrix4d[] bindTransforms = [((1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0, 0, 1)), ((1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (1, 0, 0, 1))]
            uniform matrix4d[] restTransforms = [((1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0, 0, 1)), ((1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (1, 0, 0, 1))]
        }

        def Mesh "Body"
        {
            %
            rel skel:skeleton = </Root/Skel>
            int[] primvars:skel:jointIndices = [0, 1, 1, 0] ( interpolation = "vertex" )
            float[] primvars:skel:jointWeights = [1, 1, 1, 1] ( interpolation = "vertex" )
            uniform token[] skel:blendShapes = ["Fold", "Rise"]
            rel skel:blendShapeTargets = [</Root/Body/Fold>, </Root/Body/Rise>]
            def BlendShape "Fold"
            {
                uniform vector3f[] offsets = [(0, 0, 1)]
                uniform int[] pointIndices = [0]
            }

            def BlendShape "Rise" { uniform vector3f[] offsets = [(0, 0, 2), (0, 0, 2), (0, 0, 2), (0, 0, 2)] }
        }
    }""", Quad))
    let primitive = ref scene.meshes[0].primitives[0]
    let set       = ref primitive.influences[0]
    Swag.require(primitive.positions.count == 25 and
                 primitive.influences.count == 1 and
                 primitive.targets.count == 2)
    for position, vertex in primitive.positions
    {
        // The two joints share a vertex by its distance to the sides they hold.
        var right   = 0_f32
        let weights = set.weights[vertex]
        for weight, slot in [weights.x, weights.y, weights.z, weights.w]
        {
            right += set.joints[vertex * 4 + slot] == 1 ? weight : 0
        }

        Swag.require(Math.abs(right - position.x) < 1e-5 and Math.abs(weights.x + weights.y - 1) < 1e-5)
        Swag.require(isNear(primitive.targets[1].positions[vertex], {0, 0, 2}) and isNear(primitive.targets[1].normals[vertex], {}))
        if isNear(position, {})
        {
            Swag.require(isNear(primitive.targets[0].positions[vertex], {0, 0, 1}))
            Swag.require(primitive.targets[0].normals[vertex].x > 0.1 and primitive.targets[0].normals[vertex].z < 0)
        }
    }
}

// Faces that share an edge three by three, that turn against each other, that meet at one point or
// on themselves, and points without faces are drawn all the same.
#test
{
    for faces in ["[0, 1, 2, 3], [1, 0, 4, 5], [0, 1, 5, 2]", "[0, 1, 2, 3], [0, 1, 4, 5]", "[0, 1, 2, 3], [0, 4, 5, 4]", "[0, 1, 0, 1], [2, 2, 2, 2]", "[0, 1, 2, 3], [0, 1, 2, 3], [3, 2, 1, 0]"]
    {
        var indices = String.from(faces)
        indices.replace("[", "")
        indices.replace("]", "")
        let count  = faces.count / 14 + 1
        var counts = String.from("4")
        for count - 1
        {
            counts += ", 4"
        }

        for scheme in ["catmullClark", "bilinear"]
        {
            let scene = sceneOf([Format.toString("""int[] faceVertexCounts = [%]
                                                    int[] faceVertexIndices = [%]
                                                    point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0.5), (0, 1, 0), (0, 0, 1), (1, 0, 1), (9, 9, 9)]
                                                    uniform token subdivisionScheme = "%" """, counts, indices, scheme)])
            for mesh in scene.meshes
            {
                for position in mesh.primitives[0].positions
                {
                    Swag.require(position.isFinite() and position.x < 2)
                }
            }
        }
    }
}

// A mesh takes fewer levels when the scene has no room for them.
#test
{
    func trianglesWithin(maxIndices: u64)->u64 => sceneOf([Cube], {maxIndices: maxIndices}).triangleCount()

    Swag.require(trianglesWithin(576) == 192 and trianglesWithin(575) == 48 and trianglesWithin(100) == 12)
}
