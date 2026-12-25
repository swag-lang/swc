#global private

// Advent of Code 2024 Day 1: keep one solution close to the direct puzzle
// mechanics, then cross-check it with a compile-time/interface-heavy variant.

const MaxLocationPairs = 1024
const MaxLocationId    = 100000

const SampleInput =
    """
        3   4
        4   3
        2   5
        1   3
        3   9
        3   3
        """

const DenseInput    = "10   10\r\n20   30\r\n20   20\r\n30   10\r\n"
const CoverageInput =
    """
        10   30
        20   10
        20   20
        30   20
        40   50
        50   40
        50   50
        60   20
        """

struct LocationLists
{
    count: u32
    left:  [MaxLocationPairs] u32
    right: [MaxLocationPairs] u32
}

struct HistorianReport
{
    pairCount:       u32
    totalDistance:   u64
    similarityScore: u64
}

interface IHistorianMetric
{
    mtd solve(bytes: [..] const u8)->u64
}

struct DistanceMetric {}
struct SimilarityMetric {}

func isDigit(ch: u8)->bool
{
    return ch >= '0' and ch <= '9'
}

func isSpacing(ch: u8)->bool
{
    return ch == ' '_u8 or ch == '\t'_u8 or ch == '\n'_u8 or ch == '\r'_u8
}

func skipSpacing(bytes: [..] const u8, index: *u32)
{
    while deref index < bytes.count and isSpacing(bytes[deref index])
    {
        deref index += 1
    }
}

func parseNumber(bytes: [..] const u8, index: *u32)->u32
{
    Swag.assert(deref index < bytes.count)
    Swag.assert(isDigit(bytes[deref index]))

    var result: u32
    while deref index < bytes.count and isDigit(bytes[deref index])
    {
        result      = result * 10_u32 + cast(u32, (bytes[deref index] - '0'))
        deref index += 1
    }

    return result
}

func parseLocationLists(bytes: [..] const u8)->LocationLists
{
    var result: LocationLists
    var index:  u32

    while true
    {
        skipSpacing(bytes, ref index)
        if index >= bytes.count
        {
            break
        }

        Swag.assert(result.count < MaxLocationPairs)
        result.left[result.count] = parseNumber(bytes, ref index)
        skipSpacing(bytes, ref index)
        result.right[result.count] = parseNumber(bytes, ref index)
        Swag.assert(result.left[result.count] <= MaxLocationId)
        Swag.assert(result.right[result.count] <= MaxLocationId)
        result.count += 1
    }

    return result
}

func distanceBetween(left, right: u32)->u32
{
    return left > right ? left - right : right - left
}

func buildFrequencies(leftFreq, rightFreq: [..] u32, lists: LocationLists)
{
    Swag.assert(leftFreq.count == MaxLocationId + 1)
    Swag.assert(rightFreq.count == MaxLocationId + 1)

    for idx in lists.count
    {
        let index = cast(u32, idx)
        leftFreq[lists.left[index]]   += 1
        rightFreq[lists.right[index]] += 1
    }
}

func computeSimilarityFromFrequencies(leftFreq, rightFreq: [..] const u32)->u64
{
    var result: u64

    for index in leftFreq.count
    {
        let value = cast(u32, index)
        result += cast(u64, value) * cast(u64, leftFreq[value]) * cast(u64, rightFreq[value])
    }

    return result
}

func computeDistanceFromFrequencies(leftFreq, rightFreq: [..] u32, pairCount: u32)->u64
{
    let limit = cast(u32, leftFreq.count)

    var leftValue:  u32
    var rightValue: u32
    var result:     u64

    for pairCount
    {
        while leftValue < limit and leftFreq[leftValue] == 0
        {
            leftValue += 1
        }

        while rightValue < limit and rightFreq[rightValue] == 0
        {
            rightValue += 1
        }

        Swag.assert(leftValue < limit)
        Swag.assert(rightValue < limit)
        result += cast(u64, distanceBetween(leftValue, rightValue))
        leftFreq[leftValue]   -= 1
        rightFreq[rightValue] -= 1
    }

    return result
}

func solveClean(lists: LocationLists)->HistorianReport
{
    var leftFreq:  [MaxLocationId + 1] u32
    var rightFreq: [MaxLocationId + 1] u32
    var result:    HistorianReport

    buildFrequencies(leftFreq, rightFreq, lists)

    result.pairCount       = lists.count
    result.similarityScore = computeSimilarityFromFrequencies(leftFreq, rightFreq)
    result.totalDistance   = computeDistanceFromFrequencies(leftFreq, rightFreq, lists.count)
    return result
}

func copyValues(outValues: [..] u32, sourceValues: [..] const u32)
{
    Swag.assert(outValues.count == sourceValues.count)

    for idx in sourceValues.count
    {
        let index = cast(u32, idx)
        outValues[index] = sourceValues[index]
    }
}

func sortValues(values: [..] u32)
{
    let count = cast(u32, values.count)

    var index = 1_u32
    while index < count
    {
        let value       = values[index]
        var insertIndex = index

        while insertIndex > 0 and values[insertIndex - 1] > value
        {
            values[insertIndex] = values[insertIndex - 1]
            insertIndex         -= 1
        }

        values[insertIndex] = value
        index += 1
    }
}

