#global #[Swag.StrictSafety]
#global private

using Core

// Two elements can show the same thing. Code that writes there through an element is refused, in the body of a loop or in what it calls.

struct Counter { count: u32 }

struct Work
{
    #[Swag.View]
    counter: *Counter
    turns:   u32
}

impl Work
{
    mtd run() { .counter.count += 1; }
    mtd const readCount()->u32
        where never writes => .counter.count

}

func add(work: *const Work) { work.counter.count += 1; }

func addsDirectly(works: [..] Work)
    where lends works
{
    parallel for |works| index in works.count { works[index].counter.count += 1; }     // swc-expected-error {{strict_err_shared_write}}
}

func addsInAMethod(works: [..] Work)
    where lends works
{
    parallel for |works| index in works.count { works[index].run(); }     // swc-expected-error {{strict_err_shared_write}}
}

func addsBehindConst(works: [..] const Work)
    where lends works
{
    parallel for |works| index in works.count { add(ref works[index]); }     // swc-expected-error {{strict_err_shared_write}}
}

func addsInAPart(works: [..] Work)
    where lends works
{
    let parts = Swag.partsOf(works, 2)
    parallel for |const parts| index in parts.count()
    {
        let part = parts[index]
        for i in part.count { part[i].run(); }     // swc-expected-error {{strict_err_shared_write}}
    }
}

func addsInTwoTasks(works: [..] Work)
    where lends works
    where waits
{
    let first  = ref works[0]
    let second = ref works[1]
    var group: Swag.TaskGroup
    group.spawn(func|first|() { first.run(); })
    group.spawn(func|second|() { second.run(); })     // swc-expected-error {{strict_err_shared_write}}
    group.wait()
}

func addsBesideATask(works: [..] Work)
    where lends works
    where waits
{
    let first  = ref works[0]
    let second = ref works[1]
    var group: Swag.TaskGroup
    group.spawn(func|first|() { first.run(); })
    second.run()     // swc-expected-error {{strict_err_lent_storage}}
    group.wait()
}

func start(work: *const Work, group: *Swag.TaskGroup)
    where lends work to group
{
    group.spawn(func|work|() { work.counter.count += 1; })
}

func startsTwo(works: [..] const Work)
    where lends works
    where waits
{
    var group: Swag.TaskGroup
    start(ref works[0], ref group)
    start(ref works[1], ref group)     // swc-expected-error {{strict_err_shared_write}}
    group.wait()
}

// Right: what an element shows is only read, and what it owns is its own.
struct Owner
{
    list:  Array!{u32}
    count: u32
}

impl Owner
{
    mtd grow()
        where ends .list
    {
        .list.add(1)
        .count += 1
    }
}

func readsWhatTheyShow(works: [..] const Work)
    where lends works
{
    parallel for |works| index in works.count { discard works[index].readCount(); }
}

func growsEach(owners: [..] Owner)
    where lends owners
    where ends owners
{
    parallel for |owners| index in owners.count { owners[index].grow(); }
}

func countsInTwoTasks(owners: [..] Owner)
    where lends owners
    where waits
{
    let first  = ref owners[0]
    let second = ref owners[1]
    var group: Swag.TaskGroup
    group.spawn(func|first|() { first.count += 1; })
    group.spawn(func|second|() { second.count += 1; })
    group.wait()
}

// A turn builds a value with the storage that every turn reads and the part that it writes: only what the field lets write counts.
struct Rows
{
    #[Swag.View]
    source: [..] const u8
    #[Swag.View]
    target: [..] u32
    #[Swag.View]
    work:   *const Work
}

func pack(rows: *const Rows) { rows.target[0] = rows.source[0]; }

func packEach(source: [..] const u8, target: [..] u32, work: *const Work)
    where lends source
    where lends target
    where lends work
{
    let parts = Swag.partsOf(target, 4)
    parallel for |source, const parts, work| index in parts.count()
    {
        let part = parts[index]
        let rows = Rows{source, part, work}
        pack(ref rows)     // swc-expected-error {{strict_err_shared_write}}
    }
}

struct Plain
{
    #[Swag.View]
    source: [..] const u8
    #[Swag.View]
    target: [..] u32
}

func packPlain(plain: *const Plain) { plain.target[0] = plain.source[0]; }

func packEachPlain(source: [..] const u8, target: [..] u32)
    where lends source
    where lends target
{
    let parts = Swag.partsOf(target, 4)
    parallel for |source, const parts| index in parts.count()
    {
        let part  = parts[index]
        let plain = Plain{source, part}
        packPlain(ref plain)
    }
}

func packTheWhole(source: [..] const u8, target: [..] u32)
    where lends source
    where lends target
{
    parallel for |source, target| 4
    {
        let plain = Plain{source, target}
        packPlain(ref plain)     // swc-expected-error {{strict_err_shared_write}}
    }
}
