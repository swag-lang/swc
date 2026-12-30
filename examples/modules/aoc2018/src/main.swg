#global #[Swag.StrictSafety]

// Advent of Code 2018 • https://adventofcode.com/2018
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

    Core.Console.print("Advent of Code 2018 checked 16 puzzle parts.\n")
}
