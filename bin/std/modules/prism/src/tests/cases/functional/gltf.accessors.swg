#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Appends `value` to `bytes`, least significant byte first.
func appendU16(bytes: *Array!{u8}, value: u16)
{
    bytes.add(Math.byteAt(value, 0))
    bytes.add(Math.byteAt(value, 1))
}

// Appends `value` to `bytes` as a little-endian IEEE float.
func appendF32(bytes: *Array!{u8}, value: f32)
{
    let word = cast #bit(u32, value)
    for index in 4
    {
        bytes.add(Math.byteAt(word, index))
    }
}

// Returns the 160 bytes the accessors of `AccessorDocument` read:
//
// | Bytes | Content |
// | --- | --- |
// | 0 to 36 | Positions `(0, 0, 0)`, `(1, 0, 0)` and `(0, 1, 0)` as float VEC3 |
// | 36 to 72 | Three normals `(0, 0, 1)` as float VEC3 |
// | 72 to 80 | Texture coordinates `(0, 0)`, `(1, 0)` and `(0, 1)` as normalized u8 VEC2, padded |
// | 80 to 92 | The same coordinates as normalized u16 VEC2 |
// | 92 to 100 | Indices 0, 1, 2 as u16, padded |
// | 100 to 104 | Indices 2, 1, 0 as u8, padded |
// | 104 to 112 | Indices 0, 1, 5 as u16, padded |
// | 112 to 160 | The positions again, interleaved with one float of padding |
func accessorBuffer()->Array!{u8}
{
    var result:  #returntype
    let corners: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    for corner in corners
    {
        appendF32(ref result, corner.x)
        appendF32(ref result, corner.y)
        appendF32(ref result, corner.z)
    }

    for 3
    {
        appendF32(ref result, 0)
        appendF32(ref result, 0)
        appendF32(ref result, 1)
    }

    let bytes: [8] u8 = [0, 0, 255, 0, 0, 255, 0, 0]
    result.add(bytes)
    let shorts: [24] u16 = [0, 0, 65535, 0, 0, 65535, 0, 1, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    for value in shorts[until 10]
    {
        appendU16(ref result, value)
    }

    let reversed: [4] u8 = [2, 1, 0, 0]
    result.add(reversed)
    let outside: [4] u16 = [0, 1, 5, 0]
    for value in outside
    {
        appendU16(ref result, value)
    }

    for corner in corners
    {
        appendF32(ref result, corner.x)
        appendF32(ref result, corner.y)
        appendF32(ref result, corner.z)
        appendF32(ref result, 9)
    }

    Swag.require(result.count == 160)
    return result
}

// One mesh of one primitive, `PRIMITIVE`, over accessors of varying validity on `accessorBuffer`.
const AccessorDocument = #raw """{"asset": {"version": "2.0"},
"buffers": [{"uri": "data:application/octet-stream;base64,BUFFER", "byteLength": 160}],
"bufferViews": [{"buffer": 0, "byteLength": 160},
                {"buffer": 0, "byteOffset": 112, "byteLength": 48, "byteStride": 16},
                {"buffer": 0, "byteLength": 48, "byteStride": 12}],
"accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
              {"bufferView": 0, "byteOffset": 36, "componentType": 5126, "count": 3, "type": "VEC3"},
              {"bufferView": 0, "byteOffset": 72, "componentType": 5121, "normalized": true, "count": 3, "type": "VEC2"},
              {"bufferView": 0, "byteOffset": 80, "componentType": 5123, "normalized": true, "count": 3, "type": "VEC2"},
              {"bufferView": 0, "byteOffset": 92, "componentType": 5123, "count": 3, "type": "SCALAR"},
              {"bufferView": 0, "byteOffset": 100, "componentType": 5121, "count": 3, "type": "SCALAR"},
              {"bufferView": 0, "byteOffset": 104, "componentType": 5123, "count": 3, "type": "SCALAR"},
              {"bufferView": 1, "componentType": 5126, "count": 3, "type": "VEC3"},
              {"bufferView": 0, "componentType": 5126, "count": 2, "type": "VEC3"},
              {"bufferView": 0, "byteOffset": 80, "componentType": 5123, "count": 3, "type": "VEC2"},
              {"bufferView": 0, "componentType": 5126, "count": 3, "type": "SCALAR"},
              {"bufferView": 0, "byteOffset": 92, "componentType": 5123, "count": 2, "type": "SCALAR"},
              {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC5"},
              {"bufferView": 0, "componentType": 5124, "count": 3, "type": "VEC3"},
              {"componentType": 5126, "count": 3, "type": "VEC3"},
              {"bufferView": 9, "componentType": 5126, "count": 3, "type": "VEC3"},
              {"bufferView": 2, "componentType": 5126, "count": 1, "type": "VEC4"},
              {"bufferView": 0, "componentType": 5121, "count": 3, "type": "VEC3"},
              {"bufferView": 0, "componentType": 5126, "count": 2, "type": "VEC2"},
              {"bufferView": 0, "componentType": 5126, "count": 2, "type": "VEC4"},
              {"bufferView": 0, "componentType": 5126, "count": 0, "type": "VEC3"},
              {"bufferView": 1, "componentType": 5126, "count": 3, "type": "VEC4"},
              {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC4"},
              {"bufferView": 0, "byteOffset": 92, "componentType": 5125, "count": 3, "type": "SCALAR"}],
"meshes": [{"primitives": [PRIMITIVE]}],
"nodes": [{"mesh": 0}]}"""

// Returns the accessor document whose only primitive is the JSON object `primitive`.
func primitiveDocument(primitive: string)->String
{
    var result: String = AccessorDocument
    result.replace("PRIMITIVE", primitive)
    result.replace("BUFFER", Base64.encode(accessorBuffer().toSlice()))
    return result
}

// Returns the only primitive that `primitive` imports to.
func importedPrimitive(primitive: string)->Primitive
{
    var scene = expect Scene.decode(primitiveDocument(primitive), "")
    Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives.count == 1)
    return #move scene.meshes[0].primitives[0]
}

// Every attribute reads its own accessor, and integer texture coordinates are normalized.
#test
{
    let primitive = importedPrimitive(#raw """{"attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}, "indices": 4}""")
    requireVector(primitive.positions[1], {1, 0, 0})
    requireVector(primitive.normals[2], {0, 0, 1})
    Swag.require(primitive.texCoords()[1].isEqualEpsilon({1, 0}, Tolerance))
    Swag.require(primitive.texCoords()[2].isEqualEpsilon({0, 1}, Tolerance))
    Swag.require(primitive.indices.count == 3 and primitive.indices[1] == 1 and primitive.indices[2] == 2)
    Swag.require(primitive.tangents.isEmpty())

    let wide = importedPrimitive(#raw """{"attributes": {"POSITION": 0, "TEXCOORD_0": 3}, "indices": 5}""")
    Swag.require(wide.texCoords()[1].isEqualEpsilon({1, 0}, Tolerance))
    Swag.require(wide.texCoords()[2].isEqualEpsilon({0, 1}, Tolerance))
    Swag.require(wide.indices[0] == 2 and wide.indices[2] == 0)
}

// A byte stride steps over interleaved data, and an accessor without elements adds no primitive.
#test
{
    let interleaved = importedPrimitive(#raw """{"attributes": {"POSITION": 7}}""")
    requireVector(interleaved.positions[0], {0, 0, 0})
    requireVector(interleaved.positions[2], {0, 1, 0})

    let scene = expect Scene.decode(primitiveDocument(#raw """{"attributes": {"POSITION": 20}}"""), "")
    Swag.require(scene.meshes.count == 1 and scene.meshes[0].primitives.isEmpty())
    Swag.require(scene.triangleCount() == 0)

    // An accessor without a buffer view holds zeros.
    let zeros = importedPrimitive(#raw """{"attributes": {"POSITION": 14}}""")
    Swag.require(zeros.positions.count == 3)
    requireVector(zeros.positions[2], {0, 0, 0})
}

// Float attributes are copied whole, packed or interleaved: a tangent keeps only the sign of W,
// a color its alpha.
#test
{
    let interleaved = importedPrimitive(#raw """{"attributes": {"POSITION": 0, "TANGENT": 21, "COLOR_0": 21}}""")
    Swag.require(interleaved.tangents.count == 3 and interleaved.colors.count == 3)
    Swag.require(interleaved.tangents[1].isEqualEpsilon({1, 0, 0, 1}, Tolerance))
    Swag.require(interleaved.colors[2].isEqualEpsilon({0, 1, 0, 9}, Tolerance))

    // The first three VEC3 positions and a normal, read four floats at a time.
    let packed = importedPrimitive(#raw """{"attributes": {"POSITION": 0, "COLOR_0": 22}}""")
    Swag.require(packed.colors.count == 3)
    for color in packed.colors
    {
        Swag.require(color.isEqualEpsilon({0, 0, 0, 1}, Tolerance))
    }
}

// Returns the failure of the accessor document whose only primitive is `primitive`.
func primitiveFailure(primitive: string)->String => decodeFailure(primitiveDocument(primitive))

// Each malformed accessor reports what it breaks.
#test
{
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 12}}""") == "glTF accessor 12 has the unknown type \"VEC5\"")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 13}}""") == "glTF accessor 13 has the unknown component type 5124")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 15}}""") == "glTF accessor 15 refers to missing buffer view 9")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 16}}""") ==
                 "glTF accessor 16 has elements larger than the byte stride of buffer view 2")
}

