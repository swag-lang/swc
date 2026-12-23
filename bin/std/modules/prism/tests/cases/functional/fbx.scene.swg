#global private

using Core, Core.Math

const Epsilon = 1.0e-4_f32

const TriangleGeometry = """
                         Geometry: 10, "Geometry::Triangle", "Mesh" {
                             Vertices: *9 {
                                 a: 0,0,0,1,0,0,0,1,0
                             }
                             PolygonVertexIndex: *3 {
                                 a: 0,1,-3
                             }
                         }

                         """

// Returns an ASCII document holding `objects` and `connections`, in meters with Y up.
func document(objects, connections: string, settings = "P: \"UnitScaleFactor\", \"double\", \"Number\", \"\",100")->String
{
    return Format.toString("""
                           ; FBX 7.4.0 project file
                           FBXHeaderExtension: {
                               FBXVersion: 7400
                           }
                           GlobalSettings: {
                               Properties70: {
                                   %
                               }
                           }
                           Objects: {
                           %
                           }
                           Connections: {
                           %
                           }

                           """, settings, objects, connections)
}

func decode(objects, connections: string)->Scene fail
{
    let text = document(objects, connections)
    return try Scene.decode(cast([..] const u8, text.toString()), "scene.fbx")
}

func model(id: s64, properties: string)->String
{
    return Format.toString("""
                           Model: %, "Model::M%", "Mesh" {
                               Properties70: {
                                   %
                               }
                           }

                           """, id, id, properties)
}

func mesh(vertices, polygons, layers: string)->String
{
    func countOf(numbers: string)->u64 => Tokenize.split(numbers, ",").count

    return Format.toString("""
                           Geometry: 10, "Geometry::G", "Mesh" {
                               Vertices: *% {
                                   a: %
                               }
                               PolygonVertexIndex: *% {
                                   a: %
                               }
                               %
                           }
                           Model: 20, "Model::M", "Mesh" {
                           }

                           """, countOf(vertices), vertices, countOf(polygons), polygons, layers)
}

func near(a, b: Vector3)->bool => a.distanceTo(b) < Epsilon

// Decodes triangles placed by model 20 and returns where the first one puts `point`.
func placed(objects, connections: string, point: Vector3)->Vector3
{
    let scene  = expect decode(objects, connections)
    let worlds = scene.worldTransforms()
    for node, index in scene.nodes where node.mesh != NoMesh
    {
        return worlds[index].transformPoint(point)
    }

    Swag.require(false)
    return {}
}

const PlaceOne = "C: \"OO\",10,20\nC: \"OO\",20,0"

func placedBy(properties: string, point: Vector3)->Vector3
{
    var objects = String.from(TriangleGeometry)
    objects.append(model(20, properties))
    return placed(objects, PlaceOne, point)
}

#test
{
    // Euler angles turn around X first by default, and the order can change.
    let turned = placedBy("P: \"Lcl Rotation\", \"\", \"\", \"A\",90,0,90", {0, 1, 0})
    Swag.require(near(turned, {0, 0, 1}))
    let reversedOrder = placedBy("""
                                 P: "RotationActive", "bool", "", "",1
                                 P: "RotationOrder", "enum", "", "",5
                                 P: "Lcl Rotation", "", "", "A",90,0,90
                                 """, {0, 1, 0})
    Swag.require(near(reversedOrder, {-1, 0, 0}))

    // The rotation pivot stays in place, and the offset moves it.
    let pivoted = placedBy("""
                           P: "RotationPivot", "", "", "",1,0,0
                           P: "RotationOffset", "", "", "",0,0,5
                           P: "Lcl Rotation", "", "", "A",0,0,90
                           """, {2, 0, 0})
    Swag.require(near(pivoted, {1, 1, 5}))

    // So does the scaling pivot, under its own offset.
    let scaled = placedBy("""
                          P: "ScalingPivot", "", "", "",1,0,0
                          P: "ScalingOffset", "", "", "",0,3,0
                          P: "Lcl Scaling", "", "", "A",2,2,2
                          """, {2, 0, 0})
    Swag.require(near(scaled, {3, 3, 0}))

    // The rotation before applies outside the animated one, and the one after is inverted.
    let extra = placedBy("""
                         P: "RotationActive", "bool", "", "",1
                         P: "PreRotation", "", "", "",0,0,90
                         P: "PostRotation", "", "", "",0,0,-90
                         P: "Lcl Rotation", "", "", "A",90,0,0
                         """, {0, 1, 0})
    Swag.require(near(extra, {0, -1, 0}))

    // Without the switch only the plain rotation is left.
    let inactive = placedBy("""
                            P: "RotationActive", "bool", "", "",0
                            P: "PreRotation", "", "", "",0,0,90
                            P: "Lcl Rotation", "", "", "A",90,0,0
                            """, {0, 1, 0})
    Swag.require(near(inactive, {0, 0, 1}))
}

