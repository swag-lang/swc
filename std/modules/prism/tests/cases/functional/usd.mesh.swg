#global private

using Core, Core.Math

// The numbers of two triangles of a unit square, in the XY plane.
const Square = """uniform token subdivisionScheme = "none"
                  int[] faceVertexCounts = [4]
                  int[] faceVertexIndices = [0, 1, 2, 3]
                  point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]"""

func isEqual(a, b: f32)->bool     => Math.abs(a - b) < 1e-4
func joined(a, b: string)->String => Format.toString("% %", a, b)

func primitiveOfUsda(body: string)->Primitive
{
    let scene = expect sceneOfUsda(Format.toString("def Mesh \"Body\" { % }", body))
    Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives.count == 1)
    return scene.meshes[0].primitives[0]
}

// Returns the area of `primitive` seen from +Z, negative when it faces the other way.
func areaOf(primitive: *const Primitive)->f32
{
    var result = 0_f32
    for triangle in primitive.triangleCount()
    {
        let a = primitive.positions[primitive.indices[triangle * 3]]
        let b = primitive.positions[primitive.indices[triangle * 3 + 1]]
        let c = primitive.positions[primitive.indices[triangle * 3 + 2]]
        result += (b - a).cross(c - a).z * 0.5
    }

    return result
}

// Corners share a vertex when they agree on every attribute, coordinates are flipped to the
// convention of the scene, and a face-varying seam splits only the points it goes through.
#test
{
    let primitive = primitiveOfUsda("""int[] faceVertexCounts = [4, 4]
                                       int[] faceVertexIndices = [0, 1, 4, 3, 1, 2, 5, 4]
                                       point3f[] points = [(0, 0, 0), (1, 0, 0), (2, 0, 0), (0, 1, 0), (1, 1, 0), (2, 1, 0)]
                                       normal3f[] normals = [(0, 0, 2)] ( interpolation = "constant" )
                                       texCoord2f[] primvars:st = [(0, 0), (1, 0), (1, 1), (0, 1), (0.5, 0), (1, 0.25)] ( interpolation = "faceVarying" )
                                       int[] primvars:st:indices = [0, 1, 2, 3, 1, 4, 5, 3]
                                       color3f[] primvars:displayColor = [(1, 0, 0)]
                                       uniform token subdivisionScheme = "none" """)

    // Point 1 has the same coordinates in both faces, point 4 does not.
    Swag.require(primitive.positions.count == 7 and primitive.indices.count == 12)
    Swag.require(primitive.normals[0] == Vector3{0, 0, 1} and primitive.colors[6] == Vector4{1, 0, 0, 1})
    Swag.require(primitive.texCoords()[0] == Vector2{0, 1} and primitive.texCoords()[2] == Vector2{1, 0})
    Swag.require(isEqual(areaOf(ref primitive), 2))
}

// Every interpolation reaches the corners it should, authored or guessed from the number of
// elements.
#test
{
    func colorsOf(attributes: string)->Array!{Vector4}
    {
        let body = Format.toString("""int[] faceVertexCounts = [3, 3]
                                      int[] faceVertexIndices = [0, 1, 2, 0, 2, 3]
                                      point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]
                                      uniform token subdivisionScheme = "none"
                                      %""", attributes)
        return primitiveOfUsda(body).colors
    }

    const Two  = "color3f[] primvars:displayColor = [(1, 0, 0), (0, 1, 0)]"
    const Four = "color3f[] primvars:displayColor = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]"
    let uniform = colorsOf(joined(Two, " ( interpolation = \"uniform\" )"))
    Swag.require(uniform.count == 6 and uniform[0].x == 1 and uniform[5].y == 1)
    Swag.require(colorsOf(Two).count == 6)
    Swag.require(colorsOf(joined(Four, " ( interpolation = \"vertex\" )")).count == 4 and colorsOf(joined(Four, " ( interpolation = \"varying\" )")).count == 4)
    Swag.require(colorsOf(Four)[2] == Vector4{0, 0, 1, 1})

    // A primvar with too few elements, or an index beyond them, is dropped.
    Swag.require(colorsOf(joined(Four, " ( interpolation = \"faceVarying\" )")).isEmpty())
    Swag.require(colorsOf(joined(Four, " ( interpolation = \"vertex\" )\nint[] primvars:displayColor:indices = [0, 1, 2, 4]")).isEmpty())

    let faded = colorsOf("float[] primvars:displayOpacity = [0.25]")
    Swag.require(faded[0] == Vector4{1, 1, 1, 0.25})
}

// A left-handed mesh faces the way its winding turns clockwise.
#test
{
    let right = primitiveOfUsda(Square)
    let left  = primitiveOfUsda(joined(Square, "\nuniform token orientation = \"leftHanded\""))
    Swag.require(isEqual(areaOf(ref right), 1) and isEqual(areaOf(ref left), -1))
}

// A mesh too dense to be subdivided is drawn as it is, smooth; a polygonal mesh is left faceted.
#test
{
    const Ridge = """int[] faceVertexCounts = [4, 4]
                     int[] faceVertexIndices = [0, 1, 4, 3, 1, 2, 5, 4]
                     point3f[] points = [(0, 0, 0), (1, 0, 1), (2, 0, 0), (0, 1, 0), (1, 1, 1), (2, 1, 0)]"""
    let scene  = expect sceneOfUsda(Format.toString("def Mesh \"Body\" { % }", Ridge), options: {maxIndices: 12})
    let smooth = scene.meshes[0].primitives[0]
    Swag.require(smooth.positions.count == 6 and isNear(smooth.normals[1], {0, 0, 1}))
    Swag.require(primitiveOfUsda(joined(Ridge, "\nuniform token subdivisionScheme = \"none\"")).normals.isEmpty())
}

