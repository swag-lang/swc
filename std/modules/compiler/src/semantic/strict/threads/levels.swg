#global internal
#global namespace Semantic

using Core

// The levels of the locks, and which one is above which.
//
// A task that holds a level only waits for one above it. A module orders its own levels, and everything that it imports is
// above them: no circle of tasks that wait for each other can go up all the time.

// Tells that nothing is taken, instead of the number of a level.
const NoLevel = 0_u32

// Tells that any lock can be taken, instead of the number of a level.
const AnyLevel = 1_u32

private const FirstLevel = 2_u32

// Stands for the runtime, which every module imports.
const RuntimeModule = Swag.U32.Max - 1

// Holds a level, or everything that the locks of a module can be when it has no name.
struct ThreadLevel
{
    module: u32        // Module that declares it, `RuntimeModule` or `NoModule`
    name:   NameId     // Name, or zero
    rank:   u32        // Place in the order of its module from 1, or zero when the module does not order it
}

// Holds the levels of a program. Nothing changes them once the checkers run.
struct ThreadLevels
{
    private
    {
        items:   Array!{ThreadLevel}         // From the number `FirstLevel` on
        ofUse:   HashTable!{u32, u32}        // Level that each use of `Swag.Level` gives, by its number
        locks:   HashTable!{u32, NameId}     // Lock that each use of `Swag.GuardedBy` names, by its number
        reached: Array!{bool}                // Whether a module imports another one, itself or through others
        shared:  NameId                      // `Swag`, the level of the locks of the runtime
        count:   u32     // Number of modules
    }
}

impl ThreadLevels
{
    // Reads the levels and the orders that the sources declare, and reports what is wrong in them.
    mtd read(program: *Program)
        where ends .items
        where ends .reached
        where ends program.names
    {
        .readModules(program)
        for module in .count
        {
            .items.add({module: module})
        }

        .items.add({module: NoModule})
        .items.add({module: RuntimeModule})
        .shared = program.names.intern("Swag")
        let level = program.names.intern("Level")
        let order = program.names.intern("LevelOrder")
        let guard = program.names.intern("GuardedBy")
        for i in cast(u32, program.attributeUses.count)
        {
            let use = program.attributeUses[i]
            if use.known == order
            {
                .readOrder(program, use)
            }
        }

        for i in cast(u32, program.attributeUses.count)
        {
            let use = program.attributeUses[i]
            if use.known == level
            {
                .ofUse.add(i + 1, .numberOf(moduleOf(program, use.unit), nameGiven(program, use, 0)))
            }
            else if use.known == guard
            {
                .locks.add(i + 1, nameGiven(program, use, 0))
            }
        }
    }

    // Returns the level that the attributes of a lock give it, or the one of a lock without a level in `module`.
    mtd const levelOf(program: *const Program, uses, module: u32)->u32
    {
        let level = .statedIn(program, uses)
        return level == NoLevel ? .bottomOf(module) : level
    }

    // Returns the level that some attributes name, or `NoLevel`.
    mtd const statedIn(program: *const Program, uses: u32)->u32
    {
        var item = uses
        while item != 0
        {
            if let known = .ofUse.tryFind(item)
            {
                return known.value
            }

            item = program.attributeUses[item - 1].previous
        }

        return NoLevel
    }

    // Returns the level that some attributes give to a channel or to an executor, or `NoLevel`.
    //
    // It is not the one of the runtime: only a lock always ends without anything else.
    mtd const statedForWait(program: *const Program, uses: u32)->u32
    {
        let level = .statedIn(program, uses)
        return level == .bottomOf(RuntimeModule) ? NoLevel : level
    }

    // Returns the name of the lock that guards a variable with these attributes, or zero.
    mtd const guardOf(program: *const Program, uses: u32)->NameId
    {
        var item = uses
        while item != 0
        {
            if let known = .locks.tryFind(item)
            {
                return known.value
            }

            item = program.attributeUses[item - 1].previous
        }

        return 0
    }

    // Returns whether a level has a name.
    mtd const isNamed(level: u32)->bool
    {
        return level != NoLevel and level != AnyLevel and .items[level - FirstLevel].name != 0
    }

    // Returns whether a module names levels.
    mtd const hasNames(module: u32)->bool
    {
        for ref item in .items where item.module == module and item.name != 0
        {
            return true
        }

        return false
    }

    // Returns the level below all those of a module.
    mtd const bottomOf(module: u32)->u32
    {
        let place = module == RuntimeModule ? .count + 1 : module == NoModule ? .count : module
        return FirstLevel + place
    }

    // Finds a level that a source of `module` names. Returns `NoLevel` when there is none.
    //
    // It is one of the module, else one of what it imports, else the name of a module, for all of its locks.
    mtd const find(program: *const Program, module: u32, name: NameId)->u32
    {
        if name == .shared
        {
            return .bottomOf(RuntimeModule)
        }

        var result = NoLevel
        for ref item, i in .items where item.name == name and item.module == module
        {
            return FirstLevel + cast(u32, i)
        }

        for ref item, i in .items where item.name == name and .imports(module, item.module)
        {
            result = FirstLevel + cast(u32, i)
        }

        for i in .count where result == NoLevel and program.symbols[program.modules[i].space].name == name
        {
            result = .bottomOf(i)
        }

        return result
    }

    // Returns whether a task that holds `held` can wait for `level`.
    mtd const isAbove(level, held: u32)->bool
    {
        if level < FirstLevel or held < FirstLevel
        {
            return level == NoLevel or held == NoLevel
        }

        let first  = .items.opIndexPtr(level - FirstLevel)
        let second = .items.opIndexPtr(held - FirstLevel)
        return first.module == second.module
               ? first.rank > second.rank and second.rank != 0
               : .imports(second.module, first.module)
    }

