#global internal
#global namespace Semantic

using Core

// The types that the addresses of a value show, which a call searches among the places that it receives.
//
// A search asks for all of them at once: each type is one bit, and a region is read once for those that reach it by the same number
// of addresses. What it finds for one type is what a search for this type alone finds, in the same order.

// Holds some of the types that are searched together, as a part of the list of all of them.
struct GoalGroup
{
    first: u32
    count: u32
}

// Tells for which types of a group an address counts, each one being a bit.
struct GoalMarks
{
    shown:  u64     // It can show the object, or something that has it
    passed: u64     // The addresses behind it can lead there
    exact:  u64     // What it shows is the object, and nothing else in it can be
}

// Holds an address that can lead to an object of a type of a group.
struct GoalWay
{
    word:        AddressWord
    using marks: GoalMarks
}

// Holds the types that the searches of a function look for, and the ways to them.
struct MemoryGoals
{
    program:  maybe *const Program
    types:    Array!{TypeId}         // Of all the groups
    groups:   Array!{GoalGroup}
    groupOf:  MarkTable              // By type: the group that has this type alone
    listOf:   MarkTable              // By type of a value: its first group, in the high half, and how many it has
    marks:    Array!{GoalMarks}
    marksOf:  MarkTable              // By group and type that an address shows: its place in `marks`
    ways:     Array!{GoalWay}
    waysOf:   MarkTable              // By group and type of a value: where its ways start, in the high half, and how many it has
    first:    u32                    // Groups of the call that is read
    count:    u32
}

impl MemoryChecker
{
    // The number of types of a group, which is the one of the bits.
    private const GroupSize = 64_u64

    // Says that the next searches are for what the addresses of a value show.
    private mtd startGoals(type: TypeId)
    {
        const MaxDepth = 4
        let goals = ref .goals
        if goals.program != .program
        {
            goals.program = .program
            goals.types.clear()
            goals.groups.clear()
            goals.groupOf.clear()
            goals.listOf.clear()
            goals.marks.clear()
            goals.marksOf.clear()
            goals.ways.clear()
            goals.waysOf.clear()
        }

        let known = goals.listOf.find(type)
        if known != Swag.U64.Max
        {
            goals.first = cast(u32, known >> 32)
            goals.count = cast(u32, known & 0xFFFFFFFF)
            return
        }

        var held:  Array!{TypeId}
        var found: Array!{TypeId}
        held.add(type)
        var at = 0_u64
        for MaxDepth + 1
        {
            let last = held.count
            while at < last
            {
                let words = .types.placeWords(held[at])
                at += 1
                for i in words >> 32 until (words >> 32) + (words & 0xFFFFFFFF)
                {
                    let word = .types.wordOf(i)
                    let list = word.use == .Owned ? ref held : ref found
                    let item = word.use == .Owned ? word.target : .types.goalOf(word.type, word.target)
                    if (word.use != .Owned or item != Native.Invalid and .types.hasView(item)) and not list.contains(item)
                    {
                        list.add(item)
                    }
                }
            }
        }

        goals.first = cast(u32, goals.groups.count)
        goals.count = cast(u32, (found.count + GroupSize - 1) / GroupSize)
        for i in goals.count
        {
            let start = i * GroupSize
            goals.groups.add({cast(u32, goals.types.count), cast(u32, Math.min(GroupSize, found.count - start))})
            goals.types.add(found.toSlice()[start until Math.min(start + GroupSize, found.count)])
        }

        goals.listOf.set(type, cast(u64, goals.first) << 32 | goals.count)
    }

    // Returns the group of the call that has a type, or one for this type alone.
    private mtd groupWith(type: TypeId)->u32
    {
        let goals = ref .goals
        for group in goals.first until goals.first + goals.count
        {
            let item = goals.groups[group]
            if Slice.contains(goals.types.toSlice()[item.first until item.first + item.count], type)
            {
                return group
            }
        }

        let known = goals.groupOf.find(type)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let result = cast(u32, goals.groups.count)
        goals.groups.add({cast(u32, goals.types.count), 1})
        goals.types.add(type)
        goals.groupOf.set(type, result)
        return result
    }

    // Tells for which types of a group an address that shows `target` counts.
    private mtd marksOf(target: TypeId, group: u32)->GoalMarks
    {
        let goals = ref .goals
        let key   = cast(u64, group) << 32 | target
        let known = goals.marksOf.find(key)
        if known != Swag.U64.Max
        {
            return goals.marks[known]
        }

        let item = goals.groups[group]
        var result: GoalMarks
        for i in item.count
        {
            let way = .types.wayOf({0, 8, Native.Invalid, target, .View}, goals.types[item.first + i])
            let bit = 1_u64 << i
            result.shown  |= way.isShown ? bit : 0
            result.passed |= way.isPassed ? bit : 0
            result.exact  |= way.isExact ? bit : 0
        }

        goals.marksOf.set(key, goals.marks.count)
        goals.marks.add(result)
        return result
    }

    // Lists the addresses of a type that lead to the types of a group. Returns where they start in the list of all of them, in the high
    // half, and how many there are.
    private mtd waysTo(type: TypeId, group: u32)->u64
    {
        let goals = ref .goals
        let key   = cast(u64, group) << 32 | type
        let known = goals.waysOf.find(key)
        if known != Swag.U64.Max
        {
            return known
        }

        let first = goals.ways.count
        let words = .types.placeWords(type)
        for i in words >> 32 until (words >> 32) + (words & 0xFFFFFFFF)
        {
            let word = .types.wordOf(i)
            if word.use != .None
            {
                var marks = .marksOf(word.target, group)
                marks.shown = word.use == .Owned ? 0_u64 : marks.shown
                if (marks.shown | marks.passed) != 0
                {
                    goals.ways.add({word, marks})
                }
            }
        }

        let result = first << 32 | (goals.ways.count - first)
        goals.waysOf.set(key, result)
        return result
    }
}
