#global internal

using Core

// Lists what the code of a module names outside of its functions.
//
// The passes that work on the whole module only need these instructions, which are few among all: the code is read once,
// by several threads, and a pass changes what it moves in the code and here. A pass that writes the code of a function
// again calls [[Compiler.ModuleNames.readAgain]], except when it only adds the constants and the addresses that a
// function receives.
struct ModuleNames
{
    lists:   Array!{NameList}     // Names of each function, in the order of its code
    workers: u32     // Largest number of threads that a pass on the module is worth

    // What the data names, once [[Compiler.ModuleNames.readLinks]] is called.
    links: LinkOwners

    private
    {
        storage:   Array!{Array!{ModuleName}}     // Where the lists are
        lentCount: u32     // Functions whose code is to be copied
    }
}

// An instruction that names something: a `Call`, a `FuncAddress`, a `CallHost`, a `HostAddress` or a `GlobalAddress`.
struct ModuleName
{
    inst:  *IrInst
    index: u32      // The function, the function of the host or the value of the data; [[Compiler.NoValue]] when the address is in no value
    op:    IrOp     // As in `inst`
}

// The names of one function.
struct NameList
{
    names: [..] ModuleName = []
}

impl ModuleNames
{
    // Reads all the code of `module`, with at most `workers` threads, or one per processor when it is zero.
    //
    // The first `lentCount` functions get a copy of their code. It is in the memory of a file, where the first change of each
    // page would stop all the threads.
    mtd read(module: *IrModule, workers = 0_u32, lentCount = 0_u32)
        where ends .storage
    {
        .lentCount = lentCount
        .workers   = workersFor(module, workers)
        .lists.clear()
        .storage.clear()
        if lentCount != 0
        {
            // Another capacity takes the list of the functions out of that memory at once.
            module.functions.reserve(module.functions.capacity + 1)
        }

        .readMore(module)
        .lentCount = 0
    }

    // Finds the values that the addresses in the data are in, and lead to.
    mtd readLinks(module: *const IrModule)
        where ends .links.places
        where ends .links.targets
    {
        .links.read(module, .workers)
    }

    // Reads the functions that were added to `module` after the others.
    mtd readMore(module: *IrModule)
    {
        let first = .lists.count
        let count = module.functions.count - first
        let part  = .storage.count
        .lists.resize(module.functions.count)
        .storage.resize(part + groupsOf(count))
        forEachGroup(count, .workers, func|me, module, first, part|(start, end: u64)
        {
            var names: Array!{ModuleName}
            var ends:  [GroupSize] u64
            for i in start until end
            {
                let function = ref module.functions[first + i]
                if first + i < me.lentCount
                {
                    var code: Array!{IrInst}
                    code.add(function.code.toSlice())
                    function.code = #move code
                }

                addNames(module, function, ref names)
                ends[i - start] = names.count
            }

            let group = part + start / GroupSize
            me.storage[group] = #move names
            var next = 0_u64
            for i in start until end
            {
                me.lists[first + i].names = me.storage[group].toSlice()[next until ends[i - start]]
                next = ends[i - start]
            }
        })
    }

    // Empties the list of a function whose code was written again, until [[Compiler.ModuleNames.readAgain]].
    //
    // The list keeps the addresses of the instructions, so a pass that moves names in between would write in the memory
    // that the former code left.
    mtd forget(function: u32) { .lists[function].names = [] }

    // Reads a function whose code was written again.
    mtd readAgain(module: *IrModule, function: u32)
        where ends .storage
    {
        var names: Array!{ModuleName}
        addNames(module, ref module.functions[function], ref names)
        .storage.add(#move names)
        .lists[function].names = .storage.backPtr().toSlice()
    }

    private func addNames(module: *const IrModule, function: *IrFunction, names: *Array!{ModuleName})
    {
        for ref inst in function.code
        {
            switch inst.op
            {
            case .Call, .FuncAddress, .CallHost, .HostAddress: names.add({inst, inst.a, inst.op})
            case .GlobalAddress: names.add({inst, findVariable(module, inst.imm), inst.op})
            default: break
            }
        }
    }

    // Tells whether an address of the code or of the data is in no value of the data, or leads to none.
    mtd const hasStray(module: *const IrModule)->bool
    {
        for ref list in .lists
        {
            for ref it in list.names where it.index == NoValue
            {
                return true
            }
        }

        return not .links.isWhole(module)
    }

    // Gives their new indices to what names functions and values, and adds to each address what its value gains.
    //
    // Each list goes by the old indices, or is empty when nothing changes.
    mtd move(functions: [..] const u32 = [], values: [..] const u32 = [], gains: [..] const u64 = [])
    {
        forEachGroup(.lists.count, .workers, func|me, functions, values, gains|(start, end: u64)
        {
            for i in start until end
            {
                for ref it in me.lists[i].names
                {
                    switch it.op
                    {
                        case .Call, .FuncAddress where functions.count != 0:
                        it.index  = functions[it.index]
                        it.inst.a = it.index

                        case .GlobalAddress where values.count != 0 and it.index != NoValue:
                        it.inst.imm += #wrap gains.count ? gains[it.index] : 0
                        it.index    = values[it.index]

                        default:
                        break
                    }
                }
            }
        })
    }

    // Makes each call run another function, while an address keeps its own.
    mtd moveCalls(functions: [..] const u32)
    {
        forEachGroup(.lists.count, .workers, func|me, functions|(start, end: u64)
        {
            for i in start until end
            {
                for ref it in me.lists[i].names where it.op == .Call
                {
                    it.index  = functions[it.index]
                    it.inst.a = it.index
                }
            }
        })
    }

    // Gives their new indices to what names functions of the host.
    mtd moveHosts(places: [..] const u32)
    {
        forEachGroup(.lists.count, .workers, func|me, places|(start, end: u64)
        {
            for i in start until end
            {
                for ref it in me.lists[i].names where it.op == .CallHost or it.op == .HostAddress
                {
                    it.index  = places[it.index]
                    it.inst.a = it.index
                }
            }
        })
    }
}

// Number of functions that a thread takes at once.
const GroupSize = 64_u64

private func groupsOf(count: u64)->u64 => (count + GroupSize - 1) / GroupSize

// Calls `body` with the indices below `count`, by groups of consecutive ones, from at most `workers` threads.
//
// It returns when all of them are done. Their order is not specified.
func forEachGroup(count: u64, workers: u32, body: func||(start: u64, end: u64))
{
    Driver.forEachIndex(groupsOf(count), workers, func|ref body, count|(group: u64)
    {
        body(group * GroupSize, Math.min((group + 1) * GroupSize, count))
    })
}

// Returns how many threads a pass on the whole module is worth, `workers` at most, or one per processor when it is zero.
func workersFor(module: *const IrModule, workers: u32)->u32
{
    // Threads take longer to start than a small module to read.
    const MinParallelSize = 100_000_u64
    var size = 0_u64
    for ref function in module.functions where size < MinParallelSize
    {
        size += function.code.count
    }

    return size < MinParallelSize ? 1_u32 : workers ? workers : Hardware.processorCount()
}
