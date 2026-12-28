#global private

// Whitespace after the clause word does not change its role.
func first!{T}(value: T)->T
    when on.ready
    where on.value
    => value

func second!{T}(value: T)->T
    where on .value
    when on.ready
    => value

struct Window!{N: u32} when N > 0
{
    values: [N] u32
}

const when = true
func contextual!{T}(value: T)->T when when => value
