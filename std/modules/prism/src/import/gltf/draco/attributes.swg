//! Format: Draco point attributes, version 2.2.
//! Supported: Generic, integer, quantized and octahedral normal attributes of sequential and edgebreaker meshes.
//! Role: This file reads the attribute descriptors and values of a mesh and restores their final form.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco attribute decoders, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco
#global #[Swag.Safety(.Overflow, false)]

using Core, Core.Errors

// Bytes of each Draco data type, indexed by its stream value.
const DataTypeSizes: [12] u32 = [0, 1, 1, 2, 2, 4, 4, 8, 8, 4, 8, 1]

const DataTypeF32 = 9_u8

// How an attribute's values are coded.
const KindGeneric      = 0_u8
const KindInteger      = 1_u8
const KindQuantization = 2_u8
const KindNormal       = 3_u8

// One decoded attribute, with its values in the order of its attributes decoder.
struct AttributeState
{
    type:               u8
    dataType:           u8
    components:         u32
    normalized:         bool
    uniqueId:           u32
    kind:               u8
    decoder:            u32
    entryCount:         u64
    portable:           Array!{s32}
    portableComponents: u32
    hasPortable:        bool
    values:             Array!{u8}
    minimums:           Array!{f32}
    range:              f32
    quantizationBits:   u32
    octahedronBits:     s32
}

// A group of attributes that share one order of values.
struct AttributesDecoder
{
    attributeIds:      Array!{u32}
    dataId:            s32  = -1
    isVertexAttribute: bool = true
    traversalMethod:   u8
    pointIds:          Array!{u32}
    pointToValue:      Array!{u32}
}

impl Decoder
{
    mtd reserveBytes(count: u64) fail
    {
        if count > .limits.maxBytes - .reservedBytes
        {
            fail OverflowError{"Draco mesh needs more memory than its limits allow"}
        }

        .reservedBytes += count
    }

    // Reads every attributes decoder: their headers, their descriptors, then their values.
    mtd decodeAttributes() fail
    {
        let decoderCount = try .reader.readU8()
        .decoders.resize(cast(u64, decoderCount))
        if .isEdgebreaker
        {
            for ref decoder, index in .decoders
            {
                let dataId = cast(s32, try .reader.readS8())
                let type   = try .reader.readU8()
                if dataId >= 0
                {
                    if cast(u64, dataId) >= .attributeData.count or .attributeData[cast(u64, dataId)].decoderId >= 0
                    {
                        fail InvalidFormatError{"Draco attributes decoder refers to invalid connectivity"}
                    }

                    .attributeData[cast(u64, dataId)].decoderId = cast(s32, index)
                }
                else
                {
                    if .positionDecoderId >= 0
                    {
                        fail InvalidFormatError{"Draco mesh has two position decoders"}
                    }

                    .positionDecoderId = cast(s32, index)
                }

                let traversal = try .reader.readU8()
                if traversal >= 2
                {
                    fail InvalidFormatError{"Draco attributes decoder has an unknown traversal"}
                }

                decoder.dataId = dataId
                decoder.isVertexAttribute = type == 0
                decoder.traversalMethod   = traversal
                if decoder.isVertexAttribute
                {
                    if dataId >= 0
                    {
                        .attributeData[cast(u64, dataId)].isConnectivityUsed = false
                    }
                }
                else if traversal != 0 or dataId < 0
                {
                    fail InvalidFormatError{"Draco corner attributes need their own depth-first traversal"}
                }
            }
        }

        for index in .decoders.count
        {
            try .decodeDescriptors(cast(u32, index))
        }

        for index in .decoders.count
        {
            try .decodeValues(cast(u32, index))
        }
    }

