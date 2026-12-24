#global private

// Advent of Code 2023 Day 1: extract calibration values from lines that
// contain digits (part 1) or digits and spelled-out words (part 2), then
// cross-check a clean scanner with a mixin/macro/interface-heavy variant.

const DigitCount = 9

const SampleInputA =
    """1abc2
   pqr3stu8vwx
   a1b2c3d4e5f
   treb7uchet"""

const SampleInputB =
    """two1nine
   eightwothree
   abcone2threexyz
   xtwone3four
   4nineeightseven2
   zoneight234
   7pqrstsixteen"""

const EdgeOverlap  = "eightwo"
const EdgeAllWords = "onetwothreefourfivesixseveneightnine"
const EdgeEmpty    = "abcxyz"
const EdgeSingle   = "7"

const CoverageInput = """abc1def
                         2ghi3
                         fourjkl
                         fiveight
                         sevenine
                         twone
                         nineight1twothree
                         oneone"""

struct CalibrationResult
{
    digitOnly: u64
    withWords: u64
}

interface IDigitFinder
{
    mtd findFirst(line: [..] const u8)->s32
    mtd findLast(line: [..] const u8)->s32
}

struct DigitOnlyFinder {}
struct WordAwareFinder {}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const SpelledDigits: [DigitCount] string = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]

func isDigit(ch: u8)->bool
{
    return ch >= '0' and ch <= '9'
}

func digitValue(ch: u8)->s32
{
    return cast(s32, (ch - '0'))
}

func isNewline(ch: u8)->bool
{
    return ch == '\n'_u8 or ch == '\r'_u8
}

func matchLiteral(bytes: [..] const u8, pos: u64, lit: string)->bool
{
    let litBytes = cast([..] const u8, lit)
    if pos + litBytes.count > bytes.count
    {
        return false
    }
    for index in litBytes.count
    {
        if bytes[pos + index] != litBytes[index]
        {
            return false
        }
    }
    return true
}

func spelledDigitAt(bytes: [..] const u8, pos: u64)->s32
{
    for index in DigitCount
    {
        if matchLiteral(bytes, pos, SpelledDigits[index])
        {
            return cast(s32, index) + 1
        }
    }
    return -1
}

// ---------------------------------------------------------------------------
// Clean approach: direct line-by-line scanning
// ---------------------------------------------------------------------------

func calibrationValueDigitOnly(line: [..] const u8)->u32
{
    var first = -1_s32
    var last  = -1_s32

    for index in line.count
    {
        let ch = line[index]
        if isDigit(ch)
        {
            let d = digitValue(ch)
            if first < 0
            {
                first = d
            }
            last = d
        }
    }

    if first < 0
    {
        return 0
    }
    return cast(u32, (first * 10 + last))
}

func calibrationValueWithWords(line: [..] const u8)->u32
{
    var first = -1_s32
    var last  = -1_s32

    for index in line.count
    {
        var d  = -1_s32
        let ch = line[index]

        if isDigit(ch)
        {
            d = digitValue(ch)
        }
        else
        {
            d = spelledDigitAt(line, index)
        }

        if d >= 0
        {
            if first < 0
            {
                first = d
            }
            last = d
        }
    }

    if first < 0
    {
        return 0
    }
    return cast(u32, (first * 10 + last))
}

func solveClean(bytes: [..] const u8)->CalibrationResult
{
    var result:    CalibrationResult
    var lineStart: u64

    for index in bytes.count
    {
        if isNewline(bytes[index]) or index == bytes.count - 1
        {
            var lineEnd = index
            if not isNewline(bytes[index])
            {
                lineEnd = index + 1
            }

            if lineEnd > lineStart
            {
                let lineLen = lineEnd - lineStart
                let line    = bytes[lineStart until lineStart + lineLen]
                result.digitOnly += cast(u64, calibrationValueDigitOnly(line))
                result.withWords += cast(u64, calibrationValueWithWords(line))
            }

            lineStart = index + 1
        }
    }

    return result
}

// ---------------------------------------------------------------------------
// Language-features approach: interfaces, mixins, macros
// ---------------------------------------------------------------------------

impl IDigitFinder for DigitOnlyFinder
{
    mtd impl findFirst(line: [..] const u8)->s32
    {
        for index in line.count
        {
            if isDigit(line[index])
            {
                return digitValue(line[index])
            }
        }
        return -1
    }

    mtd impl findLast(line: [..] const u8)->s32
    {
        for index in (line.count).reversed()
        {
            if isDigit(line[index])
            {
                return digitValue(line[index])
            }
        }
        return -1
    }
}

impl IDigitFinder for WordAwareFinder
{
    mtd impl findFirst(line: [..] const u8)->s32
    {
        for index in line.count
        {
            if isDigit(line[index])
            {
                return digitValue(line[index])
            }
            let w = spelledDigitAt(line, index)
            if w >= 0
            {
                return w
            }
        }
        return -1
    }

