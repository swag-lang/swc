#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Gathers many programs in one, whose exit code tells whether each did what is expected.
//
// Without an argument, the process runs every program that returns, and exits with zero when all
// agree with the reference. With `n` arguments, it runs the program that traps number `n - 1`, and
// exits with [[TrapExit]] plus the code of the trap.
struct ElfBatch
{
    module:    IrModule
    traps:     Array!{u32}     // Trap of each program that stops
    trapCases: Array!{u32}     // Function that runs it
    cases:     Array!{u32}     // Functions that return 1 when the program is right
    record:    u32             // Stands for the host function of the random modules
    digest:    u32
    trap:      u32
}

const TrapExit = 64_u32

private const HashFactor = 0x9E37_79B9_7F4A_7C15_u64

// Mixes the value `value` in the value `hash`.
private func mix(b: *IrWriter, hash, value: u32)->u32
{
    let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, hash, value), b.op(.Const, .I64, imm: HashFactor))
    return b.op(.Add, .I64, mixed, b.integer(.I64, 1))
}

// Does what the digest function of the batch does.
private func digestOf(bytes: [..] const u8)->u64
{
    var hash = 0_u64
    for byte in bytes
    {
        hash = (hash ^ byte) * #wrap HashFactor + #wrap 1
    }

    return hash
}

impl ElfBatch
{
    mtd begin()
    {
        // The first bytes hold the hash of the calls to the host.
        .module.data.resize(16)
        addHost(ref .module, "exit", null, .Void, [.I32])

        var b = IrWriter.start(ref .module, "record", .I64, [.I64, .F64])
        .record = b.index
        let place = b.op(.GlobalAddress, .I64)
        var hash  = mix(ref b, b.op(.Load, .I64, place), 0)
        hash = mix(ref b, hash, b.op(.BitCast, .I64, 1))
        b.store(.I64, place, hash)
        b.ret(b.op(.ShrU, .I64, hash, b.integer(.I64, 7)))

        // digest(address, count)
        b       = IrWriter.start(ref .module, "digest", .I64, [.I64, .I64])
        .digest = b.index
        let sum   = b.value(.I64)
        let index = b.value(.I64)
        let head  = b.addBlock()
        let body  = b.addBlock()
        let done  = b.addBlock()
        b.copy(sum, b.integer(.I64, 0))
        b.copy(index, b.integer(.I64, 0))
        b.jump(head)
        b.begin(head)
        b.branch(b.op(.LtU, .I64, index, 1), body, done)
        b.begin(body)
        let byte = b.op(.Load, .I8, b.op(.Add, .I64, 0, index))
        b.copy(sum, mix(ref b, sum, b.op(.ExtendU, .I64, byte)))
        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
        b.jump(head)
        b.begin(done)
        b.ret(sum)

        b     = IrWriter.start(ref .module, "stopped", .Void, [.I32, .I32, .I32])
        .trap = b.index
        let code = b.op(.Add, .I32, 0, b.integer(.I32, TrapExit))
        discard b.call(.CallHost, .Void, 0, [code])
        b.retVoid()
    }