// Concave faces are cut inside their outline, holes are left open, and faces with fewer than three
// corners draw nothing.
#test
{
    let arrow = primitiveOfUsda("""uniform token subdivisionScheme = "none"
                                   int[] faceVertexCounts = [4]
                                   int[] faceVertexIndices = [0, 1, 2, 3]
                                   point3f[] points = [(0, 0, 0), (2, 1, 0), (0, 2, 0), (1.5, 1, 0)]""")
    Swag.require(arrow.triangleCount() == 2 and isEqual(areaOf(ref arrow), 0.5))

    // A square ring, cut open by a bridge that runs twice along the same edge.
    let ring = primitiveOfUsda("""uniform token subdivisionScheme = "none"
                                  int[] faceVertexCounts = [10]
                                  int[] faceVertexIndices = [0, 1, 2, 3, 0, 4, 7, 6, 5, 4]
                                  point3f[] points = [(0, 0, 0), (3, 0, 0), (3, 3, 0), (0, 3, 0), (1, 1, 0), (2, 1, 0), (2, 2, 0), (1, 2, 0)]""")
    Swag.require(ring.triangleCount() == 8 and isEqual(areaOf(ref ring), 8))
    for triangle in ring.triangleCount()
    {
        let a = ring.positions[ring.indices[triangle * 3]]
        let b = ring.positions[ring.indices[triangle * 3 + 1]]
        let c = ring.positions[ring.indices[triangle * 3 + 2]]
        Swag.require((b - a).cross(c - a).z >= 0)
    }

    let holes = primitiveOfUsda("""uniform token subdivisionScheme = "none"
                                   int[] faceVertexCounts = [3, 2, 3]
                                   int[] faceVertexIndices = [0, 1, 2, 0, 1, 0, 2, 3]
                                   int[] holeIndices = [0, 9]
                                   point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]""")
    Swag.require(holes.triangleCount() == 1 and holes.positions.count == 3)
}

// Material subsets become primitives, and the faces left over another one.
#test
{
    let scene      = expect sceneOfUsda("""def Mesh "Body"
                                      {
                                          uniform token subdivisionScheme = "none"
                                          int[] faceVertexCounts = [3, 3, 3]
                                          int[] faceVertexIndices = [0, 1, 2, 0, 2, 3, 0, 3, 1]
                                          point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]

                                          def GeomSubset "Part"
                                          {
                                              uniform token elementType = "face"
                                              uniform token familyName = "materialBind"
                                              int[] indices = [2, 1]
                                          }

                                          def GeomSubset "Selection"
                                          {
                                              uniform token familyName = "other"
                                              int[] indices = [0]
                                          }
                                      }""")
    let primitives = ref scene.meshes[0].primitives
    Swag.require(primitives.count == 2 and
                 primitives[0].triangleCount() == 1 and
                 primitives[1].triangleCount() == 2)
}

// Topology that does not hold is refused with the prim it is in; a mesh without faces is a node.
#test
{
    func failureOf(counts, indices: string)->String
    {
        return failureOfUsda(Format.toString("""def Mesh "Bad"
                                                {
                                                    int[] faceVertexCounts = [%]
                                                    int[] faceVertexIndices = [%]
                                                    point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0)]
                                                }""", counts, indices))
    }

    Swag.require(failureOf("3", "0, 1, 3").startsWith("USD mesh /Bad has a vertex index 3 at corner 2 beyond its 3 points"))
    Swag.require(failureOf("3", "0, 1, -1").startsWith("USD mesh /Bad has a vertex index -1"))
    Swag.require(failureOf("4", "0, 1, 2").startsWith("USD mesh /Bad has a face 0 of 4 corners"))
    Swag.require(failureOf("-1", "0, 1, 2").startsWith("USD mesh /Bad has a face 0 of -1 corners"))
    Swag.require(failureOf("3", "0, 1, 2, 0").startsWith("USD mesh /Bad has 4 vertex indices for 3 face corners"))
    Swag.require(failureOf("3", "0, 1, 2").count == 0)

    let empty = expect sceneOfUsda("def Mesh \"Empty\" {}")
    Swag.require(empty.meshes.isEmpty() and empty.nodes.count == 1 and empty.nodes[0].mesh == NoMesh)
}

// A mesh whose points do not have the type of the schema draws nothing, and the others are kept.
#test
{
    for points in ["int[] points = [0, 1, 2, 3]", "int points = 7", "point3f points = (0, 0, 0)", "double[] points = [0, 0, 0, 1, 0, 0, 1, 1, 0]"]
    {
        let scene = expect sceneOfUsda(Format.toString("""def Mesh "Good" { % }
                                                          def Mesh "Bad"
                                                          {
                                                              int[] faceVertexCounts = [3]
                                                              int[] faceVertexIndices = [0, 1, 2]
                                                              %
                                                          }""", Square, points))
        Swag.require(scene.triangleCount() == 2, points)
        Swag.require(scene.ignoredExtensions.count == 1 and
                     scene.ignoredExtensions[0] == "UsdGeomPointBased.points that are not an array of 3D vectors",
                     points)
    }

    let empty = expect sceneOfUsda("""def Mesh "Empty" { int[] faceVertexCounts = [3]
                                                         int[] faceVertexIndices = [0, 1, 2] }""")
    Swag.require(empty.triangleCount() == 0 and empty.ignoredExtensions.isEmpty())
}
