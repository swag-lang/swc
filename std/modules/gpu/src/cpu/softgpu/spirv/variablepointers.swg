#global namespace SoftGpu.Spirv

using Swag, Core

// Pointers that a shader computes, as the VariablePointers capabilities allow: `OpPtrAccessChain`,
// and the comparison and the difference of two pointers.
//
// A pointer is two words, so selecting one, passing one through a phi, or keeping one in a private
// variable needs nothing more than copying it.

impl Decoder
{
    // Returns the step of the first index of an `OpPtrAccessChain`, which moves the pointer among the
    // elements of the array that it points into.
    mtd elementStride(ptr: *const TypeInfo)->u32 fail
    {
        if ptr.storage == .Workgroup
        {
            return .typeOf(ptr.elem).words
        }

        if ptr.storage != .StorageBuffer and ptr.storage != .PhysicalStorageBuffer
        {
            fail reject("unsupported OpPtrAccessChain on a pointer that is not to a storage buffer or to workgroup memory")
        }

        if ptr.arrayStride == 0
        {
            fail reject("invalid SPIR-V: OpPtrAccessChain needs a pointer type with an ArrayStride")
        }

        return ptr.arrayStride
    }

    // Rejects an access to a matrix through a pointer that does not tell how its columns are laid out: the
    // stride belongs to the member that holds the matrix, and a selected pointer has lost it.
    mtd requireLayout(ptr: *const IdInfo, type: u32) fail
    {
        var inner = type
        while .typeOf(inner).kind == .Array or .typeOf(inner).kind == .RuntimeArray
        {
            inner = .typeOf(inner).elem
        }

        if .typeOf(inner).kind == .Matrix and ptr.mStride == 0
        {
            fail reject("unsupported access to a matrix through a variable pointer")
        }
    }

    // Emits `OpPtrEqual`, `OpPtrNotEqual` or `OpPtrDiff`.
    mtd emitPointerCompare(at: u32, opcode: SpvOp) fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let dst = .operand(at, 2)
        let a   = .word(at, 3)
        let b   = .word(at, 4)
        if opcode != SpvOp.PtrDiff
        {
            let equal = opcode == SpvOp.PtrEqual
            let words = .alloc(2)
            .emitIns(equal ? Ins.IEq : Ins.INe, [words, .slotOf(a), .slotOf(b), 2])
            .emitIns(equal ? Ins.AllOf : Ins.AnyOf, [dst, words, 2])
            return
        }

        if .operandWords(at, 2) != 1 or .typeOf(.ids[a].type).storage == .PhysicalStorageBuffer
        {
            fail reject("unsupported OpPtrDiff with a result that is not a 32-bit integer, or on device addresses")
        }

        let stride = .alloc(1)
        .mod.template[stride] = try .elementStride(.typeOf(.ids[a].type))
        .emitIns(.ISub, [dst, .slotOf(a) + 1, .slotOf(b) + 1, 1])
        .emitIns(.SDiv, [dst, dst, stride, 1])
    }
}

impl Machine
{
    // Reports a pointer that an `OpPtrAccessChain` moves out of the workgroup memory. The access itself
    // checks a pointer to a buffer, whose size the chain does not know.
    mtd checkMovedPointer(mod: *const Module, lane: *Lane, pointer, offset: u32)
        where ends .faults
    {
        if mod.sites[lane.site].opcode != cast(u32, SpvOp.PtrAccessChain) or (lane.mem[pointer] & 15) != SpaceShared
        {
            return
        }

        if lane.mem[pointer + 1] + offset < mod.sharedWords
        {
            return
        }

        if let fault = .report(mod, lane, .Index)
        {
            fault.detail = "moves a pointer out of the workgroup memory"
        }
    }
}
