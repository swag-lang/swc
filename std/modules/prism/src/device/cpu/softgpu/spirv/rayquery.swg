#global namespace SoftGpu.Spirv

// The results must not depend on the optimizer, and a value that is not a number must stay one.
#global #[Swag.StrictFloat]

using Swag, Core

// A ray query variable holds one word: the number of its state among the queries of its lane, plus
// one, or zero before its first initialization.
//
// An instruction `Ins.RayQuery` is `[op, spvOp, d, q, x0, x1, x2, x3, x4, x5, x6]`: `d` is the result
// or `NoValue`, `q` the pointer to the variable, and the others are the operands that follow the query
// in the SPIR-V instruction. `OpConvertUToAccelerationStructureKHR` has its operand at `q`.
const RayLen = 11_u32

// An acceleration structure value holds three words: a descriptor (its two words) and zero, or an
// address (low word first) and one.
const StructureWords = 3_u32

// Values of the `Intersection` operand, and results of `OpRayQueryGetIntersectionTypeKHR`.
const RayCandidate          = 0_u32
const RayCandidateTriangle  = 0_u32
const RayCandidateBox       = 1_u32
const RayCommittedTriangle  = 1_u32
const RayCommittedGenerated = 2_u32

// Returns whether an opcode is an instruction on ray queries or acceleration structures in a function.
func isRayOp(opcode: SpvOp)->bool
{
    return opcode == SpvOp.ConvertUToAccelerationStructureKHR or
           (opcode >= SpvOp.RayQueryInitializeKHR and opcode <= SpvOp.RayQueryProceedKHR) or
           opcode == SpvOp.RayQueryGetIntersectionTypeKHR or
           (opcode >= SpvOp.RayQueryGetRayTMinKHR and opcode <= SpvOp.RayQueryGetIntersectionWorldToObjectKHR)
}

// Returns whether an opcode reads a property of the candidate or committed intersection of a query.
func isIntersectionGetter(opcode: SpvOp)->bool
{
    switch opcode
    {
    case SpvOp.RayQueryGetIntersectionTypeKHR, SpvOp.RayQueryGetIntersectionTKHR,
         SpvOp.RayQueryGetIntersectionInstanceCustomIndexKHR,
         SpvOp.RayQueryGetIntersectionInstanceIdKHR,
         SpvOp.RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
         SpvOp.RayQueryGetIntersectionGeometryIndexKHR,
         SpvOp.RayQueryGetIntersectionPrimitiveIndexKHR,
         SpvOp.RayQueryGetIntersectionBarycentricsKHR, SpvOp.RayQueryGetIntersectionFrontFaceKHR,
         SpvOp.RayQueryGetIntersectionObjectRayDirectionKHR,
         SpvOp.RayQueryGetIntersectionObjectRayOriginKHR,
         SpvOp.RayQueryGetIntersectionObjectToWorldKHR,
         SpvOp.RayQueryGetIntersectionWorldToObjectKHR:
        return true

    default: return false
    }
}

impl Decoder
{
    // Emits an instruction on a ray query or an acceleration structure.
    mtd emitRay(at, len: u32, opcode: SpvOp)
        where ends any Module.code
        where ends any Module.sites
    {
        let result = producesValue(opcode)
        let first  = result ? 3_u32 : 1
        .emitIns(.RayQuery, [cast(u32, opcode), result ? .operand(at, 2) : NoValue])
        for i in RayLen - 3
        {
            .emit(first + i < len ? .operand(at, first + i) : 0)
        }
    }
}

impl Machine
{
    // Returns the state of the query that a pointer designates, or null before its initialization.
    // With `create`, a query without a state receives one.
    mtd queryAt(mod: *const Module, lane: *Lane, w0, w1: u32, create: bool)->maybe *SoftGpu.Ray.Query
        where result from lane
        where ends lane.queries
    {
        if (w0 & 15) != SpaceLocal or not mod.holdsVariables(w1, 1)
        {
            return null
        }

        let handle = lane.mem[w1]
        if handle and handle <= lane.queryCount
        {
            return ref lane.queries[handle - 1]
        }

        if not create
        {
            return null
        }

        if lane.queryCount == lane.queries.count
        {
            lane.queries.resize(lane.queries.count + 1)
        }

        lane.queryCount += 1
        lane.mem[w1]    = lane.queryCount
        return ref lane.queries[lane.queryCount - 1]
    }