    // Reads the type and coding of each attribute of a decoder.
    mtd decodeDescriptors(decoderIndex: u32) fail
        where ends .attributes
    {
        let count = try .reader.readVarint32()
        if not count or cast(u64, count) > .reader.remaining() / 5
        {
            fail InvalidFormatError{"Draco attributes decoder has an invalid attribute count"}
        }

        let decoder = ref .decoders[decoderIndex]
        for _ in count
        {
            var attribute: AttributeState
            attribute.type       = try .reader.readU8()
            attribute.dataType   = try .reader.readU8()
            attribute.components = cast(u32, try .reader.readU8())
            attribute.normalized = (try .reader.readU8()) > 0
            if attribute.type >= 5 or
               attribute.dataType == 0 or
               attribute.dataType >= 12 or
               not attribute.components
            {
                fail InvalidFormatError{"Draco attribute descriptor is invalid"}
            }

            attribute.uniqueId = try .reader.readVarint32()
            attribute.decoder  = decoderIndex
            decoder.attributeIds.add(cast(u32, .attributes.count))
            .attributes.add(#move attribute)
        }

        for id in decoder.attributeIds
        {
            let attribute = ref .attributes[id]
            attribute.kind = try .reader.readU8()
            switch attribute.kind
            {
            case KindGeneric, KindInteger:
                break

            case KindQuantization:
                if attribute.dataType != DataTypeF32
                {
                    fail InvalidFormatError{"Draco quantized attribute is not a float attribute"}
                }

            case KindNormal:
                if attribute.dataType != DataTypeF32 or attribute.components != 3
                {
                    fail InvalidFormatError{"Draco normal attribute is not a 3D float attribute"}
                }

            default:
                fail InvalidFormatError{"Draco attribute has an unknown coding"}
            }
        }
    }

    // Orders the values of a decoder, then decodes them in three passes: portable values,
    // transform parameters, final values.
    mtd decodeValues(decoderIndex: u32) fail
    {
        try .generateSequence(decoderIndex)
        let decoder = ref .decoders[decoderIndex]
        for id in decoder.attributeIds
        {
            try .decodePortable(id)
        }

        for id in decoder.attributeIds
        {
            let attribute = ref .attributes[id]
            switch attribute.kind
            {
            case KindQuantization:
                attribute.minimums.resize(cast(u64, attribute.components))
                for ref minimum in attribute.minimums
                {
                    deref minimum = try .reader.readF32()
                }

                attribute.range = try .reader.readF32()
                attribute.quantizationBits = cast(u32, try .reader.readU8())
                if attribute.quantizationBits < 1 or attribute.quantizationBits > 30
                {
                    fail InvalidFormatError{"Draco quantization has invalid bits"}
                }

            case KindNormal:
                attribute.octahedronBits = cast(s32, try .reader.readU8())
            }
        }

        for id in decoder.attributeIds
        {
            try .finishValues(id)
        }
    }

    // Lists the points of a decoder in the order its values were coded, and maps each point to
    // its value.
    mtd generateSequence(decoderIndex: u32) fail
    {
        let decoder = ref .decoders[decoderIndex]
        decoder.pointToValue.resize(cast(u64, .pointCount))
        if not .isEdgebreaker
        {
            decoder.pointIds.resize(cast(u64, .pointCount))
            for point in .pointCount
            {
                decoder.pointIds[point]     = point
                decoder.pointToValue[point] = point
            }

            return
        }

        decoder.pointToValue.fill(Invalid)
        let encoding = .encodingOf(decoderIndex)
        var traversal: Traversal
        traversal.view     = .viewOf(decoderIndex)
        traversal.encoding = encoding
        traversal.faces    = .faces.toSlice()
        traversal.pointIds = ref decoder.pointIds
        traversal.init()
        if decoder.traversalMethod == 1
        {
            try traversal.maxPredictionDegree()
        }
        else
        {
            try traversal.depthFirst()
        }

        traversal.finish()
        let view         = traversal.view
        let vertexToData = encoding.vertexToData.storage()
        let dataCount    = encoding.vertexToData.count
        let pointToValue = decoder.pointToValue.storage()
        for point, corner in .faces
        {
            let vertex = view.vertex(cast(u32, corner))
            if cast(u64, vertex) >= dataCount
            {
                fail InvalidFormatError{"Draco corner has no attribute vertex"}
            }

            let entry = vertexToData[vertex]
            if point >= .pointCount or entry >= .pointCount
            {
                fail InvalidFormatError{"Draco attribute value index is out of range"}
            }

            pointToValue[point] = entry
        }
    }

    mtd encodingOf(decoderIndex: u32)->*EncodingData
    {
        let dataId = .decoders[decoderIndex].dataId
        if dataId >= 0
        {
            return ref .attributeData[cast(u64, dataId)].encoding
        }

        return ref .positionEncoding
    }

    // The table the traversal and predictions of a decoder walk: its own seams for a corner
    // attribute, the mesh table otherwise.
    mtd viewOf(decoderIndex: u32)->TableView
    {
        let dataId = .decoders[decoderIndex].dataId
        if dataId >= 0 and .attributeData[cast(u64, dataId)].isConnectivityUsed
        {
            return .attributeData[cast(u64, dataId)].table.view()
        }

        return .table.view()
    }

    // Reads the portable values of one attribute: raw bytes for a generic attribute, integers
    // corrected by their prediction for the others.
    mtd decodePortable(id: u32) fail
    {
        let attribute = ref .attributes[id]
        let decoder   = ref .decoders[attribute.decoder]
        let entries   = decoder.pointIds.count
        attribute.entryCount = entries
        if attribute.kind == KindGeneric
        {
            let size = entries * cast(u64, DataTypeSizes[attribute.dataType] * attribute.components)
            try .reserveBytes(size)
            try .reader.require(size)
            attribute.values.resize(size)
            if size
            {
                Memory.copy(unwrap attribute.values.buffer, .reader.head(), size)
            }

            try .reader.skip(size)
            return
        }

        if not entries
        {
            fail InvalidFormatError{"Draco attribute has no values"}
        }

        let components = attribute.kind == KindNormal ? 2_u32 : attribute.components
        let valueCount = entries * cast(u64, components)
        try .reserveBytes(valueCount * 4)

        var prediction:    Prediction
        var hasPrediction: bool
        let method = cast(s32, try .reader.readS8())
        if method < MethodNone or method >= 7
        {
            fail InvalidFormatError{"Draco prediction method is unknown"}
        }

        if method != MethodNone
        {
            let transform = cast(s32, try .reader.readS8())
            if transform < -1 or transform >= 4
            {
                fail InvalidFormatError{"Draco prediction transform is unknown"}
            }

            hasPrediction = try .selectPrediction(ref prediction, id, method, transform, components)
        }

        attribute.portable.resize(valueCount)
        attribute.portableComponents = components
        let values = unwrap attribute.portable.buffer
        if try .reader.readU8()
        {
            try decodeSymbols(ref .reader, Swag.makeSlice(cast([*] u32, values), valueCount), components)
        }
        else
        {
            let byteCount = cast(u64, try .reader.readU8())
            if byteCount > 4 or byteCount * valueCount > .reader.remaining()
            {
                fail InvalidFormatError{"Draco raw attribute values are invalid"}
            }

            let source = .reader.head()
            for index in valueCount
            {
                var value = 0_u32
                for byte in byteCount
                {
                    value |= cast(u32, source[index * byteCount + byte]) << cast(u32, byte * 8)
                }

                values[index] = cast #wrap (s32, value)
            }

            try .reader.skip(byteCount * valueCount)
        }

        // Signed values are coded with their sign in bit 0: `-half - 1` is the complement of `half`.
        if not hasPrediction or not prediction.areCorrectionsPositive()
        {
            let symbols = cast([*] u32, values)
            var index   = 0_u64
            while index + 4 <= valueCount
            {
                let symbol = Math.Simd.load(symbols + index)
                Math.Simd.store(symbols + index, (symbol >> 1) ^ (Math.Simd.splat(0_u32) - (symbol & 1)))
                index += 4
            }

            while index < valueCount
            {
                let symbol = symbols[index]
                symbols[index] = (symbol >> 1) ^ (0 - (symbol & 1))
                index += 1
            }
        }

        if hasPrediction
        {
            prediction.maxPredicted = cast(s64, valueCount)
            try prediction.decodeData(ref .reader)
            try prediction.computeOriginalValues(values, valueCount, decoder.pointIds.toSlice())
        }

        attribute.hasPortable = true
    }

    // Picks the prediction an integer attribute decoder builds for `method` and `transform`.
    // Returns false when it builds none, which the reference decoder does without failing when the
    // transform does not belong to the attribute's coding.
    mtd selectPrediction(prediction: *Prediction, id: u32, method, transform: s32, components: u32)->bool fail
        where prediction.dataToCorner keeps me
        where prediction.parent.pointToValue keeps me
        where prediction.parent.values keeps me
        where prediction.vertexToData keeps me
        where prediction.view.leftMost keeps me
        where prediction.view.opposites keeps me
        where prediction.view.vertices keeps me
    {
        let attribute = ref .attributes[id]
        if attribute.kind == KindNormal
        {
            if transform != TransformOctahedron and transform != TransformCanonical
            {
                return false
            }
        }
        else if transform != TransformWrap
        {
            return false
        }

        prediction.transform  = transform
        prediction.components = components
        prediction.method     = MethodDelta
        if not .isEdgebreaker or method < MethodParallelogram
        {
            return true
        }

        if transform == TransformWrap
        {
            switch method
            {
            case MethodTexCoordsOld:    fail UnsupportedFormatError{"Draco deprecated texture coordinate prediction is not supported"}
            case MethodGeometricNormal: fail InvalidFormatError{"Draco normal prediction needs an octahedron transform"}
            }

            prediction.method = method
        }
        else if method == MethodGeometricNormal
        {
            prediction.method = method
        }
        else
        {
            return true
        }

        let encoding = .encodingOf(attribute.decoder)
        prediction.view         = .viewOf(attribute.decoder)
        prediction.dataToCorner = encoding.dataToCorner.toSlice()
        prediction.vertexToData = encoding.vertexToData.toSlice()
        prediction.hasMeshData  = true
        if prediction.needsParent()
        {
            // The parent is the first position attribute, decoded before this one.
            var parentId = Invalid
            for other, index in .attributes
            {
                if other.type == 0
                {
                    parentId = cast(u32, index)
                    break
                }
            }

            if parentId == Invalid or not .attributes[parentId].hasPortable
            {
                fail InvalidFormatError{"Draco prediction needs positions decoded before it"}
            }

            let parent = ref .attributes[parentId]
            try prediction.setParent({parent.portable.toSlice(), .decoders[parent.decoder].pointToValue.toSlice(), parent.portableComponents})
        }

        return true
    }

    // Converts the portable values of one attribute to its final type.
    mtd finishValues(id: u32) fail
    {
        let attribute = ref .attributes[id]
        let entries   = attribute.entryCount
        let portable  = attribute.portable.toSlice()
        switch attribute.kind
        {
        case KindInteger:
            let size = cast(u64, DataTypeSizes[attribute.dataType])
            if attribute.dataType > 6
            {
                fail UnsupportedFormatError{"Draco integer attribute has an unsupported type"}
            }

            let count = entries * cast(u64, attribute.components)
            try .reserveBytes(count * size)
            attribute.values.resize(count * size)
            let target = unwrap attribute.values.buffer
            for index in count
            {
                let value = cast #wrap (u32, portable[index])
                for byte in size
                {
                    target[index * size + byte] = cast #wrap (u8, value >> cast(u32, byte * 8))
                }
            }

        case KindQuantization:
            let count = entries * cast(u64, attribute.components)
            try .reserveBytes(count * 4)
            attribute.values.resize(count * 4)
            let maxQuantized = cast(f32, (1_u32 << attribute.quantizationBits) - 1)
            let delta        = attribute.range / maxQuantized
            let target       = cast([*] f32, unwrap attribute.values.buffer)
            let source       = portable.buffer
            let minimums     = attribute.minimums.storage()
            let components   = cast(u64, attribute.components)
            for entry in entries
            {
                for component in components
                {
                    let at = entry * components + component
                    target[at] = cast(f32, source[at]) * delta + minimums[component]
                }
            }

        case KindNormal:
            var octahedron: Octahedron
            if not octahedron.setBits(attribute.octahedronBits)
            {
                fail InvalidFormatError{"Draco normal quantization has invalid bits"}
            }

            try .reserveBytes(entries * 12)
            attribute.values.resize(entries * 12)
            let target = cast([*] f32, unwrap attribute.values.buffer)
            for entry in entries
            {
                var vector: [3] f32
                octahedron.toUnitVector(portable[entry * 2], portable[entry * 2 + 1], ref vector)
                target[entry * 3]     = vector[0]
                target[entry * 3 + 1] = vector[1]
                target[entry * 3 + 2] = vector[2]
            }
        }
    }
}
