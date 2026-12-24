#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Bits of memory semantics.
private
{
    const Acquire        = 0x0002_u32
    const Release        = 0x0004_u32
    const AcquireRelease = 0x0008_u32
    const UniformMemory  = 0x0040_u32
    const SharedMemory   = 0x0100_u32
    const CounterMemory  = 0x0400_u32
    const ImageMemory    = 0x0800_u32
    const OutputMemory   = 0x1000_u32
    const MakeAvailable  = 0x2000_u32
    const MakeVisible    = 0x4000_u32
    const VolatileAccess = 0x8000_u32

    const Orders    = Acquire | Release | AcquireRelease
    const AllMemory = UniformMemory | SharedMemory | CounterMemory | ImageMemory
    const Storages  = UniformMemory | SharedMemory | ImageMemory | OutputMemory
    const ModelBits = MakeAvailable | MakeVisible | OutputMemory | VolatileAccess
}

private
{
    const DeviceScope      = 1_u32
    const WorkgroupScope   = 2_u32
    const SubgroupScope    = 3_u32
    const InvocationScope  = 4_u32
    const QueueFamilyScope = 5_u32
}

impl Body
{
    // Compiles an atomic operation on memory.
    private mtd callAtomic(function: *const BuiltinFunction, word: Word, call: *BuiltinArguments, arguments: [..] Operand, line: u32)->Operand fail
    {
        let target = arguments[0]
        if target.kind != .Place or
           (target.storage != .StorageBuffer and
            target.storage != .Workgroup and
            target.storage != .TaskPayloadWorkgroupEXT)
        {
            fail .callError(word,
                            line,
                            "Only l-values corresponding to shader block storage or shared variables can be used with atomic memory functions.")
        }

        if target.access & .ReadOnly
        {
            fail .droppedQualifier(line, "readonly")
        }

        if target.type != call.parameter(0)
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        if scalarBits(call.scalar) == 64 and arguments.count <= 3
        {
            try .requireExtension(word, line, .AtomicInt64)
        }

        // A store could as well convert its data as convert to the type of its target.
        if word == .F_atomicStore and
           arguments[1].type != target.type and
           scalarBits(scalarOf(arguments[1].type)) >= 32
        {
            fail .callError(word, line, "ambiguous best function under implicit type conversion")
        }

        call.ids[0] = try .pointerTo(target)
        let dataCount = word == .F_atomicLoad ? 0_u64 : word == .F_atomicCompSwap ? 2_u64 : 1_u64
        return try .emitAtomic(function, word, call.scalar, call.ids[0 until arguments.count], dataCount, line)
    }

    // Emits an atomic instruction. `ids` are the pointer, `dataCount` values, then nothing, or the
    // scope followed by the storage and the semantics of each access.
    private mtd emitAtomic(function: *const BuiltinFunction, word: Word, scalar: Scalar, ids: [..] const Ref, dataCount: u64, line: u32)->Operand fail
    {
        var reach      = .constants.u32Constant(DeviceScope)
        var semantics  = .constants.u32Constant(0)
        var unequal    = semantics
        let hasUnequal = dataCount == 2
        let extra      = ids[dataCount + 1 to]
        if extra.count
        {
            if extra.count != (hasUnequal ? 5_u64 : 3_u64)
            {
                fail .callError(word, line, "no matching overloaded function found")
            }

            try .requireExtension(word, line, .MemoryScopeSemantics)
            .checkScope(extra[0])
            reach     = extra[0]
            semantics = try .readSemantics(word, extra[1], extra[2], line)
            unequal   = hasUnequal ? try .readSemantics(word, extra[3], extra[4], line) : semantics
        }

        if scalarBits(scalar) == 64
        {
            .code.need(.Int64Atomics)
        }

        let type = TypeTable.scalarType(scalar)
        let op   = cast(SpvOp, isSigned(scalar) ? function.signedCode : function.unsignedCode)
        switch op
        {
        case .AtomicLoad:
            return .value(type, .emit(op, type, ids[0], reach, semantics), line)

        case .AtomicStore:
            .emitVoid(op, [ids[0], reach, semantics, ids[1]])
            return .noValue(line)

        case .AtomicCompareExchange:

            // GLSL has the value to compare first, SPIR-V the new one.
            return .value(type, .emit(op, type, [ids[0], reach, semantics, unequal, ids[2], ids[1]]), line)

        default:
            return .value(type, .emit(op, type, [ids[0], reach, semantics, ids[1]]), line)
        }
    }