    mtd impl findLast(line: [..] const u8)->s32
    {
        for index in (line.count).reversed()
        {
            if isDigit(line[index])
            {
                return digitValue(line[index])
            }
            let w = spelledDigitAt(line, index)
            if w >= 0
            {
                return w
            }
        }
        return -1
    }
}

#[Swag.Mixin]
func declareLineScanner()
{
    var scanLineStart: u64
    var scanDigitSum:  u64
    var scanWordSum:   u64
}

func accumulateLine(line: [..] const u8, finder: IDigitFinder, target: *u64)
{
    let first = finder.findFirst(line)
    let last  = finder.findLast(line)
    if first >= 0
    {
        deref target += cast(u64, (first * 10 + last))
    }
}

#[Swag.Macro]
func forEachLine(bytes: [..] const u8, stmt: #code(line))
{
    var lineStart: u64
    for index in bytes.count
    {
        if isNewline(bytes[index]) or index == bytes.count - 1
        {
            var lineEnd = index
            if not isNewline(bytes[index])
            {
                lineEnd = index + 1
            }
            if lineEnd > lineStart
            {
                let lineLen = lineEnd - lineStart
                #inject(stmt, line = bytes[lineStart until lineStart + lineLen])
            }
            lineStart = index + 1
        }
    }
}

func solveWithLanguageFeatures(bytes: [..] const u8)->CalibrationResult
{
    declareLineScanner()

    var digitFinder: DigitOnlyFinder
    var wordFinder:  WordAwareFinder
    let iDigit = cast(IDigitFinder, digitFinder)
    let iWord  = cast(IDigitFinder, wordFinder)

    defer Swag.assert(scanDigitSum >= 0)

    forEachLine(bytes)
    {
        accumulateLine(line, iDigit, ref scanDigitSum)
        accumulateLine(line, iWord, ref scanWordSum)
    }

    var result: CalibrationResult
    result.digitOnly = scanDigitSum
    result.withWords = scanWordSum
    return result
}

// ---------------------------------------------------------------------------
// Compile-time evaluation
// ---------------------------------------------------------------------------

const SampleAResult:  CalibrationResult = #run solveWithLanguageFeatures(cast([..] const u8, SampleInputA))
const SampleBResult:  CalibrationResult = #run solveWithLanguageFeatures(cast([..] const u8, SampleInputB))
const CoverageResult: CalibrationResult = #run solveWithLanguageFeatures(cast([..] const u8, CoverageInput))

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    let cleanA = solveClean(cast([..] const u8, SampleInputA))
    let featA  = solveWithLanguageFeatures(cast([..] const u8, SampleInputA))

    Swag.require(cleanA.digitOnly == 142_u64)
    Swag.require(cleanA.withWords == 142_u64)
    Swag.require(SampleAResult.digitOnly == 142_u64)
    Swag.require(SampleAResult.withWords == 142_u64)
    Swag.require(featA.digitOnly == cleanA.digitOnly)
    Swag.require(featA.withWords == cleanA.withWords)
}

#test
{
    let cleanB = solveClean(cast([..] const u8, SampleInputB))
    let featB  = solveWithLanguageFeatures(cast([..] const u8, SampleInputB))

    Swag.require(cleanB.withWords == 281_u64)
    Swag.require(SampleBResult.withWords == 281_u64)
    Swag.require(featB.digitOnly == cleanB.digitOnly)
    Swag.require(featB.withWords == cleanB.withWords)
}

#test
{
    // Overlapping spelled digits: "eightwo" -> first=8, last=2 -> 82
    let overlapLine = cast([..] const u8, EdgeOverlap)
    Swag.require(calibrationValueWithWords(overlapLine) == 82_u32)
    Swag.require(calibrationValueDigitOnly(overlapLine) == 0_u32)

    // All spelled: "onetwothreefourfivesixseveneightnine" -> first=1, last=9 -> 19
    let allWordsLine = cast([..] const u8, EdgeAllWords)
    Swag.require(calibrationValueWithWords(allWordsLine) == 19_u32)
    Swag.require(calibrationValueDigitOnly(allWordsLine) == 0_u32)

    // No digits at all
    let emptyLine = cast([..] const u8, EdgeEmpty)
    Swag.require(calibrationValueWithWords(emptyLine) == 0_u32)
    Swag.require(calibrationValueDigitOnly(emptyLine) == 0_u32)

    // Single digit
    let singleLine = cast([..] const u8, EdgeSingle)
    Swag.require(calibrationValueWithWords(singleLine) == 77_u32)
    Swag.require(calibrationValueDigitOnly(singleLine) == 77_u32)
}

#test
{
    let cleanC = solveClean(cast([..] const u8, CoverageInput))
    let featC  = solveWithLanguageFeatures(cast([..] const u8, CoverageInput))

    Swag.require(CoverageResult.digitOnly == cleanC.digitOnly)
    Swag.require(CoverageResult.withWords == cleanC.withWords)
    Swag.require(featC.digitOnly == cleanC.digitOnly)
    Swag.require(featC.withWords == cleanC.withWords)
}