#test
{
    // The geometric transform places the mesh and not the children of its model.
    var objects = String.from(TriangleGeometry)
    objects.append(model(20, "P: \"GeometricTranslation\", \"\", \"\", \"\",0,0,7"))
    objects.append(model(30, "P: \"Lcl Translation\", \"\", \"\", \"A\",1,0,0"))
    let scene  = expect decode(objects, "C: \"OO\",10,20\nC: \"OO\",10,30\nC: \"OO\",20,0\nC: \"OO\",30,20")
    let worlds = scene.worldTransforms()
    var found: u32
    for node, index in scene.nodes where node.mesh != NoMesh
    {
        let origin = worlds[index].transformPoint({})
        Swag.require(near(origin, {0, 0, 7}) or near(origin, {1, 0, 0}))
        found += 1
    }

    // Both models share one mesh.
    Swag.require(found == 2 and scene.meshes.count == 1)
}

#test
{
    // A child follows its parent, whose scale it can refuse or take along its own axes.
    func childOf(inherit: string)->Vector3
    {
        var objects = String.from(TriangleGeometry)
        objects.append(model(30, """
                                 P: "Lcl Translation", "", "", "A",0,0,1
                                 P: "Lcl Scaling", "", "", "A",1,3,1
                                 """))
        var properties = Format.toString("P: \"InheritType\", \"enum\", \"\", \"\",%\n", inherit)
        properties.append("P: \"Lcl Rotation\", \"\", \"\", \"A\",0,0,90\n")
        objects.append(model(20, properties))
        return placed(objects, "C: \"OO\",10,20\nC: \"OO\",20,30\nC: \"OO\",30,0", {1, 0, 0})
    }

    Swag.require(near(childOf("1"), {0, 3, 1}))
    Swag.require(near(childOf("0"), {0, 1, 1}))
    Swag.require(near(childOf("2"), {0, 1, 1}))
}

#test
{
    // Centimeters with Z up become meters with Y up.
    var objects = String.from(TriangleGeometry)
    objects.append(model(20, ""))
    let text   = document(objects, PlaceOne, """
                                            P: "UpAxis", "int", "Integer", "",2
                                            P: "UpAxisSign", "int", "Integer", "",1
                                            P: "FrontAxis", "int", "Integer", "",1
                                            P: "FrontAxisSign", "int", "Integer", "",-1
                                            P: "CoordAxis", "int", "Integer", "",0
                                            P: "CoordAxisSign", "int", "Integer", "",1
                                            P: "UnitScaleFactor", "double", "Number", "",1
                                            """)
    let scene  = expect Scene.decode(cast([..] const u8, text.toString()), "scene.fbx")
    let worlds = scene.worldTransforms()
    let last   = worlds[worlds.count - 1]
    Swag.require(near(last.transformPoint({100, 0, 0}), {1, 0, 0}))
    Swag.require(near(last.transformPoint({0, 0, 100}), {0, 1, 0}))
    Swag.require(near(last.transformPoint({0, 100, 0}), {0, 0, -1}))
}

// Returns the area the triangles of the first primitive cover, turned toward Z.
func areaOf(scene: *const Scene)->f32
{
    var result: f32
    let primitive = ref scene.meshes[0].primitives[0]
    for index in primitive.indices.count / 3
    {
        let a    = primitive.positions[primitive.indices[index * 3]]
        let b    = primitive.positions[primitive.indices[index * 3 + 1]]
        let c    = primitive.positions[primitive.indices[index * 3 + 2]]
        let area = (b - a).cross(c - a).z / 2
        Swag.require(area >= 0)
        result += area
    }

    return result
}

