#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Pointers, and the loads and stores through them.

// Memory spaces that a pointer value can name. A pointer is two words: the space in the low four
// bits of the first word with the slot or variable index above them, then an offset.
const SpaceLocal  = 0_u32     // Words of the invocation memory (private, function, input, output).
const SpaceShared = 1_u32     // Words of the workgroup memory.
const SpaceBuffer = 2_u32     // Bytes of a resolved buffer, `index` selects the buffer slot.
const SpacePush   = 3_u32     // Bytes of the push constants.
const SpaceDesc   = 4_u32     // A descriptor: `index` selects the resource variable, the offset the array element.
const SpaceImage  = 5_u32     // Bytes of a mip level of a storage image, see texelpointer.swg.

// Returns whether a storage class is memory of the invocation alone.
func isLocalStorage(storage: SpvStorage)->bool => storage == .Function or storage == .Private or storage == .Output

// Returns whether a storage class uses the explicit byte layout.
func isExplicit(storage: SpvStorage)->bool
{
    return storage == .Uniform or
           storage == .StorageBuffer or
           storage == .PhysicalStorageBuffer or
           storage == .PushConstant
}

// Packs the matrix layout of a pointer in the operand that `loadExplicit` and `storeExplicit` take.
func layoutContext(ptr: *const IdInfo)->u32 => layoutContext(ptr.mStride, ptr.mRow)

func layoutContext(member: *const MemberInfo)->u32 => layoutContext(member.matrixStride, member.rowMajor)

func layoutContext(stride: u32, rowMajor: bool)->u32 => stride | (rowMajor ? 0x8000_0000_u32 : 0)

impl Decoder
{
    // Returns whether a value of `type` has the same explicit layout as the register layout when it
    // is reached with the given matrix stride and orientation.
    mtd isContiguous(type: u32, matrixStride: u32, rowMajor: bool)->bool
    {
        let info = .typeOf(type)
        switch info.kind
        {
        case .Bool, .Int, .Float:
            return info.elemBytes >= 4

        case .Vector:

            // The components of a column of a row-major matrix are one stride apart.
            return info.elemBytes >= 4 and not rowMajor

        case .Matrix:
            let column = .typeOf(info.elem)
            return not rowMajor and column.elemBytes >= 4 and matrixStride == column.words * 4

        case .Array:
            let elem = .typeOf(info.elem)
            return info.arrayStride == elem.words * 4 and .isContiguous(info.elem, matrixStride, rowMajor)

        case .Struct:
            for i in info.count
            {
                let member = ref .mod.members[info.first + i]
                if member.offset != member.wordOffset * 4 or not .isContiguous(member.type, member.matrixStride, member.rowMajor)
                {
                    return false
                }
            }

            return true

        default:
            return false
        }
    }

