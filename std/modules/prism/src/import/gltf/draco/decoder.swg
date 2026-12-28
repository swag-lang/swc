//! Format: Draco compressed meshes, bitstream version 2.2.
//! Supported: The header and metadata of a mesh, and the layout of its decoded attributes per point.
//! Role: This file holds the state of one decode and turns it into a [[Prism.Draco.Mesh]].
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco decoder, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco

using Core, Core.Errors

// Public values of the stream's attribute types and data types.
const AttributeTypes: [5] AttributeType = [.Position, .Normal, .Color, .TexCoord, .Generic]
const DataTypes:      [12] DataType     = [.Invalid, .S8, .U8, .S16, .U16, .S32, .U32, .S64, .U64, .F32, .F64, .Bool]

// The state of one decode: the stream, the connectivity and the attributes.
struct Decoder
{
    reader:            Reader
    limits:            Limits
    reservedBytes:     u64
    isEdgebreaker:     bool
    isValence:         bool
    symbolBits:        BitReader
    startFaces:        RansBitDecoder
    seamDecoders:      Array!{RansBitDecoder}
    valences:          Array!{s64}
    contextSymbols:    [6] Array!{u32}
    contextCounters:   [6] s64
    lastSymbol:        u32
    activeContext:     s64 = -1
    table:             CornerTable
    faces:             Array!{u32}
    pointCount:        u32
    maxVertexCount:    u32
    isVertexHole:      Array!{bool}
    splits:            Array!{SplitEvent}
    splitCorners:      Array!{u32}
    attributeData:     Array!{AttributeData}
    positionEncoding:  EncodingData
    positionDecoderId: s32 = -1
    decoders:          Array!{AttributesDecoder}
    attributes:        Array!{AttributeState}
}

impl Decoder
{
    mtd decodeHeader() fail
    {
        try .reader.require(11)
        let signature = "DRACO"
        for index in 5
        {
            if .reader.source[index] != signature[index]
            {
                fail InvalidFormatError{"Draco stream has no DRACO signature"}
            }
        }

        try .reader.skip(5)
        let major = try .reader.readU8()
        let minor = try .reader.readU8()
        if major != 2 or minor != 2
        {
            fail UnsupportedFormatError{"Draco bitstream version is not 2.2"}
        }

        let encoderType = try .reader.readU8()
        if encoderType == 0
        {
            fail UnsupportedFormatError{"Draco point clouds are not supported"}
        }

        if encoderType != 1
        {
            fail InvalidFormatError{"Draco stream has an unknown geometry type"}
        }

        let method = try .reader.readU8()
        if method > 1
        {
            fail InvalidFormatError{"Draco mesh has an unknown connectivity method"}
        }

        .isEdgebreaker = method == 1
        let flags = try .reader.readU16()
        if flags & 0x8000
        {
            try .skipMetadata()
        }
    }

    // Skips the metadata of the mesh and of its attributes: trees of binary entries.
    mtd skipMetadata() fail
    {
        let attributeCount = try .reader.readVarint32()
        for _ in attributeCount
        {
            discard try .reader.readVarint32()
            try .skipMetadataTree()
        }

        try .skipMetadataTree()
    }

    // Skips one root block and every named block nested under it.
    mtd skipMetadataTree() fail
    {
        var pending = 0_u64
        try .skipMetadataBlock(false, ref pending)
        while pending
        {
            pending -= 1
            try .skipMetadataBlock(true, ref pending)
        }
    }

    // Skips one block, and adds the sub-blocks it announces to `pending`.
    mtd skipMetadataBlock(isNamed: bool, pending: *u64) fail
    {
        if isNamed
        {
            try .reader.skip(cast(u64, try .reader.readU8()))
        }

        let entryCount = try .reader.readVarint32()
        for _ in entryCount
        {
            try .reader.skip(cast(u64, try .reader.readU8()))
            let size = try .reader.readVarint32()
            if not size
            {
                fail InvalidFormatError{"Draco metadata entry is empty"}
            }

            try .reader.skip(cast(u64, size))
        }

        let subCount = try .reader.readVarint32()
        if cast(u64, subCount) > .reader.remaining()
        {
            fail InvalidFormatError{"Draco metadata has more blocks than its stream"}
        }

        deref pending += subCount
    }

    mtd checkLimits(faceCount, pointCount: u32) fail
    {
        if faceCount > .limits.maxFaces or pointCount > .limits.maxPoints
        {
            fail OverflowError{"Draco mesh is larger than its limits allow"}
        }

        try .reserveBytes(cast(u64, faceCount) * 3 * 4)
    }

    // Lays the values of each attribute out per point.
    mtd toMesh()->Mesh fail
    {
        var result: Mesh
        if .pointCount > .limits.maxPoints
        {
            fail OverflowError{"Draco mesh is larger than its limits allow"}
        }

        for index in .faces where index >= .pointCount
        {
            fail InvalidFormatError{"Draco triangle refers to a missing point"}
        }

        result.pointCount = .pointCount
        result.indices    = #move .faces
        for ref state in .attributes
        {
            var attribute: Attribute
            attribute.uniqueId       = state.uniqueId
            attribute.type           = AttributeTypes[state.type]
            attribute.dataType       = state.kind == KindGeneric or state.kind == KindInteger ? DataTypes[state.dataType] : .F32
            attribute.componentCount = state.components
            attribute.normalized     = state.normalized
            let elementSize = attribute.elementSize()
            if state.values.count != state.entryCount * elementSize
            {
                fail InvalidFormatError{"Draco attribute has no decoded values"}
            }

            try .reserveBytes(cast(u64, .pointCount) * elementSize)
            let mapping = .decoders[state.decoder].pointToValue.toSlice()
            if mapping.count < cast(u64, .pointCount)
            {
                fail InvalidFormatError{"Draco point has no attribute value"}
            }

            var isIdentity = state.entryCount == cast(u64, .pointCount)
            for entry, point in mapping where cast(u64, entry) != point
            {
                isIdentity = false
                break
            }

            // Values already in point order become the attribute as they are.
            if isIdentity
            {
                attribute.data = #move state.values
                result.attributes.add(#move attribute)
                continue
            }

            attribute.data.resize(cast(u64, .pointCount) * elementSize)
            let source = state.values.storage()
            let target = attribute.data.storage()
            for point in .pointCount
            {
                let entry = cast(u64, mapping[point])
                if entry >= state.entryCount
                {
                    fail InvalidFormatError{"Draco point has no attribute value"}
                }

                // The common element sizes copy as words.
                switch elementSize
                {
                case 4:
                    cast([*] u32, target)[point] = cast([*] const u32, source)[entry]

                case 8:
                    cast([*] u64, target)[point] = cast([*] const u64, source)[entry]

                case 12:
                    let values = cast([*] const u32, source) + entry * 3
                    let slot   = cast([*] u32, target) + point * 3
                    slot[0] = values[0]
                    slot[1] = values[1]
                    slot[2] = values[2]

                case 16:
                    let values = cast([*] const u64, source) + entry * 2
                    let slot   = cast([*] u64, target) + point * 2
                    slot[0] = values[0]
                    slot[1] = values[1]

                default:
                    Memory.copy(target + point * elementSize, source + entry * elementSize, elementSize)
                }
            }

            result.attributes.add(#move attribute)
        }

        return result
    }
}
