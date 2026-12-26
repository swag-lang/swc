#global #[Swag.StrictSafety]
#global public
using Core

// What a call leaves to a task is apart from another field of the same variable, and from a range with other constant bounds.

struct Sealed
{
    body: [8] u8
    tag:  [16] u8
}

func seal(plain: [..] const u8, body, tag: [..] u8)
    where lends body
{
    parallel for |body, plain| index in body.count < plain.count ? body.count : plain.count
    {
        body[index] = plain[index]
    }

    tag[0] = 1
}

func sameField(plain: [..] const u8)->Sealed
{
    var result: Sealed
    seal(plain, result.body, result.body)     // swc-expected-error {{strict_err_shared_argument}}
    return result
}

func rangesMeet(plain: [..] const u8, record: [..] u8)
    where lends record
{
    seal(plain, record[until 8], record[7 until 24])     // swc-expected-error {{strict_err_shared_argument}}
}

func rangesMeetBefore(plain: [..] const u8, record: [..] u8)
    where lends record
{
    seal(plain, record[7 until 24], record[until 8])     // swc-expected-error {{strict_err_shared_argument}}
}

func rangesUnknown(plain: [..] const u8, record: [..] u8, size: u64)
    where lends record
{
    seal(plain, record[until size], record[8 until 24])     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: two fields.
func twoFields(plain: [..] const u8)->Sealed
{
    var result: Sealed
    seal(plain, result.body, result.tag)
    return result
}

// Right: two ranges, in both orders.
func twoRanges(plain: [..] const u8, record: [..] u8)
    where lends record
{
    seal(plain, record[until 8], record[8 until 24])
    seal(plain, record[8 until 24], record[until 8])
}
