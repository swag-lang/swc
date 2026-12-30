#global #[Swag.StrictSafety]

// Advent of Code 2023 • https://adventofcode.com/2023
// Each call runs one puzzle part against its bundled input.

using Core

func readPuzzleLines(fileName: string)->Array!{String}
{
    let sourceDir = Path.directoryName(#curlocation.fileName)
    let path      = Path.combine(sourceDir, "..", "datas", fileName)
    return expect File.readAllLines(path)
}

#main
{
    day1A()
    day1B()
    day2A()
    day2B()
    day3A()
    day3B()
    day4A()
    day4B()
    day5A()
    day5B()
    day6A()
    day6B()
    day7A()
    day7B()
    day8A()
    day8B()
    day9A()
    day9B()
    day10A()
    day10B()

    Core.Console.print("Advent of Code 2023 checked 20 puzzle parts.\n")
}