    // Notes what the scope `value` needs: that of a queue family belongs to one memory model.
    private mtd checkScope(value: Ref)
    {
        if .constants.isKnown(value) and .constants.get(value).low == QueueFamilyScope
        {
            .code.need(.VulkanMemoryModel)
        }
    }

    // Returns the constant that joins storage and semantics, both constant arguments.
    private mtd readSemantics(word: Word, storage, order: Ref, line: u32)->Ref fail
    {
        if not .constants.isKnown(storage) or not .constants.isKnown(order)
        {
            fail .callError(word, line, "argument must be compile-time constant")
        }

        let storages = .constants.get(storage).low
        let orders   = .constants.get(order).low
        if orders & ~(Orders | MakeAvailable | MakeVisible | VolatileAccess)
        {
            fail .callError(word, line, "Invalid semantics value")
        }

        if storages & ~Storages
        {
            fail .callError(word, line, "Invalid storage class semantics value")
        }

        let kept = orders & Orders
        if kept & (kept - #wrap 1)
        {
            fail .callError(word, line, "Semantics must not include multiple of gl_SemanticsRelease, gl_SemanticsAcquire, or gl_SemanticsAcquireRelease")
        }

        if kept == 0 and (word == .F_memoryBarrier or orders & (MakeAvailable | MakeVisible))
        {
            fail .callError(word, line, "Semantics must include exactly one of gl_SemanticsRelease, gl_SemanticsAcquire, or gl_SemanticsAcquireRelease")
        }

        if (storages | orders) & ModelBits
        {
            // That memory model has a capability of its own for the scope other operations default to.
            .code.need(.VulkanMemoryModel)
            .code.need(.VulkanMemoryModelDeviceScope)
        }

        return .constants.u32Constant(storages | orders)
    }

    // Compiles the functions that order the accesses to memory.
    private mtd callBarrier(word: Word, ids: [..] const Ref, line: u32)->Operand fail
    {
        #[Swag.Inline]
        func number(body: *Body, value: u32)->Ref => body.constants.u32Constant(value)

        if ids.count
        {
            try .requireExtension(word, line, .MemoryScopeSemantics)
            for id in ids where not .constants.isKnown(id)
            {
                fail .callError(word, line, "argument must be compile-time constant")
            }

            let semantics = try .readSemantics(word, ids[ids.count - 2], ids[ids.count - 1], line)
            let memory    = number(me, .constants.get(ids[ids.count - 3]).low)
            .checkScope(memory)
            if word == .F_memoryBarrier
            {
                .emitVoid(.MemoryBarrier, [memory, semantics])
            }
            else
            {
                .emitVoid(.ControlBarrier, [number(me, .constants.get(ids[0]).low), memory, semantics])
            }

            return .noValue(line)
        }

        var reach     = DeviceScope
        var semantics = AllMemory
        switch word
        {
        case .F_barrier:
            let isControl = .unit.module.stage == .TessellationControl
            .emitVoid(.ControlBarrier, [
                number(me, WorkgroupScope),
                number(me, isControl ? InvocationScope : WorkgroupScope),
                number(me, isControl ? 0 : SharedMemory | AcquireRelease)])
            return .noValue(line)

        case .F_subgroupBarrier:
            let subgroup = number(me, SubgroupScope)
            .emitVoid(.ControlBarrier, [subgroup, subgroup, number(me, AllMemory | AcquireRelease)])
            return .noValue(line)

        case .F_memoryBarrierBuffer:
            semantics = UniformMemory

        case .F_memoryBarrierShared:
            semantics = SharedMemory

        case .F_memoryBarrierImage:
            semantics = ImageMemory

        case .F_memoryBarrierAtomicCounter:
            semantics = CounterMemory

        case .F_groupMemoryBarrier:
            reach = WorkgroupScope

        case .F_subgroupMemoryBarrier:
            reach = SubgroupScope

        case .F_subgroupMemoryBarrierBuffer:
            reach     = SubgroupScope
            semantics = UniformMemory

        case .F_subgroupMemoryBarrierShared:
            reach     = SubgroupScope
            semantics = SharedMemory

        case .F_subgroupMemoryBarrierImage:
            reach     = SubgroupScope
            semantics = ImageMemory

        default:
            break
        }

        .emitVoid(.MemoryBarrier, [number(me, reach), number(me, semantics | AcquireRelease)])
        return .noValue(line)
    }
}
