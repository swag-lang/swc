#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// A fast group at the exact limits leaves the same state as eight ordinary decisions.
#test
{
    let initial      = Mq.Decoder{interval: 0x8008, code: 0x0008_1234, bits: 3, offset: 2, currentByte: 13}
    var scalar       = initial
    var grouped      = initial
    var context      = Mq.Context.create(45)
    let firstContext = context.state
    let accepted     = grouped.readEightZeros(ref context)
    Swag.require(accepted)
    for 8
    {
        let bit = scalar.read(ref context)
        Swag.require(bit == 0)
    }

    Swag.require(context.state == firstContext)
    Swag.require(scalar.interval == grouped.interval and grouped.interval == 0x8000)
    Swag.require(scalar.code == grouped.code and grouped.code == 0x1234)
    Swag.require(scalar.offset == grouped.offset and scalar.bits == grouped.bits)
    Swag.require(scalar.currentByte == grouped.currentByte and not grouped.hasUnexpectedMarker())

    grouped = initial
    grouped.interval -= 1
    Swag.require(not grouped.readEightZeros(ref context))
    Swag.require(grouped.interval == 0x8007 and grouped.code == initial.code)

    grouped      = initial
    grouped.code -= 0x10000
    Swag.require(not grouped.readEightZeros(ref context))
    Swag.require(grouped.interval == initial.interval and grouped.code == 0x0007_1234)

    grouped = initial
    context = Mq.Context.create(45, mostLikely: true)
    Swag.require(not grouped.readEightZeros(ref context))
    Swag.require(grouped.interval == initial.interval and grouped.code == initial.code)
}
