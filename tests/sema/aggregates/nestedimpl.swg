#global private

struct Outer
{
    struct Nested
    {
        value: u32
    }
}

impl Outer.Nested
{
    mtd const read()->u32 => .value
}

func readNested(value: Outer.Nested)->u32 => value.read()

impl Outer
{
    func readNested(value: Nested)->u32 => value.read()
}

struct Reversed
{
    struct Nested
    {
        value: u32
    }
}

impl Reversed
{
    func readNested(value: Nested)->u32 => value.read()
}

func readNested(value: Reversed.Nested)->u32 => value.read()

impl Reversed.Nested
{
    mtd const read()->u32 => .value
}
