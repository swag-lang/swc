#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    for count in [1_u32, 7, 63, 512, 16_384]
    {
        var symbols: Array!{u32}
        var encoder: Jp2Tier1.MqEncoder
        encoder.start()
        var random = 0xC194_E52C_u32
        for index in count
        {
            random = random * #wrap 1664525 + #wrap 1013904223
            let context = (random >> 8) % 19
            let value   = (random >> (index & 15)) & 1
            symbols.add((context << 1) | value)
            encoder.write(context, value)
        }

        let data    = encoder.finish()
        var decoder = Jp2Tier1.Coder{bytes: data.toSlice()}
        decoder.resetContexts()
        decoder.start(data.toSlice(), false)
        for symbol in symbols
        {
            Swag.require(decoder.read(symbol >> 1) == (symbol & 1))
        }

        Swag.require(not decoder.unexpectedMarker())
    }
}
