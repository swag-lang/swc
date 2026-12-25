#global #[Swag.StrictSafety]
#global private
using Core

// A variable that shows a field of an object, or what a function of the module finds in it.

struct Block { size: u64 }

struct Pool
{
    first:  Own!{Block}
    others: Array!{Own!{Block}}
}

public func findBlock(pool: *Pool)->maybe *Block
    where result from pool
{
    return pool.others.isEmpty() ? null : pool.others[0].getMutable()
}

func oneOrTheOther(pool: *Pool, isFirst: bool)
    where ends pool.first
{
    var block: maybe *Block = pool.first.getMutable()
    if not isFirst
    {
        block = findBlock(pool)
    }

    pool.first = Own!{Block}{}
    if block     // swc-expected-error {{strict_err_ended_view}}
    {
        block.size = 1
    }
}

func theOther(pool: *Pool, isFirst: bool)
    where ends pool.others
{
    var block: maybe *Block = pool.first.getMutable()
    if not isFirst
    {
        block = findBlock(pool)
    }

    pool.others.clear()
    if block     // swc-expected-error {{strict_err_ended_view}}
    {
        block.size = 1
    }
}

struct Texts { title: String, others: Array!{String} }

public func findText(texts: *const Texts)->string
    where result from texts
{
    return texts.others.isEmpty() ? "" : texts.others[0].toString()
}

func oneText(texts: *Texts, isTitle: bool)
    where ends texts.title
{
    var text = texts.title.toString()
    if not isTitle
    {
        text = findText(texts)
    }

    texts.title.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func otherText(texts: *Texts, isTitle: bool)
    where ends texts.others
{
    let text = isTitle ? texts.title.toString() : findText(texts)
    texts.others.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the table itself stays, whatever the variable shows.
func readsTheTable(texts: *Texts, isTitle: bool)->u64
    where ends texts.others
{
    let text  = isTitle ? texts.title.toString() : findText(texts)
    let count = text.count
    texts.others.clear()
    return texts.title.length + count
}
