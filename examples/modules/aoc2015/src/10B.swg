#global #[Swag.StrictSafety]
/*
--- Part Two ---
Neat, right? You might also enjoy hearing John Conway talking about this sequence (that's Conway of Conway's Game of Life fame).

Now, starting again with the digits in your puzzle input, apply this process 50 times. What is the length of the new result?
*/

using Core

func day10B()
{
    day10EnsureLengths()
    Swag.assert(day10Length50 == 5103798)
}
