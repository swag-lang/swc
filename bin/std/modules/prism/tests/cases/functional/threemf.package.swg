#global private

using Core

func tinyModel()->String
    => modelPart3mf("", Format.toString("<object id=\"1\">%</object>", TriangleMesh3mf), "<item objectid=\"1\"/>")

func isInvalid(bytes: [..] const u8, options: ImportOptions = {})->bool
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "part.3mf", options: options) into error
    return error.value() is Errors.InvalidFormatError
}

func isLimited(model: string, options: ImportOptions)->bool
{
    var error: Swag.Error
    discard catch load3mf(model, options) into error
    return error.value() is Errors.OverflowError
}

// ZIP64 packages open, and so do those with a comment after their directory.
#test
{
    for deflate in [false, true]
    {
        var package = TestPackage{isZip64: true}
        package.addPart("_rels/.rels", TestRelationships3mf, deflate)
        package.addPart("3D/main.model", tinyModel(), deflate)
        Swag.require((expect Scene.decode(package.finish().toSlice(), "part.3mf")).triangleCount() == 1)
    }

    var commented = package3mf(tinyModel())
    commented[commented.count - 2] = 3
    commented.add(cast([..] const u8, "PK!"))
    Swag.require((expect Scene.decode(commented.toSlice(), "part.3mf")).triangleCount() == 1)
}

// A ZIP file is only taken for a 3MF package by its extension, and must then hold a model.
#test
{
    let bytes = package3mf(tinyModel())
    var error: Swag.Error
    discard catch Scene.decode(bytes.toSlice(), "part.zip") into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)

    var plain: TestPackage
    plain.addPart("readme.txt", "hello")
    Swag.require(isInvalid(plain.finish().toSlice()))
    Swag.require(isInvalid(""))
    Swag.require(isInvalid("PK"))

    let relationships = String.from(TestRelationships3mf)
    var external      = relationships
    external.replace("Id=\"rel1\"", "TargetMode=\"External\"")
    var package: TestPackage
    package.addPart("_rels/.rels", external)
    package.addPart("3D/main.model", tinyModel())
    Swag.require(isInvalid(package.finish().toSlice()))
}

