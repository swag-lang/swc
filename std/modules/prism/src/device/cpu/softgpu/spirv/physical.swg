#global namespace SoftGpu.Spirv

using Swag, Core

// Pointers to buffers by device address (`PhysicalStorageBuffer64`, the buffer references of GLSL).
//
// Such a pointer is a 64-bit integer in the registers and in memory, so that a shader loads it, stores it and
// converts it as one. An access chain adds to it. An instruction that reads or writes through it first turns the
// address into a pointer to the bytes of its buffer, as those of a descriptor are, with `Ins.Resolve`.

// The addressing model of a module that has them.
const PhysicalAddressing = 5348_u32

// The device addresses of a buffer that a run reached.
struct AddressRange
{
    first, size: u64
    slot:        u32     // Slot of its bytes among the buffers of the run.
}

impl Decoder
{
    // Declares a pointer type that a structure mentions before its pointee is known.
    mtd declareForwardPointer(at: u32) fail
        where ends any Module.types
    {
        if cast(SpvStorage, .word(at, 2)) != SpvStorage.PhysicalStorageBuffer
        {
            fail reject("unsupported forward pointer that is not to a physical storage buffer")
        }

        var info: TypeInfo
        info.kind    = .Pointer
        info.storage = .PhysicalStorageBuffer
        info.words   = 2
        .addType(.word(at, 1), info)
    }

    // Gives a forward pointer type its pointee, and returns false for a type that was not declared ahead.
    mtd completePointer(id: u32, info: TypeInfo)->bool
    {
        if info.kind != .Pointer or .ids[id].kind != .Type
        {
            return false
        }

        .mod.types[.ids[id].type] = info
        return true
    }

    // Returns whether an id is a pointer by device address.
    private mtd isAddress(id: u32)->bool
    {
        if .ids[id].kind != .Value
        {
            return false
        }

        let type = .typeOf(.ids[id].type)
        return type.kind == .Pointer and type.storage == .PhysicalStorageBuffer
    }

    // Emits an instruction of a module that has physical pointers: those it goes through are resolved first.
    mtd emitAddressed(at, len: u32, opcode: SpvOp) fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        // Positions of the pointer operands, and of the memory operands that can give their alignment.
        var pointers = [0_u32, 0]
        var operands = 0_u32
        switch opcode
        {
        case SpvOp.Load:
            pointers[0] = 3
            operands    = 4

        case SpvOp.Store:
            pointers[0] = 1
            operands    = 3

        case SpvOp.CopyMemory:
            pointers = [1, 2]
            operands = 3

        case SpvOp.AtomicStore:
            pointers[0] = 1

        case SpvOp.ExtInst:
            let glslOp = .word(at, 4)
            if glslOp == cast(u32, GlslOp.Modf) or glslOp == cast(u32, GlslOp.Frexp)
            {
                pointers[0] = 6
            }

        case SpvOp.ConvertUToPtr, SpvOp.ConvertPtrToU:
            if .operandWords(at, 2) != 2 or .operandWords(at, 3) != 2
            {
                fail reject("unsupported conversion of a pointer that is not to or from a 64-bit integer")
            }

            .emitCopy(.operand(at, 2), .operand(at, 3), 2)
            return

        default:
            if opcode >= SpvOp.AtomicLoad and opcode <= SpvOp.AtomicXor
            {
                pointers[0] = 3
            }
        }

        var alignment = 1_u32
        if operands != 0 and operands + 1 < len and (.word(at, operands) & 2) != 0
        {
            alignment = .word(at, operands + 1)
        }

        var slots = [NoValue, NoValue]
        for i in 2 where pointers[i] != 0
        {
            let id = .word(at, pointers[i])
            if not .isAddress(id)
            {
                continue
            }

            let resolved = .alloc(2)
            .emitIns(.Resolve, [resolved, .slotOf(id), alignment])
            slots[i]      = .ids[id].slot
            .ids[id].slot = resolved
        }

        try .emitInstruction(at, len, opcode)
        for i in 2 where slots[i] != NoValue
        {
            .ids[.word(at, pointers[i])].slot = slots[i]
        }
    }
}

impl Machine
{
    // Executes `Ins.Resolve`, `[op, d, address, alignment]`.
    //
    // An address that no buffer holds becomes a pointer to a buffer of no bytes.
    #[Swag.Safety(.All, false)]
    mtd resolve(bindings: IBindings, lane: *Lane, rec: [*] u32)
        where ends .bufs
        where ends .ranges
    {
        let mem     = lane.mem.storage()
        let address = get64(mem, rec[2])
        for ref range in .ranges
        {
            if address >= range.first and address - range.first < range.size
            {
                mem[rec[1]]     = SpaceBuffer | (range.slot << 4)
                mem[rec[1] + 1] = cast(u32, address - range.first)
                return
            }
        }

        var first = 0_u64
        let bytes = bindings.memory(address, ref first)
        if bytes.count == 0
        {
            if .nowhere == NoValue
            {
                .nowhere = cast(u32, .bufs.count)
                .bufs.add({null, 0})
            }

            mem[rec[1]]     = SpaceBuffer | (.nowhere << 4)
            mem[rec[1] + 1] = 0
            return
        }

        let slot = cast(u32, .bufs.count)
        .bufs.add({cast #unconst(maybe [*] u8, bytes.buffer), bytes.count})
        .ranges.add({first, bytes.count, slot})
        mem[rec[1]]     = SpaceBuffer | (slot << 4)
        mem[rec[1] + 1] = cast(u32, address - first)
    }

    // Checks that an address has the alignment that the instruction promises. The access itself checks that a buffer
    // holds it.
    mtd checkResolve(mod: *const Module, lane: *Lane, rec: [*] u32)
        where ends .faults
    {
        let mem   = lane.mem.storage()
        let unset = lane.unset.storage()
        let mask  = spread(unset[rec[2]] | unset[rec[2] + 1])
        fillUnset(unset + rec[1], 2, mask)
        let address = get64(mem, rec[2])
        if mask != 0 or rec[3] <= 1 or address % rec[3] == 0
        {
            return
        }

        if let fault = .report(mod, lane, .Index)
        {
            fault.detail = Format.toString("address %{X} is not a multiple of %, as the shader says", address, rec[3])
        }
    }
}
