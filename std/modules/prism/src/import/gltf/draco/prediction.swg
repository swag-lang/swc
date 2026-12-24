//! Format: Draco attribute prediction, version 2.2.
//! Supported: Delta, parallelogram, multi-parallelogram, constrained multi-parallelogram, portable
//! texture coordinate and geometric normal predictions, with the wrap and octahedron transforms.
//! Not supported: The deprecated floating-point texture coordinate prediction.
//! Role: This file turns decoded corrections back into the portable integer values of an attribute.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco prediction schemes, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco
#global #[Swag.Safety(.Overflow, false)]

using Core, Core.Errors

const MethodNone            = -2_s32
const MethodDelta           = 0_s32
const MethodParallelogram   = 1_s32
const MethodMulti           = 2_s32
const MethodTexCoordsOld    = 3_s32
const MethodConstrained     = 4_s32
const MethodTexCoords       = 5_s32
const MethodGeometricNormal = 6_s32

const TransformWrap       = 1_s32
const TransformOctahedron = 2_s32
const TransformCanonical  = 3_s32

#[Swag.Inline]
func addWrapped(a, b: s32)->s32 => cast #wrap (s32, cast #wrap (u32, a) + cast #wrap (u32, b))

// Conversions between unit vectors and the quantized octahedral coordinates of normals.
struct Octahedron
{
    bits:         s32 = -1
    maxQuantized: s32 = -1
    maxValue:     s32 = -1
    center:       s32 = -1
    scale:        f32 = 1
}

impl Octahedron
{
    mtd setBits(bits: s32)->bool
    {
        if bits < 2 or bits > 30
        {
            return false
        }

        .bits         = bits
        .maxQuantized = cast(s32, (1_u32 << cast(u32, bits)) - 1)
        .maxValue     = .maxQuantized - 1
        .scale        = 2.0 / cast(f32, .maxValue)
        .center       = .maxValue / 2
        return true
    }