    // Returns whether all that `level` tells is at `floor` or above it.
    mtd const isWithin(level, floor: u32)->bool
    {
        if level == NoLevel or level == floor or floor == AnyLevel
        {
            return true
        }

        if level == AnyLevel or floor == NoLevel
        {
            return false
        }

        let first  = .items.opIndexPtr(level - FirstLevel)
        let second = .items.opIndexPtr(floor - FirstLevel)
        return .isAbove(level, floor) or first.module == second.module and second.name == 0
    }

    // Returns a level that two others are at or above.
    mtd const lowest(first, second: u32)->u32
    {
        if .isWithin(first, second)
        {
            return second == NoLevel ? first : second
        }

        if .isWithin(second, first)
        {
            return first == NoLevel ? second : first
        }

        let isSame = first >= FirstLevel and
                     second >= FirstLevel and
                     .items[first - FirstLevel].module == .items[second - FirstLevel].module
        return isSame ? .bottomOf(.items[first - FirstLevel].module) : AnyLevel
    }

    // Returns the name of a level for a message.
    mtd const nameOf(program: *const Program, level: u32)->String
    {
        if level < FirstLevel
        {
            return level == NoLevel ? "nothing" : "any lock"
        }

        let item = .items.opIndexPtr(level - FirstLevel)
        if item.name != 0
        {
            // Two modules can have the same name for their own.
            for ref other in .items where other.name == item.name and other.module != item.module and item.module < .count
            {
                return Format.toString("level '%' of '%'", program.names.get(item.name), .nameOfModule(program, item.module))
            }

            return Format.toString("level '%'", program.names.get(item.name))
        }

        switch item.module
        {
        case RuntimeModule: return "a lock of the runtime"
        case NoModule:      return "a lock without a level"
        default:            return Format.toString("a lock of '%' without a level", .nameOfModule(program, item.module))
        }
    }

    private mtd const nameOfModule(program: *const Program, module: u32)->string
    {
        return program.names.get(program.symbols[program.modules[module].space].name)
    }

    // Returns whether a module imports another one, itself or through others.
    mtd const imports(module, other: u32)->bool
    {
        if module == RuntimeModule or module == other
        {
            return false
        }

        return other == RuntimeModule or
               other != NoModule and
               (module == NoModule or .reached[module * .count + other])
    }

    private mtd readModules(program: *const Program)
    {
        .count = cast(u32, program.modules.count)
        .reached.resize(cast(u64, .count) * .count)
        for module in .count
        {
            var waiting: Array!{u32}
            waiting.add(module)
            while not waiting.isEmpty()
            {
                for next in program.modules[waiting.popBack()].needs where next != module and not .reached[module * .count + next]
                {
                    .reached[module * .count + next] = true
                    waiting.add(next)
                }
            }
        }
    }

    // Reads an order of levels, the lowest one first. A module has only one, so that no two of them can disagree.
    private mtd readOrder(program: *Program, use: AttributeUse)
    {
        let module = moduleOf(program, use.unit)
        for ref item in .items where item.module == module and item.rank != 0
        {
            program.report(use.unit, .StrictErrLockOrder, use.item, {"tok", "LevelOrder"})
            return
        }

        for i in countGiven(program, use)
        {
            let name = nameGiven(program, use, i)
            if name == 0
            {
                continue
            }

            if name == .shared
            {
                program.report(use.unit, .StrictErrLockOrder, use.item, {"left", program.names.get(name)})
                continue
            }

            let level = .items.opIndexPtr(.numberOf(module, name) - FirstLevel)
            if level.rank != 0
            {
                program.report(use.unit, .StrictErrLockOrder, use.item, {"tok", program.names.get(name)})
            }

            level.rank = i + 1
        }
    }

    // Returns the number of a level, which is added the first time.
    //
    // A lock can have the level of the runtime, above all the others: nothing can be taken under it, not even memory.
    private mtd numberOf(module: u32, name: NameId)->u32
    {
        if name == .shared
        {
            return .bottomOf(RuntimeModule)
        }

        for ref item, i in .items where item.module == module and item.name == name
        {
            return FirstLevel + cast(u32, i)
        }

        .items.add({module: module, name: name})
        return FirstLevel + cast(u32, .items.count) - 1
    }
}

// Returns the module of a source, where the runtime is one.
func moduleOf(program: *const Program, unit: u32)->u32
{
    let source = ref program.units[unit]
    // A standalone runtime check can give its sources a module index.
    let isRuntime = source.isOwn and program.hasRuntime and not source.isLazy or
                    source.module == NoModule and (source.isLazy or source.isHost or source.isOwn)
    return isRuntime ? RuntimeModule : source.module
}

// Returns the number of arguments of an attribute.
private func countGiven(program: *const Program, use: AttributeUse)->u32
{
    return use.call == 0 ? 0 : cast(u32, program.treeOf(use.unit).childList(use.call, Slot.CallExpr.Arguments).count)
}

// Returns the name that a text given to an attribute spells, or zero.
func nameGiven(program: *Program, use: AttributeUse, index: u32)->NameId
{
    if index >= countGiven(program, use)
    {
        return 0
    }

    let tree = program.treeOf(use.unit)
    let node = tree.childList(use.call, Slot.CallExpr.Arguments)[index]
    if tree.kindOf(node) != .StringLiteral
    {
        return 0
    }

    let text = program.tokenText(use.unit, tree.node(node).token)
    return text.count < 2 ? 0 : program.names.intern(text[1 until text.count - 1])
}
