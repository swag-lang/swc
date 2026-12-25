#global private

// Advent of Code 2024 Day 2: keep one solver direct and data-oriented,
// then cross-check it with a caller-scope macro/mixin flavored variant.

const MaxReports      = 1024
const MaxReportLevels = 16

const SampleInput =
    """
        7 6 4 2 1
        1 2 7 8 9
        9 7 6 2 1
        1 3 2 4 5
        8 6 4 4 1
        1 3 6 7 9
        """

const EdgeInput     = "1 2 3 4\r\n1 3 2 4 5\r\n8 6 4 4 1\r\n9 7 6 2 1\r\n"
const CoverageInput =
    """
        1 2 3 4
        9 7 5 3
        1 3 2 4
        8 6 4 4 1
        1 2 7 8 9
        9 7 6 2 1
        4 7 10 13
        10 8 6 7
        """

enum Trend: u8
{
    Unknown
    Rising
    Falling
}

struct Report
{
    count:  u32
    levels: [MaxReportLevels] s32
}

struct ReportBatch
{
    count:   u32
    reports: [MaxReports] Report
}

struct SafetyAudit
{
    reportCount:         u32
    safeWithoutDampener: u32
    safeWithDampener:    u32
}

func isDigit(ch: u8)->bool
{
    return ch >= '0' and ch <= '9'
}

func isValidDelta(delta: s32)->bool
{
    return delta != 0 and Swag.abs(delta) <= 3
}

func deltaTrend(delta: s32)->Trend
{
    return delta > 0 ? Trend.Rising : Trend.Falling
}

func parseReports(bytes: [..] const u8)->ReportBatch
{
    var result:  ReportBatch
    var current: Report
    var value:   s32
    var readingNumber = false

    for index in bytes.count
    {
        let ch = bytes[index]
        if isDigit(ch)
        {
            value         = value * 10 + cast(s32, (ch - '0'))
            readingNumber = true
            continue
        }

        if ch == ' '_u8 or ch == '\r'_u8 or ch == '\n'_u8
        {
            if readingNumber
            {
                Swag.assert(current.count < MaxReportLevels)
                current.levels[current.count] = value
                current.count += 1
                value         = 0
                readingNumber = false
            }

            if ch == '\n'_u8 and current.count != 0
            {
                Swag.assert(result.count < MaxReports)
                result.reports[result.count] = current
                result.count  += 1
                current.count = 0
            }

            continue
        }

        Swag.assert(false)
    }

    if readingNumber
    {
        Swag.assert(current.count < MaxReportLevels)
        current.levels[current.count] = value
        current.count += 1
    }

    if current.count != 0
    {
        Swag.assert(result.count < MaxReports)
        result.reports[result.count] = current
        result.count += 1
    }

    return result
}

func isSafeReport(report: Report, skippedIndex: s32)->bool
{
    var trend        = Trend.Unknown
    var previous: s32
    var havePrevious = false

    for index in report.count
    {
        let rawIndex = cast(u32, index)
        if cast(s32, rawIndex) == skippedIndex
        {
            continue
        }

        let level = report.levels[rawIndex]
        if not havePrevious
        {
            previous     = level
            havePrevious = true
            continue
        }

        let delta = level - previous
        if not isValidDelta(delta)
        {
            return false
        }

        let currentTrend = deltaTrend(delta)
        if trend != Trend.Unknown and currentTrend != trend
        {
            return false
        }

        trend    = currentTrend
        previous = level
    }

    return true
}

func isSafeWithProblemDampener(report: Report)->bool
{
    if isSafeReport(report, -1)
    {
        return true
    }

    for index in report.count
    {
        let skippedIndex = cast(s32, index)
        if isSafeReport(report, skippedIndex)
        {
            return true
        }
    }

    return false
}

func auditReportsClean(batch: ReportBatch)->SafetyAudit
{
    var result: SafetyAudit
    result.reportCount = batch.count

    for idx in batch.count
    {
        let index      = cast(u32, idx)
        let report     = batch.reports[index]
        let strictSafe = isSafeReport(report, -1)
        if strictSafe
        {
            result.safeWithoutDampener += 1
        }

        if strictSafe or isSafeWithProblemDampener(report)
        {
            result.safeWithDampener += 1
        }
    }

    return result
}

#[Swag.Mixin]
func declareFeatureState()
{
    var featureTrend       = Trend.Unknown
    var featurePrevious:      s32
    var featureHasPrevious = false
    var featureVisitedLevels: u32
    var featureSafe        = true
}

#[Swag.Mixin]
func noteFeatureLevel(level: s32)
{
    featureVisitedLevels += 1

    if featureSafe
    {
        if let delta = level - featurePrevious where featureHasPrevious
        {
            if not isValidDelta(delta)
            {
                featureSafe = false
            }
            else
            {
                let currentTrend = deltaTrend(delta)
                switch featureTrend
                {
                case Trend.Unknown:
                    featureTrend = currentTrend
                    break

                case Trend.Rising where currentTrend == Trend.Rising:
                    break

                case Trend.Falling where currentTrend == Trend.Falling:
                    break

                default:
                    featureSafe = false
                    break
                }
            }
        }

        featurePrevious    = level
        featureHasPrevious = true
    }
}

