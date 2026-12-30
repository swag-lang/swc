//! Format: Draco mesh connectivity, version 2.2.
//! Supported: Sequential indices, and edgebreaker connectivity with the standard and valence traversals.
//! Not supported: The predictive traversal, which version 2.2 encoders no longer write.
//! Role: This file decodes the triangles of a mesh and the attribute seams cut through them.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco mesh decoders, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco
#global #[Swag.Safety(.Overflow, false)]

using Core, Core.Errors

// Edgebreaker topology symbols, as the traversal decoders return them.
const SymbolC       = 0_u32
const SymbolS       = 1_u32
const SymbolL       = 3_u32
const SymbolR       = 5_u32
const SymbolE       = 7_u32
const SymbolInvalid = 9_u32

const ValenceSymbols: [5] u32 = [SymbolC, SymbolS, SymbolL, SymbolR, SymbolE]

// A topology split joins the active corner of a split symbol with an earlier symbol's edge.
struct SplitEvent
{
    splitSymbol:  u32
    sourceSymbol: u32
    sourceEdge:   u32     // 0 is the left edge of the source face, 1 its right edge.
}

// Which attribute value each traversed vertex receives, and the corner it was reached from.
struct EncodingData
{
    dataToCorner: Array!{u32}
    vertexToData: Array!{u32}
    valueCount:   u32
}

impl EncodingData
{
    mtd init(vertexCount: u32)
        where ends .vertexToData
    {
        .dataToCorner.clear()
        .vertexToData.resize(cast(u64, vertexCount))
        .vertexToData.fill(0)
        .valueCount = 0
    }
}

// The connectivity of one attribute that has seams of its own.
struct AttributeData
{
    decoderId: s32 = -1
    table:     AttributeTable
    isConnectivityUsed: bool = true
    encoding:  EncodingData
}

impl Decoder
{
    // Reads the connectivity of a sequential mesh: plain or entropy-coded triangle indices.
    mtd decodeSequentialConnectivity() fail
        where ends .faces
    {
        let faceCount  = try .reader.readVarint32()
        let pointCount = try .reader.readVarint32()
        if faceCount > 0xFFFFFFFF_u32 / 3 or cast(u64, faceCount) > .reader.remaining() / 3
        {
            fail InvalidFormatError{"Draco face count exceeds its stream"}
        }

        try .checkLimits(faceCount, pointCount)
        .pointCount = pointCount
        .faces.resize(cast(u64, faceCount) * 3)
        let method = try .reader.readU8()
        if method == 0
        {
            try decodeSymbols(ref .reader, .faces.toSlice(), 1)

            // Each index is coded as a signed difference to the previous one, its sign in bit 0.
            var last = 0_s64
            for ref index in .faces
            {
                let difference = cast(s64, deref index >> 1)
                let value      = (deref index & 1) ? last - difference : last + difference
                if value < 0 or value >= cast(s64, pointCount)
                {
                    fail InvalidFormatError{"Draco triangle index is out of range"}
                }

                deref index = cast(u32, value)
                last        = value
            }

            return
        }

        for ref index in .faces
        {
            if pointCount < 256
            {
                deref index = cast(u32, try .reader.readU8())
            }
            else if pointCount < 65536
            {
                deref index = try .reader.readU16()
            }
            else if pointCount < (1 << 21)
            {
                deref index = try .reader.readVarint32()
            }
            else
            {
                deref index = try .reader.readU32()
            }

            if deref index >= pointCount
            {
                fail InvalidFormatError{"Draco triangle index is out of range"}
            }
        }
    }