    // Returns the offset of `stride` times the index `indexId`, or keeps the product in `dynamic` and returns zero
    // when the index is not a constant.
    mtd addStep(dynamic: *Array!{#type [2] u32}, indexId, stride: u32)->u32
        where ends dynamic
    {
        let index = ref .ids[indexId]
        if index.constant
        {
            return index.cv * stride
        }

        dynamic.add([index.slot, stride])
        return 0
    }

    // Emits an access chain: the constant part folds into the pointer, the dynamic part becomes
    // arithmetic on the pointer.
    mtd emitChain(at, len: u32) fail
        where ends .mod.code
        where ends .mod.sites
    {
        let resId    = .word(at, 2)
        let base     = .ids[.word(at, 3)]
        let ptr      = .typeOf(base.type)
        let explicit = isExplicit(ptr.storage)
        let physical = ptr.storage == .PhysicalStorageBuffer
        let moves    = cast(SpvOp, .words[at] & 0xFFFF) == SpvOp.PtrAccessChain
        let dst      = .slotOf(resId)

        // The type reached, and the layout of the matrix around it.
        var cur        = ptr.elem
        var mStride    = base.mStride
        var mRow       = base.mRow
        var rowPending = base.mRow and .typeOf(cur).kind == .Vector

        // The pointer to add to, and what to add: a number, then products of an index and a stride.
        var source   = base.slot
        var isStatic = base.ptrStatic and not moves
        var w1       = base.ptrW1
        var constOff = 0_u32
        var dynamic: Array!{#type [2] u32}

        var pos = 4_u32
        if moves
        {
            // The first index moves the pointer itself, by whole elements.
            constOff += .addStep(ref dynamic, .word(at, pos), try .elementStride(ptr))
            pos      += 1
        }

        if base.descArray
        {
            let indexId  = .word(at, pos)
            let resource = ref .mod.resources[base.descVar]
            pos += 1
            cur = resource.type
            if .typeOf(ptr.elem).kind == .Array
            {
                .emitIndexCheck(indexId, .typeOf(ptr.elem).count)
            }

            if resource.kind != .Buffer and .ids[indexId].constant
            {
                w1 = .ids[indexId].cv
            }
            else
            {
                .emitIns(resource.kind == .Buffer ? Ins.DescBuf : Ins.DescIdx, [dst, base.descVar, .slotOf(indexId)])
                isStatic = false
                source   = dst
            }
        }

        for i in pos until len
        {
            let indexId = .word(at, i)
            let info    = .typeOf(cur)
            var stride  = 0_u32
            switch info.kind
            {
            case .Struct:
                if not .ids[indexId].constant
                {
                    fail reject("invalid SPIR-V: a struct member index is not a constant")
                }

                let member = ref .mod.members[info.first + .ids[indexId].cv]
                constOff += explicit ? member.offset : member.wordOffset
                mStride  = member.matrixStride
                mRow     = member.rowMajor
                cur      = member.type
                continue

            case .Array, .RuntimeArray:
                stride = explicit ? info.arrayStride : .typeOf(info.elem).words

            case .Matrix:
                if explicit and mStride == 0
                {
                    fail reject("unsupported access to a matrix through a variable pointer")
                }

                // The components of a column of a row-major matrix are one stride apart.
                rowPending = explicit and mRow
                stride     = not explicit ? .typeOf(info.elem).words : (mRow ? info.elemBytes : mStride)

            case .Vector:
                stride     = not explicit ? .typeOf(info.elem).words : (rowPending ? mStride : info.elemBytes)
                rowPending = false

            default:
                fail reject("invalid SPIR-V: an access chain indexes a type that has no elements")
            }

            if info.kind != .RuntimeArray
            {
                .emitIndexCheck(indexId, info.count)
            }

            constOff += .addStep(ref dynamic, indexId, stride)
            cur      = info.elem
        }

        let res = ref .ids[resId]
        res.mStride   = mStride
        res.mRow      = mRow and not isComponent(.typeOf(cur).kind)
        res.ptrStatic = isStatic and dynamic.count == 0
        if res.ptrStatic
        {
            res.ptrW0                   = base.ptrW0
            res.ptrW1                   = w1 + constOff
            .mod.template[res.slot]     = res.ptrW0
            .mod.template[res.slot + 1] = res.ptrW1
            return
        }

        if constOff == 0 and dynamic.count == 0
        {
            // The chain adds nothing: the result is the base pointer itself.
            res.slot = source
            return
        }

        if constOff != 0
        {
            .emitIns(physical ? Ins.AddrAdd : Ins.PtrAdd, [dst, source, constOff])
            source = dst
        }

        for part in dynamic
        {
            .emitIns(physical ? Ins.AddrMad : Ins.PtrMad, [dst, source, part[0], part[1]])
            source = dst
        }
    }

    // Emits a load of the value that a pointer designates.
    mtd emitLoad(at: u32) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let resId     = .word(at, 2)
        let ptrId     = .word(at, 3)
        let ptr       = .ids[ptrId]
        let ptrType   = .typeOf(ptr.type)
        let valueType = .ids[resId].type
        let words     = .typeOf(valueType).words
        let dst       = .slotOf(resId)
        let storage   = ptrType.storage
        if storage == cast(u32, SpvStorage.UniformConstant)
        {
            .emitIns(.LoadD, [dst, ptr.slot, words])
        }
        else if isExplicit(storage)
        {
            if .isContiguous(valueType, ptr.mStride, ptr.mRow)
            {
                .emitIns(.LoadB, [dst, ptr.slot, words])
            }
            else
            {
                try .requireLayout(ref ptr, valueType)
                .emitIns(.LoadX, [dst, ptr.slot, valueType, layoutContext(ref ptr)])
            }
        }
        else if ptr.ptrStatic and (ptr.ptrW0 & 15) == SpaceLocal
        {
            if not .forwardLoad(resId, ptr.base, ptr.ptrW1)
            {
                .emitCopy(dst, ptr.ptrW1, words)
            }
        }
        else
        {
            .emitIns(.LoadW, [dst, ptr.slot, words])
        }
    }

    // Emits a store through a pointer.
    mtd emitStore(ptrId, valueId: u32) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let ptr       = .ids[ptrId]
        let ptrType   = .typeOf(ptr.type)
        let valueType = .ids[valueId].type
        let words     = .typeOf(valueType).words
        let src       = .slotOf(valueId)
        if isExplicit(ptrType.storage)
        {
            if .isContiguous(valueType, ptr.mStride, ptr.mRow)
            {
                .emitIns(.StoreB, [ptr.slot, src, words])
            }
            else
            {
                try .requireLayout(ref ptr, valueType)
                .emitIns(.StoreX, [ptr.slot, src, valueType, layoutContext(ref ptr)])
            }
        }
        else if ptr.ptrStatic and (ptr.ptrW0 & 15) == SpaceLocal
        {
            let value = ref .ids[valueId]
            if value.retarget and
               value.defPos != NoValue and
               value.fnStamp == .curFunction and
               .retargetDefinition(valueId, ptr.ptrW1, words)
            {
                // The instructions that computed the value write the variable themselves.
                return
            }
            else
            {
                .emitCopy(ptr.ptrW1, src, words)
            }
        }
        else
        {
            .emitIns(.StoreW, [ptr.slot, src, words])
        }
    }

    // Emits the initial value of a variable of a function, which it gets every time the function is entered.
    mtd emitInitialValue(at, len: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        let first = .ids[.word(at, 2)].ptrW1
        let words = .typeOf(.typeOf(.ids[.word(at, 2)].type).elem).words
        if len > 4
        {
            .emitCopy(first, .operand(at, 4), words)
        }
        else if .mod.checked
        {
            .emit(cast(u32, Ins.Unset))
            .emit(first)
            .emit(words)
        }
    }

    // Emits `OpCopyMemory`.
    mtd emitCopyMemory(at: u32) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let dstPtr  = .ids[.word(at, 1)]
        let srcPtr  = .ids[.word(at, 2)]
        let pointee = .typeOf(dstPtr.type).elem
        if isExplicit(.typeOf(dstPtr.type).storage)
        {
            try .requireLayout(ref dstPtr, pointee)
        }

        if isExplicit(.typeOf(srcPtr.type).storage)
        {
            try .requireLayout(ref srcPtr, pointee)
        }

        .mod.scratchWords = Math.max(.mod.scratchWords, .typeOf(pointee).words)
        .emitIns(.CopyMem, [dstPtr.slot, srcPtr.slot, pointee, layoutContext(ref dstPtr),
                            layoutContext(ref srcPtr),
                            isExplicit(.typeOf(dstPtr.type).storage) ? 1 : 0,
                            isExplicit(.typeOf(srcPtr.type).storage) ? 1 : 0])
    }

    // Emits an atomic operation.
    mtd emitAtomic(at, len: u32, ins: Ins)
        where ends any Module.code
        where ends any Module.sites
    {
        switch ins
        {
        case Ins.AtomicStore:
            .emitIns(ins, [.operand(at, 1), .operand(at, 4)])

        case Ins.AtomicCas:
            .emitIns(ins, [.operand(at, 2), .operand(at, 3), .operand(at, 8), .operand(at, 7)])

        default:
            .emitIns(ins, [.operand(at, 2), .operand(at, 3)])
            if len > 6
            {
                .emit(.operand(at, 6))
            }
        }
    }
}
