#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// A data URI round-trips through the codec registry: the media type selects the decoder the
// way a file extension does, and a parameter riding along with it does not hide the subtype.
#test
{
    var source = Image.create(4, 3, .RGBA8)
    source.fill(Color.fromArgb(255_u8, 40_u8, 80_u8, 120_u8))
    let bytes = expect source.encodeToBytes("embedded.png")

    var plain: String = "data:image/png;base64,"
    plain += Base64.encode(bytes.toSlice())
    let decoded = expect Image.fromDataUri(plain.toString())
    Swag.require(decoded.width == 4 and decoded.height == 3)
    Swag.require(Memory.compare(source.pixels.storage(), decoded.pixels.storage(), source.byteCount) == 0)

    var uppercaseUri: String = "DATA:IMAGE/PNG;base64,"
    uppercaseUri += Base64.encode(bytes.toSlice())
    let uppercase = expect Image.fromDataUri(uppercaseUri.toString())
    Swag.require(Memory.compare(source.pixels.storage(), uppercase.pixels.storage(), source.byteCount) == 0)

    var mixedCaseUri: String = "data:IMAGE/PNG;base64,"
    mixedCaseUri += Base64.encode(bytes.toSlice())
    let mixedCase = expect Image.fromDataUri(mixedCaseUri.toString())
    Swag.require(Memory.compare(source.pixels.storage(), mixedCase.pixels.storage(), source.byteCount) == 0)

    var limitOutcome: Swag.Error
    discard catch Image.fromDataUri(plain.toString(), {maxInputBytes: 1}) into limitOutcome
    Swag.require(limitOutcome.value() is Errors.UnsupportedFormatError)

    var withParameter: String = "data:image/png;name=figure;base64,"
    withParameter += Base64.encode(bytes.toSlice())
    let parameterized = expect Image.fromDataUri(withParameter.toString())
    Swag.require(parameterized.width == 4 and parameterized.height == 3)
}

// `image/jpeg` names the decoder registered under `jpg`, which is how every generator spells
// that media type.
#test
{
    var source = Image.create(8, 8, .RGB8)
    source.fill(Color.fromArgb(255_u8, 128_u8, 128_u8, 128_u8))
    let bytes = expect source.encodeToBytes("embedded.jpg")

    var uri: String = "data:image/jpeg;base64,"
    uri += Base64.encode(bytes.toSlice())
    let decoded = expect Image.fromDataUri(uri.toString())
    Swag.require(decoded.width == 8 and decoded.height == 8)
}

// A reference that is not an inline image reports a failure the caller can degrade on, never a
// decode of garbage: wrong scheme, missing base64 marker, unknown media type, broken payload.
#test
{
    var notImageOutcome: Swag.Error
    discard catch Image.fromDataUri("data:text/plain;base64,aGk=") into notImageOutcome
    let notImage = notImageOutcome.value()
    Swag.require(notImage != null)

    var notBase64Outcome: Swag.Error
    discard catch Image.fromDataUri("data:image/png,plain") into notBase64Outcome
    let notBase64 = notBase64Outcome.value()
    Swag.require(notBase64 != null)

    var noCodecOutcome: Swag.Error
    discard catch Image.fromDataUri("data:image/unknown;base64,aGk=") into noCodecOutcome
    let noCodec = noCodecOutcome.value()
    Swag.require(noCodec != null)

    var badPayloadOutcome: Swag.Error
    discard catch Image.fromDataUri("data:image/png;base64,!!!") into badPayloadOutcome
    let badPayload = badPayloadOutcome.value()
    Swag.require(badPayload != null)
}
