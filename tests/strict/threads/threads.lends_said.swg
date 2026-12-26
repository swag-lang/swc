#global #[Swag.StrictSafety]
#global private
using Core

// What a signature says of `lends` is true, and all that it does not say is still known to the callers in the file.

// Alone, one parameter only.
func alone(group: *Swag.TaskGroup, total: *u32)
    where lends total
{
    group.spawn(func|total|() { deref total += #wrap 1; })     // swc-expected-error {{strict_err_missing_clause}}
}

func callsAlone() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    alone(ref group, ref total)
    total += #wrap 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Another one is said.
func partly(group: *Swag.TaskGroup, total, other: *u32)
    where lends other to group
{
    group.spawn(func|total, other|() { deref total += #wrap 1; deref other += #wrap 1; })
}

func callsPartly() fail
{
    var total, other = 0_u32
    var group: Swag.TaskGroup
    partly(ref group, ref total, ref other)
    total += #wrap 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// A circle without a clause.
func ping(group: *Swag.TaskGroup, total: *u32, n: u32)
{
    group.spawn(func|total|() { deref total += #wrap 1; })     // swc-expected-error {{strict_err_missing_clause}}
    if n != 0
    {
        pong(group, total, n - 1)
    }
}

func pong(group: *Swag.TaskGroup, total: *u32, n: u32)
{
    if n != 0
    {
        ping(group, total, n - 1)     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func callsPing() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    ping(ref group, ref total, 0)
    total += #wrap 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func callsPong() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    pong(ref group, ref total, 2)
    total += #wrap 1
    try group.join()
}

// Exported.
public func shown(group: *Swag.TaskGroup, total: *u32)
    where lends total
{
    group.spawn(func|total|() { deref total += #wrap 1; })     // swc-expected-error {{strict_err_missing_clause}}
}

func callsShown() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    shown(ref group, ref total)
    total += #wrap 1
    try group.join()
}

// The wrong group.
public func otherGroup(first, second: *Swag.TaskGroup, total: *u32)
    where lends total to first
{
    first.spawn(func||() {})
    second.spawn(func|total|() { deref total += #wrap 1; })     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the task ends before the call returns.
public func joins(total: *u32) fail
    where lends total
{
    var group: Swag.TaskGroup
    group.spawn(func|total|() { deref total += #wrap 1; })
    try group.join()
}

func callsJoins()->u32 fail
{
    var total = 0_u32
    try joins(ref total)
    total += #wrap 1
    return total
}

// Right: the caller waits for the group that the signature names.
public func names(group: *Swag.TaskGroup, total: *u32)
    where lends total to group
{
    group.spawn(func|total|() { deref total += #wrap 1; })
}

func callsNames()->u32 fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    names(ref group, ref total)
    try group.join()
    return total
}