#test
{
    // A concave polygon is cut inside its outline: this L covers three of the four squares.
    let concave = expect decode(mesh("0,0,0,2,0,0,2,1,0,1,1,0,1,2,0,0,2,0", "0,1,2,3,4,-6", ""), PlaceOne)
    Swag.require(concave.triangleCount() == 4 and Math.abs(areaOf(ref concave) - 3) < Epsilon)

    // The same outline starting at its inner corner fails a plain fan.
    let turned = expect decode(mesh("1,1,0,1,2,0,0,2,0,0,0,0,2,0,0,2,1,0", "0,1,2,3,4,-6", ""), PlaceOne)
    Swag.require(turned.triangleCount() == 4 and Math.abs(areaOf(ref turned) - 3) < Epsilon)

    // A polygon without area is left out, and a mesh of nothing else draws nothing.
    let flat = expect decode(mesh("0,0,0,1,0,0,0,1,0,2,0,0,3,0,0,4,0,0", "0,1,-3,0,3,4,-6", ""), PlaceOne)
    Swag.require(flat.triangleCount() == 1)
    Swag.require((expect decode(mesh("0,0,0,1,0,0,2,0,0,3,0,0", "0,1,2,-4", ""), PlaceOne)).meshes.isEmpty())

    // Loose edges are left out.
    let edges = expect decode(mesh("0,0,0,1,0,0,0,1,0", "0,-2,0,1,-3", ""), PlaceOne)
    Swag.require(edges.triangleCount() == 1)
}

func layer(kind, mapping, reference, content: string)->String
{
    return Format.toString("""
                           LayerElement%: 0 {
                               Name: "%"
                               MappingInformationType: "%"
                               ReferenceInformationType: "%"
                               %
                           }

                           """, kind, kind, mapping, reference, content)
}

const Square = "0,0,0,1,0,0,1,1,0,0,1,0"
const Halves = "0,1,-3,0,2,-4"

func withLayer(kind, mapping, reference, content: string)->Scene
{
    return expect decode(mesh(Square, Halves, layer(kind, mapping, reference, content)), PlaceOne)
}

#test
{
    // Normals follow each mapping, directly or through indices.
    const X = "Normals: *3 { a: 1,0,0 }"
    let whole = withLayer("Normal", "AllSame", "Direct", X)
    Swag.require(whole.meshes[0].primitives[0].positions.count == 4)
    Swag.require(whole.meshes[0].primitives[0].normals[3] == Vector3.UnitX)

    let point = withLayer("Normal", "ByVertice", "Direct", "Normals: *12 { a: 1,0,0,0,1,0,0,0,1,1,0,0 }")
    Swag.require(point.meshes[0].primitives[0].normals[1] == Vector3.UnitY)
    Swag.require(point.meshes[0].primitives[0].normals.count == 4)

    // The two corners the halves share split when each half has its normal.
    let polygon = withLayer("Normal", "ByPolygon", "IndexToDirect", "Normals: *6 { a: 1,0,0,0,1,0 }\nNormalsIndex: *2 { a: 1,0 }")
    let faces   = ref polygon.meshes[0].primitives[0]
    Swag.require(faces.positions.count == 6)
    Swag.require(faces.normals[faces.indices[0]] == Vector3.UnitY and faces.normals[faces.indices[3]] == Vector3.UnitX)

    let corner = withLayer("Normal", "ByPolygonVertex", "IndexToDirect", "Normals: *6 { a: 1,0,0,0,1,0 }\nNormalsIndex: *6 { a: 0,0,0,0,0,1 }")
    let ends   = ref corner.meshes[0].primitives[0]
    Swag.require(ends.positions.count == 4 and ends.normals[ends.indices[5]] == Vector3.UnitY)
}

#test
{
    // The origin of V moves to the top, an unmapped corner reads zero, and the sets keep their order.
    var layers = layer("UV", "ByPolygonVertex", "IndexToDirect", "UV: *4 { a: 0.25,0.25,1,1 }\nUVIndex: *6 { a: 0,1,1,0,1,-1 }")
    layers.append(layer("UV", "ByVertice", "Direct", "UV: *8 { a: 0,0,0.5,0,0,0,0,0 }"))
    layers.append(layer("Color", "AllSame", "Direct", "Colors: *4 { a: 1,0.5,0,1 }"))
    let scene     = expect decode(mesh(Square, Halves, layers), PlaceOne)
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.texCoordSets.count == 2)
    Swag.require(primitive.texCoordSets[0][primitive.indices[0]] == Vector2{0.25, 0.75})
    Swag.require(primitive.texCoordSets[0][primitive.indices[1]] == Vector2{1, 0})
    Swag.require(primitive.texCoordSets[0][primitive.indices[5]] == Vector2{0, 0})
    Swag.require(primitive.texCoordSets[1][primitive.indices[1]] == Vector2{0.5, 1})
    Swag.require(primitive.colors[0] == Vector4{1, 0.5, 0, 1})
}

