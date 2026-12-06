#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func appendOpcodeWord(bytes: *Array!{u8}, value: u32)
{
    bytes.add([cast(u8, value >> 24), cast(u8, (value >> 16) & 255),
               cast(u8, (value >> 8) & 255), cast(u8, value & 255)])
}

func appendOpcodeDouble(bytes: *Array!{u8}, value: f64)
{
    let bits = cast #bit (u64, value)
    appendOpcodeWord(bytes, cast(u32, bits >> 32))
    appendOpcodeWord(bytes, cast(u32, bits & 0xFFFF_FFFF_u64))
}

func appendWarp(bytes: *Array!{u8}, scale: f64)
{
    for value in [1_u32, 0x01030000, 0, 68, 1]
    {
        appendOpcodeWord(bytes, value)
    }

    for value in [scale, 0, 0, 0, 0, 0, 0.5, 0.5]
    {
        appendOpcodeDouble(bytes, value)
    }
}

func appendGain(bytes: *Array!{u8}, second: f32)
{
    // One red gain plane, two horizontal map samples, covering the whole 6×4 active image.
    for value in [9_u32, 0x01030000, 0, 84, 0, 0, 4, 6, 0, 1, 1, 1, 1, 2]
    {
        appendOpcodeWord(bytes, value)
    }

    for value in [1.0_f64, 1.0, 0.0, 0.0]
    {
        appendOpcodeDouble(bytes, value)
    }

    appendOpcodeWord(bytes, 1)
    appendOpcodeWord(bytes, cast #bit (u32, 1.0_f32))
    appendOpcodeWord(bytes, cast #bit (u32, second))
}

#test
{
    for reverse in [false, true]
    {
        var bytes: Array!{u8}
        appendOpcodeWord(ref bytes, 2)
        if reverse
        {
            appendGain(ref bytes, 2)
            appendWarp(ref bytes, 0.5)
        }
        else
        {
            appendWarp(ref bytes, 0.5)
            appendGain(ref bytes, 2)
        }

        var reader     = Raw.Reader{bytes: bytes.toSlice(), littleEndian: true}
        let operations = expect Raw.readDngStage3Operations({ref reader, 0, 7, cast(u32, bytes.count)})
        Swag.require(operations.count == 2)
        var grid = Raw.DngStage3Grid{width: 3, height: 2, activeWidth: 6, activeHeight: 4}
        grid.pixels.resize(6)
        for index in 6
        {
            let value = 0.2 * (1.0 + cast(f32, index % 3))
            grid.pixels[index] = {x: value, y: value, z: value}
        }

        expect Raw.applyDngStage3(ref grid, operations.toSlice(), 144)
        Swag.require(Math.isEqualEpsilon(grid.pixels[0].x, reverse ? 0.4166667 : 0.35, 0.000002))
        Swag.require(Math.isEqualEpsilon(grid.pixels[0].y, 0.3, 0.000002))
        Swag.require(Math.isEqualEpsilon(grid.pixels[2].z, 0.5, 0.000002))
    }
}

#test
{
    var bytes: Array!{u8}
    appendOpcodeWord(ref bytes, 3)
    appendWarp(ref bytes, 1)
    appendGain(ref bytes, 1)

    // Ignore unsupported preview-optional opcodes after consuming exactly their payload.
    for value in [777_u32, 0x01030000, 2, 4, 0]
    {
        appendOpcodeWord(ref bytes, value)
    }

    var reader     = Raw.Reader{bytes: bytes.toSlice(), littleEndian: true}
    let operations = expect Raw.readDngStage3Operations({ref reader, 0, 7, cast(u32, bytes.count)})
    Swag.require(operations.isEmpty())
    var error: Swag.Error
    discard catch Raw.readDngStage3Operations({ref reader, 0, 7, cast(u32, bytes.count - 1)}) into error
    Swag.require(error.value() is InvalidFormatError)
}