    // Reads edgebreaker connectivity, then assigns points to corners from the attribute seams.
    mtd decodeEdgebreakerConnectivity() fail
    {
        let traversal = try .reader.readU8()
        switch traversal
        {
        case 0:  .isValence = false
        case 2:  .isValence = true
        case 1:  fail UnsupportedFormatError{"Draco predictive edgebreaker traversal is not supported"}
        default: fail InvalidFormatError{"Draco edgebreaker traversal is unknown"}
        }

        let encodedVertexCount = try .reader.readVarint32()
        let faceCount = try .reader.readVarint32()
        if faceCount > 0xFFFFFFFF_u32 / 3 or cast(u64, encodedVertexCount) > cast(u64, faceCount) * 3
        {
            fail InvalidFormatError{"Draco mesh has more vertices than corners"}
        }

        let vertices64 = cast(u64, encodedVertexCount)
        let maxEdges   = vertices64 ? vertices64 * (vertices64 - 1) / 2 : 0
        if maxEdges < cast(u64, faceCount) * 3 / 2
        {
            fail InvalidFormatError{"Draco mesh has more edges than its vertices allow"}
        }

        try .checkLimits(faceCount, encodedVertexCount)
        let attributeDataCount = try .reader.readU8()
        let symbolCount        = try .reader.readVarint32()
        if faceCount < symbolCount or cast(u64, faceCount) > cast(u64, symbolCount) + symbolCount / 3
        {
            fail InvalidFormatError{"Draco mesh face count does not match its symbols"}
        }

        let splitSymbolCount = try .reader.readVarint32()
        if splitSymbolCount > symbolCount
        {
            fail InvalidFormatError{"Draco mesh has more split symbols than symbols"}
        }

        .attributeData.resize(cast(u64, attributeDataCount))
        .table.reset(faceCount)
        .maxVertexCount = encodedVertexCount + splitSymbolCount
        .isVertexHole.resize(cast(u64, .maxVertexCount))
        .isVertexHole.fill(true)

        try .decodeSplits(faceCount)
        try .startTraversal(faceCount, attributeDataCount)
        let connectivityVertexCount = try .decodeTopology(symbolCount)

        for ref data in .attributeData
        {
            data.table.initEmpty(.table)
        }

        .decodeAttributeSeams()
        var fans: VertexFans
        if not .attributeData.isEmpty()
        {
            fans.build(.table)
        }

        for ref data in .attributeData
        {
            try data.table.recomputeVertices(.table, fans)
        }

        .positionEncoding.init(.table.vertexCount())
        for ref data in .attributeData
        {
            data.encoding.init(Math.max(cast(u32, data.table.vertexCorners.count), .table.vertexCount()))
        }

        try .assignPointsToCorners(connectivityVertexCount, fans)
    }

    // Reads the topology split events and the edge bit of each.
    mtd decodeSplits(faceCount: u32) fail
        where ends .splits
    {
        let splitCount = try .reader.readVarint32()
        if not splitCount
        {
            return
        }

        if splitCount > faceCount
        {
            fail InvalidFormatError{"Draco mesh has more topology splits than faces"}
        }

        var lastSource = 0_u32
        for _ in splitCount
        {
            var event: SplitEvent
            event.sourceSymbol = (try .reader.readVarint32()) + lastSource
            let delta = try .reader.readVarint32()
            if delta > event.sourceSymbol
            {
                fail InvalidFormatError{"Draco topology split precedes its source"}
            }

            event.splitSymbol = event.sourceSymbol - delta
            lastSource        = event.sourceSymbol
            .splits.add(event)
        }

        var bits = .reader.startBits()
        for ref event in .splits
        {
            event.sourceEdge = bits.readBit()
        }

        .reader.endBits(bits)
    }