// Parts that lie about their size, checksum or name, or appear twice, are refused.
#test
{
    for deflate in [false, true]
    {
        for size in [10_u32, 100_000, 0xFFFFFF]
        {
            var package: TestPackage
            package.addPart("_rels/.rels", TestRelationships3mf)
            package.addPart("3D/main.model", tinyModel(), deflate, declaredSize: size)
            Swag.require(isInvalid(package.finish().toSlice()))
        }
    }

    // The first letter of the model, then of its name in the local header.
    let model = tinyModel()
    for text in ["<model", "3D/main.model"]
    {
        var bytes = package3mf(model)
        let at    = Utf8.indexOf(bytes.toSlice(), text, TestRelationships3mf.count + 40)
        Swag.require(at != Swag.U64.Max)
        bytes[at + 1] = 'n'
        Swag.require(isInvalid(bytes.toSlice()))
    }

    var twice: TestPackage
    twice.addPart("_rels/.rels", TestRelationships3mf)
    twice.addPart("3D/main.model", model)
    twice.addPart("3d/MAIN.model", model)
    Swag.require(isInvalid(twice.finish().toSlice()))

    var encrypted: TestPackage
    encrypted.addPart("_rels/.rels", TestRelationships3mf, flags: 1)
    var error: Swag.Error
    discard catch Scene.decode(encrypted.finish().toSlice(), "part.3mf") into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Whatever byte is damaged, or wherever the package is cut, the import ends with a scene or a
// failure.
#test
{
    for deflate in [false, true]
    {
        let bytes = package3mf(tinyModel(), deflate)
        for index in bytes.count
        {
            discard catch Scene.decode(bytes.toSlice()[until index], "part.3mf")
            for mask in [0xFF_u8, 0x01]
            {
                var damaged = bytes
                damaged[index] ^= mask
                discard catch Scene.decode(damaged.toSlice(), "part.3mf")
            }
        }
    }
}

// Damaged XML with a valid checksum reaches the document reader, which must survive it too.
#test
{
    let model = tinyModel()
    let bytes: [10] u8 = [' ', '<', '>', '"', '&', '/', ':', '0', '-', 0]
    for index in model.toSlice().count
    {
        discard catch load3mf(model.toString()[until index])
        for value in bytes
        {
            var damaged = model
            damaged.toSlice()[index] = value
            discard catch load3mf(damaged)
        }
    }
}

// Malformed or unsupported documents.
#test
{
    let mesh = TriangleMesh3mf
    let item = "<item objectid=\"1\"/>"
    let good = Format.toString("<object id=\"1\">%</object>", mesh)
    for resources in ["<object id=\"1\"></mesh></object>",
                      "<object id=\"1\"><mesh></object>",
                      "<object id=\"1\" id=\"1\"/>",
                      "<object id=1/>",
                      "<object id=\"1\"name=\"x\"/>",
                      "<object id=\"&undefined;\"/>",
                      "<object id=\"1\" name=\"&#0;\"/>",
                      "<object id=\"1\" name=\"&#xD800;\"/>",
                      "<object id=\"1\" name=\"&#99999999999999999999;\"/>",
                      "<object id=\"1\" name=\"<\"/>",
                      "<object id=\"0\"/>",
                      "<object id=\"-1\"/>",
                      "<object id=\"4294967297\"/>",
                      "<object id=\"1\" type=\"solid\"/>",
                      "<object name=\"none\"/>",
                      "<!-- open",
                      "<object id=\"1\"/>",
                      "<object id=\"1\"><components/></object>",
                      "<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\"/></vertices></mesh></object>",
                      "<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"nan\"/></vertices></mesh></object>",
                      "<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"1e99\"/></vertices></mesh></object>",
                      "<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"1 2\"/></vertices></mesh></object>",
                      "<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"1\"/></vertices><triangles><triangle v1=\"0\" v2=\"0\" v3=\"1\"/></triangles></mesh></object>"]
    {
        Swag.require(isInvalid(package3mf(modelPart3mf("", resources, item)).toSlice()), resources)
    }

    for build in ["", "<item/>", "<item objectid=\"2\"/>", "<item objectid=\"1\" transform=\"1 0 0\"/>",
                  "<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 0 0 0 1\"/>",
                  "<item objectid=\"1\" p:path=\"/3D/missing.model\"/>"]
    {
        Swag.require(isInvalid(package3mf(modelPart3mf("", good, build)).toSlice()), build)
    }

    // A document type could define entities that expand without bound: none is accepted.
    var error: Swag.Error
    discard catch load3mf(Format.toString("<!DOCTYPE model [<!ENTITY a \"b\">]>%", tinyModel())) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    discard catch load3mf(Format.toString("%<model/>", tinyModel())) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Components that contain themselves fail, and those that multiply stop at the node limit.
#test
{
    let cycle = "<object id=\"1\"><components><component objectid=\"2\"/></components></object><object id=\"2\"><components><component objectid=\"1\"/></components></object>"
    Swag.require(isInvalid(package3mf(modelPart3mf("", cycle, "<item objectid=\"1\"/>")).toSlice()))

    var doubling = Format.toString("<object id=\"1\">%</object>", TriangleMesh3mf)
    var chain    = doubling
    for id in 2 until 202_u32
    {
        if id < 42
        {
            doubling += Format.toString("<object id=\"%\"><components><component objectid=\"%\"/><component objectid=\"%\"/></components></object>", id, id - 1, id - 1).toString()
        }

        chain += Format.toString("<object id=\"%\"><components><component objectid=\"%\"/></components></object>", id, id - 1).toString()
    }

    Swag.require(isLimited(modelPart3mf("", doubling, "<item objectid=\"41\"/>"), {}))
    Swag.require(isLimited(modelPart3mf("", chain, "<item objectid=\"201\"/>"), {}))
    Swag.require((expect load3mf(modelPart3mf("", doubling, "<item objectid=\"11\"/>"))).triangleCount() == 1024)
}

// Every limit of the options that the format can reach is enforced at its exact value.
#test
{
    let model = tinyModel()
    Swag.require((expect load3mf(model, {maxNodes: 2, maxVertices: 3, maxIndices: 3})).triangleCount() == 1)
    Swag.require(isLimited(model, {maxNodes: 1}))
    Swag.require(isLimited(model, {maxNodes: 0}))
    Swag.require(isLimited(model, {maxVertices: 2}))
    Swag.require(isLimited(model, {maxIndices: 2}))

    // The input limit covers the package and what it unpacks to.
    let packed = package3mf(model, deflate: true)
    let needed = packed.count + TestRelationships3mf.count + model.toSlice().count
    for bytes in [packed.count - 1, packed.count, needed - 1]
    {
        var error: Swag.Error
        discard catch Scene.decode(packed.toSlice(), "part.3mf", options: {maxInputBytes: bytes}) into error
        Swag.require(error.value() is Errors.OverflowError)
    }

    Swag.require((expect Scene.decode(packed.toSlice(), "part.3mf", options: {maxInputBytes: needed})).triangleCount() == 1)
}

// Deeply nested elements and piles of attributes stop at the limits of the document reader.
#test
{
    var nested: String
    for 300
    {
        nested += "<x>"
    }

    var attributes: String
    for index in 300
    {
        attributes += Format.toString(" a%=\"\"", index).toString()
    }

    Swag.require(isLimited(modelPart3mf("", nested, ""), {}))
    Swag.require(isLimited(modelPart3mf(attributes, "", ""), {}))
}
