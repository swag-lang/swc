#global private

using Core, Core.Math

// Returns a document with the surface that has the children `content`, on a model of its own.
func decode(content: string, options: ImportOptions = {})->Scene fail
{
    let text = Format.toString("""
                               ; FBX 7.4.0 project file
                               FBXHeaderExtension: {
                                   FBXVersion: 7400
                               }
                               GlobalSettings: {
                                   Properties70: {
                                       P: "UnitScaleFactor", "double", "Number", "",100
                                   }
                               }
                               Objects: {
                                   Geometry: 10, "Geometry::G", "NurbsSurface" {
                                       %
                                   }
                                   Model: 20, "Model::M", "NurbsSurface" {
                                   }
                               }
                               Connections: {
                                   C: "OO",10,20
                                   C: "OO",20,0
                               }

                               """, content)
    return try Scene.decode(cast([..] const u8, text.toString()), "surface.fbx", options: options)
}

func surface(order, dimensions, step, form: string, points, uKnots, vKnots: string, rest = "")->String
{
    func countOf(numbers: string)->u64 => Tokenize.split(numbers, ",").count

    return Format.toString("""
                           NurbsSurfaceOrder: %
                           Dimensions: %
                           Step: %
                           Form: %
                           Points: *% {
                               a: %
                           }
                           KnotVectorU: *% {
                               a: %
                           }
                           KnotVectorV: *% {
                               a: %
                           }
                           %
                           """, order, dimensions, step, form, countOf(points), points, countOf(uKnots), uKnots, countOf(vKnots), vKnots, rest)
}

func requireReason(content, reason: string, location = #callerlocation)
{
    var error: Swag.Error
    discard catch decode(content) into error
    let message = Errors.message(error.value())
    Swag.require(error.value() is Errors.InvalidFormatError and Utf8.contains(message, reason), message, location)
}

// A quarter of a cylinder around Z, of radius 2 and height 1. Its weights make the arc exact.
const Arc = "2,0,0,1,2,2,0,0.70710678118654752,0,2,0,1,2,0,1,1,2,2,1,0.70710678118654752,0,2,1,1"

// A rational surface is exact, with normals across it and coordinates along both directions. The
// straight direction takes no more than two points whatever the steps.
#test
{
    for isFlipped in [false, true]
    {
        let content   = surface("3,2", "3,2", "8,8", "\"Open\", \"Open\"", Arc, "0,0,0,1,1,1", "0,0,1,1", isFlipped ? "FlipNormals: 1" : "")
        let scene     = expect decode(content)
        let primitive = ref scene.meshes[0].primitives[0]
        Swag.require(primitive.positions.count == 18 and scene.triangleCount() == 16)
        for position, index in primitive.positions
        {
            let normal = primitive.normals[index]
            let radial = Vector3{position.x / 2, position.y / 2, 0}
            Swag.require(Math.abs(radial.length() - 1) < 1e-5)
            Swag.require(normal.isEqualEpsilon(isFlipped ? radial * -1 : radial, 1e-5))
            Swag.require(primitive.texCoordSets[0][index].y == 1 - position.z)
        }

        // Faces turn around the normals.
        for triangle in primitive.triangleCount()
        {
            let a      = primitive.indices[triangle * 3]
            let b      = primitive.indices[triangle * 3 + 1]
            let c      = primitive.indices[triangle * 3 + 2]
            let across = (primitive.positions[b] - primitive.positions[a]).cross(primitive.positions[c] - primitive.positions[a])
            Swag.require(across.dot(primitive.normals[a]) > 0)
        }
    }
}

// A closed direction reads its first control points again: one for a closed form, and as many as the
// degree for a periodic one.
#test
{
    const Square = "1,0,0,1,0,1,0,1,-1,0,0,1,0,-1,0,1,1,0,1,1,0,1,1,1,-1,0,1,1,0,-1,1,1"
    let closed = expect decode(surface("2,2", "4,2", "4,4", "\"Closed\", \"Open\"", Square, "0,0,1,2,3,4,4", "0,0,1,1"))
    Swag.require(closed.triangleCount() == 8 and closed.meshes[0].primitives[0].positions.count == 10)

    let periodic  = expect decode(surface("4,2", "4,2", "2,2", "\"Periodic\", \"Open\"", Square, "-3,-2,-1,0,1,2,3,4,5,6,7", "0,0,1,1"))
    let primitive = ref periodic.meshes[0].primitives[0]
    Swag.require(primitive.positions.count == 18 and periodic.triangleCount() == 16)

    // The uniform cubic curve goes through (a + 4b + c) / 6 at each knot. Its ends meet, with one normal.
    const Places: [4] Vector3 = [{0, 2.0 / 3, 0}, {-2.0 / 3, 0, 0}, {0, -2.0 / 3, 0}, {2.0 / 3, 0, 1}]
    for place in Places
    {
        var count: u32
        for position, index in primitive.positions where position.isEqualEpsilon(place, 1e-6)
        {
            count += 1
            Swag.require(primitive.normals[index].isEqualEpsilon(Vector3{place.x, place.y, 0} * 1.5, 1e-5))
        }

        Swag.require(count == (place.y > 0 ? 2 : 1))
    }
}

// The points of a side at one place make a pole, with triangles around it and one normal.
#test
{
    const Cone = "1,0,0,1,0,1,0,1,-1,0,0,1,0,-1,0,1,0,0,2,1,0,0,2,1,0,0,2,1,0,0,2,1"
    let scene     = expect decode(surface("2,2", "4,2", "1,1", "\"Closed\", \"Open\"", Cone, "0,0,1,2,3,4,4", "0,0,1,1"))
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(scene.triangleCount() == 4)
    for position, index in primitive.positions where position.z == 2
    {
        Swag.require(primitive.normals[index].isFinite() and primitive.normals[index].z > 0)
    }
}

// Knots, points and grids that do not hold are refused.
#test
{
    const Open = "\"Open\", \"Open\""
    for knots in ["0,0,0,1,1", "0,0,0,1,1,1,1,1,1", "0,0,1,0,1,1", "1,1,1,1,1,1", "0,0,0,nan,1,1"]
    {
        requireReason(surface("3,2", "3,2", "4,4", Open, Arc, knots, "0,0,1,1"), "knots that do not go with")
    }

    requireReason(surface("99,2", "3,2", "4,4", Open, Arc, "0,0,0,1,1,1", "0,0,1,1"), "knots that do not go with")
    requireReason(surface("3,2", "3,3", "4,4", Open, Arc, "0,0,0,1,1,1", "0,0,0,1,1"), "has 24 coordinates for 3 by 3 points")
    requireReason(surface("3,2", "3,2", "4,4", Open, "0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0", "0,0,0,1,1,1", "0,0,1,1"), "a place that is not finite")
    let arc = surface("3,2", "3,2", "32,4", Open, Arc, "0,0,0,1,1,1", "0,0,1,1")
    requireError(try decode(arc, {maxVertices: 60}), Errors.OverflowError)
}