    // Starts the traversal decoder after the split events and re-bases the main stream past it.
    mtd startTraversal(faceCount: u32, attributeDataCount: u8) fail
        where ends .seamDecoders
        where ends .valences
    {
        var buffer = .reader
        if not .isValence
        {
            let size = try buffer.readVarint64()
            .symbolBits = buffer.startBits()
            if size > buffer.remaining()
            {
                fail InvalidFormatError{"Draco traversal symbols exceed their stream"}
            }

            try buffer.skip(size)
        }

        try .startFaces.start(ref buffer)
        .seamDecoders.resize(cast(u64, attributeDataCount))
        for ref decoder in .seamDecoders
        {
            try decoder.start(ref buffer)
        }

        .reader = buffer
        if not .isValence
        {
            return
        }

        .valences.resize(cast(u64, .maxVertexCount))
        .lastSymbol    = Invalid
        .activeContext = -1
        for context in 6
        {
            let count = try .reader.readVarint32()
            if count > faceCount
            {
                fail InvalidFormatError{"Draco valence context has more symbols than faces"}
            }

            .contextSymbols[context].resize(cast(u64, count))
            .contextCounters[context] = cast(s64, count)
            try decodeSymbols(ref .reader, .contextSymbols[context].toSlice(), 1)
        }
    }

    mtd nextSymbol()->u32 fail
    {
        if not .isValence
        {
            if not .symbolBits.readBit()
            {
                return SymbolC
            }

            return SymbolS | ((try .symbolBits.readBits(2)) << 1)
        }

        if .activeContext < 0
        {
            .lastSymbol = SymbolE
            return SymbolE
        }

        let context = cast(u64, .activeContext)
        .contextCounters[context] -= 1
        let counter = .contextCounters[context]
        if counter < 0
        {
            return SymbolInvalid
        }

        let symbol = .contextSymbols[context][cast(u64, counter)]
        if symbol > 4
        {
            return SymbolInvalid
        }

        .lastSymbol = ValenceSymbols[symbol]
        return .lastSymbol
    }

    // The valence traversal picks the context of the next symbol from the valence of the vertex
    // the new active corner leaves.
    mtd activeCornerReached(corner: u32)
    {
        if not .isValence
        {
            return
        }

        let tip   = .table.vertex(corner)
        let after = .table.vertex(next(corner))
        let befor = .table.vertex(previous(corner))
        switch .lastSymbol
        {
        case SymbolC, SymbolS:
            .addValence(after, 1)
            .addValence(befor, 1)

        case SymbolR:
            .addValence(tip, 1)
            .addValence(after, 1)
            .addValence(befor, 2)

        case SymbolL:
            .addValence(tip, 1)
            .addValence(after, 2)
            .addValence(befor, 1)

        case SymbolE:
            .addValence(tip, 2)
            .addValence(after, 2)
            .addValence(befor, 2)
        }

        let valence = cast(u64, after) < .valences.count ? .valences[after] : 0
        .activeContext = Math.clamp(valence, 2, 7) - 2
    }

    #[Swag.Inline]
    mtd addValence(vertex: u32, amount: s64)
    {
        if cast(u64, vertex) < .valences.count
        {
            .valences[vertex] += amount
        }
    }

    mtd mergeValences(target, source: u32)
    {
        if .isValence and cast(u64, source) < .valences.count
        {
            .addValence(target, .valences[source])
        }
    }

    // Returns the split events whose source is `encoderSymbol`, last first, as the active corners
    // they open. Fails when an event was skipped.
    mtd openSplits(encoderSymbol, symbolCount: u32, stack: Array!{u32}) fail
    {
        while .splits.count
        {
            let event = .splits.back()
            if event.sourceSymbol > encoderSymbol
            {
                fail InvalidFormatError{"Draco topology split was not reached"}
            }

            if event.sourceSymbol != encoderSymbol
            {
                return
            }

            discard .splits.popBack()
            if event.splitSymbol >= 0x80000000
            {
                fail InvalidFormatError{"Draco topology split symbol is out of range"}
            }

            let top    = stack.back()
            let corner = event.sourceEdge ? next(top) : previous(top)
            let symbol = cast(s64, symbolCount) - cast(s64, event.splitSymbol) - 1
            if symbol >= 0 and symbol < cast(s64, .splitCorners.count)
            {
                .splitCorners[cast(u64, symbol)] = corner
            }
        }
    }