#test
{
    // Each material slot gets a primitive, and a polygon outside the slots no material.
    var objects = mesh(Square, "0,1,-3,0,2,-4,0,1,-4", layer("Material", "ByPolygon", "IndexToDirect", "Materials: *3 { a: 1,0,7 }"))
    objects.append("Material: 40, \"Material::First\", \"\" {\n}\nMaterial: 41, \"Material::Second\", \"\" {\n}\n")
    let scene      = expect decode(objects, "C: \"OO\",10,20\nC: \"OO\",20,0\nC: \"OO\",40,20\nC: \"OO\",41,20")
    let primitives = ref scene.meshes[0].primitives
    Swag.require(primitives.count == 3)
    Swag.require(scene.materials[primitives[0].material].name == "First")
    Swag.require(scene.materials[primitives[1].material].name == "Second")
    Swag.require(primitives[2].material == NoMaterial)
}

func isInvalid(objects, connections: string)->bool
{
    var error: Swag.Error
    discard catch decode(objects, connections) into error
    return error.value() is Errors.InvalidFormatError
}

#test
{
    // Bad geometry is refused instead of read out of bounds.
    Swag.require(isInvalid(mesh("0,0,0,1,0,0,0,1,0", "0,1,-9", ""), PlaceOne))
    Swag.require(isInvalid(mesh("0,0,0,1,0,0,0,1,0", "0,1,2", ""), PlaceOne))
    Swag.require(isInvalid(mesh("0,0,0,1,0,0,0,1", "0,1,-3", ""), PlaceOne))
    Swag.require(isInvalid(mesh("0,0,0,1,0,0,0,nan,0", "0,1,-3", ""), PlaceOne))
    Swag.require(isInvalid(mesh(Square, Halves, layer("Normal", "ByPolygonVertex", "Direct", "Normals: *3 { a: 1,0,0 }")), PlaceOne))
    Swag.require(isInvalid(mesh(Square, Halves, layer("UV", "ByPolygon", "IndexToDirect", "UV: *2 { a: 1,0 }\nUVIndex: *2 { a: 0,1 }")), PlaceOne))

    // So are a cycle, a repeated identifier and a document without models.
    var pair = model(20, "")
    pair.append(model(30, ""))
    Swag.require(isInvalid(pair, "C: \"OO\",20,30\nC: \"OO\",30,20"))
    Swag.require(isInvalid(pair, "C: \"OO\",20,20\nC: \"OO\",30,0"))
    var twins = model(20, "")
    twins.append(model(20, ""))
    Swag.require(isInvalid(twins, ""))
    Swag.require(isInvalid(TriangleGeometry, ""))

    // A property that is not a finite number keeps its default.
    let still = expect decode(model(20, "P: \"Lcl Translation\", \"\", \"\", \"A\",nan,1e300,2"), "C: \"OO\",20,0")
    Swag.require(still.nodes[0].translation.isFinite())

    // A connection to an absent object is dropped, and a repeated one counts once.
    let scene = expect decode(pair, "C: \"OO\",20,0\nC: \"OO\",99,20\nC: \"OO\",20,98\nC: \"OO\",30,20\nC: \"OO\",30,20")
    Swag.require(scene.nodes.count == 2 and scene.nodes[0].children.count == 1)
}

#test
{
    // Every import limit holds.
    let text  = document(mesh(Square, Halves, ""), PlaceOne)
    let bytes = cast([..] const u8, text.toString())

    func isLimited(bytes: [..] const u8, options: ImportOptions)->bool
    {
        var error: Swag.Error
        discard catch Scene.decode(bytes, "scene.fbx", options: options) into error
        return error.value() is Errors.OverflowError
    }

    Swag.require(not isLimited(bytes, {}))
    Swag.require(isLimited(bytes, {maxInputBytes: 64}))
    Swag.require(isLimited(bytes, {maxVertices: 3}))
    Swag.require(isLimited(bytes, {maxIndices: 5}))
    Swag.require(isLimited(bytes, {maxNodes: 0}))

    // A long chain of models is refused rather than followed.
    var objects: String
    var links:   String
    for index in 1100
    {
        objects.append(Format.toString("Model: %, \"Model::M\", \"Null\" {\n}\n", index + 1))
        links.append(Format.toString("C: \"OO\",%,%\n", index + 1, index))
    }

    let chain = document(objects, links)
    Swag.require(isLimited(cast([..] const u8, chain.toString()), {}))
}

