#global #[Swag.StrictSafety]
// Advent of Code 2015 • https://adventofcode.com/2015
// Each call runs one puzzle part against its bundled input.

#main
{
    day1A()
    day1B()
    let presents = day2ReadPresents()
    day2A(presents.toSlice())
    day2B(presents.toSlice())
    day3A()
    day3B()
    day4A()
    day4B()
    day5A()
    day5B()
    let instructions = day6ReadInstructions()
    day6A(instructions.toSlice())
    day6B(instructions.toSlice())
    day7A()
    day7B()
    day8A()
    day8B()
    day9A()
    day9B()
    let (length40, length50) = day10Lengths()
    day10A(length40)
    day10B(length50)

    Core.Console.print("Advent of Code 2015 checked 20 puzzle parts.\n")
}
