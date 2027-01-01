#global public

// The IR defines what the checks of this program would stop: wrapping, conversions out of range, NaN.
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]

using Core

// Tells how a call made by an [[Compiler.Interpreter]] ended.
enum InterpreterStatus: u8
{
    Finished          // The function returned
    Trapped           // The program stopped itself, for the reason in [[Compiler.InterpreterResult.trap]]
    BadAddress        // It accessed memory it does not own and that the host did not allow
    BadCall           // It called an address that is not a function of that signature, or gave one of its functions to the host
    HostMissing       // It called a host function with no address, or with more arguments than a native call takes
    HostStopped       // A host function asked to stop
    StackOverflow     // The calls are too deep or need too much stack
    OutOfBudget       // It used all of [[Compiler.Interpreter.budget]]
    BadArguments      // The host gave a wrong function index or a wrong number of arguments; nothing ran
}

// Holds the result of [[Compiler.Interpreter.call]].
struct InterpreterResult
{
    public value:    u64                               // Bits of the result, zero-extended; zero when there is none
    public status:   InterpreterStatus = .Finished     // How the call ended
    public trap:     IrTrap = .Unreachable             // Reason, when `status` is `Trapped`
    public function: u32    = NoValue                  // Function that was running when the call was stopped
    public position: u32                               // Source position it had reached, as in [[Compiler.IrInst.position]]
}

impl InterpreterResult
{
    // Returns true when the function returned.
    mtd const isFinished()->bool => .status == .Finished
}

// Limits what one [[Compiler.Interpreter]] can use, and chooses what it can reach.
struct InterpreterOptions
{
    public stackSize:       u64  = 1024 * 1024     // Bytes for the stack variables of every running function
    public registerCount:   u64  = 256 * 1024      // Values of every running function
    public maxDepth:        u32  = 16 * 1024       // Number of functions that can run at the same time
    public trustsAddresses: bool                   // Lets the program access any address, as compiled code does
    public runsLong:        bool = true            // Spends more time on the code before it runs, so that it runs faster
    public wideMultiply:    u32  = NoValue         // Function that runs as one instruction, or [[Compiler.NoValue]]: it returns the low half of `a * b + c + d`, and writes the high half at the address `e`
}

// Writes `size` bytes of the module data from `offset` on at `target`, with the addresses that they hold.
internal alias InterpreterFill = func||(interpreter: *Interpreter, target: [*] u8, offset: u64, size: u64)

// Holds one call to a host function bound with [[Compiler.Interpreter.bindHost]].
struct InterpreterHostCall
{
    public interpreter: *Interpreter       // The interpreter, which the host function can call back
    public function:    u32                // Index of the host function in the module
    public arguments:   [..] const u64     // Bits of the arguments, zero-extended
    public result:      u64                // Bits of the result, zero unless the host function sets it
    public stops:       bool               // Set it to end the program with `HostStopped`
}

// Implements a host function without a native address.
alias InterpreterHostBody = func||(call: *InterpreterHostCall)

// Runs an [[Compiler.IrModule]] without producing machine code.
//
// It is for hosts that forbid executable memory, and for code that runs too rarely to be compiled.
// The interpreter owns everything it needs once the module is loaded: the decoded code, the module
// data, the registers and the stack. Nothing is global, so a host can run as many of them as it
// wants, each one used by one thread at a time.
//
// The program cannot crash its host by itself. It reaches the module data, its stack variables and
// what [[Compiler.Interpreter.allowMemory]] adds; any other access ends the call with a status, as
// a trap, an endless recursion or an exhausted budget does. A native host function stays the
// responsibility of the host.
//
// An integer is passed and returned as its bits, zero-extended to 64 bits, and an `F32` as its 32
// low bits. Reading a value that was never written gives any bits. A division by zero traps, and so
// does the signed division of the lowest number by -1; a shift uses the low bits of its count; a
// float too large for the integer it is converted to gives an unspecified number.
//
// ```swag
// var interpreter: Interpreter
// let check = interpreter.load(ref module)
// Swag.assert(check.isValid())
// let result = interpreter.call(0, [40, 2])
// if result.isFinished()
// {
//     Core.Console.println(result.value)
// }
// ```
#[Swag.NoCopy]
struct Interpreter
{
    // Number of instructions the next calls can still run, decreased as they run.
    //
    // A call is charged with the length of its function and a loop with the length of each turn, so
    // the program never runs more instructions than that and can be stopped before.
    public readonly budget: s64 = Swag.S64.Max

    // The host function without a body that ended the last call with [[Compiler.InterpreterStatus.HostMissing]].
    public missing: u32 = NoValue

    // The address that ended the last call with [[Compiler.InterpreterStatus.BadCall]] when it is not that of a function, or zero.
    public refused: u64

    private
    {
        options: InterpreterOptions

        decoder:      Decoder            // Holds the code
        paramTypes:   Array!{IrType}     // Types of the parameters of the hosts
        hosts:        Array!{Host}
        foreignHosts: u32     // First of the ones that `addForeignHosts` made
        ranges:       Array!{MemoryRange}

        // One block: an address for each function, the module data, then the stack.
        memory:     maybe [*] u8
        memorySize: u64
        blockSize:  u64     // Size of the block that has `memory`
        shift:      u64     // Offset of `memory` in this block
        other:      u64     // Address of the data of the interpreter given to `standApart`, or zero
        dataStart:  u64     // Offset of the module data in `memory`
        dataSize:   u64

        // The accesses that start in the window need no other check. It holds the whole memory, or only the
        // stack while pages of the data are missing.
        windowStart: u64     // Address
        windowSize:  u64
        fill:        maybe InterpreterFill     // Gives the missing pages
        filled:      Array!{u64}     // One bit for each page of the data that is there
        dataUses:    u64             // Number of accesses outside of the window while pages are missing
        maxDataUses: u64             // Number after which every page is loaded

        registers:   maybe [*] u64
        frames:      maybe [*] Frame     // Callers of the running function
        depth:       u64     // Number of `frames` in use
        registerTop: u64     // Registers used by the calls in progress
        stackTop:    u64     // Offset in `memory` of the free part of the stack
    }
}

private struct Host
{
    address:    maybe *const void
    body:       maybe InterpreterHostBody
    returnType: IrType
    words:      [2] IrType
    isIndirect: bool
    isWindows:  bool
    firstParam: u32
    paramCount: u32
    signature:  u32
}

// Memory of the host the program can access.
private struct MemoryRange
{
    start: u64
    size:  u64
}

private struct Frame
{
    code:      [*] const ByteInst     // The call to resume after
    registers: [*] u64
    stack:     u64     // Address of the stack variables
    function:  u32
    result:    u32     // Register that receives the result
}

// Bytes after the stack, so that an access that starts inside of the memory never leaves it.
private const MemoryTail = 16_u64

// Size of the parts of the data that a program loads when it first uses them.
private const DataPageSize = 256_u64

// Uses of the data after which loading every page costs less than looking for the missing ones: at least this
// number, and one for each part of this size of the data. A large program has far more data than one evaluation reads.
private const MinDataUses = 16 * 1024_u64
private const DataPerUse  = 32_u64

// What separates the data of two interpreters that stand apart, in the last bits of their addresses, and the room for it.
// No two bits that follow each other are the same in both, above those of the alignment.
private const ApartRoom   = 0x40_0000_u64
private const ApartBits   = 0x15_5555_u64

