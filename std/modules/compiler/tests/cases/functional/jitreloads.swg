#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const MemoryBytes = 256_u32

// Writes functions that load more values than there are registers, and that write some of these places before the
// values are read.
struct ReloadWriter
{
    dice:   IrDice
    b:      IrBuilder
    slot:   u32
    memory: u32     // Address of the bytes in the slot
    hash:   u32
    loaded: Array!{u32}
}

impl ReloadWriter
{
    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        let touch = .b.begin("touch", .Void, [.I64, .I64])
        .b.store(.I64, 0, 1, 24)
        .b.retVoid()
        .b.module.functions[touch].isKept = true

        discard .b.begin("reloads", .I64, [.I64, .I64, .I64, .I64])
        .slot   = .b.slot(MemoryBytes)
        .memory = .b.emit(.SlotAddress, .I64, .I64, .slot, NoValue)
        for i in MemoryBytes / 8
        {
            let mixed = .b.binary(.Mul, .I64, .b.binary(.Add, .I64, i & 3, .b.constant(.I64, i + 1)), .b.constant(.I64, 0x9E37_79B9_7F4A_7C15))
            .b.store(.I64, .memory, mixed, i * 8)
        }

        .hash = .b.value(.I64)
        .b.copy(.hash, 3)
        for _ in 2
        {
            .loaded.clear()
            for _ in 16 + .dice.below(24)
            {
                .loaded.add(.load())
                .disturb(4)
            }

            .useAll()
            if .dice.chance(50)
            {
                .loop()
            }

            .disturb(50)
            .useAll()
        }

        .b.ret(.I64, .hash)
    }

    // Returns an address in the memory, and sometimes hides where it is.
    mtd address()->struct {base: u32, offset: u64}
    {
        let offset = .dice.below(MemoryBytes / 8 - 1) * 8
        switch .dice.below(3)
        {
        case 0:
            return {.memory, offset}

        case 1:
            return {.b.emit(.SlotAddress, .I64, .I64, .slot, NoValue), offset}

        default:
            let index = .b.binary(.And, .I64, .b.emit(.Copy, .I64, .I64, .dice.below(4)), .b.constant(.I64, 15))
            return {.b.binary(.Add, .I64, .memory, .b.binary(.Shl, .I64, index, .b.constant(.I64, 3))), (offset / 2) & ~7_u64}
        }
    }

    mtd load()->u32
    {
        let place = .address()
        return .b.load(.dice.pick([IrType.I64, .I64, .I32, .I16, .F64, .F32]), place.base, place.offset + .dice.below(2) * 4)
    }

    mtd disturb(percent: u32)
    {
        if .dice.chance(percent)
        {
            let place = .address()
            let type  = .dice.pick([IrType.I64, .I32, .I8])
            .b.store(type, place.base, type == .I64 ? .hash : .b.emit(.Truncate, type, type, .hash), place.offset)
        }

        if .dice.chance(percent / 4)
        {
            discard .b.call(.Call, .Void, 0, [.memory, .hash])
        }
    }

    mtd use(value: u32)
    {
        let type = .b.current().values[value]
        var bits = value
        if type == .F64
        {
            bits = .b.emit(.BitCast, .I64, .I64, .b.binary(.AddF, .F64, value, value))
        }
        else if type == .F32
        {
            bits = .b.emit(.ExtendU, .I64, .I64, .b.emit(.BitCast, .I32, .I32, value))
        }
        else if type != .I64
        {
            bits = .b.emit(.ExtendU, .I64, .I64, value)
        }

        .b.copy(.hash, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .hash, .b.constant(.I64, 31)), bits))
    }

    mtd useAll()
    {
        for value in .loaded
        {
            .use(value)
        }
    }

    // Reads some of the values at each turn, and sometimes writes where they come from.
    mtd loop()
    {
        let turn = .b.value(.I64)
        let body = .b.newBlock()
        let next = .b.newBlock()
        .b.copy(turn, .b.constant(.I64, 0))
        .b.jump(body)
        .b.enter(body)
        for _ in 6
        {
            .use(.dice.pick(.loaded.toSlice()))
        }

        .disturb(30)
        .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, turn, .b.constant(.I64, 5)), body, next)
        .b.enter(next)
    }
}

// A value that has no register is read again where it was loaded from, only when this place still holds it.
#test
{
    let seeds = seedCount(300)
    var count = 0_u32
    for seed in seeds
    {
        var writer: ReloadWriter
        writer.write(seed)
        let source = ref writer.b.module
        Swag.require(verifyModule(source).isValid(), verifyModule(source).message)
        var module = deref source
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(source) and checkModule(ref module, source), Format.toString("seed %", seed).toString())

        var body:      X64.Body
        var allocator: X64.Allocator
        let abi = X64.abiOf(.SystemV)
        body.build(source, 1)
        allocator.run(source, 1, ref body, ref abi, ref abi)
        for place in allocator.places where place >= X64.LoadedBase and place < X64.IncomingBase
        {
            count += 1
        }
    }

    Swag.require(count > seeds, Format.toString("% values stay in memory", count).toString())
}
