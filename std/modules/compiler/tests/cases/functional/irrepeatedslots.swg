#global private

using Core

enum AddressCase { Same, DifferentSlot, DifferentOffset, DifferentOp }
enum AddressPath { Direct, Copied, Added }

// Both arms compute the address of a slot. The written bytes still agree when the addresses do not.
#test
{
    for isDevice in [false, true]
    {
        for kind in AddressCase
        {
            for path in AddressPath
            {
                var module: IrModule
                module.data.resize(8)
                var b             = IrWriter.start(ref module, "choice", .I64, [.I8])
                let first         = b.slot(16)
                let second        = b.slot(16)
                let firstAddress  = b.op(.SlotAddress, .I64, first)
                let secondAddress = b.op(.SlotAddress, .I64, second)
                b.store(.I32, firstAddress, b.integer(.I32, 11))
                b.store(.I32, firstAddress, b.integer(.I32, 22), 8)
                b.store(.I32, secondAddress, b.integer(.I32, 33))
                let address = b.value(.I64)
                let yes     = b.addBlock()
                let no      = b.addBlock()
                let join    = b.addBlock()
                b.branch(0, yes, no)
                b.begin(yes)
                b.emit({op: .SlotAddress, type: .I64, dst: address, a: first})
                b.jump(join)
                b.begin(no)
                if kind == .DifferentOp
                {
                    b.emit({op: .GlobalAddress, type: .I64, dst: address})
                }
                else
                {
                    b.emit({op: .SlotAddress, type: .I64, dst: address, a: kind == .DifferentSlot ? second : first, imm: kind == .DifferentOffset ? 8 : 0})
                }

                b.jump(join)
                b.begin(join)
                var read = address
                if path == .Copied
                {
                    read = b.op(.Copy, .I64, address)
                }
                else if path == .Added
                {
                    read = b.op(.Add, .I64, address, b.integer(.I64, 0))
                }

                b.ret(b.op(.ExtendU, .I64, b.op(.Load, .I32, read)))

                let before = module
                var promoter: SlotPromoter
                promoter.isForDevice = isDevice
                let changed = promoter.run(ref module.functions[0])
                requireValid(ref module)
                for condition in [0_u64, 1]
                {
                    let expected = runOnce(ref before, 0, [condition])
                    let actual   = runOnce(ref module, 0, [condition])
                    Swag.require(expected.status == .Finished and actual.status == .Finished)
                    Swag.require(actual.value == expected.value)
                }

                if kind == .Same and isDevice
                {
                    Swag.require(changed)
                    Swag.require(countOf(ref module, 0, .Load) == 0)
                }
                else
                {
                    Swag.require(countOf(ref module, 0, .Load) == 1)
                    Swag.require(countOf(ref module, 0, .Store) != 0)
                }
            }
        }
    }
}

// A parameter initially points elsewhere, even if its later write always names a local slot.
#test
{
    for isDevice in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "parameter", .I64, [.I64, .I8])
        let slot  = b.slot(8)
        let local = b.op(.SlotAddress, .I64, slot)
        b.store(.I32, local, b.integer(.I32, 17))
        let yes  = b.addBlock()
        let join = b.addBlock()
        b.branch(1, yes, join)
        b.begin(yes)
        b.emit({op: .SlotAddress, type: .I64, dst: 0, a: slot})
        b.jump(join)
        b.begin(join)
        b.ret(b.op(.ExtendU, .I64, b.op(.Load, .I32, 0)))

        var main     = IrWriter.start(ref module, "caller", .I64, [.I8])
        let external = main.op(.SlotAddress, .I64, main.slot(8))
        main.store(.I32, external, main.integer(.I32, 41))
        main.ret(main.call(.Call, .I64, b.index, [external, 0]))
        let before = module
        var promoter: SlotPromoter
        promoter.isForDevice = isDevice
        discard promoter.run(ref module.functions[b.index])
        requireValid(ref module)
        for condition in [0_u64, 1]
        {
            let expected = runOnce(ref before, main.index, [condition])
            let actual   = runOnce(ref module, main.index, [condition])
            Swag.require(expected.status == .Finished and actual.status == .Finished)
            Swag.require(actual.value == expected.value and actual.value == (condition == 0 ? 41 : 17))
        }

        Swag.require(countOf(ref module, b.index, .Load) == 1)
        Swag.require(countOf(ref module, b.index, .Store) == 1)
    }
}

// The current address is read before a loop writes that same address again.
#test
{
    for isDevice in [false, true]
    {
        var module: IrModule
        var b       = IrWriter.start(ref module, "repeated", .I32, [.I32])
        let slot    = b.slot(4)
        let address = b.value(.I64)
        b.emit({op: .SlotAddress, type: .I64, dst: address, a: slot})
        b.store(.I32, address, b.integer(.I32, 5))
        let count = b.value(.I32)
        b.copy(count, b.integer(.I32, 0))
        let loop = b.addBlock()
        let done = b.addBlock()
        b.branch(b.op(.Eq, .I32, 0, count), done, loop)
        b.begin(loop)
        let value = b.op(.Load, .I32, address)
        b.emit({op: .SlotAddress, type: .I64, dst: address, a: slot})
        b.store(.I32, address, b.op(.Add, .I32, value, b.integer(.I32, 1)))
        b.copy(count, b.op(.Add, .I32, count, b.integer(.I32, 1)))
        b.branch(b.op(.LtU, .I32, count, 0), loop, done)
        b.begin(done)
        b.ret(b.op(.Load, .I32, address))
        let before = module
        var promoter: SlotPromoter
        promoter.isForDevice = isDevice
        let changed = promoter.run(ref module.functions[0])
        requireValid(ref module)
        for count in [0_u64, 1, 7]
        {
            let expected = runOnce(ref before, 0, [count])
            let actual   = runOnce(ref module, 0, [count])
            Swag.require(expected.status == .Finished and actual.status == .Finished)
            Swag.require(actual.value == expected.value and actual.value == 5 + count)
        }

        if isDevice
        {
            Swag.require(changed)
            Swag.require(countOf(ref module, 0, .Load) == 0)
            Swag.require(countOf(ref module, 0, .Store) == 0)
        }
        else
        {
            Swag.require(countOf(ref module, 0, .Load) == 2)
            Swag.require(countOf(ref module, 0, .Store) == 2)
        }
    }
}