// Addresses below are never valid, as in a process.
private const NullPageSize = 4096_u64

private const TrapsByIndex: [#typeof(IrTrap).values.count] IrTrap = #run {
    var table: [#typeof(IrTrap).values.count] IrTrap
    for trap in IrTrap
    {
        table[cast(u8, trap)] = trap
    }

    return table
}

impl Interpreter
{
    mtd opDrop() { .release() }

    // Forgets the module and frees the memory.
    mtd release()
        where ends .decoder.signatures
        where ends .frames
        where ends .memory
        where ends .registers
    {
        if .memory
        {
            Memory.free(.memory - .shift, .blockSize)
        }

        if .registers
        {
            Memory.free(.registers, .options.registerCount * 8)
            Memory.free(.frames, .options.maxDepth * #sizeof(Frame))
        }

        .memory      = null
        .frames      = null
        .memorySize  = 0
        .registers   = null
        .registerTop = 0
        .decoder.clear()
        .paramTypes.clear()
        .hosts.clear()
        .fill = null
        .filled.clear()
    }

    // Replaces the program by `module`, which is not referenced afterwards.
    //
    // The interpreter keeps its own copy of the data, with the relocations applied, so two
    // interpreters never share a global variable. Returns what is wrong with a module that cannot
    // run, and is then empty.
    mtd load(module: *const IrModule, options: InterpreterOptions = {})->IrVerification
    {
        let check = verifyModule(module)
        return check.isValid() ? .loadWith(module, module.data.count, null, options) : check
    }

    // Tells that the next module to load runs in `other` too, with as much data, and that the numbers made from the addresses
    // must be different here, whatever their part that is kept.
    //
    // Two blocks of the allocator are often at the same place of two parts of the memory, and then many digits are the same.
    internal mtd standApart(other: *const Interpreter) { .other = other.addressAt(other.dataStart) }

    // Loads a valid module whose `dataSize` bytes of data come from `fill`, when the program uses them. Without it,
    // the module has them.
    //
    // With it, a function is only decoded when it is first called: `module` must stay as it is, and a host cannot
    // call the interpreter back. `sources` gives the functions that run instead of those of the module, or is empty.
    // `places` then tells the index of each function that their code names.
    internal mtd loadWith(module: *const IrModule, dataSize: u64, fill: maybe InterpreterFill, options: InterpreterOptions = {}, sources: [..] *const IrFunction = [], places: maybe *const HashTable!{u32, u32} = null)->IrVerification
    {
        .release()
        var check: IrVerification
        .options = options
        .allocate(module, sources.count != 0 ? sources.count : module.functions.count, dataSize, fill)

        let decoder = ref .decoder
        decoder.module       = module
        decoder.dataAddress  = .addressAt(.dataStart)
        decoder.tokenAddress = .addressAt(0)
        decoder.wideMultiply = options.wideMultiply
        decoder.fuses        = options.runsLong
        decoder.places       = places
        decoder.sources.add(sources)
        if sources.count == 0
        {
            for ref function in module.functions
            {
                decoder.sources.add(function)
            }
        }

        decoder.functions.reserve(decoder.sources.count)
        decoder.start()
        for ref host in module.hosts
        {
            var copy: Host
            copy.address    = host.address
            copy.returnType = host.returnType
            copy.words      = host.words
            copy.isIndirect = host.isIndirect
            copy.isWindows  = host.isWindows
            copy.firstParam = cast(u32, .paramTypes.count)
            copy.paramCount = cast(u32, host.params.count)
            copy.signature  = decoder.signatureOf(host.returnType, host.params.toSlice())
            .paramTypes.add(host.params.toSlice())
            .hosts.add(#move copy)
        }

        for function, i in decoder.sources
        {
            if not decoder.addFunction(cast(u32, i))
            {
                check.function = cast(u32, i)
                check.message  = Format.toString("function % `%`: stack variables are too large", i, function.name)
                .release()
                return check
            }
        }

        if fill == null
        {
            var count = decoder.code.count
            for ref function in module.functions
            {
                count += function.code.count + 1
            }

            decoder.code.reserve(count)
            decoder.positions.reserve(count)
            for i in module.functions.count
            {
                decoder.decodeFunction(cast(u32, i))
            }
        }

        if options.trustsAddresses
        {
            // Every signature must be known.
            decoder.addSignatures()
            .addForeignHosts(decoder)
        }

        .relocate(module)
        if module.interpreted != 0 and module.interpreted <= dataSize
        {
            .touch(module.interpreted - 1, 1)
            (unwrap .memory)[.dataStart + module.interpreted - 1] = 1
        }

        return check
    }

    // Adds a host function for each signature, which stands for any function at an address that the
    // program received.
    private mtd addForeignHosts(decoder: *const Decoder)
    {
        .foreignHosts = cast(u32, .hosts.count)
        .hosts.resize(.hosts.count + decoder.signatures.count)
        for key, index in decoder.signatures
        {
            let host = ref .hosts[.foreignHosts + index]
            host.returnType = Decoder.typeOf(key[0])
            host.firstParam = cast(u32, .paramTypes.count)
            host.paramCount = cast(u32, key.length - 1)
            host.signature  = index
            for i in 1 until key.length
            {
                .paramTypes.add(Decoder.typeOf(key[i]))
            }
        }
    }

    // Lets the program access the `size` bytes of the host at `address`.
    mtd allowMemory(address: [*] const void, size: u64)
        where ends .ranges
    {
        .ranges.add(MemoryRange{cast(u64, address), size})
    }

    // Forbids every address given to [[Compiler.Interpreter.allowMemory]].
    mtd forbidMemory()
    {
        .ranges.clear()
    }

    // Forbids one address given to [[Compiler.Interpreter.allowMemory]].
    mtd forbidMemory(address: [*] const void)
    {
        for i in .ranges.count where .ranges[i].start == cast(u64, address)
        {
            .ranges.removeAt(i)
            return
        }
    }

    // Returns the `size` bytes of the program at `address`, or null when it cannot read them all.
    mtd readable(address, size: u64)->maybe [*] const u8
    {
        return address != 0 and .canAccess(address, size) ? cast([*] const u8, address) : null
    }

    // Makes `body` run when the program calls host function `index`, instead of its native address.
    //
    // It must be called after [[Compiler.Interpreter.load]], which forgets the previous bodies.
    mtd bindHost(index: u32, body: InterpreterHostBody)
        where .hosts keeps body
    {
        .hosts[index].body = body
    }

    // Returns the address of byte `offset` of the module data, valid until the next load.
    mtd dataAddress(offset: u64 = 0)->[*] void
    {
        Swag.assert(offset <= .dataSize)
        return unwrap .memory + .dataStart + offset
    }

    // Loads the bytes of the module data that a host reads or writes, before it does.
    internal mtd touch(offset, size: u64)
    {
        if .fill == null or offset >= .dataSize or size == 0
        {
            return
        }

        let last = Math.min(size - 1, .dataSize - 1 - offset) + offset
        for page in offset / DataPageSize until last / DataPageSize + 1
        {
            let bit = 1_u64 << cast(u32, page % 64)
            if .filled[page / 64] & bit == 0
            {
                .filled[page / 64] |= bit
                let start = page * DataPageSize
                .fill(me, unwrap .memory + .dataStart + start, start, Math.min(DataPageSize, .dataSize - start))
            }
        }
    }

    // Returns the address that stands for function `index` in the program. It is not executable.
    mtd const functionAddress(index: u32)->u64
    {
        Swag.assert(index < .decoder.functions.count)
        return .addressAt(cast(u64, index) * FunctionTokenSize)
    }

    // Returns the index of the function that `address` stands for, or [[Compiler.NoValue]].
    //
    // A host function that receives a callback uses it to call the function back.
    mtd const functionAt(address: u64)->u32
    {
        let offset = address - #wrap .addressAt(0)
        let index  = offset / FunctionTokenSize
        return offset % FunctionTokenSize == 0 and index < .decoder.functions.count ? cast(u32, index) : NoValue
    }

    // Returns whether a call reached function `index`, when the data of the module comes from [[loadWith]].
    internal mtd const hasRun(index: u32)->bool => .decoder.functions[index].count != 0

    // Sets how many instructions the next calls can run.
    //
    // A negative budget makes the next call stop before it runs a function.
    mtd setBudget(instructions: s64)
    {
        .budget = instructions
    }

    // Runs function `index` with the bits of its arguments, and returns when it ends.
    //
    // A host function can call it while the program runs. A call that was stopped leaves the module
    // data as it was at that time, and the next call can be made as usual.
    mtd call(index: u32, arguments: [..] const u64)->InterpreterResult
    {
        if index >= .decoder.functions.count or arguments.count != .decoder.functions[index].params
        {
            return {status: .BadArguments}
        }

        let function = ref .decoder.functions[index]
        if not .hasRoom(.registerTop, function, .stackTop)
        {
            return {status: .StackOverflow, function: index}
        }

        let registers = unwrap .registers + .registerTop
        for value, i in arguments
        {
            registers[i] = value
        }

        // The state is restored whatever stopped the call, with the callers it had.
        let depth       = .depth
        let registerTop = .registerTop
        let stackTop    = .stackTop
        defer
        {
            .depth       = depth
            .registerTop = registerTop
            .stackTop    = stackTop
        }

        .budget -= function.count
        if .budget < 0
        {
            .budget = 0
            return {status: .OutOfBudget, function: index}
        }

        return .run(index, registers)
    }
}

private impl Interpreter
{
    mtd const addressAt(offset: u64)->u64 => cast(u64, .memory) + offset

    mtd allocate(module: *const IrModule, functionCount, dataSize: u64, fill: maybe InterpreterFill)
    {
        let alignment = Math.max(module.dataAlign, 64)
        .dataStart  = Memory.align(functionCount * FunctionTokenSize, alignment)
        .dataSize   = dataSize
        .stackTop   = Memory.align(.dataStart + .dataSize, 16)
        .memorySize = .stackTop + Memory.align(.options.stackSize, 16)

        .blockSize = .memorySize + MemoryTail + (.other ? ApartRoom : 0_u64)
        let block  = cast([*] u8, Memory.alloc(.blockSize, alignment: alignment))
        let wanted = .other + #wrap (ApartBits & ~cast(u64, alignment - 1))
        .shift = .other ? (wanted - #wrap (cast(u64, block) + .dataStart)) % ApartRoom : 0
        let memory = block + .shift
        .memory    = memory
        .registers = cast([*] u64, Memory.alloc(.options.registerCount * 8, alignment: 16))
        .frames    = cast([*] Frame, Memory.alloc(.options.maxDepth * #sizeof(Frame), alignment: 16))
        Memory.clear(memory, .dataStart)
        .fill        = fill
        .dataUses    = 0
        .maxDataUses = Math.max(MinDataUses, dataSize / DataPerUse)
        if fill != null
        {
            .filled.resize(dataSize / DataPageSize / 64 + 1)
            .windowStart = .addressAt(.stackTop)
            .windowSize  = .memorySize - .stackTop
        }
        else
        {
            Memory.copy(memory + .dataStart, module.data.storage(), dataSize)
            .openWindow()
        }
    }

    // Lets every access to the memory go without another check, once all the data is there.
    mtd openWindow()
    {
        .fill        = null
        .windowStart = .addressAt(0)
        .windowSize  = .memorySize
    }

    mtd relocate(module: *const IrModule)
    {
        for ref it in module.relocations
        {
            let place   = cast(*const u64, unwrap .memory + .dataStart + it.offset)
            let address = it.wordOf(.addressAt(it.isFunction ? it.target * FunctionTokenSize : .dataStart + it.target), deref place)
            Swag.memcpy(.memory + .dataStart + it.offset, ref address, 8)
        }
    }

    // Tells whether `function` can start with its registers and its stack variables there.
    #[Swag.Inline]
    mtd const hasRoom(registers: u64, function: *const ByteFunction, stack: u64)->bool
    {
        return registers + function.registers <= .options.registerCount and stack + function.frame <= .memorySize
    }

    // Tells whether the program can access a few bytes at `address`, which is not in the window.
    #[Swag.NoInline]
    mtd isReachable(address, size: u64)->bool
    {
        let offset = address - #wrap .addressAt(0)
        if offset < .memorySize
        {
            .useData(offset, size)
            return true
        }

        return .isAllowed(address, size)
    }

    // Tells whether the host lets the program access `size` bytes at `address`.
    internal mtd const isAllowed(address, size: u64)->bool
    {
        if .options.trustsAddresses
        {
            return address >= NullPageSize
        }

        for ref it in .ranges
        {
            let offset = address - #wrap it.start
            if offset <= it.size and size <= it.size - offset
            {
                return true
            }
        }

        return false
    }

    // Loads what the program is about to access from byte `offset` of its memory on.
    mtd useData(offset, size: u64)
    {
        if .fill == null
        {
            return
        }

        .dataUses += 1
        if .dataUses > .maxDataUses
        {
            .touch(0, .dataSize)
            .openWindow()
            return
        }

        // An access can start before the data, in what stands for the functions.
        let end = offset + size
        if end > .dataStart
        {
            let start = Math.max(offset, .dataStart)
            .touch(start - .dataStart, end - start)
        }
    }

    // Tells whether the program can access `size` bytes at `address`, whatever the size.
    mtd canAccess(address, size: u64)->bool
    {
        let offset = address - #wrap .addressAt(0)
        if offset <= .memorySize and size <= .memorySize - offset
        {
            .useData(offset, size)
            return true
        }

        return .isAllowed(address, size)
    }

    // Finds the function or the host function that the program calls by its address.
    mtd findCallee(address: u64, signature: u32)->struct {function: u32, host: u32}
    {
        let index = .functionAt(address)
        if index != NoValue
        {
            // A function ignores the last addresses that a call gives when it does not take them.
            let known = .decoder.functions[index].signature
            var given = signature
            while given != known and given != NoValue
            {
                given = .decoder.shorter[given]
            }

            return {given == known ? index : NoValue, NoValue}
        }

        for ref host, i in .hosts
        {
            if address != 0 and cast(u64, host.address) == address and host.signature == signature
            {
                return {NoValue, cast(u32, i)}
            }
        }

        if .options.trustsAddresses and address >= NullPageSize
        {
            let place = .foreignHosts + signature
            .hosts[place].address = cast(*const void, address)
            return {NoValue, place}
        }

        return {NoValue, NoValue}
    }

    // Calls a host function whose arguments follow the registers in use.
    mtd callHost(index: u32, arguments: [*] const u64, result: *u64)->InterpreterStatus
    {
        let host  = ref .hosts[index]
        let count = cast(u64, host.paramCount)
        if host.body
        {
            var call = InterpreterHostCall{interpreter: me, function: index, arguments: Swag.makeSlice(arguments, count)}
            host.body(ref call)
            deref result = call.result & maskOf(host.returnType)
            return call.stops ? .HostStopped : .Finished
        }

        let place   = host.isWindows ? count - 1 : count - 2
        let address = host.isIndirect or host.isWindows ? cast(*const void, arguments[place]) : host.address
        if not address
        {
            .missing = index
            return .HostMissing
        }

        let known = host.isIndirect or host.isWindows ? .functionAt(cast(u64, address)) : NoValue
        if known != NoValue
        {
            return .callEntry(known, arguments, place, host.isWindows ? result : null)
        }

        // The address of an interpreted function means nothing outside of the interpreter.
        let params = rangeOf(ref .paramTypes, host.firstParam, host.paramCount)
        for i in count where params[i] == .I64 and .functionAt(arguments[i]) != NoValue
        {
            return .BadCall
        }

        if host.isWindows
        {
            let isDone = callWindows(address, host.returnType, params[until count - 1], arguments, result)
            deref result &= maskOf(host.returnType)
            return isDone ? .Finished : .HostMissing
        }

        return callNative(address, host.returnType, host.words, params, arguments, result) ? .Finished : .HostMissing
    }

    // Runs a function of the program that a call gives the address of, after its `count` arguments. It can take fewer.
    //
    // Without a place for its result, it returns the address of two words, and the address of their copy follows its own.
    mtd callEntry(index: u32, arguments: [*] const u64, count: u64, value: maybe *u64)->InterpreterStatus
    {
        let params = cast(u64, .decoder.functions[index].params)
        if params > count
        {
            return .BadCall
        }

        let result = .call(index, Swag.makeSlice(arguments, params))
        if not result.isFinished()
        {
            return result.status
        }

        if value != null
        {
            deref value = result.value
            return .Finished
        }

        const WordsSize = 16_u64
        let target = arguments[count + 1]
        if .readable(result.value, WordsSize) == null or .readable(target, WordsSize) == null
        {
            return .BadAddress
        }

        Memory.copy(cast([*] u8, target), cast([*] const u8, result.value), WordsSize)
        return .Finished
    }

    // Runs `entry`, whose arguments are in `firstRegisters`, until it returns.
    //
    // The state of the running function lives in locals and its callers wait in `frames`.
    mtd run(entry: u32, firstRegisters: [*] u64)->InterpreterResult
    {
        var functions     = .decoder.functions.storage()
        let frames        = unwrap .frames
        let firstDepth    = .depth
        let memoryStart   = .addressAt(0)
        let stackEnd      = .addressAt(.memorySize)
        let registerStart = unwrap .registers
        let registerEnd   = registerStart + .options.registerCount

        // Decoding a function can move them.
        var code: [*] const ByteInst = .decoder.code.storage()
        var lists  = .decoder.lists.storage()
        var before = cast(u64, code)

        var function  = entry
        var inst      = code + functions[entry].code
        var registers = firstRegisters
        var stack     = .addressAt(.stackTop)
        var budget    = .budget
        var depth     = firstDepth

        // What the program accesses without another check. Using the data can make it larger.
        var windowStart = .windowStart
        var windowSize  = .windowSize

        // Where the program was when it went to the instruction that stops it, and why.
        var stoppedAt  = inst
        var reason     = InterpreterStatus.Finished
        var badAddress = 0_u64

        defer { .budget = budget > 0 ? budget : 0 }

        // Goes on with the instruction that ends the call, since a mixin cannot leave this function.
        #[Swag.Mixin]
        func refuse(status: InterpreterStatus)
        {
            reason    = status
            stoppedAt = inst
            inst      = code
        }

        // Goes to the target of the jump, and charges the turn of the loop when it goes back.
        #[Swag.Mixin]
        func jump()
        {
            let distance = inst.offset()
            inst += distance
            if distance < 0
            {
                budget += distance
                if budget < 0
                {
                    refuse(.OutOfBudget)
                }
            }
        }

        #[Swag.Mixin]
        func jumpIf(taken: #code->bool)
        {
            if #inject(taken)
            {
                jump()
            }
        }

        #[Swag.Mixin]
        func reaches(address, size: u64)->bool
        {
            var result = address - #wrap windowStart < windowSize
            if not result
            {
                result      = .isReachable(address, size)
                windowStart = .windowStart
                windowSize  = .windowSize
            }

            return result
        }

        // The same for any size, even zero.
        #[Swag.Mixin]
        func reachesAll(address, size: u64)->bool
        {
            return address - #wrap windowStart < windowSize and size <= windowStart + windowSize - address or .canAccess(address, size)
        }

        #[Swag.Mixin]
        func load!{T}(address: u64)
        {
            if reaches(address, #sizeof(T))
            {
                registers[inst.d] = deref cast(*const T, address)
            }
            else
            {
                badAddress = address
                refuse(.BadAddress)
            }
        }

        #[Swag.Mixin]
        func store!{T}(address: u64)
        {
            if reaches(address, #sizeof(T))
            {
                deref cast(*T, address) = cast #wrap (T, registers[inst.b])
            }
            else
            {
                badAddress = address
                refuse(.BadAddress)
            }
        }

        // Gives the callers the code where it is now, which decoding a function can move.
        #[Swag.Mixin]
        func follow()
        {
            let now = cast(u64, code)
            if now != before
            {
                for i in firstDepth until depth
                {
                    frames[i].code = code + (cast(u64, frames[i].code) - before) / #sizeof(ByteInst)
                }

                before = now
            }
        }

        // The function to call, and the registers of its arguments.
        var callee = 0_u32
        var list   = lists

        // Starts function `callee`, whose registers follow these of its caller.
        #[Swag.Mixin]
        func enter()
        {
            let caller    = functions + function
            let target    = functions + callee
            let arguments = registers + caller.registers
            let frame     = stack + caller.frame
            if arguments + target.registers > registerEnd or
               frame + target.frame > stackEnd or
               depth == .options.maxDepth
            {
                refuse(.StackOverflow)
            }
            else
            {
                for i in target.params
                {
                    arguments[i] = registers[list[i]]
                }

                frames[depth] = {inst, registers, stack, function, inst.d}
                depth         += 1
                function      = callee
                registers     = arguments
                stack         = frame
                inst          = code + target.code - 1
                budget        -= target.count
                if budget < 0
                {
                    refuse(.OutOfBudget)
                }
            }
        }

        // Runs host function `callee`, whose arguments follow the registers of its caller.
        #[Swag.Mixin]
        func enterHost()
        {
            let caller    = functions + function
            let count     = .hosts[callee].paramCount
            let arguments = registers + caller.registers
            var status    = InterpreterStatus.StackOverflow
            if arguments + count <= registerEnd
            {
                for i in count
                {
                    arguments[i] = registers[list[i]]
                }

                .budget      = budget
                .depth       = depth
                .stackTop    = stack + caller.frame - memoryStart
                .registerTop = cast(u64, arguments + count - registerStart)
                let at = inst - code
                status = .callHost(callee, arguments, ref registers[inst.d])
                budget = .budget

                // A function of the program can have run, and been decoded.
                functions = .decoder.functions.storage()
                code      = .decoder.code.storage()
                lists     = .decoder.lists.storage()
                follow()
                inst      = code + at
                stoppedAt = inst
            }

            if status != .Finished
            {
                refuse(status)
            }
        }

        // Each turn starts with `inst += 1`, so a jump leaves `inst` before its target.
        inst -= 1
        for
        {
            inst += 1
            switch inst.op
            {
            case .Const:
                registers[inst.d] = inst.wide()

            case .Move:
                registers[inst.d] = registers[inst.a]

            // Integers
            case .Add64:
                registers[inst.d] = registers[inst.a] + #wrap registers[inst.b]

            case .Add64I:
                registers[inst.d] = registers[inst.a] + #wrap inst.immediate()

            case .Add32:
                registers[inst.d] = low32(registers[inst.a]) + #wrap low32(registers[inst.b])

            case .Add32I:
                registers[inst.d] = low32(registers[inst.a]) + #wrap inst.b

            case .Sub64:
                registers[inst.d] = registers[inst.a] - #wrap registers[inst.b]

            case .Sub32:
                registers[inst.d] = low32(registers[inst.a]) - #wrap low32(registers[inst.b])

            case .Mul64:
                registers[inst.d] = registers[inst.a] * #wrap registers[inst.b]

            case .MulHigh:
                var high: u64
                discard Swag.mulWide(registers[inst.a], registers[inst.b], ref high)
                registers[inst.d] = high

            case .Mul64I:
                registers[inst.d] = registers[inst.a] * #wrap inst.immediate()

            case .Mul32:
                registers[inst.d] = low32(registers[inst.a]) * #wrap low32(registers[inst.b])

            case .Mul32I:
                registers[inst.d] = low32(registers[inst.a]) * #wrap inst.b

            case .And:
                registers[inst.d] = registers[inst.a] & registers[inst.b]

            case .AndI:
                registers[inst.d] = registers[inst.a] & inst.immediate()

            case .Or:
                registers[inst.d] = registers[inst.a] | registers[inst.b]

            case .OrI:
                registers[inst.d] = registers[inst.a] | inst.immediate()

            case .Xor:
                registers[inst.d] = registers[inst.a] ^ registers[inst.b]

            case .XorI:
                registers[inst.d] = registers[inst.a] ^ inst.immediate()

            case .Neg64:
                registers[inst.d] = 0_u64 - #wrap registers[inst.a]

            case .Neg32:
                registers[inst.d] = 0_u32 - #wrap low32(registers[inst.a])

            case .CountOnes:
                registers[inst.d] = Swag.countOnes(registers[inst.a])

            case .LeadingZeros64:
                registers[inst.d] = Swag.leadingZeros(registers[inst.a])

            case .LeadingZeros32:
                registers[inst.d] = Swag.leadingZeros(low32(registers[inst.a]))

            case .TrailingZeros64:
                registers[inst.d] = Swag.trailingZeros(registers[inst.a])

            case .TrailingZeros32:
                registers[inst.d] = Swag.trailingZeros(low32(registers[inst.a]))

            case .SwapBytes64:
                registers[inst.d] = Swag.byteSwap(registers[inst.a])

            case .SwapBytes32:
                registers[inst.d] = Swag.byteSwap(registers[inst.a]) >> 32

            case .Shl64:
                registers[inst.d] = registers[inst.a] << (registers[inst.b] & 63)

            case .Shl64I:
                registers[inst.d] = registers[inst.a] << (inst.b & 63)

            case .Shl32:
                registers[inst.d] = low32(registers[inst.a]) << (registers[inst.b] & 31)

            case .Shl32I:
                registers[inst.d] = low32(registers[inst.a]) << (inst.b & 31)

            case .ShrU64:
                registers[inst.d] = registers[inst.a] >> (registers[inst.b] & 63)

            case .ShrU64I:
                registers[inst.d] = registers[inst.a] >> (inst.b & 63)

            case .ShrU32:
                registers[inst.d] = registers[inst.a] >> (registers[inst.b] & 31)

            case .ShrU32I:
                registers[inst.d] = registers[inst.a] >> (inst.b & 31)

            case .ShrS64:
                registers[inst.d] = cast #bit (u64, signed64(registers[inst.a]) >> (registers[inst.b] & 63))

            case .ShrS64I:
                registers[inst.d] = cast #bit (u64, signed64(registers[inst.a]) >> (inst.b & 63))

            case .ShrS32:
                registers[inst.d] = cast #bit (u32, signed32(registers[inst.a]) >> (registers[inst.b] & 31))

            case .ShrS32I:
                registers[inst.d] = cast #bit (u32, signed32(registers[inst.a]) >> (inst.b & 31))

            // Divisions
            case .DivS:
                if registers[inst.b] == 0
                {
                    return .stop(.Trapped, inst, function, .DivideByZero)
                }

                registers[inst.d] = divideSigned(registers[inst.a], registers[inst.b], inst.size)

            case .RemS:
                if registers[inst.b] == 0
                {
                    return .stop(.Trapped, inst, function, .DivideByZero)
                }

                registers[inst.d] = remainderSigned(registers[inst.a], registers[inst.b], inst.size)

            case .DivU:
                if registers[inst.b] == 0
                {
                    return .stop(.Trapped, inst, function, .DivideByZero)
                }

                registers[inst.d] = registers[inst.a] / registers[inst.b]

            case .RemU:
                if registers[inst.b] == 0
                {
                    return .stop(.Trapped, inst, function, .DivideByZero)
                }

                registers[inst.d] = registers[inst.a] % registers[inst.b]

            case .Zext8:
                registers[inst.d] = registers[inst.a] & 0xFF

            case .Zext16:
                registers[inst.d] = registers[inst.a] & 0xFFFF

            case .Zext32:
                registers[inst.d] = registers[inst.a] & 0xFFFF_FFFF

            case .Sext8:
                registers[inst.d] = cast #bit (u64, signed64(registers[inst.a] << 56) >> 56)

            case .Sext16:
                registers[inst.d] = cast #bit (u64, signed64(registers[inst.a] << 48) >> 48)

            case .Sext32:
                registers[inst.d] = cast #bit (u64, cast(s64, signed32(registers[inst.a])))

            // What several of the others do
            case .AddShifted:
                registers[inst.d] = registers[inst.a] + #wrap (registers[inst.b] << inst.size)

            case .AddAdd:
                registers[inst.d] = registers[inst.a] + #wrap registers[inst.b] + #wrap registers[inst.extra]

            case .AddLtU:
                registers[inst.d] = registers[inst.extra] + #wrap one(registers[inst.a] < registers[inst.b])

            case .OrLtU:
                registers[inst.d] = registers[inst.extra] | one(registers[inst.a] < registers[inst.b])

            // Floats
            case .AddF32:
                registers[inst.d] = bitsOf(addFloats(asF32(registers[inst.a]), asF32(registers[inst.b])))

            case .SubF32:
                registers[inst.d] = bitsOf(asF32(registers[inst.a]) - asF32(registers[inst.b]))

            case .MulF32:
                registers[inst.d] = bitsOf(multiplyFloats(asF32(registers[inst.a]), asF32(registers[inst.b])))

            case .DivF32:
                registers[inst.d] = bitsOf(asF32(registers[inst.a]) / asF32(registers[inst.b]))

            case .NegF32:
                registers[inst.d] = registers[inst.a] ^ 0x8000_0000

            case .SqrtF32:
                registers[inst.d] = bitsOf(Swag.sqrt(asF32(registers[inst.a])))

            case .FloorF32:
                registers[inst.d] = bitsOf(Swag.floor(asF32(registers[inst.a])))

            case .CeilF32:
                registers[inst.d] = bitsOf(Swag.ceil(asF32(registers[inst.a])))

            case .TruncF32:
                registers[inst.d] = bitsOf(Swag.trunc(asF32(registers[inst.a])))

            case .RoundF32:
                registers[inst.d] = bitsOf(cast(f32, roundAway(asF32(registers[inst.a]))))

            case .Device:
                let function = cast(u8, inst.extra)
                discard computeDevice(deref cast(*const IrDeviceCall, ref function), registers[inst.a], registers[inst.b], ref registers[inst.d])

            case .AddF64:
                registers[inst.d] = bitsOf(addFloats(asF64(registers[inst.a]), asF64(registers[inst.b])))

            case .SubF64:
                registers[inst.d] = bitsOf(asF64(registers[inst.a]) - asF64(registers[inst.b]))

            case .MulF64:
                registers[inst.d] = bitsOf(multiplyFloats(asF64(registers[inst.a]), asF64(registers[inst.b])))

            case .DivF64:
                registers[inst.d] = bitsOf(asF64(registers[inst.a]) / asF64(registers[inst.b]))

            case .NegF64:
                registers[inst.d] = registers[inst.a] ^ 0x8000_0000_0000_0000

            case .SqrtF64:
                registers[inst.d] = bitsOf(Swag.sqrt(asF64(registers[inst.a])))

            case .FloorF64:
                registers[inst.d] = bitsOf(Swag.floor(asF64(registers[inst.a])))

            case .CeilF64:
                registers[inst.d] = bitsOf(Swag.ceil(asF64(registers[inst.a])))

            case .TruncF64:
                registers[inst.d] = bitsOf(Swag.trunc(asF64(registers[inst.a])))

            case .RoundF64:
                registers[inst.d] = bitsOf(roundAway(asF64(registers[inst.a])))

            // Comparisons
            case .Eq:
                registers[inst.d] = one(registers[inst.a] == registers[inst.b])

            case .EqI:
                registers[inst.d] = one(registers[inst.a] == inst.immediate())

            case .Ne:
                registers[inst.d] = one(registers[inst.a] != registers[inst.b])

            case .NeI:
                registers[inst.d] = one(registers[inst.a] != inst.immediate())

            case .LtU:
                registers[inst.d] = one(registers[inst.a] < registers[inst.b])

            case .LtUI:
                registers[inst.d] = one(registers[inst.a] < inst.immediate())

            case .LeU:
                registers[inst.d] = one(registers[inst.a] <= registers[inst.b])

            case .LeUI:
                registers[inst.d] = one(registers[inst.a] <= inst.immediate())

            case .LtS64:
                registers[inst.d] = one(signed64(registers[inst.a]) < signed64(registers[inst.b]))

            case .LtS64I:
                registers[inst.d] = one(signed64(registers[inst.a]) < signed64(inst.immediate()))

            case .LeS64:
                registers[inst.d] = one(signed64(registers[inst.a]) <= signed64(registers[inst.b]))

            case .LeS64I:
                registers[inst.d] = one(signed64(registers[inst.a]) <= signed64(inst.immediate()))

            case .LtS32:
                registers[inst.d] = one(signed32(registers[inst.a]) < signed32(registers[inst.b]))

            case .LtS32I:
                registers[inst.d] = one(signed32(registers[inst.a]) < signed32(inst.b))

            case .LeS32:
                registers[inst.d] = one(signed32(registers[inst.a]) <= signed32(registers[inst.b]))

            case .LeS32I:
                registers[inst.d] = one(signed32(registers[inst.a]) <= signed32(inst.b))

            case .EqF32:
                registers[inst.d] = one(asF32(registers[inst.a]) == asF32(registers[inst.b]))

            case .NeF32:
                registers[inst.d] = one(asF32(registers[inst.a]) != asF32(registers[inst.b]))

            case .LtF32:
                registers[inst.d] = one(asF32(registers[inst.a]) < asF32(registers[inst.b]))

            case .LeF32:
                registers[inst.d] = one(asF32(registers[inst.a]) <= asF32(registers[inst.b]))

            case .EqF64:
                registers[inst.d] = one(asF64(registers[inst.a]) == asF64(registers[inst.b]))

            case .NeF64:
                registers[inst.d] = one(asF64(registers[inst.a]) != asF64(registers[inst.b]))

            case .LtF64:
                registers[inst.d] = one(asF64(registers[inst.a]) < asF64(registers[inst.b]))

            case .LeF64:
                registers[inst.d] = one(asF64(registers[inst.a]) <= asF64(registers[inst.b]))

            case .MulAddF32:
                let addend = asF32(registers[inst[1].a])
                registers[inst.d] = bitsOf(fuseFloats(asF32(registers[inst.a]), asF32(registers[inst.b]), addend))
                inst += 1

            case .MulAddF64:
                let addend = asF64(registers[inst[1].a])
                registers[inst.d] = bitsOf(fuseFloats(asF64(registers[inst.a]), asF64(registers[inst.b]), addend))
                inst += 1

            case .Select:
                registers[inst.d] = registers[registers[inst[1].a] != 0 ? inst.a : inst.b]
                inst += 1

            // Conversions
            case .SignedToF32:
                registers[inst.d] = bitsOf(cast(f32, signed64(registers[inst.a])))

            case .SignedToF64:
                registers[inst.d] = bitsOf(cast(f64, signed64(registers[inst.a])))

            case .UnsignedToF32:
                registers[inst.d] = bitsOf(cast(f32, registers[inst.a]))

            case .UnsignedToF64:
                registers[inst.d] = bitsOf(cast(f64, registers[inst.a]))

            case .F32ToF64:
                registers[inst.d] = bitsOf(cast(f64, asF32(registers[inst.a])))

            case .F64ToF32:
                registers[inst.d] = bitsOf(cast(f32, asF64(registers[inst.a])))

            case .F32ToInt:
                registers[inst.d] = floatToInteger(asF32(registers[inst.a]), inst.size, inst.extra != 0)

            case .F64ToInt:
                registers[inst.d] = floatToInteger(asF64(registers[inst.a]), inst.size, inst.extra != 0)

            // Memory
            case .Load8:
                load!{u8}(registers[inst.a] + #wrap inst.immediate())

            case .Load16:
                load!{u16}(registers[inst.a] + #wrap inst.immediate())

            case .Load32:
                load!{u32}(registers[inst.a] + #wrap inst.immediate())

            case .Load64:
                load!{u64}(registers[inst.a] + #wrap inst.immediate())

            case .LoadAt8:
                load!{u8}(registers[inst.a] + #wrap registers[inst.b] + #wrap inst.extra)

            case .LoadAt16:
                load!{u16}(registers[inst.a] + #wrap registers[inst.b] + #wrap inst.extra)

            case .LoadAt32:
                load!{u32}(registers[inst.a] + #wrap registers[inst.b] + #wrap inst.extra)

            case .LoadAt64:
                load!{u64}(registers[inst.a] + #wrap registers[inst.b] + #wrap inst.extra)

            case .LoadScaled16:
                load!{u16}(registers[inst.a] + #wrap registers[inst.b] * #wrap 2 + #wrap inst.extra)

            case .LoadScaled32:
                load!{u32}(registers[inst.a] + #wrap registers[inst.b] * #wrap 4 + #wrap inst.extra)

            case .LoadScaled64:
                load!{u64}(registers[inst.a] + #wrap registers[inst.b] * #wrap 8 + #wrap inst.extra)

            case .Store8:
                store!{u8}(registers[inst.a] + #wrap cast #bit (u64, inst.offset()))

            case .Store16:
                store!{u16}(registers[inst.a] + #wrap cast #bit (u64, inst.offset()))

            case .Store32:
                store!{u32}(registers[inst.a] + #wrap cast #bit (u64, inst.offset()))

            case .Store64:
                store!{u64}(registers[inst.a] + #wrap cast #bit (u64, inst.offset()))

            case .StoreAt8:
                store!{u8}(registers[inst.a] + #wrap registers[inst.d] + #wrap inst.extra)

            case .StoreAt16:
                store!{u16}(registers[inst.a] + #wrap registers[inst.d] + #wrap inst.extra)

            case .StoreAt32:
                store!{u32}(registers[inst.a] + #wrap registers[inst.d] + #wrap inst.extra)

            case .StoreAt64:
                store!{u64}(registers[inst.a] + #wrap registers[inst.d] + #wrap inst.extra)

            case .StoreScaled16:
                store!{u16}(registers[inst.a] + #wrap registers[inst.d] * #wrap 2 + #wrap inst.extra)

            case .StoreScaled32:
                store!{u32}(registers[inst.a] + #wrap registers[inst.d] * #wrap 4 + #wrap inst.extra)

            case .StoreScaled64:
                store!{u64}(registers[inst.a] + #wrap registers[inst.d] * #wrap 8 + #wrap inst.extra)

            case .LoadSlot8:
                registers[inst.d] = deref cast(*const u8, stack + inst.b)

            case .LoadSlot16:
                registers[inst.d] = deref cast(*const u16, stack + inst.b)

            case .LoadSlot32:
                registers[inst.d] = deref cast(*const u32, stack + inst.b)

            case .LoadSlot64:
                registers[inst.d] = deref cast(*const u64, stack + inst.b)

            case .StoreSlot8:
                deref cast(*u8, stack + inst.d) = cast #wrap (u8, registers[inst.b])

            case .StoreSlot16:
                deref cast(*u16, stack + inst.d) = cast #wrap (u16, registers[inst.b])

            case .StoreSlot32:
                deref cast(*u32, stack + inst.d) = cast #wrap (u32, registers[inst.b])

            case .StoreSlot64:
                deref cast(*u64, stack + inst.d) = registers[inst.b]

            case .ZeroSlot:
                Swag.memset(cast([*] void, stack + inst.d), 0, inst.wide())

            case .ZeroSlot64:
                deref cast(*u64, stack + inst.d) = 0

            case .SlotAddress:
                registers[inst.d] = stack + inst.b

            case .MemCopy:
                let size        = inst[1].wide()
                let destination = registers[inst.a]
                let source      = registers[inst.b]
                inst += 1
                if size != 0
                {
                    if not reachesAll(destination, size)
                    {
                        return .stopOnAddress(destination, inst, function)
                    }

                    if not reachesAll(source, size)
                    {
                        return .stopOnAddress(source, inst, function)
                    }

                    // The ranges must not overlap, but a wrong program cannot be trusted for that.
                    if size == 16
                    {
                        copyWords(destination, source, 2)
                    }
                    else if size == 32
                    {
                        copyWords(destination, source, 4)
                    }
                    else
                    {
                        Swag.memmove(cast([*] void, destination), cast([*] const void, source), size)
                    }
                }

            case .MemEqual:
                let size  = registers[inst[1].a]
                let left  = registers[inst.a]
                let right = registers[inst.b]
                let into  = inst.d
                inst += 1
                if size != 0 and (not reachesAll(left, size) or not reachesAll(right, size))
                {
                    return .stopOnAddress(.canAccess(left, size) ? right : left, inst, function)
                }

                registers[into] = size == 0 or Swag.memcmp(cast([*] const void, left), cast([*] const void, right), size) == 0 ? 1 : 0

            case .MemZero:
                let size        = inst[1].wide()
                let destination = registers[inst.a]
                inst += 1
                if size != 0
                {
                    if not reachesAll(destination, size)
                    {
                        return .stopOnAddress(destination, inst, function)
                    }

                    Swag.memset(cast([*] void, destination), 0, size)
                }

            case .Atomic:
                let address = registers[inst.a]
                if not reachesAll(address, 1_u64 << inst.size)
                {
                    return .stopOnAddress(address, inst, function)
                }

                registers[inst.d] = runAtomic(inst.extra, inst.size, address, registers[inst.b], registers[inst[1].a])
                inst += 1

            case .Vector:
                let detail = inst[1].d
                let type   = deref cast(*const IrType, ref inst.size)
                let target = registers[inst.a]
                let first  = registers[inst.b]
                let second = registers[inst[1].a]
                let bytes  = isWideVector(detail) ? 32_u64 : 16
                let op     = vectorOpOf(detail)
                if not reachesAll(target, op == .SignMask or op == .ReadXcr0 ? 4 : bytes)
                {
                    return .stopOnAddress(target, inst, function)
                }

                if op < .CpuId and not reachesAll(first, op == .Splat ? sizeOf(type) : bytes)
                {
                    return .stopOnAddress(first, inst, function)
                }

                if not isUnary(op) and not reachesAll(second, op >= .Shl and op <= .ShrS ? 16 : bytes)
                {
                    return .stopOnAddress(second, inst, function)
                }

                runVector(detail, type, target, first, second)
                inst += 1

            case .MulWide:
                list = lists + inst.b
                let address = registers[list[4]]
                if reaches(address, 8)
                {
                    registers[inst.d] = Swag.mulWide(registers[list[0]],
                                                     registers[list[1]],
                                                     registers[list[2]],
                                                     registers[list[3]],
                                                     ref deref cast(*u64, address))
                }
                else
                {
                    badAddress = address
                    refuse(.BadAddress)
                }

            // Calls
            case .Call:
                callee = inst.a
                list   = lists + inst.b
                enter()

            case .CallHost:
                callee = inst.a
                list   = lists + inst.b
                enterHost()

            case .CallIndirect:
                let found = .findCallee(registers[inst.a], lists[inst.b])
                list = lists + inst.b + 1
                if found.function != NoValue
                {
                    callee = found.function
                    enter()
                }
                else if found.host != NoValue
                {
                    callee = found.host
                    enterHost()
                }
                else
                {
                    .refused = registers[inst.a]
                    return .stop(.BadCall, inst, function)
                }

            case .Return:
                let value = inst.size != 0 ? registers[inst.a] : 0
                if depth == firstDepth
                {
                    return {value: value}
                }

                depth -= 1
                let frame = ref frames[depth]
                inst      = frame.code
                registers = frame.registers
                stack     = frame.stack
                function  = frame.function
                registers[frame.result] = value

            // Jumps
            case .Jump:
                jump()

            case .JumpIf:
                jumpIf(registers[inst.a] != 0)

            case .JumpIfNot:
                jumpIf(registers[inst.a] == 0)

            case .JumpEq:
                jumpIf(registers[inst.a] == registers[inst.b])

            case .JumpEqI:
                jumpIf(registers[inst.a] == inst.immediate())

            case .JumpNe:
                jumpIf(registers[inst.a] != registers[inst.b])

            case .JumpNeI:
                jumpIf(registers[inst.a] != inst.immediate())

            case .JumpLtU:
                jumpIf(registers[inst.a] < registers[inst.b])

            case .JumpLtUI:
                jumpIf(registers[inst.a] < inst.immediate())

            case .JumpLeU:
                jumpIf(registers[inst.a] <= registers[inst.b])

            case .JumpGeUI:
                jumpIf(registers[inst.a] >= inst.immediate())

            case .JumpLtS64:
                jumpIf(signed64(registers[inst.a]) < signed64(registers[inst.b]))

            case .JumpLtS64I:
                jumpIf(signed64(registers[inst.a]) < signed64(inst.immediate()))

            case .JumpLeS64:
                jumpIf(signed64(registers[inst.a]) <= signed64(registers[inst.b]))

            case .JumpGeS64I:
                jumpIf(signed64(registers[inst.a]) >= signed64(inst.immediate()))

            case .JumpLtS32:
                jumpIf(signed32(registers[inst.a]) < signed32(registers[inst.b]))

            case .JumpLtS32I:
                jumpIf(signed32(registers[inst.a]) < signed32(inst.b))

            case .JumpLeS32:
                jumpIf(signed32(registers[inst.a]) <= signed32(registers[inst.b]))

            case .JumpGeS32I:
                jumpIf(signed32(registers[inst.a]) >= signed32(inst.b))

            case .StepJumpLtUI32:
                registers[inst.a] = low32(registers[inst.a]) + #wrap inst.extra
                jumpIf(registers[inst.a] < inst.immediate())

            case .StepJumpLtU32:
                registers[inst.a] = low32(registers[inst.a]) + #wrap inst.extra
                jumpIf(registers[inst.a] < registers[inst.b])

            case .StepJumpLtUI64:
                registers[inst.a] = registers[inst.a] + #wrap inst.extra
                jumpIf(registers[inst.a] < inst.immediate())

            case .StepJumpLtU64:
                registers[inst.a] = registers[inst.a] + #wrap inst.extra
                jumpIf(registers[inst.a] < registers[inst.b])

            case .Trap:
                return .stop(.Trapped, inst, function, TrapsByIndex[inst.a])

            case .Stop:
                if reason == .BadAddress
                {
                    return .stopOnAddress(badAddress, stoppedAt, function)
                }

                return .stop(reason, stoppedAt, function)

            case .Decode:
                .decoder.decodeFunction(function)
                functions = .decoder.functions.storage()
                code      = .decoder.code.storage()
                lists     = .decoder.lists.storage()
                follow()
                inst   = code + functions[function].code - 1
                budget -= functions[function].count
                if budget < 0
                {
                    refuse(.OutOfBudget)
                }

            case .Next, .Nop:
                unreachable
            }
        }
    }

    // Describes why `function` stops at the instruction `at`.
    #[Swag.NoInline]
    mtd stop(status: InterpreterStatus, at: [*] const ByteInst, function: u32, trap: IrTrap = .Unreachable)->InterpreterResult
    {
        let position = .decoder.positions[cast(u64, at - .decoder.code.storage())]
        return {status: status, trap: trap, function: function, position: position}
    }

    #[Swag.NoInline]
    mtd stopOnAddress(address: u64, at: [*] const ByteInst, function: u32)->InterpreterResult
    {
        return address < NullPageSize ? .stop(.Trapped, at, function, .NullAddress) : .stop(.BadAddress, at, function)
    }
}

#[Swag.Inline]
{
    private func one(condition: bool)->u64 => condition ? 1 : 0
    internal func low32(bits: u64)->u32    => cast(u32, bits & 0xFFFF_FFFF)
    private func signed32(bits: u64)->s32  => cast #bit (s32, low32(bits))
    private func signed32(bits: u32)->s32  => cast #bit (s32, bits)
    private func signed64(bits: u64)->s64  => cast #bit (s64, bits)
    private func asF32(bits: u64)->f32     => cast #bit (f32, low32(bits))
    private func asF64(bits: u64)->f64     => cast #bit (f64, bits)
    internal func bitsOf(value: f32)->u64  => cast #bit (u32, value)
    internal func bitsOf(value: f64)->u64  => cast #bit (u64, value)
}

// Copies 8-byte words, for sizes too small to call something.
#[Swag.Inline]
private func copyWords(destination, source, count: u64)
{
    let into = cast([*] u64, destination)
    let from = cast([*] const u64, source)
    for i in count
    {
        into[i] = from[i]
    }
}

// Divides signed numbers that leave `unused` high bits. The machine refuses the most negative value over -1,
// where the IR wraps.
private func divideSigned(left, right: u64, unused: u8)->u64
{
    let dividend = signed64(left << unused) >> unused
    let divisor  = signed64(right << unused) >> unused
    let quotient = divisor == -1 ? 0 - #wrap dividend : dividend / divisor
    return (cast #bit (u64, quotient) << unused) >> unused
}

private func remainderSigned(left, right: u64, unused: u8)->u64
{
    let dividend  = signed64(left << unused) >> unused
    let divisor   = signed64(right << unused) >> unused
    let remainder = divisor == -1 ? 0 : dividend % divisor
    return (cast #bit (u64, remainder) << unused) >> unused
}

// Runs the atomic operation numbered `op` on the integer of `1 << size` bytes at `address`, and returns
// what was there.
#[Swag.NoInline]
private func runAtomic(op: u16, size: u8, address, value, expected: u64)->u64
{
    switch size
    {
    case 0:  return accessAtomic!{u8}(op, address, value, expected)
    case 1:  return accessAtomic!{u16}(op, address, value, expected)
    case 2:  return accessAtomic!{u32}(op, address, value, expected)
    default: return accessAtomic!{u64}(op, address, value, expected)
    }
}

private func accessAtomic!{T}(op: u16, address, value, expected: u64)->T
{
    let place  = cast(*T, address)
    let number = cast #wrap (T, value)
    switch op
    {
    case cast(u8, IrOp.AtomicLoad):     return Swag.atomicLoad(place)
    case cast(u8, IrOp.AtomicAdd):      return Swag.atomicAdd(place, number)
    case cast(u8, IrOp.AtomicAnd):      return Swag.atomicAnd(place, number)
    case cast(u8, IrOp.AtomicOr):       return Swag.atomicOr(place, number)
    case cast(u8, IrOp.AtomicXor):      return Swag.atomicXor(place, number)
    case cast(u8, IrOp.AtomicExchange): return Swag.atomicExchange(place, number)
    case cast(u8, IrOp.AtomicCompare):  return Swag.atomicCompareExchange(place, cast #wrap (T, expected), number)
    }

    Swag.atomicStore(place, number)
    return 0
}

// Converts a float to an integer of `size` bits. The result is unspecified when it does not fit.
private func floatToInteger(value: f64, size: u8, signed: bool)->u64
{
    // A float below 2^63 converts through a signed number; NaN fails every comparison.
    let mask = Swag.U64.Max >> (64_u32 - size)
    if value >= -9223372036854775808.0 and value < 9223372036854775808.0
    {
        return cast #bit (u64, cast(s64, value)) & mask
    }

    if not signed and value >= 9223372036854775808.0 and value < 18446744073709551616.0
    {
        return ((cast #bit (u64, cast(s64, value - 9223372036854775808.0))) | (1_u64 << 63)) & mask
    }

    return 0
}
