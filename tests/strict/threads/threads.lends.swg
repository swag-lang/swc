#global #[Swag.StrictSafety]
#global public
using Core

// A function that leaves a parameter to a task says it, even when it joins before its end.

func startSaid(group: *Swag.TaskGroup, total: *u32)
    where lends total to group
{
    group.spawn(func|total|() { deref total += 1; })
}

func startSilently(group: *Swag.TaskGroup, total: *u32)
{
    group.spawn(func|total|() { deref total += 1; })     // swc-expected-error {{strict_err_missing_clause}}
}

func joinsSilently(total: *u32) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|total|() { deref total += 1; })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()
}

func bothSilently(a, b: *u32) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|a|() { discard deref a + 1; })     // swc-expected-error {{strict_err_missing_clause}}
    deref b += 1
    try group.join()
}

func writtenAfterStart() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    startSaid(ref group, ref total)
    total += 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func startedTwice() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    startSaid(ref group, ref total)
    startSaid(ref group, ref total)     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func startWithBoth(group: *Swag.TaskGroup, total: *u32, other: *u32)
    where lends total to group
{
    group.spawn(func|total|() { deref total += 1; })
    deref other += 1
}

func givesTheSameTwice() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    startWithBoth(ref group, ref total, ref total)     // swc-expected-error {{strict_err_shared_argument}}
    try group.join()
}

// Right.
func writtenAfterJoin() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    startSaid(ref group, ref total)
    try group.join()
    total += 1
}

// Right.
func givesTwo() fail
{
    var total = 0_u32
    var other = 0_u32
    var group: Swag.TaskGroup
    startWithBoth(ref group, ref total, ref other)
    other += 1
    try group.join()
}