    // Copies the functions and the data of `source`, and returns the number of its first function.
    mtd append(source: *const IrModule)->u32
    {
        let first = cast(u32, .module.functions.count)
        let data  = .module.data.count
        .module.data.add(source.data.toSlice())
        .module.data.resize((.module.data.count + 15) & ~15_u64)
        for ref function in source.functions
        {
            var copy = deref function
            for ref inst in copy.code
            {
                switch inst.op
                {
                case .Call, .FuncAddress:
                    inst.a += first

                case .GlobalAddress:
                    inst.imm += data

                case .CallHost:
                    inst.op = .Call
                    inst.a  = .record

                default:
                    break
                }
            }

            .module.functions.add(#move copy)
        }

        return first
    }

    // Adds a program of [[IrFuzzer]].
    mtd addFuzz(seed: u64, level: OptimizationLevel)
    {
        var fuzzer: IrFuzzer
        fuzzer.build(seed)
        let source = ref fuzzer.builder.module
        let main   = cast(u32, source.functions.count - 1)
        var wanted: [FuzzInputs.count] u64
        var traps:  [FuzzInputs.count] u32
        for i in FuzzInputs.count
        {
            var reference = IrInterpreter{module: source}
            wanted[i] = reference.run(main, inputsOf(i))
            traps[i]  = reference.trap
        }

        if level != .None
        {
            optimizeModule(source, level)
        }

        let first = .append(source)
        for i in FuzzInputs.count where traps[i] != GaveUp
        {
            var b      = IrWriter.start(ref .module, "case", .I32, [])
            let inputs = inputsOf(i)
            var arguments: [4] u32
            for k in 4
            {
                arguments[k] = b.op(.Const, .I64, imm: inputs[k])
            }

            let result = b.call(.Call, .I64, first + main, arguments)
            b.ret(b.op(.ExtendU, .I32, b.op(.Eq, .I64, result, b.op(.Const, .I64, imm: wanted[i]))))
            .addCase(b.index, traps[i])
        }
    }

    // Adds a program of [[buildRandomModule]], whose calls to the host and data are compared too.
    mtd addRandom(seed: u64, level: OptimizationLevel)
    {
        var source   = buildRandomModule(seed)
        let expected = observe(ref source, seed, seed & 3)
        if expected.result.status != .Finished and expected.result.status != .Trapped
        {
            return
        }

        if level != .None
        {
            optimizeModule(ref source, level)
        }

        let data  = .module.data.count
        let first = .append(ref source)
        var b     = IrWriter.start(ref .module, "case", .I32, [])
        let place = b.op(.GlobalAddress, .I64)
        b.store(.I64, place, b.integer(.I64, 0))
        let result = b.call(.Call, .I64, first, [b.op(.Const, .I64, imm: seed), b.op(.Const, .I64, imm: seed & 3)])
        let calls  = b.op(.Load, .I64, place)
        let digest = b.call(.Call, .I64, .digest, [b.op(.GlobalAddress, .I64, imm: data), b.op(.Const, .I64, imm: source.data.count)])
        var same   = b.op(.Eq, .I64, result, b.op(.Const, .I64, imm: expected.result.value))
        same = b.op(.And, .I8, same, b.op(.Eq, .I64, calls, b.op(.Const, .I64, imm: expected.calls)))
        same = b.op(.And, .I8, same, b.op(.Eq, .I64, digest, b.op(.Const, .I64, imm: digestOf(expected.data.toSlice()))))
        b.ret(b.op(.ExtendU, .I32, same))
        .addCase(b.index, expected.result.status == .Trapped ? cast(u32, expected.result.trap) : NoValue)
    }

    private mtd addCase(function, trap: u32)
    {
        if trap == NoValue
        {
            .cases.add(function)
        }
        else
        {
            .trapCases.add(function)
            .traps.add(trap)
        }
    }

    // Writes the entry, which finds the function of each case in the module data.
    mtd finish()->NativeOptions
    {
        let table = .module.data.count
        .module.data.resize(table + (.cases.count + .trapCases.count) * 8)
        for list in 2
        {
            for function, i in list ? .trapCases : .cases
            {
                let offset = table + (list ? .cases.count + i : i) * 8
                .module.relocations.add(IrRelocation{offset, true, function})
            }
        }

        var b      = IrWriter.start(ref .module, "main", .I32, [.I32])
        let places = b.op(.GlobalAddress, .I64, imm: table)
        let index  = b.value(.I64)
        let failed = b.value(.I32)
        let single = b.addBlock()
        let all    = b.addBlock()
        let head   = b.addBlock()
        let body   = b.addBlock()
        let wrong  = b.addBlock()
        let next   = b.addBlock()
        let done   = b.addBlock()
        let count  = b.op(.ExtendU, .I64, 0)
        b.branch(b.op(.LtU, .I32, b.integer(.I32, 1), 0), single, all)

        func load(b: *IrWriter, table, index: u32)->u32
        {
            return b.op(.Load, .I64, b.op(.Add, .I64, table, b.op(.Mul, .I64, index, b.integer(.I64, 8))))
        }

        b.begin(single)
        let offset = b.op(.Add, .I64, count, b.op(.Const, .I64, imm: .cases.count - #wrap 2))
        discard b.call(.CallIndirect, .I32, load(ref b, places, offset))
        b.ret(b.integer(.I32, 1))

        // The exit code is the number of wrong programs, up to 50.
        b.begin(all)
        b.copy(index, b.integer(.I64, 0))
        b.copy(failed, b.integer(.I32, 0))
        b.jump(head)
        b.begin(head)
        b.branch(b.op(.LtU, .I64, index, b.op(.Const, .I64, imm: .cases.count)), body, done)
        b.begin(body)
        let isRight = b.call(.CallIndirect, .I32, load(ref b, places, index))
        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
        b.branch(b.op(.Eq, .I32, isRight, b.integer(.I32, 0)), wrong, head)
        b.begin(wrong)
        b.copy(failed, b.op(.Add, .I32, failed, b.integer(.I32, 1)))
        b.branch(b.op(.LtU, .I32, failed, b.integer(.I32, 50)), next, done)
        b.begin(next)
        b.jump(head)
        b.begin(done)
        b.ret(failed)

        const Libc: [1] NativeImport = [{library: "libc.so.6"}]
        return NativeOptions{output: .Executable, entry: b.index, trap: .trap, imports: Libc}
    }
}
