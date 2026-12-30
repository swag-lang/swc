#global #[Swag.StrictSafety]

// Advent of Code 2024 • https://adventofcode.com/2024
// Each call runs one puzzle part against its bundled input.

using Core

func puzzleInputPath(fileName: string)->String
{
    let sourceDir = Path.directoryName(#curlocation.fileName)
    return Path.combine(sourceDir, "..", "datas", fileName)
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

    Core.Console.print("Advent of Code 2024 checked 18 puzzle parts.\n")
}
