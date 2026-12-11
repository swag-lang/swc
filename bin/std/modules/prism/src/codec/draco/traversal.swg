//! Format: Draco mesh attribute order, version 2.2.
//! Supported: The depth-first and maximum-prediction-degree traversals of edgebreaker meshes.
//! Role: This file orders the attribute values of a mesh as its encoder visited their vertices.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco mesh traversers, https://github.com/google/draco
// @NOTICE: /bin/THIRDPARTY.md#draco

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
}

impl Traversal
{
    mtd init()
    {
        .visitedFaces.resize(cast(u64, .view.faceCount()))
        .visitedVertices.resize(cast(u64, .view.vertexCount()))
    }

    #[Swag.Inline]
    mtd const isFaceVisited(corner: u32)->bool
    {
        if corner == Invalid
        {
            return true
        }

        return .visitedFaces[corner / 3]
    }

    #[Swag.Inline]
    mtd const isVertexVisited(vertex: u32)->bool => .visitedVertices[vertex]

    // Visits `vertex` from `corner` unless it was visited already.
    mtd visit(vertex, corner: u32) fail
    {
        let encoding = unwrap .encoding
        if cast(u64, vertex) >= .visitedVertices.count or cast(u64, vertex) >= encoding.vertexToData.count
        {
            fail InvalidFormatError{"Draco traversal reaches an invalid vertex"}
        }

        if .visitedVertices[vertex]
        {
            return
        }

        .visitedVertices[vertex] = true
        .pointIds!.add(.faces[corner])
        encoding.dataToCorner.add(corner)
        encoding.vertexToData[vertex] = encoding.valueCount
        encoding.valueCount += 1
    }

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
        var stack: Array!{u32}
        for face in .view.faceCount()
        {
            if .visitedFaces[face]
            {
                continue
            }

            let start = face * 3
            stack.clear()
            stack.add(start)
            try .visit(.view.vertex(next(start)), next(start))
            try .visit(.view.vertex(previous(start)), previous(start))
            while not stack.isEmpty()
            {
                var corner = stack.back()
                if .isFaceVisited(corner)
                {
                    discard stack.popBack()
                    continue
                }

                while true
                {
                    .visitedFaces[corner / 3] = true
                    let vertex = .view.vertex(corner)
                    try .checkVertex(vertex)
                    if not .isVertexVisited(vertex)
                    {
                        let isOnBoundary = .view.isOnBoundary(vertex)
                        try .visit(vertex, corner)
                        if not isOnBoundary
                        {
                            corner = .view.rightCorner(corner)
                            if corner == Invalid
                            {
                                fail InvalidFormatError{"Draco interior vertex has an open edge"}
                            }

                            continue
                        }
                    }

                    let right = .view.rightCorner(corner)
                    let left  = .view.leftCorner(corner)
                    if .isFaceVisited(right)
                    {
                        if .isFaceVisited(left)
                        {
                            discard stack.popBack()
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
                        deref stack.backPtr() = left
                        stack.add(right)
                        break
                    }
                }
            }
        }
    }

    // Visits first the faces whose tip vertex the most visited neighbours can predict.
    mtd maxPredictionDegree() fail
    {
        var stacks: [3] Array!{u32}
        .degrees.resize(cast(u64, .view.vertexCount()))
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
                    .visitedFaces[corner / 3] = true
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
