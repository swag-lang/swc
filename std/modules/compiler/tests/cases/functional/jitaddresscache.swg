#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Keep many values live while one computed address is read and written. The intervening
// operation varies whether the same address remains valid or a new one must be used.
#test
{
    for variant in 5_u32
    {
        var b: IrBuilder
        discard b.begin("address", .I64, [.I64, .I64, .I64, .I64])
        var pool: [24] u32
        for i in pool.count
        {
            pool[i] = b.binary(.Mul, .I64, i % 3 + 1, b.constant(.I64, i + 2))
        }

        let offset = b.binary(.And, .I64, 1, b.constant(.I64, 8))
        var addresses: [24] u32
        for i in addresses.count
        {
            let start = b.binary(.Add, .I64, 0, b.binary(.Add, .I64, offset, b.constant(.I64, i * 8)))
            let disguised = b.binary(.Xor, .I64, start, 3)
            addresses[i] = b.value(.I64)
            b.copy(addresses[i], b.binary(.Xor, .I64, disguised, 3))
        }
        let address = addresses[0]
        let value = b.load(.I64, address)
        if variant == 1
        {
            b.copy(address, b.binary(.Add, .I64, 0, b.binary(.Xor, .I64, offset, b.constant(.I64, 8))))
        }
        else if variant == 2
        {
            // Division uses fixed and scratch registers in the generated code.
            pool[0] = b.binary(.DivU, .I64, pool[0], b.binary(.Or, .I64, 2, b.constant(.I64, 1)))
        }
        else if variant == 3
        {
            let next = b.newBlock()
            b.jump(next)
            b.enter(next)
        }

        var stored = b.binary(.Add, .I64, value, 1)
        if variant == 4
        {
            // A fused comparison and selection can use r11 only when an operand needs it.
            let condition = b.compare(.LtU, .I64, b.constant(.I64, 20), value)
            let incremented = b.binary(.Add, .I64, value, 2)
            stored = b.emit(.Select, .I64, .I64, incremented, value, cast(u64, condition))
        }
        b.store(.I64, address, stored)
        var sum = value
        for item in pool
        {
            sum = b.binary(.Add, .I64, sum, item)
        }
        for _ in 8
        {
            for i in 1_u32 until 24
            {
                sum = b.binary(.Add, .I64, sum, b.load(.I64, addresses[i]))
            }
        }
        b.ret(.I64, sum)
        Swag.require(verifyModule(ref b.module).isValid())
        var body: X64.Body
        var allocator: X64.Allocator
        let abi = X64.abiOf(.SystemV)
        body.build(ref b.module, 0)
        allocator.run(ref b.module, 0, ref body, ref abi, ref abi)
        let place = allocator.places[address]
        Swag.require(place >= X64.SpillBase and place < X64.LoadedBase)
        if variant == 0
        {
            var emitter = X64.Emitter{module: ref b.module, abi: abi, isNative: true}
            emitter.begin()
            emitter.emit(0)
            emitter.asm.finish()
            let bytes = emitter.asm.code.toSlice()[emitter.functions[0] until emitter.functions[0] + emitter.sizes[0]]
            // The address is loaded into r11 once for the read and remains there for the write.
            const Access: [10] u8 = [0x49, 0x8B, 0x1B, 0x4C, 0x8D, 0x0C, 0x33, 0x4D, 0x89, 0x0B]
            var found = false
            for i in 0 until bytes.count - Access.count + 1
            {
                if not Memory.compare(ref bytes[i], ref Access[0], Access.count)
                {
                    found = true
                    break
                }
            }
            Swag.require(found)
        }
        for abiVariant in VariantCount
        {
            let program = compileVariant(ref b.module, abiVariant)
            for selector in 0_u64 until 2
            {
                var words: [25] u64
                for i in words.count
                {
                    words[i] = 11 + i * 12
                }
                let old = words[selector]
                let result = program.call(0, cast(u64, ref words[0]), selector * 8, 3, 5)
                var expected = old
                for i in 24_u64
                {
                    let arg = i % 3 == 0 ? selector * 8 : i % 3 == 1 ? 3_u64 : 5_u64
                    let item = arg * (i + 2)
                    expected += i == 0 and variant == 2 ? item / 3 : item
                }
                let target = variant == 1 ? 1 - selector : selector
                let increment = variant == 4 ? (old > 20 ? 3_u64 : 0_u64) : selector * 8
                for _ in 8
                {
                    for i in 1_u64 until 24
                    {
                        let index = selector + i
                        expected += index == target ? old + increment : 11 + index * 12
                    }
                }
                Swag.require(result == expected)
                Swag.require(words[target] == old + increment)
                Swag.require(words[1 - target] == (target == 0 ? 23_u64 : 11_u64))
            }
        }
    }
}