// Each attribute and the indices must have the type and the count of the positions.
#test
{
    Swag.require(primitiveFailure(#raw """{"attributes": {"NORMAL": 1}}""") == "glTF mesh 0 primitive 0 has no POSITION attribute")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 17}}""") == "glTF accessor 17 holds POSITION values that are not float VEC3")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0, "NORMAL": 18}}""") == "glTF accessor 18 holds NORMAL values that are not float VEC3")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0, "NORMAL": 8}}""") == "glTF mesh 0 primitive 0 has 2 NORMAL values for 3 positions")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0, "TANGENT": 19}}""") == "glTF mesh 0 primitive 0 has 2 TANGENT values for 3 positions")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0, "TEXCOORD_0": 8}}""") ==
                 "glTF accessor 8 holds TEXCOORD_0 values that are not float or normalized VEC2")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0, "TEXCOORD_0": 9}}""") ==
                 "glTF accessor 9 holds TEXCOORD_0 values that are not float or normalized VEC2")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0, "TEXCOORD_0": 18}}""") ==
                 "glTF mesh 0 primitive 0 has 2 TEXCOORD_0 values for 3 positions")
}

// Indices are unsigned integer scalars naming a vertex, three per triangle.
#test
{
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0}, "indices": 10}""") ==
                 "glTF accessor 10 holds indices that are not unsigned integer scalars")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0}, "indices": 11}""") ==
                 "glTF mesh 0 primitive 0 has 2 indices, which is not a whole number of triangles")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 8}}""") ==
                 "glTF mesh 0 primitive 0 has 2 indices, which is not a whole number of triangles")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0}, "indices": 6}""") ==
                 "glTF accessor 6 holds the index 5 beyond the 3 vertices of mesh 0 primitive 0")

    // Of the u32 indices 65536, 2 and 258, the first out of range is reported.
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0}, "indices": 23}""") ==
                 "glTF accessor 23 holds the index 65536 beyond the 3 vertices of mesh 0 primitive 0")
    Swag.require(primitiveFailure(#raw """{"attributes": {"POSITION": 0}, "material": 0}""") ==
                 "glTF mesh 0 primitive 0 refers to missing material 0")
}

// Returns the failure of the accessor document under `options`, which must be a limit failure.
func limitFailure(primitive: string, options: ImportOptions)->String
{
    var error: Swag.Error
    discard catch Scene.decode(primitiveDocument(primitive), "", null, options) into error
    Swag.require(error.value() is Errors.OverflowError)
    return Errors.message(error.value())
}

// Every limit of the import options stops the import with an overflow, the bytes of data URIs
// included.
#test
{
    const Primitive = #raw """{"attributes": {"POSITION": 0}, "indices": 4}"""
    let size = primitiveDocument(Primitive).count
    Swag.require(limitFailure(Primitive, {maxInputBytes: 10}) == "glTF input exceeds the limit of 10 bytes")
    Swag.require(limitFailure(Primitive, {maxInputBytes: size}) == Format.toString("glTF input exceeds the limit of % bytes", size))
    Swag.require(limitFailure(Primitive, {maxInputBytes: size + 100}) == Format.toString("glTF input exceeds the limit of % bytes", size + 100))
    Swag.require(limitFailure(Primitive, {maxVertices: 2}) == "glTF scene exceeds the limit of 2 vertices")
    Swag.require(limitFailure(Primitive, {maxIndices: 2}) == "glTF scene exceeds the limit of 2 indices")

    // Exactly at a limit is allowed.
    with var options: ImportOptions
    {
        .maxInputBytes = size + 160
        .maxVertices   = 3
        .maxIndices    = 3
        .maxNodes      = 1
    }

    let scene = expect Scene.decode(primitiveDocument(Primitive), "", null, options)
    Swag.require(scene.triangleCount() == 1)
}
