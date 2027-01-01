#global private
#global #[Swag.StrictSafety]

using Core

func encodedResponse(coding: string, body: [..] const u8)->Http.Response
{
    var result = Http.Response{status: 200}
    result.body.add(body)
    result.headers.add({name: String.from("Content-Encoding"), value: String.from(coding)})
    result.headers.add({name: String.from("Content-Length"), value: Format.toString("%", body.count)})
    result.headers.add({name: String.from("X-Kept"), value: String.from("yes")})
    return result
}

func expectDecoded(coding: string, body: [..] const u8)
{
    var response = encodedResponse(coding, body)
    expect Http.decodeBody(ref response, 19)
    Swag.require(cast(string, response.body.toSlice()) == "swag swag swag swag")
    Swag.require(response.headers.count == 1 and response.header("x-kept") == "yes")

    var limited = encodedResponse(coding, body)
    requireError(try Http.decodeBody(ref limited, 18))
    Swag.require(limited.body.count == body.count and limited.headers.count == 3)
}

#test
{
    let plain          = cast([..] const u8, "swag swag swag swag")
    var gzip:   Compress.Gzip
    var zlib:   Compress.ZLib
    let packed         = expect gzip.compress(plain)
    let wrapped        = expect zlib.compress(plain)
    let brotli: [?] u8 = [0x1B, 0x12, 0x00, 0xF8, 0x8D, 0x54, 0xB5, 0xBF, 0x3C, 0x9B,
                          0xBB, 0x2B, 0x90, 0xB0, 0x50, 0x27, 0x0A, 0xA0, 0x03]
    let zstd = Compress.Zstd.compress("swag swag swag swag")
    expectDecoded("gzip", packed.toSlice())
    expectDecoded("x-gzip", packed.toSlice())
    expectDecoded("deflate", wrapped.toSlice())
    expectDecoded("deflate", wrapped[2 until wrapped.count - 4])
    expectDecoded("br", brotli)
    expectDecoded("zstd", zstd.toSlice())

    // Codings are undone from the last one applied.
    let twice = expect gzip.compress(wrapped.toSlice())
    var both  = encodedResponse("deflate, identity, GZIP", twice.toSlice())
    expect Http.decodeBody(ref both, 1024)
    Swag.require(cast(string, both.body.toSlice()) == "swag swag swag swag")
}

#test
{
    var unknown = encodedResponse("compress", cast([..] const u8, "x"))
    requireError(try Http.decodeBody(ref unknown, 10), Errors.UnsupportedFormatError)

    var damaged = encodedResponse("gzip", cast([..] const u8, "not gzip"))
    requireError(try Http.decodeBody(ref damaged, 100))

    // The answer to a HEAD request keeps its headers.
    var empty = encodedResponse("gzip", [])
    expect Http.decodeBody(ref empty, 0)
    Swag.require(empty.headers.count == 3)
}

#test
{
    let full = Http.parseContentType("Text/HTML; boundary=\"a;b\"; Charset=\"UTF-8\"")
    Swag.require(full.mediaType == "text/html" and full.charset == "utf-8")
    let escaped = Http.parseContentType("text/html; boundary=\"a\\\";b\"; charset=utf-8")
    Swag.require(escaped.mediaType == "text/html" and escaped.charset == "utf-8")
    let escapedBackslash = Http.parseContentType("text/html; boundary=\"a\\\\\"; charset=utf-8")
    Swag.require(escapedBackslash.charset == "utf-8")
    let escapedCharset = Http.parseContentType("text/html; charset=\"UTF\\-8\"")
    Swag.require(escapedCharset.charset == "utf-8")
    let unfinished = Http.parseContentType("text/html; charset=\"utf-8\\\"")
    Swag.require(unfinished.charset.isEmpty())
    let bare = Http.parseContentType("image/png")
    Swag.require(bare.mediaType == "image/png" and bare.charset.isEmpty())
    let bad = Http.parseContentType("nonsense; charset=")
    Swag.require(bad.mediaType.isEmpty() and bad.charset.isEmpty())
    let first = Http.parseContentType(";charset=latin1;charset=utf-8")
    Swag.require(first.charset == "latin1")
}
