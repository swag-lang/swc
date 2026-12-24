#global private

// Advent of Code 2024 Day 3: scan corrupted memory for mul(X,Y) instructions,
// then cross-check a clean state-machine parser with a macro/mixin flavored one.

const MaxTokens = 1024

const SampleInputA = "xmul(2,4)%&mul[3,7]!@^do_not_mul(5,5)+mul(32,64]then(mul(11,8)mul(8,5))"
const SampleInputB = "xmul(2,4)&mul[3,7]!^don't()_mul(5,5)+mul(32,64](mul(11,8)undo()_mul(8,5))"

const EdgeInput     = "mul(1,1)don't()mul(2,2)do()mul(3,3)"
const EmptyInput    = "nothing here at all"
const CoverageInput = "mul(2,3)xxdon't()mul(4,5)??do()mul(6,7)!mul[8,9]don't()mul(1,1)do()mul(3,4)"

enum TokenKind: u8
{
    Mul
    Do
    Dont
}

struct Token
{
    kind: TokenKind
    lhs:  s32
    rhs:  s32
}

struct TokenStream
{
    count:  u32
    tokens: [MaxTokens] Token
}

struct MulResult
{
    sumAll:     s64
    sumEnabled: s64
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func isDigit(ch: u8)->bool
{
    return ch >= '0' and ch <= '9'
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

func parseNumber(bytes: [..] const u8, pos: u64, outVal: *s32, outEnd: *u64)->bool
{
    var digits: u32
    var value:  s32
    var i = pos

    while i < bytes.count and isDigit(bytes[i]) and digits < 3
    {
        value  = value * 10 + cast(s32, (bytes[i] - '0'))
        digits += 1
        i      += 1
    }

    if digits == 0 or digits > 3
    {
        return false
    }

    deref outVal = value
    deref outEnd = i
    return true
}

// ---------------------------------------------------------------------------
// Clean approach: state-machine scanner
// ---------------------------------------------------------------------------

func tokenizeClean(bytes: [..] const u8)->TokenStream
{
    var result: TokenStream
    var i:      u64

    while i < bytes.count
    {
        if matchLiteral(bytes, i, "don't()")
        {
            Swag.assert(result.count < MaxTokens)
            result.tokens[result.count].kind = TokenKind.Dont
            result.count += 1
            i += 7
            continue
        }

        if matchLiteral(bytes, i, "do()")
        {
            Swag.assert(result.count < MaxTokens)
            result.tokens[result.count].kind = TokenKind.Do
            result.count += 1
            i += 4
            continue
        }

        if matchLiteral(bytes, i, "mul(")
        {
            var lhs:      s32
            var rhs:      s32
            var afterLhs: u64
            var afterRhs: u64

            if parseNumber(bytes, i + 4, ref lhs, ref afterLhs)
            {
                if afterLhs < bytes.count and bytes[afterLhs] == ','
                {
                    if parseNumber(bytes, afterLhs + 1, ref rhs, ref afterRhs)
                    {
                        if afterRhs < bytes.count and bytes[afterRhs] == ')'
                        {
                            Swag.assert(result.count < MaxTokens)
                            result.tokens[result.count].kind = TokenKind.Mul
                            result.tokens[result.count].lhs  = lhs
                            result.tokens[result.count].rhs  = rhs
                            result.count += 1
                            i = afterRhs + 1
                            continue
                        }
                    }
                }
            }
        }

        i += 1
    }

    return result
}

func evaluateClean(stream: TokenStream)->MulResult
{
    var result: MulResult
    var enabled = true

    for index in stream.count
    {
        let tok = stream.tokens[cast(u32, index)]
        switch tok.kind
        {
        case TokenKind.Do:
            enabled = true
        case TokenKind.Dont:
            enabled = false
        case TokenKind.Mul:
            let product = cast(s64, tok.lhs) * cast(s64, tok.rhs)
            result.sumAll += product
            if enabled
            {
                result.sumEnabled += product
            }
        }
    }

    return result
}

// ---------------------------------------------------------------------------
// Language-features approach: mixins, macros, defer, switch-where
// ---------------------------------------------------------------------------

#[Swag.Mixin]
func declareScannerState()
{
    var scanPos:        u64
    var scanTokens:     TokenStream
    var scanEnabled = true
    var scanSumAll:     s64
    var scanSumEnabled: s64
}

#[Swag.Mixin]
func emitToken(kind: TokenKind, lhs: s32, rhs: s32)
{
    Swag.assert(scanTokens.count < MaxTokens)
    scanTokens.tokens[scanTokens.count].kind = kind
    scanTokens.tokens[scanTokens.count].lhs  = lhs
    scanTokens.tokens[scanTokens.count].rhs  = rhs
    scanTokens.count += 1
}

#[Swag.Mixin]
func accumulateMul(lhs: s32, rhs: s32)
{
    let product = cast(s64, lhs) * cast(s64, rhs)
    scanSumAll += product
    if scanEnabled
    {
        scanSumEnabled += product
    }
}

#[Swag.Macro]
func visitTokens(stream: TokenStream, stmt: #code(tok, idx: u32))
{
    for index in stream.count
    {
        #inject(stmt, tok = stream.tokens[cast(u32, index)], idx = cast(u32, index))
    }
}

func tokenizeWithLanguageFeatures(bytes: [..] const u8)->TokenStream
{
    declareScannerState()
    defer Swag.assert(scanPos >= bytes.count)

    while scanPos < bytes.count
    {
        if matchLiteral(bytes, scanPos, "don't()")
        {
            emitToken(TokenKind.Dont, 0, 0)
            scanPos += 7
            continue
        }

        if matchLiteral(bytes, scanPos, "do()")
        {
            emitToken(TokenKind.Do, 0, 0)
            scanPos += 4
            continue
        }

        if matchLiteral(bytes, scanPos, "mul(")
        {
            var lhs:      s32
            var rhs:      s32
            var afterLhs: u64
            var afterRhs: u64

            if parseNumber(bytes, scanPos + 4, ref lhs, ref afterLhs)
            {
                if afterLhs < bytes.count and bytes[afterLhs] == ','
                {
                    if parseNumber(bytes, afterLhs + 1, ref rhs, ref afterRhs)
                    {
                        if afterRhs < bytes.count and bytes[afterRhs] == ')'
                        {
                            emitToken(TokenKind.Mul, lhs, rhs)
                            scanPos = afterRhs + 1
                            continue
                        }
                    }
                }
            }
        }

        scanPos += 1
    }

    return scanTokens
}

func evaluateWithLanguageFeatures(stream: TokenStream)->MulResult
{
    declareScannerState()

    visitTokens(stream)
    {
        Swag.assert(idx < stream.count)
        switch tok.kind
        {
        case TokenKind.Do:
            scanEnabled = true
        case TokenKind.Dont:
            scanEnabled = false
        case TokenKind.Mul:
            accumulateMul(tok.lhs, tok.rhs)
        }
    }

    var result: MulResult
    result.sumAll     = scanSumAll
    result.sumEnabled = scanSumEnabled
    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    let sampleStreamA = tokenizeClean(cast([..] const u8, SampleInputA))
    let sampleCleanA  = evaluateClean(sampleStreamA)

    Swag.require(sampleStreamA.count == 4_u32)
    Swag.require(sampleCleanA.sumAll == 161)
    Swag.require(sampleCleanA.sumEnabled == 161)

    let sampleFeatA = evaluateWithLanguageFeatures(tokenizeWithLanguageFeatures(cast([..] const u8, SampleInputA)))
    Swag.require(sampleFeatA.sumAll == sampleCleanA.sumAll)
    Swag.require(sampleFeatA.sumEnabled == sampleCleanA.sumEnabled)
}

#test
{
    let sampleStreamB = tokenizeClean(cast([..] const u8, SampleInputB))
    let sampleCleanB  = evaluateClean(sampleStreamB)

    Swag.require(sampleCleanB.sumAll == 161)
    Swag.require(sampleCleanB.sumEnabled == 48)

    let sampleFeatB = evaluateWithLanguageFeatures(tokenizeWithLanguageFeatures(cast([..] const u8, SampleInputB)))
    Swag.require(sampleFeatB.sumAll == sampleCleanB.sumAll)
    Swag.require(sampleFeatB.sumEnabled == sampleCleanB.sumEnabled)
}

#test
{
    let edgeStream = tokenizeClean(cast([..] const u8, EdgeInput))
    let edgeClean  = evaluateClean(edgeStream)

    Swag.require(edgeStream.count == 5_u32)
    Swag.require(edgeClean.sumAll == 14)
    Swag.require(edgeClean.sumEnabled == 10)

    let edgeFeat = evaluateWithLanguageFeatures(tokenizeWithLanguageFeatures(cast([..] const u8, EdgeInput)))
    Swag.require(edgeFeat.sumAll == edgeClean.sumAll)
    Swag.require(edgeFeat.sumEnabled == edgeClean.sumEnabled)
}

#test
{
    let emptyStream = tokenizeClean(cast([..] const u8, EmptyInput))
    let emptyClean  = evaluateClean(emptyStream)

    Swag.require(emptyStream.count == 0_u32)
    Swag.require(emptyClean.sumAll == 0)
    Swag.require(emptyClean.sumEnabled == 0)

    let emptyFeat = evaluateWithLanguageFeatures(tokenizeWithLanguageFeatures(cast([..] const u8, EmptyInput)))
    Swag.require(emptyFeat.sumAll == 0)
    Swag.require(emptyFeat.sumEnabled == 0)
}

#test
{
    let coverageStream = tokenizeClean(cast([..] const u8, CoverageInput))
    let coverageClean  = evaluateClean(coverageStream)

    Swag.require(coverageStream.count == 9_u32)
    Swag.require(coverageClean.sumAll == 81)
    Swag.require(coverageClean.sumEnabled == 60)

    let coverageFeat = evaluateWithLanguageFeatures(tokenizeWithLanguageFeatures(cast([..] const u8, CoverageInput)))
    Swag.require(coverageFeat.sumAll == coverageClean.sumAll)
    Swag.require(coverageFeat.sumEnabled == coverageClean.sumEnabled)
}
