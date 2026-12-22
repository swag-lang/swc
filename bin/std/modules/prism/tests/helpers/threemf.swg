#global internal

using Core

// Builds the ZIP packages the 3MF importer tests read, so that no fixture hides their bytes.
struct TestPackage
{
    bytes:     Array!{u8}
    directory: Array!{u8}
    count:     u16
    isZip64:   bool     // Whether sizes and offsets are written in ZIP64 fields.
}

private func addU16(bytes: *Array!{u8}, value: u16)
{
    bytes.add(cast(u8, value & 0xFF))
    bytes.add(cast(u8, value >> 8))
}

private func addU32(bytes: *Array!{u8}, value: u32)
{
    addU16(bytes, cast(u16, value & 0xFFFF))
    addU16(bytes, cast(u16, value >> 16))
}

private func addU64(bytes: *Array!{u8}, value: u64)
{
    addU32(bytes, cast(u32, value & 0xFFFFFFFF))
    addU32(bytes, cast(u32, value >> 32))
}

impl TestPackage
{
    // Adds the part `name`. `declaredSize` and `flags` replace the true ones in malformed packages.
    mtd addPart(name: string, content: [..] const u8, deflate: bool = false, declaredSize: u32 = Swag.U32.Max, flags: u16 = 0)
    {
        var packed: Array!{u8}
        if deflate
        {
            var encoder: Compress.Deflate
            encoder.init(.Default, flags: .Zero)
            expect encoder.compress(ref packed, content)
        }
        else
        {
            packed.add(content)
        }

        let method = deflate ? 8_u16 : 0_u16
        let size   = declaredSize == Swag.U32.Max ? cast(u32, content.count) : declaredSize
        let crc    = Hash.Crc32.compute(content)
        let offset = .bytes.count

        addU32(ref .bytes, 0x04034B50)
        .addCommonFields(ref .bytes, flags, method, crc, cast(u32, packed.count), size, name)
        addU16(ref .bytes, 0)
        .bytes.add(cast([..] const u8, name))
        .bytes.add(packed.toSlice())

        addU32(ref .directory, 0x02014B50)
        addU16(ref .directory, 20)
        .addCommonFields(ref .directory, flags, method, crc, .isZip64 ? Swag.U32.Max : cast(u32, packed.count), .isZip64 ? Swag.U32.Max : size, name)
        addU16(ref .directory, .isZip64 ? 28 : 0)
        for 5
        {
            addU16(ref .directory, 0)
        }

        addU32(ref .directory, .isZip64 ? Swag.U32.Max : cast(u32, offset))
        .directory.add(cast([..] const u8, name))
        if .isZip64
        {
            addU16(ref .directory, 1)
            addU16(ref .directory, 24)
            addU64(ref .directory, size)
            addU64(ref .directory, packed.count)
            addU64(ref .directory, offset)
        }

        .count += 1
    }

    // Closes the package with its directory, and returns its bytes.
    mtd finish()->Array!{u8}
    {
        let offset = .bytes.count
        .bytes.add(.directory.toSlice())
        if .isZip64
        {
            let record = .bytes.count
            addU32(ref .bytes, 0x06064B50)
            addU64(ref .bytes, 44)
            addU32(ref .bytes, 45)
            addU64(ref .bytes, 0)
            addU64(ref .bytes, .count)
            addU64(ref .bytes, .count)
            addU64(ref .bytes, .directory.count)
            addU64(ref .bytes, offset)
            addU32(ref .bytes, 0x07064B50)
            addU32(ref .bytes, 0)
            addU64(ref .bytes, record)
            addU32(ref .bytes, 1)
        }

        addU32(ref .bytes, 0x06054B50)
        addU32(ref .bytes, 0)
        addU16(ref .bytes, .count)
        addU16(ref .bytes, .count)
        addU32(ref .bytes, .isZip64 ? Swag.U32.Max : cast(u32, .directory.count))
        addU32(ref .bytes, .isZip64 ? Swag.U32.Max : cast(u32, offset))
        addU16(ref .bytes, 0)
        return #move .bytes
    }

    private mtd addCommonFields(bytes: *Array!{u8}, flags, method: u16, crc, packedSize, size: u32, name: string)
    {
        addU16(bytes, 20)
        addU16(bytes, flags)
        addU16(bytes, method)
        addU32(bytes, 0)
        addU32(bytes, crc)
        addU32(bytes, packedSize)
        addU32(bytes, size)
        addU16(bytes, cast(u16, name.count))
    }
}

// The relationships of a package whose root model is not at the usual place.
const TestRelationships3mf = """<?xml version="1.0" encoding="UTF-8"?>
                                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                                  <Relationship Target="/Metadata/thumbnail.png" Id="rel0" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail"/>
                                  <Relationship Target="/3D/main.model" Id="rel1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
                                </Relationships>"""

// Returns a model part. `attributes` are added to its root element.
func modelPart3mf(attributes, resources, build: string)->String
{
    return Format.toString("""<?xml version="1.0" encoding="UTF-8"?>
                              <model xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02" xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06" %>
                                <metadata name="Title">A &amp; B <![CDATA[ </model> ]]></metadata>
                                <!-- <object id="1"/> -->
                                <resources>%</resources>
                                <build>%</build>
                              </model>""", attributes, resources, build)
}

// Returns a package that holds `model` as its root model.
func package3mf(model: string, deflate: bool = false)->Array!{u8}
{
    var package: TestPackage
    package.addPart("_rels/.rels", TestRelationships3mf, deflate)
    package.addPart("3D/main.model", model, deflate)
    return package.finish()
}

// A right triangle with legs of `10` units along X and Y, facing Z.
const TriangleMesh3mf = """<mesh><vertices>
                             <vertex x="0" y="0" z="0"/><vertex x="1e1" y="0" z="0"/><vertex x="0" y="+10" z=".0"/>
                           </vertices><triangles><triangle v1="0" v2="1" v3="2"/></triangles></mesh>"""

// The same triangle, whose corners read three properties of the group 9.
const ColoredMesh3mf = """<mesh><vertices>
                            <vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="10" z="0"/>
                          </vertices><triangles><triangle v1="0" v2="1" v3="2" pid="9" p1="0" p2="1" p3="2"/></triangles></mesh>"""

// Imports `model` as the root of a package.
func load3mf(model: string, options: ImportOptions = {})->Scene fail
    => try Scene.decode(package3mf(model).toSlice(), "part.3mf", options: options)
