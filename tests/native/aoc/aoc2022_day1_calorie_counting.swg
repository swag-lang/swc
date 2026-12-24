#global private

// Advent of Code 2022 - Day 1: Calorie Counting
//
// Each Elf carries a list of food items (calories per item).
// Part 1: find the Elf with the most total calories.
// Part 2: find the total carried by the top 3 Elves.
//
// The solution deliberately exercises many Swag features:
// structs, enums, generics, lambdas, interfaces, UFCS,
// slices, element iteration, compile-time assertions, and more.

const MaxElves = 8
const MaxFoodItemsPerElf = 8

// ---------------------------------------------------------------------------
// Domain types
// ---------------------------------------------------------------------------

enum Rank: u8
{
    First
    Second
    Third
}

struct FoodItem
{
    name:     string = ""
    calories: u32
}

struct Elf
{
    id:        u32
    itemCount: u32
    items:     [MaxFoodItemsPerElf] FoodItem
}

// ---------------------------------------------------------------------------
// Interface: anything that can report a calorie total
// ---------------------------------------------------------------------------

interface ICalorieSource
{
    mtd totalCalories()->u32
}

impl ICalorieSource for Elf
{
    func impl totalCalories(me)->u32
    {
        var total: u32
        for item in me.items[until me.itemCount]
        {
            total += item.calories
        }
        return total
    }
}

// ---------------------------------------------------------------------------
// Generic utilities
// ---------------------------------------------------------------------------

func maxOf!{T}(a, b: T)->T
{
    if a >= b
    {
        return a
    }
    return b
}

func minOf!{T}(a, b: T)->T
{
    if a <= b
    {
        return a
    }
    return b
}

func swap!{T}(a, b: *T)
{
    let tmp = deref a
    deref a = deref b
    deref b = tmp
}

// ---------------------------------------------------------------------------
// Core logic - written with UFCS style helpers
// ---------------------------------------------------------------------------

func elfTotal(elf: Elf)->u32
{
    let itf = cast(ICalorieSource, elf)
    return itf.totalCalories()
}

func collectTotals(outTotals: [..] u32, elves: [..] const Elf, mapper: func(Elf)->u32)->u32
{
    Swag.assert(outTotals.count >= elves.count)

    let elfCount = cast(u32, elves.count)
    for idx in elfCount
    {
        let index = cast(u32, idx)
        outTotals[index] = mapper(elves[index])
    }

    return elfCount
}

func sortDescending(values: [..] u32)
{
    let count = values.count
    for var i = 0_u64; i < count; i += 1
    {
        var best = i
        for var j = i + 1; j < count; j += 1
        {
            if values[j] > values[best]
            {
                best = j
            }
        }

        if best != i
        {
            swap!{u32}(ref values[i], ref values[best])
        }
    }
}

func solvePartOne(elves: [..] const Elf)->u32
{
    var best: u32
    for e in elves
    {
        best = maxOf!{u32}(best, elfTotal(e))
    }
    return best
}

func solvePartTwo!{N: u32 = 3}(elves: [..] const Elf)->u32
{
    var totals: [MaxElves] u32
    let totalCount = collectTotals(totals, elves, func(e: Elf)->u32 { return elfTotal(e) })
    sortDescending(totals[until totalCount])

    var sum: u32
    let limit = minOf!{u32}(N, totalCount)
    for var i = 0_u32; i < limit; i += 1
    {
        sum += totals[i]
    }
    return sum
}

// ---------------------------------------------------------------------------
// Rank helper - converts index to Rank enum.
// ---------------------------------------------------------------------------

func rankFromIndex(idx: u32)->Rank
{
    if idx == 0
    {
        return Rank.First
    }
    if idx == 1
    {
        return Rank.Second
    }
    return Rank.Third
}

// ---------------------------------------------------------------------------
// Builder helpers
// ---------------------------------------------------------------------------

func addFoodItem(elf: *Elf, name: string, calories: u32)
{
    Swag.assert(elf.itemCount < MaxFoodItemsPerElf)
    let itemIndex = elf.itemCount
    elf.items[itemIndex] = FoodItem{name: name, calories: calories}
    elf.itemCount        += 1
}

func makeElf(id: u32, cals: [..] const u32)->Elf
{
    var elf: Elf
    elf.id = id

    for c in cals
    {
        addFoodItem(ref elf, "food", c)
    }

    return elf
}

// ---------------------------------------------------------------------------
// Compile-time sanity checks
// ---------------------------------------------------------------------------

#assert(#sizeof(Rank) == 1)
#assert(#sizeof(FoodItem) != 0)

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    var elves: [5] Elf

    var e0: Elf
    e0.id = 0
    addFoodItem(ref e0, "bread", 1000)
    addFoodItem(ref e0, "cheese", 2000)
    addFoodItem(ref e0, "apple", 3000)
    elves[0] = e0

    elves[1] = makeElf(1, [4000_u32])

    var e2: Elf
    e2.id = 2
    addFoodItem(ref e2, "candy", 5000_u32)
    addFoodItem(ref e2, "energy", 6000)
    elves[2] = e2

    elves[3] = makeElf(3, [7000_u32, 8000, 9000])
    elves[4] = makeElf(4, [10000_u32])

    let elfSlice = elves[to]
    Swag.require(elfSlice.count == 5)

    let best = solvePartOne(elfSlice)
    Swag.require(best == 24000)

    let top3 = solvePartTwo(elfSlice)
    Swag.require(top3 == 45000)

    let top2 = solvePartTwo!{2}(elfSlice)
    Swag.require(top2 == 35000)

    let totalE0 = e0.ICalorieSource.totalCalories()
    Swag.require(totalE0 == 6000)

    Swag.require(maxOf!{u32}(10, 20) == 20)
    Swag.require(minOf!{u32}(10, 20) == 10)

    var a = 42_u32
    var b = 99_u32
    swap!{u32}(ref a, ref b)
    Swag.require(a == 99 and b == 42)

    Swag.require(rankFromIndex(0) == .First)
    Swag.require(rankFromIndex(1) == .Second)
    Swag.require(rankFromIndex(2) == .Third)

    var totals: [MaxElves] u32
    let totalCount = collectTotals(totals, elfSlice, func(e: Elf)->u32 { return elfTotal(e) })
    Swag.require(totalCount == 5)
    Swag.require(totals[0] == 6000)
    Swag.require(totals[3] == 24000)

    var sorted = totals
    sortDescending(sorted[until totalCount])
    Swag.require(sorted[0] == 24000)
    Swag.require(sorted[1] == 11000)
    Swag.require(sorted[2] == 10000)
    Swag.require(sorted[3] == 6000)
    Swag.require(sorted[4] == 4000)
}