    // Returns the scene that the acceleration structure value at `slot` names, or null.
    mtd sceneAt(mod: *const Module, bindings: IBindings, lane: *Lane, slot: u32)->maybe *const SoftGpu.Ray.TopLevel
    {
        let w0 = lane.mem[slot]
        let w1 = lane.mem[slot + 1]
        if lane.mem[slot + 2]
        {
            return bindings.accelerationStructureAt(Math.make64(w1, w0))
        }

        if (w0 & 15) != SpaceDesc or (w0 >> 4) >= mod.resources.count
        {
            return null
        }

        let resource = ref mod.resources[w0 >> 4]
        return bindings.accelerationStructure(resource.set, resource.binding, w1)
    }

    // Executes an `Ins.RayQuery` instruction. One on a query without the state that it needs gives
    // zeros, or does nothing.
    mtd execRay(mod: *const Module, bindings: IBindings, lane: *Lane, rec: [*] u32)
        where ends .faults
        where ends lane.queries
    {
        let mem    = lane.mem.storage()
        let memf   = asF32(mem)
        let opcode = cast(SpvOp, rec[1])
        let d      = rec[2]
        if opcode == SpvOp.ConvertUToAccelerationStructureKHR
        {
            mem[d]     = mem[rec[3]]
            mem[d + 1] = mem[rec[3] + 1]
            mem[d + 2] = 1
            return
        }

        let query = .queryAt(mod, lane, mem[rec[3]], mem[rec[3] + 1], opcode == SpvOp.RayQueryInitializeKHR)
        if query == null
        {
            if d != NoValue
            {
                Memory.clear(mem + d, rayResultWords(opcode) * 4)
            }

            return
        }

        switch opcode
        {
        case SpvOp.RayQueryInitializeKHR:
            let scene     = .sceneAt(mod, bindings, lane, rec[4])
            let origin    = rec[7]
            let direction = rec[9]
            if mod.checked and
               scene == null and
               anyUnset(lane.unset.storage(), rec[4], StructureWords) == 0
            {
                .reportRay(mod, lane, "traces an acceleration structure that is not bound or not built")
            }

            // `rec[10]` is the last operand, the end of the ray.
            query.begin(scene, mem[rec[5]], mem[rec[6]], [memf[origin], memf[origin + 1], memf[origin + 2]], memf[rec[8]], [memf[direction], memf[direction + 1], memf[direction + 2]], memf[rec[10]])

        case SpvOp.RayQueryProceedKHR:
            mem[d] = query.proceed() ? 1 : 0

        case SpvOp.RayQueryTerminateKHR:
            query.terminate()

        case SpvOp.RayQueryConfirmIntersectionKHR:
            query.confirm()

        case SpvOp.RayQueryGenerateIntersectionKHR:
            query.generate(memf[rec[4]])

        case SpvOp.RayQueryGetRayTMinKHR:
            memf[d] = query.tMin

        case SpvOp.RayQueryGetRayFlagsKHR:
            mem[d] = query.flags

        case SpvOp.RayQueryGetWorldRayDirectionKHR:
            Memory.copy(mem + d, ref query.ray.direction, 12)

        case SpvOp.RayQueryGetWorldRayOriginKHR:
            Memory.copy(mem + d, ref query.ray.origin, 12)

        case SpvOp.RayQueryGetIntersectionCandidateAABBOpaqueKHR:
            mem[d] = query.candidate.opaque ? 1 : 0

        default:
            .readIntersection(query, opcode, mem[rec[4]] != RayCandidate, mem + d)
        }
    }

