#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Atomic reads use the original address even when its base or index is subsequently redefined.
#test
{
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        var b: IrBuilder
        for scale in 4_u32
        {
            for changed in 4_u32
            {
                discard b.begin("read", .I64, [.I64, .I64, .I64])
                let base = b.value(.I64)
                b.copy(base, 0)
                let movingIndex = b.value(.I64)
                b.copy(movingIndex, 2)
                let index = b.binary(.Shl, .I64, movingIndex, b.constant(.I64, scale + 3))
                let sum = b.binary(.Add, .I64, base, index)
                let address = b.binary(.Add, .I64, sum, b.constant(.I64, 16))
                if changed & 1 != 0
                {
                    b.copy(base, 1)
                }
                if changed & 2 != 0
                {
                    b.copy(movingIndex, b.constant(.I64, 0))
                }

                let read = b.emit(.AtomicLoad, type, type, address)
                let result = type == .I64 ? read : b.emit(.ExtendU, .I64, .I64, read)
                b.ret(.I64, result)
            }
        }

        Swag.require(verifyModule(ref b.module).isValid())
        let body = bodyOf(ref b.module)
        var folded = false
        for ref inst in body.insts where inst.op == .AtomicLoad and inst.c != NoValue
        {
            let address = body.addresses[inst.c]
            folded = address.index != NoValue and address.disp == 16
        }
        Swag.require(folded)
        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            var source, other: [64] u64
            for i in source.count
            {
                source[i] = 0xFFEEDDCCBBAA0000_u64 + cast(u64, i)
                other[i] = 0x1122334455660000_u64 + cast(u64, i)
            }

            for scale in 4_u32
            {
                for changed in 4_u32
                {
                    for index in 4_u64
                    {
                        let offset = 2 + (index << scale)
                        let result = variant.call(scale * 4 + changed, cast(u64, ref source[0]), cast(u64, ref other[0]), index, 0)
                        Swag.require(result == clip(type, source[offset]))
                    }
                }
            }
        }
    }
}

// Stack slots and indexed module data also keep their address and value.
#test
{
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        var b: IrBuilder
        b.module.data.resize(128)
        discard b.begin("readPlaces", .I64, [.I64, .I64, .I64])
        let stack = b.emit(.SlotAddress, .I64, .I64, b.slot(32))
        let stackPlace = b.binary(.Add, .I64, stack, b.constant(.I64, 16))
        let first = type == .I64 ? 0_u32 : b.emit(.Truncate, type, type, 0)
        b.store(type, stackPlace, first)
        let readStack = b.emit(.AtomicLoad, type, type, stackPlace)
        let data = b.emit(.GlobalAddress, .I64, .I64, imm: 32)
        let offset = b.binary(.Shl, .I64, 2, b.constant(.I64, 3))
        let dataPlace = b.binary(.Add, .I64, data, offset)
        let second = type == .I64 ? 1_u32 : b.emit(.Truncate, type, type, 1)
        b.store(type, dataPlace, second)
        let readData = b.emit(.AtomicLoad, type, type, dataPlace)
        let result = b.binary(.Xor, type, readStack, readData)
        b.ret(.I64, type == .I64 ? result : b.emit(.ExtendU, .I64, .I64, result))
        Swag.require(verifyModule(ref b.module).isValid())
        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            for index in 8_u64
            {
                let firstBits = 0xFFEEDDCCBBAA0099_u64 + index
                let secondBits = 0x0123456789ABCDEF_u64 - index
                Swag.require(variant.call(0, firstBits, secondBits, index, 0) == clip(type, firstBits ^ secondBits))
            }
        }
    }
}

// Folding an address does not move an atomic read across another atomic write.
#test
{
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        var b: IrBuilder
        discard b.begin("exchange", .I64, [.I64, .I64])
        let address = b.binary(.Add, .I64, 0, b.constant(.I64, 16))
        let before = b.emit(.AtomicLoad, type, type, address)
        let value = type == .I64 ? 1_u32 : b.emit(.Truncate, type, type, 1)
        b.raw(.AtomicStore, type, NoValue, address, value, 0)
        let after = b.emit(.AtomicLoad, type, type, address)
        let difference = b.binary(.Xor, type, before, after)
        b.ret(.I64, type == .I64 ? difference : b.emit(.ExtendU, .I64, .I64, difference))
        Swag.require(verifyModule(ref b.module).isValid())
        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            var data: [4] u64 = [11, 22, 0xFFEEDDCCBBAA0099, 44]
            let value = 0x0123456789ABCDEF_u64
            let result = variant.call(0, cast(u64, ref data[0]), value, 0, 0)
            Swag.require(result == clip(type, 0xFFEEDDCCBBAA0099_u64 ^ value))
            Swag.require(clip(type, data[2]) == clip(type, value))
            Swag.require(data[0] == 11 and data[1] == 22 and data[3] == 44)
        }
    }
}