func lowerBound(sortedValues: [..] const u32, value: u32)->u32
{
    var first: u32
    var last = cast(u32, sortedValues.count)

    while first < last
    {
        let middle = first + (last - first) / 2
        if sortedValues[middle] < value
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

func upperBound(sortedValues: [..] const u32, value: u32)->u32
{
    var first: u32
    var last = cast(u32, sortedValues.count)

    while first < last
    {
        let middle = first + (last - first) / 2
        if sortedValues[middle] <= value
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

func countSortedOccurrences(sortedValues: [..] const u32, value: u32)->u32
{
    let first = lowerBound(sortedValues, value)
    let count = cast(u32, sortedValues.count)

    if first == count or sortedValues[first] != value
    {
        return 0
    }

    return upperBound(sortedValues, value) - first
}

func computeDistanceBySorting(lists: LocationLists)->u64
{
    var leftSorted:  [MaxLocationPairs] u32
    var rightSorted: [MaxLocationPairs] u32

    copyValues(leftSorted[until lists.count], lists.left[until lists.count])
    copyValues(rightSorted[until lists.count], lists.right[until lists.count])
    sortValues(leftSorted[until lists.count])
    sortValues(rightSorted[until lists.count])

    var result: u64
    for idx in lists.count
    {
        let index = cast(u32, idx)
        result += cast(u64, distanceBetween(leftSorted[index], rightSorted[index]))
    }

    return result
}

func computeSimilarityBySorting(lists: LocationLists)->u64
{
    var rightSorted: [MaxLocationPairs] u32
    copyValues(rightSorted[until lists.count], lists.right[until lists.count])
    sortValues(rightSorted[until lists.count])

    let sortedSlice = rightSorted[until lists.count]
    var result: u64

    for idx in lists.count
    {
        let index     = cast(u32, idx)
        let value     = lists.left[index]
        let frequency = countSortedOccurrences(sortedSlice, value)
        result += cast(u64, value) * cast(u64, frequency)
    }

    return result
}

impl IHistorianMetric for DistanceMetric
{
    mtd impl solve(bytes: [..] const u8)->u64
    {
        let lists = parseLocationLists(bytes)
        return computeDistanceBySorting(lists)
    }
}

impl IHistorianMetric for SimilarityMetric
{
    mtd impl solve(bytes: [..] const u8)->u64
    {
        let lists = parseLocationLists(bytes)
        return computeSimilarityBySorting(lists)
    }
}

func runMetric(metric: IHistorianMetric, bytes: [..] const u8)->u64
{
    return metric.solve(bytes)
}

func solveWithLanguageFeatures(bytes: [..] const u8)->HistorianReport
{
    let lists = parseLocationLists(bytes)

    var distanceMetric:   DistanceMetric
    var similarityMetric: SimilarityMetric
    var result:           HistorianReport

    result.pairCount       = lists.count
    result.totalDistance   = runMetric(cast(IHistorianMetric, distanceMetric), bytes)
    result.similarityScore = runMetric(cast(IHistorianMetric, similarityMetric), bytes)
    return result
}

const SampleLanguageReport:   HistorianReport = #run solveWithLanguageFeatures(cast([..] const u8, SampleInput))
const DenseLanguageReport:    HistorianReport = #run solveWithLanguageFeatures(cast([..] const u8, DenseInput))
const CoverageLanguageReport: HistorianReport = #run solveWithLanguageFeatures(cast([..] const u8, CoverageInput))

#test
{
    let sampleLists    = parseLocationLists(cast([..] const u8, SampleInput))
    let sampleClean    = solveClean(sampleLists)
    let sampleFeatures = solveWithLanguageFeatures(cast([..] const u8, SampleInput))

    Swag.require(sampleClean.pairCount == 6_u32)
    Swag.require(sampleClean.totalDistance == 11_u64)
    Swag.require(sampleClean.similarityScore == 31_u64)
    Swag.require(SampleLanguageReport.pairCount == 6_u32)
    Swag.require(SampleLanguageReport.totalDistance == 11_u64)
    Swag.require(SampleLanguageReport.similarityScore == 31_u64)
    Swag.require(sampleFeatures.pairCount == SampleLanguageReport.pairCount)
    Swag.require(sampleFeatures.totalDistance == SampleLanguageReport.totalDistance)
    Swag.require(sampleFeatures.similarityScore == SampleLanguageReport.similarityScore)
    Swag.require(sampleClean.totalDistance == sampleFeatures.totalDistance)
    Swag.require(sampleClean.similarityScore == sampleFeatures.similarityScore)
}

#test
{
    let denseLists = parseLocationLists(cast([..] const u8, DenseInput))
    let denseClean = solveClean(denseLists)

    Swag.require(DenseLanguageReport.pairCount == 4_u32)
    Swag.require(DenseLanguageReport.totalDistance == 10_u64)
    Swag.require(DenseLanguageReport.similarityScore == 90_u64)
    Swag.require(denseClean.pairCount == DenseLanguageReport.pairCount)
    Swag.require(denseClean.totalDistance == DenseLanguageReport.totalDistance)
    Swag.require(denseClean.similarityScore == DenseLanguageReport.similarityScore)
}

#test
{
    let coverageLists = parseLocationLists(cast([..] const u8, CoverageInput))
    let coverageClean = solveClean(coverageLists)

    Swag.require(CoverageLanguageReport.pairCount == 8_u32)
    Swag.require(CoverageLanguageReport.totalDistance == 40_u64)
    Swag.require(CoverageLanguageReport.similarityScore == 400_u64)
    Swag.require(coverageClean.pairCount == CoverageLanguageReport.pairCount)
    Swag.require(coverageClean.totalDistance == CoverageLanguageReport.totalDistance)
    Swag.require(coverageClean.similarityScore == CoverageLanguageReport.similarityScore)
}