    // Sets the bits from the largest quantized value, which must be odd.
    mtd setMaxQuantized(value: s32)->bool
    {
        if value % 2 == 0
        {
            return false
        }

        let bits = 32 - cast(s32, Math.leadingZeros(cast #wrap (u32, value)))
        return .setBits(bits)
    }

    mtd const toUnitVector(s, t: s32, result: *[3] f32)
    {
        var y      = cast(f32, s) * .scale - 1.0
        var z      = cast(f32, t) * .scale - 1.0
        let x      = 1.0 - Math.abs(y) - Math.abs(z)
        let offset = Math.max(-x, 0.0)
        y += y < 0 ? offset : -offset
        z += z < 0 ? offset : -offset
        let normSquared = x * x + y * y + z * z
        if cast(f64, normSquared) < 1e-6
        {
            deref result = [0.0, 0.0, 0.0]
            return
        }

        let scale = 1.0 / Math.sqrt(normSquared)
        deref result = [x * scale, y * scale, z * scale]
    }

    mtd const canonicalize(s, t: *s32)
    {
        let max    = .maxValue
        let center = .center
        if (deref s == 0 and deref t == 0) or
           (deref s == 0 and deref t == max) or
           (deref s == max and deref t == 0)
        {
            deref s = max
            deref t = max
        }
        else if deref s == 0 and deref t > center
        {
            deref t = center - (deref t - center)
        }
        else if deref s == max and deref t < center
        {
            deref t = center + (center - deref t)
        }
        else if deref t == max and deref s < center
        {
            deref s = center + (center - deref s)
        }
        else if deref t == 0 and deref s > center
        {
            deref s = center - (deref s - center)
        }
    }

    mtd const vectorToCoords(vector: [3] s32, s, t: *s32)
    {
        if vector[0] >= 0
        {
            deref s = vector[1] + .center
            deref t = vector[2] + .center
        }
        else
        {
            deref s = vector[1] < 0 ? Math.abs(vector[2]) : .maxValue - Math.abs(vector[2])
            deref t = vector[2] < 0 ? Math.abs(vector[1]) : .maxValue - Math.abs(vector[1])
        }

        .canonicalize(s, t)
    }

    mtd const canonicalizeVector(input: [3] s32)->[3] s32
    {
        var vector = input
        let sum    = cast(s64, Math.abs(vector[0])) + cast(s64, Math.abs(vector[1])) + cast(s64, Math.abs(vector[2]))
        if sum == 0
        {
            vector[0] = .center
            return vector
        }

        let center = cast(s64, .center)
        vector[0] = cast #wrap (s32, (cast(s64, vector[0]) * center) / sum)
        vector[1] = cast #wrap (s32, (cast(s64, vector[1]) * center) / sum)
        let rest = .center - Math.abs(vector[0]) - Math.abs(vector[1])
        vector[2] = vector[2] >= 0 ? rest : -rest
        return vector
    }

    #[Swag.Inline]
    mtd const isInDiamond(s, t: s32)->bool => cast #wrap (u32, Math.abs(s)) + cast #wrap (u32, Math.abs(t)) <= cast #wrap (u32, .center)

    mtd const invertDiamond(s, t: *s32)
    {
        var signS, signT: s32
        if deref s >= 0 and deref t >= 0
        {
            signS, signT = 1
        }
        else if deref s <= 0 and deref t <= 0
        {
            signS, signT = -1
        }
        else
        {
            signS = deref s > 0 ? 1 : -1
            signT = deref t > 0 ? 1 : -1
        }

        let cornerS = cast #wrap (u32, signS * .center)
        let cornerT = cast #wrap (u32, signT * .center)
        var us      = cast #wrap (u32, deref s)
        var ut      = cast #wrap (u32, deref t)
        us = us + us - cornerS
        ut = ut + ut - cornerT
        if signS * signT >= 0
        {
            let temp = us
            us = 0 - ut
            ut = 0 - temp
        }
        else
        {
            swap(ref us, ref ut)
        }

        us      += cornerS
        ut      += cornerT
        deref s = cast #wrap (s32, us) / 2
        deref t = cast #wrap (s32, ut) / 2
    }

    #[Swag.Inline]
    mtd const modMax(x: s32)->s32
    {
        if x > .center
        {
            return x - .maxQuantized
        }

        if x < -.center
        {
            return x + .maxQuantized
        }

        return x
    }
}

// The portable integer attribute a prediction reads, POSITION for the mesh-aware schemes.
struct ParentAttribute
{
    values:       [..] const s32 = []
    pointToValue: [..] const u32 = []
    components:   u32
}

// One prediction scheme with its transform, as an integer attribute decoder selected it.
struct Prediction
{
    method:        s32
    transform:     s32
    components:    u32
    minValue:      s32
    maxValue:      s32
    maxDifference: s32
    octahedron:    Octahedron
    view:          TableView
    dataToCorner:  [..] const u32 = []
    vertexToData:  [..] const u32 = []
    hasMeshData:   bool
    parent:        ParentAttribute
    creaseFlags:   [4] Array!{bool}
    orientations:  Array!{bool}
    maxPredicted:  s64 = -1
    flips:         RansBitDecoder
    predictions:   Array!{s32}
    zero:          Array!{s32}
    positions:     Array!{s32}     // The parent position of every entry, then zeros for a missing one.
    positionCount: u32
}

impl Prediction
{
    mtd const needsParent()->bool => .method == MethodTexCoords or .method == MethodGeometricNormal

    // Octahedron transforms code positive corrections, so they skip the zigzag mapping.
    mtd const areCorrectionsPositive()->bool => .transform != TransformWrap

    mtd setParent(parent: ParentAttribute) fail
        where .parent.values keeps parent
    {
        if parent.components != 3
        {
            fail InvalidFormatError{"Draco prediction parent is not a 3D position"}
        }

        .parent = parent
    }

    // Reads the data of the scheme, then the data of its transform.
    mtd decodeData(reader: *Reader) fail
        where .flips.data keeps reader
        where ends .orientations
    {
        switch .method
        {
        case MethodConstrained:
            for context in 4
            {
                let count = try reader.readVarint32()
                if count > .view.cornerCount
                {
                    fail InvalidFormatError{"Draco prediction has more crease flags than corners"}
                }

                if not count
                {
                    continue
                }

                .creaseFlags[context].resize(cast(u64, count))
                var decoder: RansBitDecoder
                try decoder.start(reader)
                decoder.decodeInto(.creaseFlags[context].toSlice())
            }

        case MethodTexCoords:
            let count = try reader.readS32()
            if count < 0 or (.maxPredicted >= 0 and cast(s64, count) > .maxPredicted)
            {
                fail InvalidFormatError{"Draco texture coordinate prediction has too many orientations"}
            }

            .orientations.resize(cast(u64, count))

            // A zero bit flips the orientation of the entry before.
            var decoder: RansBitDecoder
            try decoder.start(reader)
            decoder.decodeInto(.orientations.toSlice())
            var orientation = true
            for ref flag in .orientations
            {
                if not deref flag
                {
                    orientation = not orientation
                }

                deref flag = orientation
            }
        }

        switch .transform
        {
        case TransformWrap:
            .minValue = try reader.readS32()
            .maxValue = try reader.readS32()
            if .minValue > .maxValue
            {
                fail InvalidFormatError{"Draco wrap transform has an empty range"}
            }

            let difference = cast(s64, .maxValue) - cast(s64, .minValue)
            if difference >= 0x7FFFFFFF
            {
                fail InvalidFormatError{"Draco wrap transform range is too large"}
            }

            .maxDifference = 1 + cast(s32, difference)

        case TransformCanonical, TransformOctahedron:
            let maxQuantized = try reader.readS32()
            if .transform == TransformCanonical
            {
                discard try reader.readS32()
            }

            if not .octahedron.setMaxQuantized(maxQuantized)
            {
                fail InvalidFormatError{"Draco octahedron transform has invalid quantization"}
            }
        }

        if .method == MethodGeometricNormal
        {
            try .flips.start(reader)
        }
    }

    // Writes the original value of the entry at `values` from its correction there and `prediction`.
    mtd originalValue(prediction: [*] const s32, values: [*] s32)
    {
        switch .transform
        {
        case TransformWrap:

            // The prediction never overlaps the entry it corrects.
            let minValue = cast(s64, .minValue)
            let maxValue = cast(s64, .maxValue)
            for component in .components
            {
                var value = cast(s64, Math.clamp(prediction[component], .minValue, .maxValue)) + cast(s64, values[component])
                if value > maxValue
                {
                    value -= .maxDifference
                }
                else if value < minValue
                {
                    value += .maxDifference
                }

                values[component] = cast #wrap (s32, value)
            }

        case TransformCanonical:
            .canonicalValue(prediction[0], prediction[1], values)

        case TransformOctahedron:
            let center = cast #wrap (u32, .octahedron.center)
            var s      = cast #wrap (s32, cast #wrap (u32, prediction[0]) - center)
            var t      = cast #wrap (s32, cast #wrap (u32, prediction[1]) - center)
            let isIn   = .octahedron.isInDiamond(s, t)
            if not isIn
            {
                .octahedron.invertDiamond(ref s, ref t)
            }

            s = .octahedron.modMax(addWrapped(s, values[0]))
            t = .octahedron.modMax(addWrapped(t, values[1]))
            if not isIn
            {
                .octahedron.invertDiamond(ref s, ref t)
            }

            values[0] = cast #wrap (s32, cast #wrap (u32, s) + center)
            values[1] = cast #wrap (s32, cast #wrap (u32, t) + center)
        }
    }

    mtd canonicalValue(predictionS, predictionT: s32, values: [*] s32)
    {
        let center = .octahedron.center
        var s      = predictionS - center
        var t      = predictionT - center
        let isIn   = .octahedron.isInDiamond(s, t)
        if not isIn
        {
            .octahedron.invertDiamond(ref s, ref t)
        }

        let isBottomLeft = (s == 0 and t == 0) or (s < 0 and t <= 0)
        let rotation     = rotationCount(s, t)
        if not isBottomLeft
        {
            rotate(ref s, ref t, rotation)
        }

        var originalS = .octahedron.modMax(addWrapped(s, values[0]))
        var originalT = .octahedron.modMax(addWrapped(t, values[1]))
        if not isBottomLeft
        {
            rotate(ref originalS, ref originalT, (4 - rotation) % 4)
        }

        if not isIn
        {
            .octahedron.invertDiamond(ref originalS, ref originalT)
        }

        values[0] = originalS + center
        values[1] = originalT + center
    }

    // Returns the value of `vertex` in the attribute's data order, or an invalid entry.
    #[Swag.Inline]
    mtd const dataOf(vertex: u32)->u32 => cast(u64, vertex) < .vertexToData.count ? .vertexToData[vertex] : Invalid

    // Predicts the entry `dataId` across the edge opposite `corner`, from the triangle beyond it.
    mtd const parallelogram(dataId, corner: u32, values: [*] const s32, result: [*] s32)->bool
    {
        let opposite = .view.opposite(corner)
        if opposite == Invalid
        {
            return false
        }

        let oppositeData = .dataOf(.view.vertex(opposite))
        let nextData     = .dataOf(.view.vertex(next(opposite)))
        let previousData = .dataOf(.view.vertex(previous(opposite)))
        if oppositeData >= dataId or nextData >= dataId or previousData >= dataId
        {
            return false
        }

        let components = cast(u64, .components)
        for component in components
        {
            let nextValue     = cast(s64, values[cast(u64, nextData) * components + component])
            let previousValue = cast(s64, values[cast(u64, previousData) * components + component])
            let oppositeValue = cast(s64, values[cast(u64, oppositeData) * components + component])
            result[component] = cast #wrap (s32, nextValue + previousValue - oppositeValue)
        }

        return true
    }

    // Decodes `size` values in place: on entry they hold corrections, on return original values.
    mtd computeOriginalValues(values: [*] s32, size: u64, entryToPoint: [..] const u32) fail
        where ends .positions
        where ends .predictions
        where ends .zero
    {
        let components = cast(u64, .components)
        .zero.resize(components)
        .predictions.resize(components * 4)
        let mapSize = cast(u64, .dataToCorner.count)
        if .method != MethodDelta and mapSize * components > size
        {
            fail InvalidFormatError{"Draco prediction covers more values than decoded"}
        }

        switch .method
        {
        case MethodDelta:
            .originalValue(unwrap .zero.buffer, values)
            var at = components
            while at < size
            {
                .originalValue(values + at - components, values + at)
                at += components
            }

        case MethodParallelogram:
            .originalValue(unwrap .zero.buffer, values)
            for entry in 1 until mapSize
            {
                let at = entry * components
                if .parallelogram(cast(u32, entry), .dataToCorner[entry], values, unwrap .predictions.buffer)
                {
                    .originalValue(.predictions.buffer, values + at)
                }
                else
                {
                    .originalValue(values + at - components, values + at)
                }
            }

        case MethodMulti:
            try .multiParallelogram(values, mapSize)

        case MethodConstrained:
            try .constrainedMultiParallelogram(values, mapSize)

        case MethodTexCoords:
            try .texCoords(values, mapSize, entryToPoint)

        case MethodGeometricNormal:
            try .geometricNormal(values, mapSize, entryToPoint)
        }
    }

    // Averages every parallelogram around the vertex of the entry.
    mtd multiParallelogram(values: [*] s32, mapSize: u64) fail
    {
        let components = cast(u64, .components)
        let limit      = cast(u64, .view.cornerCount) + 1
        let sums       = unwrap .predictions.buffer
        let single     = .predictions.buffer + components
        .originalValue(unwrap .zero.buffer, values)
        for entry in 1 until mapSize
        {
            let start  = .dataToCorner[entry]
            var corner = start
            var count  = 0_s32
            var steps  = 0_u64
            for component in components
            {
                sums[component] = 0
            }

            while corner != Invalid
            {
                if .parallelogram(cast(u32, entry), corner, values, single)
                {
                    for component in components
                    {
                        sums[component] = addWrapped(sums[component], single[component])
                    }

                    count += 1
                }

                corner = .view.swingRight(corner)
                steps  += 1
                if corner == start or steps > limit
                {
                    corner = Invalid
                }
            }

            let at = entry * components
            if not count
            {
                .originalValue(values + at - components, values + at)
                continue
            }

            for component in components
            {
                sums[component] /= count
            }

            .originalValue(sums, values + at)
        }
    }

    // Averages up to four parallelograms around the vertex of the entry, leaving out the edges the
    // encoder flagged as creases.
    mtd constrainedMultiParallelogram(values: [*] s32, mapSize: u64) fail
    {
        let components = cast(u64, .components)
        let limit      = cast(u64, .view.cornerCount) + 1
        var sums: Array!{s32}
        sums.resize(components)
        var flagPositions: [4] u64
        .originalValue(unwrap .zero.buffer, values)
        for entry in 1 until mapSize
        {
            let start   = .dataToCorner[entry]
            var corner  = start
            var count   = 0_u64
            var isFirst = true
            var steps   = 0_u64
            while corner != Invalid
            {
                if .parallelogram(cast(u32, entry), corner, values, unwrap .predictions.buffer + count * components)
                {
                    count += 1
                    if count == 4
                    {
                        break
                    }
                }

                corner = isFirst ? .view.swingLeft(corner) : .view.swingRight(corner)
                steps  += 1
                if corner == start or steps > limit
                {
                    break
                }

                if corner == Invalid and isFirst
                {
                    isFirst = false
                    corner  = .view.swingRight(start)
                }
            }

            var used = 0_s32
            if count
            {
                sums.fill(0)
                let slot = count - 1
                for index in count
                {
                    let position = flagPositions[slot]
                    flagPositions[slot] += 1
                    if position >= .creaseFlags[slot].count
                    {
                        fail InvalidFormatError{"Draco prediction runs out of crease flags"}
                    }

                    if .creaseFlags[slot][position]
                    {
                        continue
                    }

                    used += 1
                    let prediction = unwrap .predictions.buffer + index * components
                    for component in components
                    {
                        sums[component] = addWrapped(sums[component], prediction[component])
                    }
                }
            }

            let at = entry * components
            if not used
            {
                .originalValue(values + at - components, values + at)
                continue
            }

            for ref sum in sums
            {
                deref sum /= used
            }

            .originalValue(unwrap sums.buffer, values + at)
        }
    }

    // Reads the portable position of the point that holds each entry of the attribute, once for
    // every prediction that reads them. An entry that has no position reads as zeros.
    mtd cachePositions(entryToPoint: [..] const u32)
        where ends .positions
    {
        let count = entryToPoint.count
        .positionCount = cast(u32, count)
        .positions.resize((count + 1) * 3)
        let target       = .positions.storage()
        let pointToValue = .parent.pointToValue
        let values       = .parent.values
        for point, entry in entryToPoint
        {
            if cast(u64, point) >= pointToValue.count
            {
                continue
            }

            let at = cast(u64, pointToValue[point]) * 3
            if at + 3 > values.count
            {
                continue
            }

            target[entry * 3]     = values[at]
            target[entry * 3 + 1] = values[at + 1]
            target[entry * 3 + 2] = values[at + 2]
        }
    }

    // Returns the cached position of the entry `entry`.
    #[Swag.Inline]
    mtd const positionOf(entry: u32)->[*] const s32 => .positions.storage() + cast(u64, Math.min(entry, .positionCount)) * 3

    // Predicts texture coordinates by projecting the entry's position on the edge of the two known
    // corners of its triangle, with the side of the edge the encoder recorded.
    mtd texCoords(values: [*] s32, mapSize: u64, entryToPoint: [..] const u32) fail
        where ends .positions
    {
        if .components != 2
        {
            fail InvalidFormatError{"Draco texture coordinate prediction needs two components"}
        }

        // Orientations are used from the last one.
        var remaining = .orientations.count
        .cachePositions(entryToPoint)
        for entry in mapSize
        {
            let dataId     = cast(u32, entry)
            let corner     = .dataToCorner[entry]
            let nextData   = .dataOf(.view.vertex(next(corner)))
            let beforeData = .dataOf(.view.vertex(previous(corner)))
            var prediction: [2] s32
            if beforeData < dataId and nextData < dataId
            {
                let nextU     = cast(s64, values[nextData * 2])
                let nextV     = cast(s64, values[nextData * 2 + 1])
                let previousU = cast(s64, values[beforeData * 2])
                let previousV = cast(s64, values[beforeData * 2 + 1])
                if previousU == nextU and previousV == nextV
                {
                    prediction = [cast #wrap (s32, previousU), cast #wrap (s32, previousV)]
                    .originalValue(ref prediction[0], values + entry * 2)
                    continue
                }

                let tip      = .positionOf(dataId)
                let nextPos  = .positionOf(nextData)
                let previous = .positionOf(beforeData)
                var pn, cn: [3] s64
                for component in 3
                {
                    pn[component] = cast(s64, previous[component]) - cast(s64, nextPos[component])
                    cn[component] = cast(s64, tip[component]) - cast(s64, nextPos[component])
                }

                let pnNorm = cast #wrap (u64, pn[0] * pn[0] + pn[1] * pn[1] + pn[2] * pn[2])
                if pnNorm != 0
                {
                    let cnDotPn = pn[0] * cn[0] + pn[1] * cn[1] + pn[2] * cn[2]
                    let pnU     = previousU - nextU
                    let pnV     = previousV - nextV
                    let nAbsMax = Math.max(Math.abs(nextU), Math.abs(nextV))
                    if cast #wrap (u64, nAbsMax) > cast(u64, Swag.S64.Max) / pnNorm
                    {
                        fail InvalidFormatError{"Draco texture coordinate prediction overflows"}
                    }

                    let pnUvAbsMax = Math.max(Math.abs(pnU), Math.abs(pnV))
                    if Math.abs(cnDotPn) > Swag.S64.Max / pnUvAbsMax
                    {
                        fail InvalidFormatError{"Draco texture coordinate prediction overflows"}
                    }

                    let xU       = cast #wrap (s64, cast #wrap (u64, nextU) * pnNorm + cast #wrap (u64, pnU) * cast #wrap (u64, cnDotPn))
                    let xV       = cast #wrap (s64, cast #wrap (u64, nextV) * pnNorm + cast #wrap (u64, pnV) * cast #wrap (u64, cnDotPn))
                    let pnAbsMax = Math.max(Math.max(Math.abs(pn[0]), Math.abs(pn[1])), Math.abs(pn[2]))
                    if Math.abs(cnDotPn) > Swag.S64.Max / pnAbsMax
                    {
                        fail InvalidFormatError{"Draco texture coordinate prediction overflows"}
                    }

                    let divisor = cast #wrap (s64, pnNorm)
                    var cx: [3] s64
                    for component in 3
                    {
                        let xPos = cast(s64, nextPos[component]) + (cnDotPn * pn[component]) / divisor
                        cx[component] = cast(s64, tip[component]) - xPos
                    }

                    let cxNorm = cast #wrap (u64, cx[0] * cx[0] + cx[1] * cx[1] + cx[2] * cx[2])
                    let root   = cast #wrap (s64, intSqrt(cxNorm * pnNorm))
                    let cxU    = pnV * root
                    let cxV    = -pnU * root
                    if not remaining
                    {
                        fail InvalidFormatError{"Draco texture coordinate prediction runs out of orientations"}
                    }

                    remaining -= 1
                    let orientation = .orientations[remaining]
                    var u, v: u64
                    if orientation
                    {
                        u = cast #wrap (u64, xU) + cast #wrap (u64, cxU)
                        v = cast #wrap (u64, xV) + cast #wrap (u64, cxV)
                    }
                    else
                    {
                        u = cast #wrap (u64, xU) - cast #wrap (u64, cxU)
                        v = cast #wrap (u64, xV) - cast #wrap (u64, cxV)
                    }

                    prediction = [cast #wrap (s32, cast #wrap (s64, u) / divisor), cast #wrap (s32, cast #wrap (s64, v) / divisor)]
                    .originalValue(ref prediction[0], values + entry * 2)
                    continue
                }
            }

            // Without a usable triangle, the prediction is an earlier entry. The reference decoder
            // prefers the next corner's entry, else the previous entry, whatever the previous corner holds.
            if nextData < dataId
            {
                prediction = [values[nextData * 2], values[nextData * 2 + 1]]
            }
            else if dataId > 0
            {
                prediction = [values[(dataId - 1) * 2], values[(dataId - 1) * 2 + 1]]
            }

            .originalValue(ref prediction[0], values + entry * 2)
        }
    }

    // Predicts normals from the area-weighted normals of the faces around the entry's vertex.
    mtd geometricNormal(values: [*] s32, mapSize: u64, entryToPoint: [..] const u32) fail
        where ends .positions
    {
        if .components != 2
        {
            fail InvalidFormatError{"Draco normal prediction needs two components"}
        }

        // The position of the vertex of every corner, then zeros for a missing corner, gathered
        // once for the swings around every entry.
        .cachePositions(entryToPoint)
        let cornerCount = .view.cornerCount
        var cornerPositions: Array!{s32}
        cornerPositions.resize((cast(u64, cornerCount) + 1) * 3)
        let positions = cornerPositions.storage()
        for corner in cornerCount
        {
            let position = .positionOf(.dataOf(.view.vertex(corner)))
            let at       = cast(u64, corner) * 3
            positions[at]     = position[0]
            positions[at + 1] = position[1]
            positions[at + 2] = position[2]
        }

        let limit = cast(u64, cornerCount) + 1
        for entry in mapSize
        {
            let start   = .dataToCorner[entry]
            let center  = positions + cast(u64, Math.min(start, cornerCount)) * 3
            let centerX = cast(s64, center[0])
            let centerY = cast(s64, center[1])
            let centerZ = cast(s64, center[2])
            var normalX, normalY, normalZ: u64
            var corner  = start
            var left    = true
            var steps   = 0_u64
            while corner != Invalid
            {
                // The area-weighted normal of the face, in wrapping arithmetic as the reference decoder.
                let nextPos     = positions + cast(u64, Math.min(next(corner), cornerCount)) * 3
                let previousPos = positions + cast(u64, Math.min(previous(corner), cornerCount)) * 3
                let uX          = cast #wrap (u64, cast(s64, nextPos[0]) - centerX)
                let uY          = cast #wrap (u64, cast(s64, nextPos[1]) - centerY)
                let uZ          = cast #wrap (u64, cast(s64, nextPos[2]) - centerZ)
                let vX          = cast #wrap (u64, cast(s64, previousPos[0]) - centerX)
                let vY          = cast #wrap (u64, cast(s64, previousPos[1]) - centerY)
                let vZ          = cast #wrap (u64, cast(s64, previousPos[2]) - centerZ)
                normalX += uY * vZ - uZ * vY
                normalY += uZ * vX - uX * vZ
                normalZ += uX * vY - uY * vX

                if left
                {
                    corner = .view.swingLeft(corner)
                    if corner == Invalid
                    {
                        corner = .view.swingRight(start)
                        left   = false
                    }
                    else if corner == start
                    {
                        corner = Invalid
                    }
                }
                else
                {
                    corner = .view.swingRight(corner)
                }

                steps += 1
                if steps > limit
                {
                    fail InvalidFormatError{"Draco corners do not close around a vertex"}
                }
            }

            // The sum of absolute values saturates rather than overflows.
            var normal: [3] s64 = [cast #wrap (s64, normalX), cast #wrap (s64, normalY), cast #wrap (s64, normalZ)]
            var absSum = 0_s64
            for component in 3
            {
                let magnitude = normal[component] == Swag.S64.Min ? Swag.S64.Max : Math.abs(normal[component])
                absSum = magnitude > Swag.S64.Max - absSum ? Swag.S64.Max : absSum + magnitude
            }

            let upperBound = 1_s64 << 29
            if absSum > upperBound
            {
                let quotient = absSum / upperBound
                for component in 3
                {
                    normal[component] /= quotient
                }
            }

            var predicted: [3] s32 = [cast #wrap (s32, normal[0]), cast #wrap (s32, normal[1]), cast #wrap (s32, normal[2])]
            predicted = .octahedron.canonicalizeVector(predicted)
            if .flips.decodeBit()
            {
                for component in 3
                {
                    predicted[component] = 0 - predicted[component]
                }
            }

            var s, t: s32
            .octahedron.vectorToCoords(predicted, ref s, ref t)
            .canonicalValue(s, t, values + entry * 2)
        }
    }
}

// Rotation that brings a point into the bottom-left quadrant of the octahedron.
func rotationCount(s, t: s32)->s32
{
    if s == 0
    {
        return t == 0 ? 0 : (t > 0 ? 3 : 1)
    }

    if s > 0
    {
        return t >= 0 ? 2 : 1
    }

    return t <= 0 ? 0 : 3
}

func rotate(s, t: *s32, count: s32)
{
    let x = deref s
    let y = deref t
    switch count
    {
    case 1:
        deref s = y
        deref t = -x

    case 2:
        deref s = -x
        deref t = -y

    case 3:
        deref s = -y
        deref t = x
    }
}

// Integer square root, rounded down. The float root is within one of it, and the exact root
// below 2^32 is then found by comparing squares.
func intSqrt(number: u64)->u64
{
    var result = Math.min(cast(u64, Math.sqrt(cast(f64, number))), 0xFFFFFFFF)
    while result * result > number
    {
        result -= 1
    }

    while result < 0xFFFFFFFF and (result + 1) * (result + 1) <= number
    {
        result += 1
    }

    return result
}
