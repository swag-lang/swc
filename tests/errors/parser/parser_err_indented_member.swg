#global private

struct Counter
{
    count: s32
}

impl Counter
{
    #[Swag.Discardable]
    mtd add()->s32
    {
        .count += 1
        return .count
    }

    // Indented, a '.name' line reads as a chain on the line above. It is a statement on the receiver.
    mtd indented()
    {
        let first = .add()
            .add()     // swc-expected-error {{parser_err_indented_member}}
        discard first
    }

    mtd field()
    {
        .add()
          .count = 0     // swc-expected-error {{parser_err_indented_member}}
    }

    // At the indentation of its block, it is a statement like another. A chain keeps its dot at the end of the line.
    mtd valid()
    {
        let first = .add()
        .add()
        let sum = first +
            .add()
        discard sum
        scope
        {
            .count = 0
        }
    }
}