    // Rebuilds the corner table from the edgebreaker symbols. Returns the number of vertices that
    // remain once merged vertices are compacted.
    mtd decodeTopology(symbolCount: u32)->u32 fail
        where ends .splitCorners
        where ends .table.vertexCorners
    {
        var stack:  Array!{u32}
        var merged: Array!{u32}
        let removeMerged = .attributeData.isEmpty()
        let limit        = cast(u64, .table.cornerCount()) + 1
        .splitCorners.resize(cast(u64, symbolCount))
        .splitCorners.fill(Invalid)

        var faceCount = 0_u32
        for symbolId in symbolCount
        {
            let face   = faceCount
            let corner = face * 3
            faceCount += 1
            var checkSplits = false
            let symbol      = try .nextSymbol()
            switch symbol
            {
            case SymbolC:
                if stack.isEmpty()
                {
                    fail InvalidFormatError{"Draco C symbol has no active edge"}
                }

                let cornerA = stack.back()
                let vertexX = .table.vertex(next(cornerA))
                let cornerB = next(.table.leftMostCorner(vertexX))
                if cornerB == Invalid or
                   cornerA == cornerB or
                   .table.opposite(cornerA) != Invalid or
                   .table.opposite(cornerB) != Invalid
                {
                    fail InvalidFormatError{"Draco C symbol closes an invalid edge"}
                }

                .table.setOpposites(cornerA, corner + 1)
                .table.setOpposites(cornerB, corner + 2)
                let vertexAPrevious = .table.vertex(previous(cornerA))
                let vertexBNext     = .table.vertex(next(cornerB))
                if vertexX == vertexAPrevious or vertexX == vertexBNext
                {
                    fail InvalidFormatError{"Draco C symbol makes a degenerate face"}
                }

                .table.mapCorner(corner, vertexX)
                .table.mapCorner(corner + 1, vertexBNext)
                .table.mapCorner(corner + 2, vertexAPrevious)
                .table.setLeftMostCorner(vertexAPrevious, corner + 2)
                if cast(u64, vertexX) < .isVertexHole.count
                {
                    .isVertexHole[vertexX] = false
                }

                deref stack.backPtr() = corner

            case SymbolR, SymbolL:
                if stack.isEmpty()
                {
                    fail InvalidFormatError{"Draco L or R symbol has no active edge"}
                }

                let cornerA = stack.back()
                if .table.opposite(cornerA) != Invalid
                {
                    fail InvalidFormatError{"Draco L or R symbol reuses an edge"}
                }

                let isRight        = symbol == SymbolR
                let oppositeCorner = isRight ? corner + 2 : corner + 1
                let cornerL        = isRight ? corner + 1 : corner
                let cornerR        = isRight ? corner : corner + 2
                .table.setOpposites(oppositeCorner, cornerA)
                let newVertex = .table.addVertex()
                if .table.vertexCount() > .maxVertexCount
                {
                    fail InvalidFormatError{"Draco mesh creates more vertices than it declares"}
                }

                .table.mapCorner(oppositeCorner, newVertex)
                .table.setLeftMostCorner(newVertex, oppositeCorner)
                let vertexR = .table.vertex(previous(cornerA))
                .table.mapCorner(cornerR, vertexR)
                .table.setLeftMostCorner(vertexR, cornerR)
                .table.mapCorner(cornerL, .table.vertex(next(cornerA)))
                deref stack.backPtr() = corner
                checkSplits = true

            case SymbolS:
                if stack.isEmpty()
                {
                    fail InvalidFormatError{"Draco S symbol has no active edge"}
                }

                let cornerB = stack.popBack()
                let opened  = .splitCorners[symbolId]
                if opened != Invalid
                {
                    stack.add(opened)
                }

                if stack.isEmpty()
                {
                    fail InvalidFormatError{"Draco S symbol has no second active edge"}
                }

                let cornerA = stack.back()
                if cornerA == cornerB or
                   .table.opposite(cornerA) != Invalid or
                   .table.opposite(cornerB) != Invalid
                {
                    fail InvalidFormatError{"Draco S symbol joins invalid edges"}
                }

                .table.setOpposites(cornerA, corner + 2)
                .table.setOpposites(cornerB, corner + 1)
                let vertexP = .table.vertex(previous(cornerA))
                .table.mapCorner(corner, vertexP)
                .table.mapCorner(corner + 1, .table.vertex(next(cornerA)))
                let vertexBPrevious = .table.vertex(previous(cornerB))
                .table.mapCorner(corner + 2, vertexBPrevious)
                .table.setLeftMostCorner(vertexBPrevious, corner + 2)

                // The vertex at the end of the second edge is the same as the first one's: merge it.
                var cornerN = next(cornerB)
                let vertexN = .table.vertex(cornerN)
                let firstN  = cornerN
                var steps   = 0_u64
                .mergeValences(vertexP, vertexN)
                .table.setLeftMostCorner(vertexP, .table.leftMostCorner(vertexN))
                while cornerN != Invalid
                {
                    .table.mapCorner(cornerN, vertexP)
                    cornerN = .table.swingLeft(cornerN)
                    steps   += 1
                    if cornerN == firstN or steps > limit
                    {
                        fail InvalidFormatError{"Draco S symbol merges a closed vertex"}
                    }
                }

                .table.setLeftMostCorner(vertexN, Invalid)
                if removeMerged
                {
                    merged.add(vertexN)
                }

                deref stack.backPtr() = corner

            case SymbolE:
                let firstVertex = .table.addVertex()
                discard .table.addVertex()
                discard .table.addVertex()
                if .table.vertexCount() > .maxVertexCount
                {
                    fail InvalidFormatError{"Draco mesh creates more vertices than it declares"}
                }

                for index in 3_u32
                {
                    .table.mapCorner(corner + index, firstVertex + index)
                    .table.setLeftMostCorner(firstVertex + index, corner + index)
                }

                stack.add(corner)
                checkSplits = true

            default:
                fail InvalidFormatError{"Draco edgebreaker symbol is invalid"}
            }

            .activeCornerReached(stack.back())
            if checkSplits
            {
                try .openSplits(symbolCount - symbolId - 1, symbolCount, stack)
            }
        }

        if .table.vertexCount() > .maxVertexCount
        {
            fail InvalidFormatError{"Draco mesh creates more vertices than it declares"}
        }

        // Every edge still active starts a new component; its start face may be an interior one.
        while not stack.isEmpty()
        {
            let corner = stack.popBack()
            if not .startFaces.decodeBit()
            {
                continue
            }

            if faceCount >= .table.faceCount()
            {
                fail InvalidFormatError{"Draco mesh has more start faces than faces"}
            }

            let vertexN = .table.vertex(next(corner))
            let cornerB = next(.table.leftMostCorner(vertexN))
            let vertexX = .table.vertex(next(cornerB))
            let cornerC = next(.table.leftMostCorner(vertexX))
            if cornerB == Invalid or
               cornerC == Invalid or
               corner == cornerB or
               corner == cornerC or
               cornerB == cornerC
            {
                fail InvalidFormatError{"Draco interior start face is degenerate"}
            }

            if .table.opposite(corner) != Invalid or
               .table.opposite(cornerB) != Invalid or
               .table.opposite(cornerC) != Invalid
            {
                fail InvalidFormatError{"Draco interior start face reuses an edge"}
            }

            let vertexP   = .table.vertex(next(cornerC))
            let newCorner = faceCount * 3
            faceCount += 1
            .table.setOpposites(newCorner, corner)
            .table.setOpposites(newCorner + 1, cornerB)
            .table.setOpposites(newCorner + 2, cornerC)
            .table.mapCorner(newCorner, vertexX)
            .table.mapCorner(newCorner + 1, vertexP)
            .table.mapCorner(newCorner + 2, vertexN)
            for index in 3_u32
            {
                let vertex = .table.vertex(newCorner + index)
                if cast(u64, vertex) < .isVertexHole.count
                {
                    .isVertexHole[vertex] = false
                }
            }
        }

        if faceCount != .table.faceCount()
        {
            fail InvalidFormatError{"Draco mesh decodes fewer faces than it declares"}
        }

        // Without attribute data, merged vertices are filled with the last live vertices.
        var vertexCount = .table.vertexCount()
        for invalidVertex in merged
        {
            var source = vertexCount - 1
            while vertexCount and .table.leftMostCorner(source) == Invalid
            {
                vertexCount -= 1
                source      = vertexCount - 1
            }

            if not vertexCount or source < invalidVertex
            {
                continue
            }

            let start = .table.leftMostCorner(source)
            var walk  = start
            var left  = true
            var steps = 0_u64
            while walk != Invalid
            {
                if .table.vertex(walk) != source
                {
                    fail InvalidFormatError{"Draco merged vertex has foreign corners"}
                }

                .table.mapCorner(walk, invalidVertex)
                if left
                {
                    walk = .table.swingLeft(walk)
                    if walk == Invalid
                    {
                        walk = .table.swingRight(start)
                        left = false
                    }
                    else if walk == start
                    {
                        walk = Invalid
                    }
                }
                else
                {
                    walk = .table.swingRight(walk)
                }

                steps += 1
                if steps > limit
                {
                    fail InvalidFormatError{"Draco corners do not close around a vertex"}
                }
            }

            .table.setLeftMostCorner(invalidVertex, start)
            .table.setLeftMostCorner(source, Invalid)
            if cast(u64, source) < .isVertexHole.count and cast(u64, invalidVertex) < .isVertexHole.count
            {
                .isVertexHole[invalidVertex] = .isVertexHole[source]
                .isVertexHole[source]        = false
            }

            vertexCount -= 1
        }

        return vertexCount
    }

