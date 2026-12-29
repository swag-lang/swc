//! Format: Draco compressed meshes, bitstream version 2.2, as `KHR_draco_mesh_compression` stores them.
//! Supported: Triangle meshes with sequential or edgebreaker connectivity (standard and valence
//! traversals) and every attribute coding and prediction a version 2.2 encoder writes.
//! Not supported: Point clouds, bitstreams other than version 2.2, and the predictive traversal and
//! floating-point texture coordinate prediction that only older encoders write.
//! Role: This file reads the header of a Draco mesh and returns its triangles and attributes.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco decoder, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global public
#global namespace Draco

using Core, Core.Errors

// What an attribute holds, as the encoder named it.
enum AttributeType: u8
{
    Position
    Normal
    Color
    TexCoord
    Generic
}

// The type of each component of an attribute's decoded values.
enum DataType: u8
{
    Invalid
    S8
    U8
    S16
    U16
    S32
    U32
    S64
    U64
    F32
    F64
    Bool
}

// One decoded attribute: one element of `componentCount` components per point.
//
// Quantized attributes and normals decode to [[Prism.Draco.DataType.F32]]; integer attributes keep
// the type the encoder declared, and generic ones their raw bytes.
struct Attribute
{
    uniqueId:       u32     // Identifier of the attribute, which glTF uses to name it.
    type:           AttributeType
    dataType:       DataType
    componentCount: u32
    normalized:     bool           // Integer values stand for the range 0 to 1, or -1 to 1 when signed.
    data:           Array!{u8}     // `pointCount` elements, little-endian, tightly packed.
}

impl Attribute
{
    // Bytes of one element.
    mtd const elementSize()->u64 => cast(u64, DataTypeSizes[cast(u8, .dataType)]) * .componentCount
}

// A decoded mesh: triangles over points, and the attributes of each point.
struct Mesh
{
    pointCount: u32
    indices:    Array!{u32}     // Three point indices per triangle.
    attributes: Array!{Attribute}
}

impl Mesh
{
    // Returns the attribute whose unique identifier is `uniqueId`, or null.
    mtd const findAttribute(uniqueId: u32)->maybe *const Attribute
    {
        for attribute in .attributes where attribute.uniqueId == uniqueId
        {
            return attribute
        }

        return null
    }
}

// Limits a decode checks before it allocates, so that a small corrupt stream cannot claim a huge mesh.
struct Limits
{
    maxFaces:  u32 = 1 << 24
    maxPoints: u32 = 1 << 24
    maxBytes:  u64 = 1 << 31     // Bytes of decoded values, across every attribute.
}

// Decodes a Draco mesh.
//
// Fails with [[Core.Errors.InvalidFormatError]] when `source` is malformed, with
// [[Core.Errors.UnsupportedFormatError]] for a point cloud or another bitstream version, and with
// [[Core.Errors.OverflowError]] when the mesh exceeds `limits`. Nothing is read outside `source`.
//
// ```swag
// let mesh      = try Prism.Draco.decode(bytes)
// let positions = mesh.findAttribute(0)
// ```
func decode(source: [..] const u8, limits: Limits = {})->Mesh fail
{
    var decoder: Decoder
    decoder.reader.source = source
    decoder.limits        = limits
    try decoder.decodeHeader()
    if decoder.isEdgebreaker
    {
        try decoder.decodeEdgebreakerConnectivity()
    }
    else
    {
        try decoder.decodeSequentialConnectivity()
    }

    try decoder.decodeAttributes()
    return try decoder.toMesh()
}

// The `KHR_draco_mesh_compression` decoder of the glTF importer.
//
// It converts each attribute to the component type its accessor declares; integer values become
// floats in 0 to 1 (or -1 to 1) when the attribute is normalized.
struct GltfDecoder {}

impl Gltf.IPrimitiveDecoder for GltfDecoder
{
    mtd impl extension()->string => "KHR_draco_mesh_compression"

