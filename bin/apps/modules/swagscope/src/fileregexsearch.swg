#global internal

using Core

enum FileRegexSearchStatus
{
    Complete
    InvalidPattern
    PatternLimit
    SourceLimit
    WorkLimit
    Cancelled
}

struct FileRegexSearchResult
{
    matches: Array!{Viewer.SearchMatch}
    status:  FileRegexSearchStatus
    capped:  bool
}

// One operation at a time per window. While a cancelled worker releases its input, the host
// keeps only the newest pending query and submits it when this task is available again.
struct FileRegexSearch
{
    task:      Swag.Task!{FileRegexSearchResult}
    fileName:  String
    query:     String
    isCurrent: bool
}

impl FileRegexSearch
{
    const SourceByteLimit = 8 * 1024 * 1024_u64

    private const PatternByteLimit = 512_u64
    private const ExpansionLimit   = 64 * 1024_u64
    private const MatchWorkLimit   = 64 * 1024 * 1024_u64
    private const MatchStackLimit  = 512 * 1024_u64

    mtd start(fileName, query: string, encoding: Text.Encoding, range: Viewer.SearchByteRange, matchCase, wholeWord: bool)
    {
        Swag.assert(not .task.isPending())
        .fileName  = fileName
        .query     = query
        .isCurrent = true

        let job = me
        .task.submit(func|job, encoding, range, matchCase, wholeWord|()->FileRegexSearchResult fail
        {
            return try scan(job.fileName, job.query, encoding, range, matchCase, wholeWord)
        },
                     priority: .Background)
    }

    mtd cancel()
    {
        if .isCurrent
        {
            .task.cancel()
            .isCurrent = false
        }
    }

    mtd opDrop()
    {
        .cancel()
        .task.wait()
    }

    private func scan(fileName, query: string, encoding: Text.Encoding, range: Viewer.SearchByteRange, matchCase, wholeWord: bool)->FileRegexSearchResult fail
    {
        if Swag.isCancelled()
        {
            return {status: .Cancelled}
        }

        // The compiled matcher borrows the last subject until it is destroyed.
        var bytes:      Array!{u8}
        var decoded:    String
        var expression: Parser.RegExp
        let limits = Parser.RegExpCompileLimits{PatternByteLimit, ExpansionLimit}
        catch expression.compile(query, limits, ignoreCase: not matchCase) as e
        {
            return {status: e is Errors.OverflowError ? .PatternLimit : .InvalidPattern}
        }

        // Keep one handle while reading, so an atomic replacement cannot mix bytes from two files.
        var stream = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
        let size   = try stream.size()
        let offset = range.length ? range.offset : 0
        let length = range.length ? range.length : size
        if offset > size or length > size - offset
        {
            fail Errors.InvalidFormatError{}
        }

        if length > SourceByteLimit
        {
            return {status: .SourceLimit}
        }

        if offset
        {
            try stream.seek(.Begin, offset)
        }

        bytes.resize(length)
        var read = 0_u64
        while read < length
        {
            if Swag.isCancelled()
            {
                return {status: .Cancelled}
            }

            let end = read + Math.min(ViewerWindow.SearchChunkSize, length - read)
            if not (try stream.readExact(bytes.toSlice()[read until end]))
            {
                fail Errors.InvalidFormatError{}
            }

            read = end
        }

        let bom     = offset == 0 and Text.hasBom(bytes.toSlice(), encoding) ? Text.bomLength(encoding) : 0
        let source  = bytes.toSlice()[bom to]
        var subject = cast(string, source)
        if encoding != .Utf8
        {
            decoded = Text.decode(source, encoding)
            subject = decoded
        }

        // Keep the entire bounded subject so anchors retain their document meaning and a match
        // crossing a read boundary is indistinguishable from any other match.
        var result:   #returntype
        var budget   = Parser.RegExpSearchBudget{MatchWorkLimit, MatchStackLimit}
        var searchAt: u64
        var mappedAt: u64
        var sourceAt = offset + bom
        while searchAt < subject.count
        {
            let found = expression.find(subject, searchAt, ref budget)
            switch found.status
            {
            case .NoMatch:   return result
            case .Exhausted: return {status: .WorkLimit}
            case .Cancelled: return {status: .Cancelled}
            case .Match:     break
            }

            let span = found.span
            searchAt = span.end
            if span.start == span.end
            {
                // Empty occurrences are invisible. Advance through the whole scalar value before
                // trying again, including when that value has several UTF-8 bytes.
                let runeBytes = Utf8.decodeRune(subject[searchAt to]).eat
                searchAt += Math.max(runeBytes, 1)
                continue
            }

            let matchBytes = span.end - span.start
            if wholeWord and not Viewer.isWholeWordMatch(subject, span.start, matchBytes)
            {
                continue
            }

            if result.matches.count == ViewerWindow.SearchMatchLimit
            {
                result.capped = true
                break
            }

            sourceAt += Viewer.sourceByteCount(subject[mappedAt until span.start], encoding)
            let sourceBytes = Viewer.sourceByteCount(subject[span.start until span.end], encoding)
            result.matches.add({offset: sourceAt, length: sourceBytes})
            sourceAt += sourceBytes
            mappedAt = span.end
        }

        return result
    }
}
