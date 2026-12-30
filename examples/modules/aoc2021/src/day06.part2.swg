#global #[Swag.StrictSafety]

/*
--- Part Two ---
Suppose the lanternfish live forever and have unlimited food and space. Would they take over the entire ocean?

After 256 days in the example above, there would be a total of 26984457539 lanternfish!

How many lanternfish would there be after 256 days?
*/

using Core

func day6B()
{
    let lines = expect File.readAllLines(puzzleInputPath("day06.txt"))
    let str   = Tokenize.split(lines[0], ','_u8)

    var state: [9] u64
    for v in str
    {
        state[expect StrConv.toS32(v)] += 1
    }

    var total: u64
    for _ in 256
    {
        let oldState = state
        for ref bucket in state
        {
            deref bucket = 0
        }

        state[6], state[8] = oldState[0]
        total = oldState[0] * 2

        for _, i in oldState[1 to]
        {
            state[i] += oldState[i + 1]
            total    += oldState[i + 1]
        }
    }

    Swag.assert(total == 1741362314973)
}