#[Swag.Macro]
func visitReportLevels(report: Report, skippedIndex: s32, stmt: #code(level, rawIndex: u32))
{
    for index in report.count
    {
        if cast(s32, index) == skippedIndex
        {
            continue
        }

        #inject(stmt, level = report.levels[cast(u32, index)], rawIndex = cast(u32, index))
    }
}

func isSafeReportWithLanguageFeatures(report: Report, skippedIndex: s32)->bool
{
    declareFeatureState()
    defer Swag.assert(featureVisitedLevels <= report.count)

    visitReportLevels(report, skippedIndex)
    {
        Swag.assert(rawIndex < report.count)
        noteFeatureLevel(level)
    }

    return featureSafe
}

func isSafeWithProblemDampenerLanguageFeatures(report: Report)->bool
{
    if isSafeReportWithLanguageFeatures(report, -1)
    {
        return true
    }

    for index in report.count
    {
        let skippedIndex = cast(s32, index)
        if isSafeReportWithLanguageFeatures(report, skippedIndex)
        {
            return true
        }
    }

    return false
}

func auditReportsWithLanguageFeatures(batch: ReportBatch)->SafetyAudit
{
    var result: SafetyAudit
    result.reportCount = batch.count

    for idx in batch.count
    {
        let index      = cast(u32, idx)
        let report     = batch.reports[index]
        let strictSafe = isSafeReportWithLanguageFeatures(report, -1)
        if strictSafe
        {
            result.safeWithoutDampener += 1
        }

        if strictSafe or isSafeWithProblemDampenerLanguageFeatures(report)
        {
            result.safeWithDampener += 1
        }
    }

    return result
}

#test
{
    let sampleBatch    = parseReports(cast([..] const u8, SampleInput))
    let sampleClean    = auditReportsClean(sampleBatch)
    let sampleFeatures = auditReportsWithLanguageFeatures(sampleBatch)

    Swag.require(sampleBatch.count == 6_u32)
    Swag.require(isSafeReport(sampleBatch.reports[0], -1))
    Swag.require(not isSafeReport(sampleBatch.reports[1], -1))
    Swag.require(not isSafeWithProblemDampener(sampleBatch.reports[2]))
    Swag.require(isSafeWithProblemDampener(sampleBatch.reports[3]))
    Swag.require(isSafeWithProblemDampener(sampleBatch.reports[4]))
    Swag.require(isSafeReportWithLanguageFeatures(sampleBatch.reports[0], -1))
    Swag.require(not isSafeReportWithLanguageFeatures(sampleBatch.reports[1], -1))
    Swag.require(not isSafeWithProblemDampenerLanguageFeatures(sampleBatch.reports[2]))
    Swag.require(sampleClean.reportCount == 6_u32)
    Swag.require(sampleClean.safeWithoutDampener == 2_u32)
    Swag.require(sampleClean.safeWithDampener == 4_u32)
    Swag.require(sampleFeatures.reportCount == sampleClean.reportCount)
    Swag.require(sampleFeatures.safeWithoutDampener == sampleClean.safeWithoutDampener)
    Swag.require(sampleFeatures.safeWithDampener == sampleClean.safeWithDampener)
}

#test
{
    let edgeBatch    = parseReports(cast([..] const u8, EdgeInput))
    let edgeClean    = auditReportsClean(edgeBatch)
    let edgeFeatures = auditReportsWithLanguageFeatures(edgeBatch)

    Swag.require(edgeBatch.count == 4_u32)
    Swag.require(edgeClean.safeWithoutDampener == 1_u32)
    Swag.require(edgeClean.safeWithDampener == 3_u32)
    Swag.require(edgeFeatures.reportCount == edgeClean.reportCount)
    Swag.require(edgeFeatures.safeWithoutDampener == edgeClean.safeWithoutDampener)
    Swag.require(edgeFeatures.safeWithDampener == edgeClean.safeWithDampener)
}

#test
{
    let coverageBatch    = parseReports(cast([..] const u8, CoverageInput))
    let coverageClean    = auditReportsClean(coverageBatch)
    let coverageFeatures = auditReportsWithLanguageFeatures(coverageBatch)

    Swag.require(coverageClean.reportCount == 8_u32)
    Swag.require(coverageClean.safeWithoutDampener == 3_u32)
    Swag.require(coverageClean.safeWithDampener == 6_u32)
    Swag.require(coverageFeatures.reportCount == coverageClean.reportCount)
    Swag.require(coverageFeatures.safeWithoutDampener == coverageClean.safeWithoutDampener)
    Swag.require(coverageFeatures.safeWithDampener == coverageClean.safeWithDampener)
}
