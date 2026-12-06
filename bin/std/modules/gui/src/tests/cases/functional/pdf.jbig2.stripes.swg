#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pdf

private func requireStripedSamples(samples: [..] const u8)
{
    let packed = expect decodeJbig2Bitmap(samples, 399, 400)
    Swag.require(packed.count == 20_000)
    Swag.require(Hash.Crc32.compute(packed.toSlice()) == 0x384729DA)
}

private func requireInvalidStripes(samples: [..] const u8)
{
    var error: Swag.Error
    discard catch decodeJbig2Bitmap(samples, 399, 400) into error
    Swag.require(error.value() is InvalidFormatError)
}

// PDF.js bitmap-stripe and bitmap-stripe-single. The unknown-height fixture shares the first stream's regions.
#test
{
    const Multiple = "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAYBkAAAAAScAAQAAADsAAAGPAAAAZAAAAAAAAAAAAAAD//3/Av7+/qv2Wy+9zc/CFqS+f45b79/ni/72XS78UDJyVeI4t3f/rAAAAAIyAAEAAAAEAAAAYwAAAAMnAAEAAACfAAABjwAAAGQAAAAAAAAAZAAAA//9/wL+/v6oWpceCOEnGnpTI7OiC22i3TbRoYvhoxQ7mSJK7Y/pP8np7yGQen0qqb/H47/adhT52abE8BrZvN6ONLq8PaXPtDhtMX8nOnA+je7rtCs/GemwcewEoB+HlARW92pgXOXA0BB8ySLWHBC00BFIpCAEJ2kmgpsqMrQX4xGhykL17z2vf/+sAAAABDIAAQAAAAQAAADHAAAABScAAQAAAHoAAAGPAAAAZAAAAAAAAADIAAAD//3/Av7+/qjdgdW9KBeR6YH/f/9//xU7QT92wIrAEF3n+UthhkYlybMToXB4Ku3+X+DgDzTy/pGZTNg2vWxVEQlxy3euYdP12LYei+rGJS4MsoW3SBvmrHtC6ZKALzGT+ZZGc4f/rAAAAAYyAAEAAAAEAAABKwAAAAcnAAEAAAA7AAABjwAAAGQAAAAAAAABLAAAA//9/wL+/v6oLN+qw26h3UIUlQcY+W/+c2GfRFgqlN+AWzvkN547/6wAAAAIMgABAAAABAAAAY8="
    const Single   = "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAYGPAAAAAScAAQAAAPgAAAGPAAABkAAAAAAAAAAAAAAD//3/Av7+/qv2Wy+9zc/CFqS+f45b79/ni/72XS78UDJyVeI4t3qXwvM6GPiBOv1m+k8CwTR9IzrFqHLqM9c6lVFIhFclmgqxv6OEbqzRNXYkbOhw5jH/Tc7HaYR4ZztDp9vY6oXPBfkZkPoQ9k6qbnd8thySWF9kDiGvHCZX0HksURbZZbW5IE4n5eRYhp6KKlGiDZT/Sfczf/T/UbA6F0XvbWC/bxQuLc92xajnjQbtV0xb8qmgnmuhLVRH7/A3GSVMKvY7dyrVL5IsTL7J9ualRI3DXFORCQ4tVg137jc46RH/rAAAAAIyAAEAAAAEAAABjw=="
    let single = expect Base64.decode(Single)
    requireStripedSamples(single.toSlice())

    var stripes = expect Base64.decode(Multiple)
    requireStripedSamples(stripes.toSlice())

    // Known-height pages may omit the last end-of-stripe segment.
    requireStripedSamples(stripes.toSlice()[until 518])
    Memory.set(stripes.storage() + 15, 0xFF, 4)
    requireStripedSamples(stripes.toSlice())
    requireInvalidStripes(stripes.toSlice()[until 518])

    stripes[532] = 0x8E     // The final region extends below this end-of-stripe row.
    requireInvalidStripes(stripes.toSlice())
    stripes[532] = 0x90     // The final end row lies below the PDF image.
    requireInvalidStripes(stripes.toSlice())
    stripes[532] = 0x8F
    stripes[141] = 99
    requireInvalidStripes(stripes.toSlice())
    stripes[141] = 100
    stripes[29]  = 32
    requireInvalidStripes(stripes.toSlice())
    stripes[29] = 100
    stripes[28] = 0     // Only a striped page may have an unknown JBIG2 height.
    requireInvalidStripes(stripes.toSlice())
}