    mtd impl decodePrimitive(source: [..] const u8, requests: [..] const Gltf.AttributeRequest)->Gltf.DecodedPrimitive fail
        => try decodeRequests(source, requests, {})
}

// Decodes `source` within `limits` into the indices and the attributes of `requests`.
internal func decodeRequests(source: [..] const u8, requests: [..] const Gltf.AttributeRequest, limits: Limits)->Gltf.DecodedPrimitive fail
{
    var mesh = try decode(source, limits)
    var result: Gltf.DecodedPrimitive
    for request in requests
    {
        let attribute = mesh.findAttribute(request.id)
        if attribute == null
        {
            fail InvalidFormatError{"Draco mesh has no attribute with the requested identifier"}
        }

        if attribute.componentCount != request.components or request.count != mesh.pointCount
        {
            fail InvalidFormatError{"Draco attribute does not match its accessor"}
        }

        result.attributes.add(try convertAttribute(deref attribute, request.componentType))
    }

    result.indices = #move mesh.indices
    return result
}

// Returns component `index` of an attribute as a float, normalized if the attribute is.
private func readComponent(attribute: Attribute, index: u64)->f64
{
    let data  = unwrap attribute.data.buffer
    var value: f64
    var scale = 1.0
    switch attribute.dataType
    {
    case .S8:
        value = cast(f64, cast #bit (s8, data[index]))
        scale = 127

    case .U8, .Bool:
        value = cast(f64, data[index])
        scale = 255

    case .S16:
        value = cast(f64, deref cast(*const s16, data + index * 2))
        scale = 32767

    case .U16:
        value = cast(f64, deref cast(*const u16, data + index * 2))
        scale = 65535

    case .S32:
        value = cast(f64, deref cast(*const s32, data + index * 4))
        scale = 2147483647

    case .U32:
        value = cast(f64, deref cast(*const u32, data + index * 4))
        scale = 4294967295

    case .S64:
        value = cast(f64, deref cast(*const s64, data + index * 8))

    case .U64:
        value = cast(f64, deref cast(*const u64, data + index * 8))

    case .F32:
        return cast(f64, deref cast(*const f32, data + index * 4))

    case .F64:
        return deref cast(*const f64, data + index * 8)

    case .Invalid:
        break
    }

    return attribute.normalized ? Math.max(value / scale, -1.0) : value
}

// Converts an attribute to the glTF component type `componentType`, tightly packed.
private func convertAttribute(attribute: Attribute, componentType: u32)->Array!{u8} fail
{
    let count = cast(u64, attribute.componentCount) * (attribute.data.count / Math.max(attribute.elementSize(), 1))
    var size: u64
    switch componentType
    {
    case 5120, 5121: size = 1
    case 5122, 5123: size = 2
    case 5125, 5126: size = 4
    default:         fail InvalidFormatError{"Draco attribute has an unknown glTF component type"}
    }

    var result: Array!{u8}
    result.resize(count * size)
    let target = unwrap result.buffer
    for index in count
    {
        let value = readComponent(attribute, index)
        switch componentType
        {
        case 5126: deref cast(*f32, target + index * 4) = cast(f32, value)
        case 5120: target[index] = cast #bit (u8, cast(s8, Math.clamp(attribute.normalized ? Math.round(value * 127) : value, -128.0, 127.0)))
        case 5121: target[index] = cast(u8, Math.clamp(attribute.normalized ? Math.round(value * 255) : value, 0.0, 255.0))
        case 5122: deref cast(*s16, target + index * 2) = cast(s16, Math.clamp(attribute.normalized ? Math.round(value * 32767) : value, -32768.0, 32767.0))
        case 5123: deref cast(*u16, target + index * 2) = cast(u16, Math.clamp(attribute.normalized ? Math.round(value * 65535) : value, 0.0, 65535.0))
        case 5125: deref cast(*u32, target + index * 4) = cast(u32, Math.clamp(value, 0.0, 4294967295.0))
        }
    }

    return result
}
