#global #[Swag.StrictSafety]
#global private

using Core

private func arithmetic(attributes: string)->ShaderReport
{
    let source = Format.toString("""
            struct Push { target: u32, factor: f32 }

            #[%Swag.Shader.Compute]
            func controlled(push: Push)
            {
                let index = Swag.Shader.globalInvocationId().x
                let values = Swag.Shader.buffer!{f32}(0, 2, push.target)
                values[index] = values[index] * push.factor + push.factor
            }
        """, attributes)
    return compileShaders(source.toString())
}

// Read the numeric SPIR-V operands independently of the compiler's opcode tables.
private func floatControls(report: *const ShaderReport)->u32
{
    var seen  = 0_u32
    let words = ref report.shaders[0].words
    var at    = 5_u64
    while at < words.count
    {
        let length = words[at] >> 16
        let op     = words[at] & 0xFFFF
        if op == 17
        {
            switch words[at + 1]
            {
            case 4464: seen |= 1
            case 4466: seen |= 2
            case 4467: seen |= 4
            }
        }
        else if op == 16 and length == 4 and words[at + 3] == 32
        {
            switch words[at + 2]
            {
            case 4459: seen |= 8
            case 4461: seen |= 16
            case 4462: seen |= 32
            }
        }

        at += length
    }

    return seen
}

#test
{
    let controlled = arithmetic("Swag.Shader.StrictFloat32, ")
    Swag.require(floatControls(ref controlled) == 63)
    Swag.require(controlled.countDecorated(.NoContraction) == 2)
    Swag.require(controlled.count(.ExecutionMode) == 4)

    let strict = arithmetic("Swag.StrictFloat, ")
    Swag.require(strict.countDecorated(.NoContraction) == 2)
    Swag.require(floatControls(ref strict) == 0 and strict.count(.ExecutionMode) == 1)

    let ordinary = arithmetic("")
    Swag.require(floatControls(ref ordinary) == 0 and ordinary.count(.ExecutionMode) == 1)
}
