#global private

struct AstGeneratedString
{
    buffer: maybe [*] u8
    length: u64
}

impl AstGeneratedString
{
    #[Implicit]
    mtd const opCast()->string
    {
        return Swag.makeString(.buffer, .length)
    }
}

struct AstGeneratedBuilder
{
    buffer:   maybe [*] u8
    length:   u64
    capacity: u64
}

impl AstGeneratedBuilder
{
    mtd opDrop()
    {
        if not .buffer
        {
            return
        }

        for i in .length
        {
            .buffer[i] = 0
        }
        testFree(.buffer)
    }

    mtd append(value: string)
    {
        if not .buffer
        {
            .capacity = 128
            .buffer   = cast(maybe [*] u8, test-alloc(.capacity))
        }

        Swag.assert(.length + cast(u64, value.count) <= .capacity)
        Swag.memcpy(unwrap .buffer + .length, value.buffer, cast(u64, value.count))
        .length += cast(u64, value.count)
    }

    mtd const toString()->AstGeneratedString
    {
        return AstGeneratedString{.buffer, .length}
    }
}

var compilerAstImplicitStringTotal: s32

#test
{
    #ast
    {
        var sb: AstGeneratedBuilder
        sb.append("compilerAstImplicitStringTotal += 17\n")
        return sb.toString()
    }

    Swag.require(compilerAstImplicitStringTotal == 17)
}
