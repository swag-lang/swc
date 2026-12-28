#global private

func add(x: s32, y: bool)->f32 { discard x, y
    return 1.0 }
func consume(value: string) { discard value }

#assert(assume cast(*const Swag.TypeInfoFunc, #typeof(add)).name == "func(x: s32, y: bool)->f32")

const ADD = assume cast(*const Swag.TypeInfoFunc, #typeof(add))
#assert(ADD.parameters.count == 2)
#assert(ADD.parameters[0].name == "x")
#assert(ADD.parameters[1].name == "y")
#assert(ADD.parameters[0].pointedType == s32)
#assert(ADD.parameters[1].pointedType == bool)
#assert(ADD.returnType == f32)

const CONSUME = assume cast(*const Swag.TypeInfoFunc, #typeof(consume))
#assert(CONSUME.parameters.count == 1)
#assert(CONSUME.parameters[0].name == "value")
#assert(CONSUME.parameters[0].pointedType == string)

func semaTest001()
{
    let typeFunc = assume cast(*const Swag.TypeInfoFunc, #typeof(add))
    let ok       = typeFunc.parameters[0].pointedType == s32 and typeFunc.returnType == f32
    discard ok
}