    // Reads, for every interior edge seen first from its corner, whether each attribute has a seam
    // there. Boundary edges are seams of every attribute. Each attribute codes its seams in a
    // stream of its own, one bit per such edge, so the attributes are read one after the other.
    mtd decodeAttributeSeams()
    {
        if .attributeData.isEmpty()
        {
            return
        }

        // The boundary corners and the corners whose edge is coded, listed once for every
        // attribute without a branch on each corner.
        let opposites       = .table.opposites.storage()
        let cornerCount     = .table.cornerCount()
        var boundaries, coded:         Array!{u32}
        let boundaryCorners = boundaries.emplaceAddress(cornerCount)
        let codedCorners    = coded.emplaceAddress(cornerCount)
        var boundaryCount, codedCount: u64
        for corner in cornerCount
        {
            let opposite = opposites[corner]
            boundaryCorners[boundaryCount] = corner
            codedCorners[codedCount]       = corner
            boundaryCount                  += cast(u64, opposite == Invalid)
            codedCount                     += cast(u64, opposite != Invalid) & cast(u64, opposite / 3 >= corner / 3)
        }

        var bits: Array!{bool}
        bits.resize(codedCount)
        let isSeam = bits.storage()
        for ref data, index in .attributeData
        {
            for at in boundaryCount
            {
                data.table.markSeamCorner(.table, boundaryCorners[at])
            }

            .seamDecoders[index].decodeInto(bits.toSlice())
            for at in codedCount where isSeam[at]
            {
                data.table.addSeamEdge(.table, codedCorners[at])
            }
        }
    }