    // Reads a property of the committed or candidate intersection of a query, zero without one.
    mtd readIntersection(query: *const SoftGpu.Ray.Query, opcode: SpvOp, committed: bool, result: [*] u32)
    {
        let hit = committed ? ref query.committed : ref query.candidate
        if hit.kind == .None
        {
            Memory.clear(result, rayResultWords(opcode) * 4)
            return
        }

        let instance = query.instanceOf(hit)
        switch opcode
        {
        case SpvOp.RayQueryGetIntersectionTypeKHR:
            let triangle = hit.kind == .Triangle
            result[0] = committed ? (triangle ? RayCommittedTriangle : RayCommittedGenerated) : (triangle ? RayCandidateTriangle : RayCandidateBox)

        case SpvOp.RayQueryGetIntersectionTKHR:
            result[0] = cast #bit (u32, hit.t)

        case SpvOp.RayQueryGetIntersectionInstanceCustomIndexKHR:
            result[0] = instance.customIndex

        case SpvOp.RayQueryGetIntersectionInstanceIdKHR:
            result[0] = hit.instance

        case SpvOp.RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR:
            result[0] = instance.hitOffset

        case SpvOp.RayQueryGetIntersectionGeometryIndexKHR:
            result[0] = hit.geometry

        case SpvOp.RayQueryGetIntersectionPrimitiveIndexKHR:
            result[0] = hit.primitive

        case SpvOp.RayQueryGetIntersectionBarycentricsKHR:
            result[0] = cast #bit (u32, hit.u)
            result[1] = cast #bit (u32, hit.v)

        case SpvOp.RayQueryGetIntersectionFrontFaceKHR:
            result[0] = hit.front ? 1 : 0

        case SpvOp.RayQueryGetIntersectionObjectRayDirectionKHR:
            let ray = query.objectRay(hit)
            Memory.copy(result, ref ray.direction, 12)

        case SpvOp.RayQueryGetIntersectionObjectRayOriginKHR:
            let ray = query.objectRay(hit)
            Memory.copy(result, ref ray.origin, 12)

        case SpvOp.RayQueryGetIntersectionObjectToWorldKHR,
             SpvOp.RayQueryGetIntersectionWorldToObjectKHR:

            // Four columns of three rows, from three rows of four columns.
            let rows = opcode == SpvOp.RayQueryGetIntersectionObjectToWorldKHR ? instance.toWorld : instance.toObject
            for column in 4
            {
                for row in 3
                {
                    result[column * 3 + row] = cast #bit (u32, rows[row * 4 + column])
                }
            }

        default:
            break
        }
    }

    // Records a fault of a ray query.
    mtd reportRay(mod: *const Module, lane: *Lane, detail: string)
        where ends .faults
    {
        if let fault = .report(mod, lane, .RayQuery)
        {
            fault.detail = detail
        }
    }

    // Checks an `Ins.RayQuery` instruction, and writes the masks of its result.
    mtd checkRay(mod: *const Module, lane: *Lane, rec: [*] u32)
        where ends .faults
        where ends lane.queries
    {
        let mem    = lane.mem.storage()
        let memf   = asF32(mem)
        let unset  = lane.unset.storage()
        let opcode = cast(SpvOp, rec[1])
        let d      = rec[2]
        let q      = rec[3]
        if opcode == SpvOp.ConvertUToAccelerationStructureKHR
        {
            Memory.copy(unset + d, unset + q, 8)
            unset[d + 2] = 0
            return
        }

        if d != NoValue
        {
            fillUnset(unset + d, rayResultWords(opcode), 0)
        }

        if (unset[q] | unset[q + 1]) != 0
        {
            .reportUnset(mod, lane, "uses a ray query at an address that was never set")
            return
        }

        let state = .unsetAt(lane, mem[q], mem[q + 1], 1)
        if opcode == SpvOp.RayQueryInitializeKHR
        {
            if state
            {
                state[0] = 0
            }

            .checkRayOperands(mod, lane, rec)
            return
        }

        let query = .queryAt(mod, lane, mem[q], mem[q + 1], false)
        if query == null or state == null or state[0] != 0
        {
            .reportRay(mod, lane, "uses a ray query before its initialization")
            return
        }

        switch opcode
        {
        case SpvOp.RayQueryConfirmIntersectionKHR:
            if query.candidate.kind != .Triangle
            {
                .reportRay(mod, lane, "confirms without a candidate triangle")
            }

        case SpvOp.RayQueryGenerateIntersectionKHR:
            if query.candidate.kind != .Box
            {
                .reportRay(mod, lane, "generates a hit without a candidate box")
            }
            else if unset[rec[4]] != 0
            {
                .reportUnset(mod, lane, "generates a hit at a distance that was never set")
            }
            else if not query.accepts(memf[rec[4]])
            {
                .reportRay(mod, lane, "generates a hit outside the interval of the ray")
            }

        case SpvOp.RayQueryGetIntersectionCandidateAABBOpaqueKHR:
            if query.candidate.kind != .Box
            {
                .reportRay(mod, lane, "reads a candidate box without one")
            }

        default:
            if isIntersectionGetter(opcode)
            {
                .checkIntersection(mod, lane, query, opcode, mem[rec[4]] != RayCandidate)
            }
        }
    }