#test
{
    // Of the levels of detail of a group, the first one shows, unless the file shows or hides a level.
    // Lists the levels that show.
    func levels(display: string)->String
    {
        var objects = Format.toString("Model: 20, \"Model::Group\", \"LodGroup\" {\n}\nNodeAttribute: 30, \"NodeAttribute::Group\", \"LodGroup\" {\nProperties70: {\n%\n}\n}\n", display)
        var links   = String.from("C: \"OO\",20,0\nC: \"OO\",30,20\n")
        for id in 21_s64 to 23
        {
            objects.append(model(id, ""))
            links.append(Format.toString("C: \"OO\",%,20\n", id))
        }

        let scene = expect decode(objects, links)
        var result: #returntype
        for id in 21_s64 to 23
        {
            for node in scene.nodes where node.visible and node.name == Format.toString("M%", id)
            {
                result += Format.toString("%", id - 21)
            }
        }

        return result
    }

    Swag.require(levels("") == "0")
    let shown = levels("P: \"DisplayLevels|Level0\", \"enum\", \"\", \"\",2\nP: \"DisplayLevels|Level2\", \"enum\", \"\", \"\",1")
    Swag.require(shown == "12")
}

// Returns the normals of the three faces around the corner shared by a unit cube cut open, with
// the smoothing of `layer`. The faces look along -Z, -Y and -X.
func smoothed(layer: string)->Array!{Vector3}
{
    let objects   = mesh("0,0,0,1,0,0,1,1,0,0,1,0,1,0,1,0,0,1,0,1,1", "0,3,2,-2,0,1,4,-6,0,5,6,-4", layer)
    let scene     = expect decode(objects, PlaceOne)
    let primitive = ref scene.meshes[0].primitives[0]
    var result: #returntype
    for face in 3
    {
        // The first corner of each face is that of the cube, and each face makes two triangles.
        for corner in 6
        {
            let vertex = primitive.indices[face * 6 + corner]
            if primitive.positions[vertex] == Vector3{}
            {
                result.add(primitive.normals.isEmpty() ? Vector3{} : primitive.normals[vertex])
                break
            }
        }
    }

    Swag.require(result.count == 3)
    return result
}

#test
{
    const Groups = "LayerElementSmoothing: 0 {\nMappingInformationType: \"ByPolygon\"\nReferenceInformationType: \"Direct\"\nSmoothing: *3 {\na: %\n}\n}"

    // Without a common group the mesh stays flat or keeps sharp faces.
    Swag.require(smoothed("")[0].isZero() and smoothed(Format.toString(Groups, "0,0,0"))[0].isZero())
    let sharp = smoothed(Format.toString(Groups, "1,2,4"))
    Swag.require(near(sharp[0], {0, 0, -1}) and near(sharp[1], {0, -1, 0}) and near(sharp[2], {-1, 0, 0}))

    // Faces with a bit in common blend, and the third keeps its own normal.
    let half  = Math.sqrt(0.5_f32)
    let third = Math.sqrt(1.0_f32 / 3)
    let pair  = smoothed(Format.toString(Groups, "1,3,4"))
    Swag.require(near(pair[0], {0, -half, -half}) and
                 near(pair[1], {0, -half, -half}) and
                 near(pair[2], {-1, 0, 0}))

    // One face links the groups of two others, here with the high bit written as a negative number.
    let linked = smoothed(Format.toString(Groups, "1,-2147483647,-2147483648"))
    Swag.require(near(linked[0], {-third, -third, -third}) and near(linked[2], {-third, -third, -third}))
}

#test
{
    // An edge is named by the corner that starts it. The face around it blend, and others do not.
    const Edges = "Edges: *3 {\na: 3,0,8\n}\nLayerElementSmoothing: 0 {\nMappingInformationType: \"ByEdge\"\nReferenceInformationType: \"Direct\"\nSmoothing: *3 {\na: %\n}\n}"
    let half = Math.sqrt(0.5_f32)
    let pair = smoothed(Format.toString(Edges, "1,0,0"))
    Swag.require(near(pair[0], {0, -half, -half}) and
                 near(pair[1], {0, -half, -half}) and
                 near(pair[2], {-1, 0, 0}))

    var bad = String.from(Format.toString(Edges, "1,0,0"))
    bad.replace("a: 3,0,8", "a: 99,0,8")
    requireError(try decode(mesh("0,0,0,1,0,0,0,1,0", "0,1,-3", bad), PlaceOne), Errors.InvalidFormatError)
}