    // Gives every corner its point: corners around a vertex share a point until an attribute seam
    // separates them.
    mtd assignPointsToCorners(connectivityVertexCount: u32, fans: VertexFans) fail
        where ends .faces
    {
        let cornerCount = .table.cornerCount()
        .faces.resize(cast(u64, cornerCount))
        let points = .faces.storage()
        let base   = .table.view()
        if .attributeData.isEmpty()
        {
            for corner in cornerCount
            {
                points[corner] = base.vertices[corner]
            }

            .pointCount = connectivityVertexCount
            return
        }

        // The attribute vertex of every corner, one array per attribute.
        var attributeTables: Array!{#type [*] const u32}
        for data in .attributeData
        {
            attributeTables.add(data.table.cornerToVertex.storage())
        }

        let tables     = attributeTables.storage()
        let tableCount = attributeTables.count
        let limit      = cast(u64, cornerCount) + 1
        var pointCount = 0_u32
        for vertex in base.vertexCount
        {
            let corner = base.leftMost[vertex]
            if corner == Invalid
            {
                continue
            }

            let fanKind  = fans.kinds[vertex]
            let fan      = fans.corners.storage() + fans.starts[vertex]
            let fanCount = cast(u64, fans.starts[vertex + 1] - fans.starts[vertex])
            var first    = corner
            if cast(u64, vertex) < .isVertexHole.count and not .isVertexHole[vertex]
            {
                // An interior vertex starts at a seam, so that the walk below meets it last.
                for data, index in .attributeData
                {
                    if not data.table.isVertexOnSeam(base.vertices[corner])
                    {
                        continue
                    }

                    let vertices        = tables[index]
                    let attributeVertex = vertices[corner]
                    if fanKind == FanChain or fanKind == FanCycle
                    {
                        var isFanFound = false
                        for at in 1 until fanCount where vertices[fan[at]] != attributeVertex
                        {
                            first      = fan[at]
                            isFanFound = true
                            break
                        }

                        if isFanFound
                        {
                            break
                        }

                        if fanKind == FanChain
                        {
                            fail InvalidFormatError{"Draco interior vertex is open"}
                        }

                        continue
                    }

                    var swung   = base.swingRight(corner)
                    var isFound = false
                    var steps   = 0_u64
                    while swung != corner
                    {
                        if swung == Invalid or steps > limit
                        {
                            fail InvalidFormatError{"Draco interior vertex is open"}
                        }

                        if vertices[swung] != attributeVertex
                        {
                            first   = swung
                            isFound = true
                            break
                        }

                        swung = base.swingRight(swung)
                        steps += 1
                    }

                    if isFound
                    {
                        break
                    }
                }
            }

            points[first] = pointCount
            pointCount    += 1

            // The swing from `first` follows the gathered fan from where `first` sits in it.
            let position = fans.find(vertex, first, corner)
            if position != Swag.U64.Max
            {
                var before = first
                for step in 1 until fanCount
                {
                    let at     = position + step
                    let walk   = fan[at < fanCount ? at : at - fanCount]
                    var isSeam = false
                    for index in tableCount
                    {
                        if tables[index][walk] != tables[index][before]
                        {
                            isSeam = true
                            break
                        }
                    }

                    if isSeam
                    {
                        points[walk] = pointCount
                        pointCount   += 1
                    }
                    else
                    {
                        points[walk] = points[before]
                    }

                    before = walk
                }

                continue
            }

            var before = first
            var walk   = base.swingRight(first)
            var steps  = 0_u64
            while walk != Invalid and walk != first
            {
                var isSeam = false
                for index in tableCount
                {
                    if tables[index][walk] != tables[index][before]
                    {
                        isSeam = true
                        break
                    }
                }

                if isSeam
                {
                    points[walk] = pointCount
                    pointCount   += 1
                }
                else
                {
                    points[walk] = points[before]
                }

                before = walk
                walk   = base.swingRight(walk)
                steps  += 1
                if steps > limit
                {
                    fail InvalidFormatError{"Draco corners do not close around a vertex"}
                }
            }
        }

        .pointCount = pointCount
    }
}