    // Checks that a query has the intersection whose property an instruction reads.
    mtd checkIntersection(mod: *const Module, lane: *Lane, query: *const SoftGpu.Ray.Query, opcode: SpvOp, committed: bool)
        where ends .faults
    {
        let kind = committed ? query.committed.kind : query.candidate.kind
        if kind == .None
        {
            // Whether there is a committed intersection is what its type tells.
            if not committed
            {
                .reportRay(mod, lane, "reads the candidate intersection without one")
            }
            else if opcode != SpvOp.RayQueryGetIntersectionTypeKHR
            {
                .reportRay(mod, lane, "reads the committed intersection without one")
            }

            return
        }

        if kind == .Triangle
        {
            return
        }

        if opcode == SpvOp.RayQueryGetIntersectionBarycentricsKHR or opcode == SpvOp.RayQueryGetIntersectionFrontFaceKHR
        {
            .reportRay(mod, lane, "reads a property of a triangle from a box")
        }
        else if opcode == SpvOp.RayQueryGetIntersectionTKHR and not committed
        {
            .reportRay(mod, lane, "reads the distance of a candidate box, which has none")
        }
    }

    // Checks the operands of `OpRayQueryInitializeKHR`.
    mtd checkRayOperands(mod: *const Module, lane: *Lane, rec: [*] u32)
        where ends .faults
    {
        let unset     = lane.unset.storage()
        let origin    = rec[7]
        let direction = rec[9]
        let operands  = anyUnset(unset, rec[4], StructureWords) |
                        unset[rec[5]] |
                        unset[rec[6]] |
                        anyUnset(unset, origin, 3) |
                        unset[rec[8]] |
                        anyUnset(unset, direction, 3) |
                        unset[rec[10]]
        if operands != 0
        {
            .reportUnset(mod, lane, "traces a ray from a value that was never set")
            return
        }

        let mem  = asF32(lane.mem.storage())
        let tMin = mem[rec[8]]
        let tMax = mem[rec[10]]
        if not SoftGpu.Ray.Query.isValidRay([mem[origin], mem[origin + 1], mem[origin + 2]], tMin, [mem[direction], mem[direction + 1], mem[direction + 2]], tMax)
        {
            if let fault = .report(mod, lane, .RayQuery)
            {
                fault.detail = Format.toString("traces a ray from (%, %, %) along (%, %, %) between % and %",
                                               mem[origin],
                                               mem[origin + 1],
                                               mem[origin + 2],
                                               mem[direction],
                                               mem[direction + 1],
                                               mem[direction + 2],
                                               tMin,
                                               tMax)
            }
        }

        // The flags of each group exclude each other.
        const Opacity = SoftGpu.Ray.FlagOpaque |
                        SoftGpu.Ray.FlagNoOpaque |
                        SoftGpu.Ray.FlagCullOpaque |
                        SoftGpu.Ray.FlagCullNoOpaque
        const Facing  = SoftGpu.Ray.FlagCullBack | SoftGpu.Ray.FlagCullFront
        const Skipped = SoftGpu.Ray.FlagSkipTriangles | SoftGpu.Ray.FlagSkipBoxes
        let flags = lane.mem[rec[5]]
        for group in [Opacity, Facing, Skipped, Facing | SoftGpu.Ray.FlagSkipTriangles]
        {
            // Skipping the triangles excludes culling them, whichever the face.
            if Swag.countOnes(flags & group) > 1
            {
                .reportRay(mod, lane, "traces a ray with flags that exclude each other")
                break
            }
        }
    }
}

// Returns the number of words of the result of an instruction on ray queries.
func rayResultWords(opcode: SpvOp)->u32
{
    switch opcode
    {
    case SpvOp.ConvertUToAccelerationStructureKHR:     return StructureWords
    case SpvOp.RayQueryGetIntersectionBarycentricsKHR: return 2

    case SpvOp.RayQueryGetIntersectionObjectRayDirectionKHR,
         SpvOp.RayQueryGetIntersectionObjectRayOriginKHR,
         SpvOp.RayQueryGetWorldRayDirectionKHR, SpvOp.RayQueryGetWorldRayOriginKHR:
        return 3

    case SpvOp.RayQueryGetIntersectionObjectToWorldKHR,
         SpvOp.RayQueryGetIntersectionWorldToObjectKHR:
        return 12

    default: return 1
    }
}
