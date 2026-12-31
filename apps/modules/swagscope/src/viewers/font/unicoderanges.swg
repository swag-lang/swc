#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Typeface

using Core

// One named block of the Unicode code space.
struct UnicodeBlock
{
    first, last: u32
    assigned:    u32     // Characters Unicode assigns in the block, controls left out.
    name:        string
}

// Consecutive assigned characters of one script.
struct ScriptRun
{
    first:  u32
    count:  u32
    script: u8     // Index in [[UnicodeScripts]].
}

// The index of no block, script or run.
const NoRange = Swag.U32.Max

// A named part of Unicode: a block, or every character of a script.
struct UnicodeName
{
    index:    u32
    isScript: bool
}

impl UnicodeName
{
    mtd const text()->string => .isScript ? UnicodeScripts[.index] : UnicodeBlocks[.index].name
}

// Returns the index in [[UnicodeBlocks]] of the block holding `code`, or [[NoRange]].
func blockIndexOf(code: u32)->u32
{
    var first     = 0_u64
    var last: u64 = UnicodeBlocks.count
    while first < last
    {
        let middle = first + (last - first) / 2
        if UnicodeBlocks[middle].last < code
        {
            first = middle + 1
        }
        else
        {
            last = middle
        }
    }

    return first < UnicodeBlocks.count and UnicodeBlocks[first].first <= code ? cast(u32, first) : NoRange
}

// Returns the index in [[ScriptRuns]] of the first run that ends at or after `code`.
func scriptRunFrom(code: u32)->u64
{
    var first     = 0_u64
    var last: u64 = ScriptRuns.count
    while first < last
    {
        let middle = first + (last - first) / 2
        if ScriptRuns[middle].first + ScriptRuns[middle].count <= code
        {
            first = middle + 1
        }
        else
        {
            last = middle
        }
    }

    return first
}

// Returns the index in [[UnicodeScripts]] of the script of `code`, or [[NoRange]] for a control, a
// private-use character or one Unicode does not assign.
func scriptIndexOf(code: u32)->u32
{
    let run = scriptRunFrom(code)
    return run < ScriptRuns.count and ScriptRuns[run].first <= code ? ScriptRuns[run].script : NoRange
}

// Finds the block or script called `name`, whatever its case. Its index is [[NoRange]] when there
// is none.
func findUnicodeName(name: string, isScript: bool)->UnicodeName
{
    let wanted = Latin1.trim(name)
    let count  = isScript ? UnicodeScripts.count : UnicodeBlocks.count
    for index in cast(u32, count)
    {
        let candidate = UnicodeName{index, isScript}
        if Utf8.compare(candidate.text(), wanted, .Latin1NoCase) == 0
        {
            return candidate
        }
    }

    return {NoRange, isScript}
}

// Lists the blocks and scripts a typed query names: each of its words starts a different word of the
// name. A query shorter than three characters names nothing, since almost everything answers it.
func matchUnicodeNames(query: string)->Array!{UnicodeName}
{
    var result: #returntype
    let typed = Latin1.trim(query)
    if typed.count < 3
    {
        return result
    }

    let words = Tokenize.split(typed, ' '_u8)
    for index in cast(u32, UnicodeScripts.count) where answersWords(UnicodeScripts[index], words.toSlice())
    {
        result.add({index, true})
    }

    for ref block, index in UnicodeBlocks where answersWords(block.name, words.toSlice())
    {
        result.add({cast(u32, index), false})
    }

    return result
}

private func answersWords(name: string, words: [..] const string)->bool
{
    var from = 0_u64
    for word in words where word.count
    {
        var found = false
        while from < name.count and not found
        {
            let starts = from == 0 or name[from - 1] == ' ' or name[from - 1] == '-'
            found = starts and
                    name.count - from >= word.count and
                    Utf8.compare(name[from until from + word.count], word, .Latin1NoCase) == 0
            from += found ? word.count : 1
        }

        if not found
        {
            return false
        }
    }

    return true
}

// Returns how many characters Unicode assigns to the script `index`.
func scriptSize(index: u32)->u32
{
    var result = 0_u32
    for run in ScriptRuns where run.script == index
    {
        result += run.count
    }

    return result
}
