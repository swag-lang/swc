#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Core.Errors, Gui, Viewers.Model.Unreal

#test
{
    const Fbx = """
        FBXHeaderExtension: {
            FBXVersion: 7400
        }
        GlobalSettings: {
            Properties70: {
                P: "UnitScaleFactor", "double", "Number", "", 100
            }
        }
        Objects: {
            Geometry: 10, "Geometry::Triangle", "Mesh" {
                Vertices: *9 { a: 0,0,0, 2,0,0, 0,3,0 }
                PolygonVertexIndex: *3 { a: 0,1,-3 }
            }
            Model: 20, "Model::Triangle", "Mesh" {
                Properties70: {
                    P: "Lcl Translation", "Lcl Translation", "", "A", 5,0,0
                    P: "Lcl Scaling", "Lcl Scaling", "", "A", -1,1,1
                }
            }
        }
        Connections: {
            C: "OO",10,20
            C: "OO",20,0
        }

        """

    let path = Testing.tempFilePath("scope-unreal-source-", ".fbx")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Fbx)
    let data = expect File.readAllBytes(path)
    let md5  = Hash.Md5.toString(Hash.Md5.compute(data.toSlice()))
    let json = Format.toString(#raw """[{"RelativeFilename":"../../original/%","Timestamp":"0","FileMD5":"%"}]""",
                               Path.fileName(path) orelse "", md5)

    var package = Package{version: 1008, path: Path.combine(Path.directoryName(path) orelse ".", "Triangle.uasset")}
    for name in ["None", "AssetImportData", "ObjectProperty", "Triangle", "InterchangeAssetImportData"]
    {
        package.names.add(String.from(name))
    }

    for word in [1_u32, 0, 2, 0, 4, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(2_u32)
    package.data.addLittleEndian(0_u64)
    let offset = package.data.count
    package.data.addLittleEndian(cast(u32, json.count + 1))
    package.data.add(cast([..] const u8, json.toString()))
    package.data.add(0)
    package.imports.add({outer: 0, nameIndex: 4})
    package.exports.add({nameIndex: 3, size: offset})
    package.exports.add({classIndex: -1, outer: 1, nameIndex: 4, offset: offset, size: package.data.count - offset})

    let imported  = expect readMesh(ref package, 0)
    let primitive = ref imported.mesh.primitives[0]
    let bounds    = primitive.bounds()
    Swag.require(imported.geometry == .OriginalFbx and primitive.triangleCount() == 1)
    Swag.require(bounds.min.distanceTo({3, 0, 0}) < 1e-5)
    Swag.require(bounds.max.distanceTo({5, 3, 0}) < 1e-5)

    let a = primitive.positions[primitive.indices[0]]
    let b = primitive.positions[primitive.indices[1]]
    let c = primitive.positions[primitive.indices[2]]
    Swag.require((b - a).cross(c - a).z > 0)

    // An editable source that has changed since import must not replace the authored mesh.
    discard expect File.writeAllText(path, Format.toString("%\n", Fbx))
    discard catch readMesh(ref package, 0) as error
    {
        Swag.require(error is UnsupportedFormatError)
        Swag.require(Utf8.contains(Errors.message(error), "no local editor mesh description"))
        return
    }

    Swag.require(false)
}
