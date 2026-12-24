#global private

struct Vec { x: s32 }

func assign(a: *Vec, b: #move Vec)
{
    deref a = #move b
}

func assign(a: *Vec, b: Vec)
{
    deref a = b
}

func semaTest001()
{
    var v = Vec{1}
    var out: Vec
    assign(ref out, #move v)
    out = #move v
}
