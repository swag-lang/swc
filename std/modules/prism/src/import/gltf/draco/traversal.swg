//! Format: Draco mesh attribute order, version 2.2.
//! Supported: The depth-first and maximum-prediction-degree traversals of edgebreaker meshes.
//! Role: This file orders the attribute values of a mesh as its encoder visited their vertices.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco mesh traversers, https://github.com/google/draco
// @NOTICE: /THIRDPARTY.md#draco

#global namespace Draco

using Core, Core.Errors

// The state of one traversal over a table. Each newly visited vertex receives the next attribute
// value: its point joins the sequence and the corner it was reached from is recorded.
struct Traversal
{
    view:            TableView
    encoding:        maybe *EncodingData
    faces:           [..] const u32 = []
    pointIds:        maybe *Array!{u32}
    visitedFaces:    Array!{bool}
    visitedVertices: Array!{bool}
    degrees:         Array!{u32}
    vertexLimit:     u32     // Vertices below it have a visited flag and a value slot.
    valueCount:      u32
    faceFlags:       maybe [*] bool
    vertexFlags:     maybe [*] bool
    points:          maybe [*] u32
    corners:         maybe [*] u32
    vertexToData:    maybe [*] u32
}

impl Traversal
{
    // Sizes the visited flags, and the sequences for the most values a traversal can visit: one
    // per vertex. [[Prism.Draco.Traversal.finish]] trims them to the values visited.
    mtd init()
    {
        let encoding = unwrap .encoding
        .visitedFaces.resize(cast(u64, .view.faceCount()))
        .visitedVertices.resize(cast(u64, .view.vertexCount))
        .vertexLimit = cast(u32, Math.min(.visitedVertices.count, encoding.vertexToData.count))
        .valueCount  = 0
        .pointIds!.resize(cast(u64, .vertexLimit))
        encoding.dataToCorner.resize(cast(u64, .vertexLimit))
        .faceFlags    = .visitedFaces.storage()
        .vertexFlags  = .visitedVertices.storage()
        .points       = .pointIds.storage()
        .corners      = encoding.dataToCorner.storage()
        .vertexToData = encoding.vertexToData.storage()
    }

    mtd finish()
        where ends any EncodingData.dataToCorner
    {
        let encoding = unwrap .encoding
        .pointIds!.resize(cast(u64, .valueCount))
        encoding.dataToCorner.resize(cast(u64, .valueCount))
        encoding.valueCount = .valueCount
    }

    #[Swag.Inline]
    mtd const isFaceVisited(corner: u32)->bool => corner == Invalid or .faceFlags![corner / 3]

    #[Swag.Inline]
    mtd const isVertexVisited(vertex: u32)->bool => .vertexFlags![vertex]

    // Visits `vertex` from `corner` unless it was visited already.
    #[Swag.Inline]
    mtd visit(vertex, corner: u32) fail
    {
        if vertex >= .vertexLimit
        {
            fail InvalidFormatError{"Draco traversal reaches an invalid vertex"}
        }

        if .vertexFlags![vertex]
        {
            return
        }

        .vertexFlags[vertex]   = true
        .points![.valueCount]  = .faces[corner]
        .corners![.valueCount] = corner
        .vertexToData![vertex] = .valueCount
        .valueCount += 1
    }

    #[Swag.Inline]
    mtd checkVertex(vertex: u32) fail
    {
        if cast(u64, vertex) >= .visitedVertices.count
        {
            fail InvalidFormatError{"Draco traversal reaches an invalid vertex"}
        }
    }

    // Walks every face in order, extending each unvisited one depth first.
    mtd depthFirst() fail
    {
        let view      = .view
        let faceFlags = .visitedFaces.storage()
        var stack: Array!{u32}
        for face in view.faceCount()
        {
            if faceFlags[face]
            {
                continue
            }

            // The next and previous corners of a face's first corner.
            let start = face * 3
            stack.count = 0
            stack.add(start)
            try .visit(view.vertex(start + 1), start + 1)
            try .visit(view.vertex(start + 2), start + 2)
            while stack.count
            {
                var corner = stack.storage()[stack.count - 1]
                if .isFaceVisited(corner)
                {
                    stack.count -= 1
                    continue
                }

                while true
                {
                    faceFlags[corner / 3] = true
                    let vertex = view.vertex(corner)
                    try .checkVertex(vertex)
                    if not .isVertexVisited(vertex)
                    {
                        let isOnBoundary = view.isOnBoundary(vertex)
                        try .visit(vertex, corner)
                        if not isOnBoundary
                        {
                            corner = view.rightCorner(corner)
                            if corner == Invalid
                            {
                                fail InvalidFormatError{"Draco interior vertex has an open edge"}
                            }

                            continue
                        }
                    }

                    let right = view.rightCorner(corner)
                    let left  = view.leftCorner(corner)
                    if .isFaceVisited(right)
                    {
                        if .isFaceVisited(left)
                        {
                            stack.count -= 1
                            break
                        }

                        corner = left
                    }
                    else if .isFaceVisited(left)
                    {
                        corner = right
                    }
                    else
                    {
                        stack.storage()[stack.count - 1] = left
                        stack.add(right)
                        break
                    }
                }
            }
        }
    }

    // Visits first the faces whose tip vertex the most visited neighbours can predict.
    mtd maxPredictionDegree() fail
        where ends .degrees
    {
        let faceFlags = .visitedFaces.storage()
        var stacks: [3] Array!{u32}
        .degrees.resize(cast(u64, .view.vertexCount))
        if .degrees.isEmpty()
        {
            return
        }

        for face in .view.faceCount()
        {
            let start = face * 3
            stacks[0].add(start)
            var bestPriority = 0_u64
            try .visit(.view.vertex(next(start)), next(start))
            try .visit(.view.vertex(previous(start)), previous(start))
            try .visit(.view.vertex(start), start)
            while true
            {
                // Pops the next corner from the stack of the lowest priority that holds one.
                var corner = Invalid
                for priority in bestPriority until 3
                {
                    if not stacks[priority].isEmpty()
                    {
                        corner       = stacks[priority].popBack()
                        bestPriority = priority
                        break
                    }
                }

                if corner == Invalid
                {
                    break
                }

                if .isFaceVisited(corner)
                {
                    continue
                }

                while true
                {
                    faceFlags[corner / 3] = true
                    try .visit(.view.vertex(corner), corner)
                    let right          = .view.rightCorner(corner)
                    let left           = .view.leftCorner(corner)
                    let isRightVisited = .isFaceVisited(right)
                    let isLeftVisited  = .isFaceVisited(left)
                    if not isLeftVisited
                    {
                        let priority = try .priorityOf(left)
                        if isRightVisited and priority <= bestPriority
                        {
                            corner = left
                            continue
                        }

                        stacks[priority].add(left)
                        bestPriority = Math.min(bestPriority, priority)
                    }

                    if not isRightVisited
                    {
                        let priority = try .priorityOf(right)
                        if priority <= bestPriority
                        {
                            corner = right
                            continue
                        }

                        stacks[priority].add(right)
                        bestPriority = Math.min(bestPriority, priority)
                    }

                    break
                }
            }
        }
    }

    // 0 when the tip vertex is visited, 1 when it was reached before, 2 otherwise.
    mtd priorityOf(corner: u32)->u64 fail
    {
        let tip = .view.vertex(corner)
        try .checkVertex(tip)
        if .isVertexVisited(tip)
        {
            return 0
        }

        .degrees[tip] += 1
        return .degrees[tip] > 1 ? 1 : 2
    }
}
