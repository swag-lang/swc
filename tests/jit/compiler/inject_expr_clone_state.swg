#global private
using Swag

namespace InjectExprCloneSupport
{
    struct VisitProbe
    {
        value: s32
    }

    struct VisitBuffer
    {
        values: [4] VisitProbe
        count:  u64
    }

    impl VisitBuffer
    {
        mtd add(value: VisitProbe)
        {
            .values[.count] = value
            .count += 1
        }

        #[Macro]
        mtd opVisit!{ptr: bool}(stmt: #code(item: *InjectExprCloneSupport.VisitProbe, index: u64))
        {
            var cursor: u64 = 0

            scope(Up)
            while true
            {
                if cursor >= .count
                {
                    break
                }

                scope(Down)
                {
                    #inject(stmt, item = cast(*InjectExprCloneSupport.VisitProbe, ref .values[cursor]), index = cursor, break = break to Up, continue = break to Down)
                }

                cursor += 1
            }
        }
    }

    #[Inline]
    func visitStructBuffer(values: *VisitBuffer)->s32
    {
        var code = 0
        for value in values
        {
            if value.value == 12
            {
                continue
            }

            code = code * 10 + value.value
            if value.value == 13
            {
                return code
            }
        }

        return code
    }

    #[Macro]
    func assignInjectedS32(out: *s32, expr: #code->s32)
    {
        deref out = #inject(expr)
    }
}

#test
{
    var values: InjectExprCloneSupport.VisitBuffer
    values.add(InjectExprCloneSupport.VisitProbe{value: 1})
    values.add(InjectExprCloneSupport.VisitProbe{value: 2})
    values.add(InjectExprCloneSupport.VisitProbe{value: 3})

    for ref value in values
    {
        value.value += 10
    }

    var direct = 0
    InjectExprCloneSupport.assignInjectedS32(ref direct, InjectExprCloneSupport.visitStructBuffer(ref values))
    Swag.require(direct == 123)
    Swag.require(InjectExprCloneSupport.visitStructBuffer(ref values) == 123)
}
