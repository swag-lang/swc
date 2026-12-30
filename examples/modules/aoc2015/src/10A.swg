#global #[Swag.StrictSafety]
/*
--- Day 10: Elves Look, Elves Say ---
Today, the Elves are playing a game called look-and-say. They take turns making sequences by reading aloud the previous sequence and using that reading as the next sequence. For example, 211 is read as "one two, two ones", which becomes 1221 (1 2, 2 1s).

Look-and-say sequences are generated iteratively, using the previous value as input for the next step. For each step, take the previous value, and replace each run of digits (like 111) with the number of digits (3) followed by the digit itself (1).

For example:

1 becomes 11 (1 copy of digit 1).
11 becomes 21 (2 copies of digit 1).
21 becomes 1211 (one 2 followed by one 1).
1211 becomes 111221 (one 1, one 2, and two 1s).
111221 becomes 312211 (three 1s, two 2s, and one 1).
Starting with the digits in your puzzle input, apply this process 40 times. What is the length of the result?

Your puzzle input is 1113122113.
*/

using Core

private func day10WriteLargeCount(destination: [..] u8, count: u64)->u64
{
    var digits: [20] u8
    var digitCount = 0_u64
    var remaining  = count
    while remaining
    {
        digits[digitCount] = cast(u8, remaining % 10) + '0'
        digitCount         += 1
        remaining          /= 10
    }

    for index in digitCount
    {
        destination[index] = digits[digitCount - index - 1]
    }

    return digitCount
}

private func day10RunStep(input: [..] const u8, output: *Array!{u8})
    where ends output.buffer
    where output.buffer apart from input
{
    // A run of n bytes uses at most n digits and one byte for the symbol.
    output.resize(input.count * 2)
    let destination = output.toSlice()

    var index   = 0_u64
    var written = 0_u64
    while index < input.count
    {
        let digit = input[index]
        var count = 1_u64
        index += 1
        while index < input.count and input[index] == digit
        {
            count += 1
            index += 1
        }

        if count < 10
        {
            destination[written] = cast(u8, count) + '0'
            written += 1
        }
        else
        {
            written += day10WriteLargeCount(destination[written until], count)
        }

        destination[written] = digit
        written += 1
    }

    output.truncate(written)
}

internal func day10Lengths()->(u64, u64)
{
    var current, next: Array!{u8}
    current.add(cast([..] const u8, "1113122113"))

    var length40: u64
    for index in 50
    {
        day10RunStep(current.toSlice(), ref next)
        swap(ref current, ref next)

        if index == 39
        {
            length40 = current.count
        }
    }

    return (length40, current.count)
}

func day10A(length: u64)
{
    Swag.assert(length == 360154)
}