#test
{
    // A normal map reads the tangents of the file, whose binormals tell its side. Without a map
    // they are left out.
    func layer(name, values: string)->String
        => Format.toString("LayerElement%: 0 {\nMappingInformationType: \"ByVertice\"\nReferenceInformationType: \"Direct\"\n%s: *9 {\na: %\n}\n}\n", name, name, values)

    var layers = layer("Normal", "0,0,1,0,0,1,0,0,1")
    layers.append(layer("Tangent", "0,2,0,0,2,0,0,2,0"))
    layers.append(layer("Binormal", "1,0,0,1,0,0,-1,0,0"))
    layers.append("LayerElementUV: 0 {\nMappingInformationType: \"ByVertice\"\nReferenceInformationType: \"Direct\"\nUV: *6 {\na: 0,0,1,0,0,1\n}\n}\n")
    let image   = Pixel.Image.create(1, 1, .RGBA8, [128_u8, 128, 255, 255])
    let encoded = expect image.encode(".png")
    var objects = mesh("0,0,0,1,0,0,0,1,0", "0,1,-3", layers)
    objects.append("Material: 40, \"Material::M\", \"\" {\n}\nTexture: 50, \"Texture::T\", \"\" {\n}\n")
    objects.append(Format.toString("Video: 51, \"Video::V\", \"Clip\" {\nContent: , \"%\"\n}\n", Base64.encode(encoded.toArray().toSlice())))
    var links = String.from(PlaceOne)
    links.append("\nC: \"OO\",40,20\n")
    let plain = expect decode(objects, links)
    Swag.require(plain.meshes[0].primitives[0].tangents.isEmpty())

    links.append("C: \"OP\",50,40,\"NormalMap\"\nC: \"OO\",51,50\n")
    let mapped   = expect decode(objects, links)
    let tangents = mapped.meshes[0].primitives[0].tangents
    Swag.require(tangents.count == 3 and
                 tangents[0] == Vector4{0, 1, 0, -1} and
                 tangents[2] == Vector4{0, 1, 0, 1})
}

// Line geometry becomes the lines of the mesh of its model, with the material of the model.
#test
{
    const Line = """
                 Geometry: 10, "Geometry::Path", "Line" {
                     Points: *15 {
                         a: 0,0,0,1,0,0,1,1,0,2,0,0,3,0,0
                     }
                     PointsIndex: *5 {
                         a: 0,1,-3,3,-5
                     }
                 }
                 Material: 20, "Material::Red", "" {
                 }

                 """
    let scene = expect decode(Format.toString("%\n%", Line, model(1, "")), "C: \"OO\",1,0\nC: \"OO\",10,1\nC: \"OO\",20,1")
    Swag.require(scene.skippedPrimitives == 0 and scene.meshes.count == 1 and scene.meshes[0].primitives.isEmpty())
    let marks = ref scene.meshes[0].marks[0]
    Swag.require(marks.kind == .Lines and marks.indices.toSlice() == [0_u32, 1, 1, 2, 3, 4])
    Swag.require(marks.positions[2] == Vector3{1, 1, 0} and scene.materials[marks.material].name == "Red")
}

// Comments can sit between the numbers of an array, and names can be quoted, as MotionBuilder writes
// those of its settings.
#test
{
    const Objects = """Geometry: 10, "Geometry::G", "Mesh" {
                           Vertices: *9 {
                               a: 0,0,0, ; the origin }
                               1,0,0 ;0,1
                               ;5,6
                               ,0,1,0
                           }
                           PolygonVertexIndex: *3 {
                               a: 0,1,-3 ; one face
                           }
                       }
                       Model: 20, "Model::M", "Mesh" {
                       }
                       "Transport Tool Settings":  {
                           "Take 001":  {
                           }
                       }
                       """
    let scene = expect decode(Objects, PlaceOne)
    Swag.require(scene.triangleCount() == 1 and scene.meshes[0].primitives[0].positions[1].x == 1)
}
