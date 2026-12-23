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
func isLocalStorage(storage: u32)->bool
{
    return storage == cast(u32, SpvStorage.Function) or
           storage == cast(u32, SpvStorage.Private) or
           storage == cast(u32, SpvStorage.Output)
}

// Returns whether a storage class uses the explicit byte layout.
func isExplicit(storage: u32)->bool
{
    return storage == cast(u32, SpvStorage.Uniform) or
           storage == cast(u32, SpvStorage.StorageBuffer) or
           storage == PhysicalStorage or
           storage == cast(u32, SpvStorage.PushConstant)
}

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

    // Emits an access chain: the constant part folds into the pointer, the dynamic part becomes
    // arithmetic on the pointer.
    mtd emitChain(at, len: u32) fail
    {
        let resId    = .word(at, 2)
        let baseId   = .word(at, 3)
        let base     = .ids[baseId]
        let ptr      = .typeOf(base.type)
        let explicit = isExplicit(ptr.storage)

        var cur        = ptr.elem
        var curSlot    = base.slot
        var isStatic   = base.ptrStatic and cast(SpvOp, .words[at] & 0xFFFF) != SpvOp.PtrAccessChain
        var w0         = base.ptrW0
        var w1         = base.ptrW1
        var constOff   = 0_u32
        var mStride    = base.mStride
        var mRow       = base.mRow
        var rowPending = base.mRow and .typeOf(cur).kind == .Vector
        var dyn: Array!{u32}
        let dst        = .slotOf(resId)

        var pos = 4_u32
        if cast(SpvOp, .words[at] & 0xFFFF) == SpvOp.PtrAccessChain
        {
            // The first index moves the pointer itself, by whole elements.
            let element = .word(at, pos)
            let stride  = try .elementStride(ptr)
            pos += 1
            if .ids[element].constant
            {
                constOff += .ids[element].cv * stride
            }
            else
            {
                dyn.add(.slotOf(element))
                dyn.add(stride)
            }
        }

        if base.descArray
        {
            let indexId  = .word(at, pos)
            let resource = .mod.resources[base.descVar]
            let array    = .typeOf(ptr.elem)
            pos += 1
            cur = resource.type
            if array.kind == .Array
            {
                .emitIndexCheck(indexId, array.count)
            }

            if resource.kind == .Buffer
            {
                .op(.DescBuf)
                .emit(dst)
                .emit(base.descVar)
                .emit(.slotOf(indexId))
                isStatic = false
                curSlot  = dst
            }
            else if .ids[indexId].constant
            {
                w1 = .ids[indexId].cv
            }
            else
            {
                .op(.DescIdx)
                .emit(dst)
                .emit(base.descVar)
                .emit(.slotOf(indexId))
                isStatic = false
                curSlot  = dst
            }
        }

        while pos < len
        {
            let indexId = .word(at, pos)
            pos += 1
            let info    = .typeOf(cur)
            var stride  = 0_u32
            var indexed = true
            switch info.kind
            {
            case .Struct:
                if not .ids[indexId].constant
                {
                    fail reject("a struct member index must be a constant")
                }

                let member = ref .mod.members[info.first + .ids[indexId].cv]
                constOff += explicit ? member.offset : member.wordOffset
                mStride  = member.matrixStride
                mRow     = member.rowMajor
                cur      = member.type
                indexed  = false

            case .Array, .RuntimeArray:
                stride = explicit ? info.arrayStride : .typeOf(info.elem).words
                cur    = info.elem

            case .Matrix:
                if not explicit
                {
                    stride = .typeOf(info.elem).words
                }
                else if mStride == 0
                {
                    fail reject("unsupported access to a matrix through a variable pointer")
                }
                else if mRow
                {
                    stride     = info.elemBytes
                    rowPending = true
                }
                else
                {
                    stride = mStride
                }

                cur = info.elem

            case .Vector:
                if not explicit
                {
                    stride = .typeOf(info.elem).words
                }
                else
                {
                    stride     = rowPending ? mStride : info.elemBytes
                    rowPending = false
                }

                cur = info.elem

            default:
                fail reject("an access chain indexes a type that cannot be indexed")
            }

            if indexed
            {
                if info.kind != .RuntimeArray
                {
                    .emitIndexCheck(indexId, info.count)
                }

                if .ids[indexId].constant
                {
                    constOff += .ids[indexId].cv * stride
                }
                else
                {
                    dyn.add(.slotOf(indexId))
                    dyn.add(stride)
                }
            }
        }

        let res = ref .ids[resId]
        res.mStride = mStride
        res.mRow    = mRow and not isComponent(.typeOf(cur).kind)
        if isStatic and dyn.count == 0
        {
            res.ptrStatic               = true
            res.ptrW0                   = w0
            res.ptrW1                   = w1 + constOff
            .mod.template[res.slot]     = w0
            .mod.template[res.slot + 1] = w1 + constOff
            return
        }

        res.ptrStatic = false
        var source = curSlot
        if constOff == 0 and dyn.count == 0
        {
            // The chain adds nothing: the result is the base pointer itself.
            res.slot = source
            return
        }

        if constOff != 0
        {
            .op(ptr.storage == PhysicalStorage ? Ins.AddrAdd : Ins.PtrAdd)
            .emit(dst)
            .emit(source)
            .emit(constOff)
            source = dst
        }

        for i in dyn.count / 2
        {
            .op(ptr.storage == PhysicalStorage ? Ins.AddrMad : Ins.PtrMad)
            .emit(dst)
            .emit(source)
            .emit(dyn[i * 2])
            .emit(dyn[i * 2 + 1])
            source = dst
        }
    }

    // Emits a load of the value that a pointer designates.
    mtd emitLoad(at: u32) fail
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
            .op(.LoadD)
            .emit(dst)
            .emit(ptr.slot)
            .emit(words)
        }
        else if isExplicit(storage)
        {
            if .isContiguous(valueType, ptr.mStride, ptr.mRow)
            {
                .op(.LoadB)
                .emit(dst)
                .emit(ptr.slot)
                .emit(words)
            }
            else
            {
                try .requireLayout(ref ptr, valueType)
                .op(.LoadX)
                .emit(dst)
                .emit(ptr.slot)
                .emit(valueType)
                .emit(ptr.mStride | (ptr.mRow ? 0x8000_0000 : 0))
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
            .op(.LoadW)
            .emit(dst)
            .emit(ptr.slot)
            .emit(words)
        }
    }

    // Emits a store through a pointer.
    mtd emitStore(ptrId, valueId: u32) fail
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
                .op(.StoreB)
                .emit(ptr.slot)
                .emit(src)
                .emit(words)
            }
            else
            {
                try .requireLayout(ref ptr, valueType)
                .op(.StoreX)
                .emit(ptr.slot)
                .emit(src)
                .emit(valueType)
                .emit(ptr.mStride | (ptr.mRow ? 0x8000_0000 : 0))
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
            // A store to memory that only this invocation sees is not a side effect for the others.
            let effects = .mod.sideEffects
            .op(.StoreW)
            .emit(ptr.slot)
            .emit(src)
            .emit(words)
            if isLocalStorage(ptrType.storage)
            {
                .mod.sideEffects = effects
            }
        }
    }
}
