#global #[Swag.StrictSafety]
#global private

using Core

// A clause names one way to an object. A store in an object that another way can lead to is not the one of the clause.

struct Leaf
{
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
    #[Swag.View]
    other: maybe *const Leaf
    #[Swag.View]
    next: maybe *Note
}

struct Desk
{
    #[Swag.View]
    last: maybe *Note
    #[Swag.View]
    first: maybe *Note
    #[Swag.View]
    notes: Array!{*Note}
}

func countOf(note: *const Note)->u64
{
    let leaf = note.leaf
    return leaf ? leaf.count : 0
}

// The note is perhaps the one of the other field.
internal func ofTwoFields(desk: *Desk, leaf: *const Leaf, isLast: bool)
    where desk.last keeps leaf
{
    let note = isLast ? desk.last : desk.first
    if note
    {
        note.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The same one step before the object.
internal func ofTwoWays(desk: *Desk, leaf: *const Leaf, isLast: bool)
    where desk.last.next keeps leaf
{
    let note = isLast ? desk.last : desk.first
    let next = note ? note.next : null
    if next
    {
        next.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The note is perhaps the parameter itself.
internal func ofTheNext(note: *Note, leaf: *const Leaf, isNext: bool)
    where note.next keeps leaf
{
    let goal = isNext ? note.next : note
    if goal
    {
        goal.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func ofTheNote(note: *Note, leaf: *const Leaf, isNext: bool)
    where note keeps leaf
{
    let goal = isNext ? note.next : note
    if goal
    {
        goal.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Another field of the object.
internal func inTheOther(desk: *Desk, leaf: *const Leaf)
    where desk.last.leaf keeps leaf
{
    let last = desk.last
    if last
    {
        last.other = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func inTheField(desk: *Desk, leaf: *const Leaf)
    where desk.last.leaf keeps leaf
{
    let last = desk.last
    if last
    {
        last.leaf = leaf
    }
}

// The list can have the note itself, so that the callers look no further.
internal func behindTheList(desk: *Desk, note: *Note)
    where desk.notes keeps note
{
    if desk.notes.count != 0
    {
        desk.notes[0].next = note     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Private: the function stores in the notes of a list.
func inTheNotes(desk: *Desk, leaf: *const Leaf)
{
    if desk.notes.count != 0
    {
        desk.notes[0].leaf = leaf
    }
}

func readsTheNotes()->u64
{
    var note: Note
    var desk: Desk
    desk.notes.add(ref note)
    if true
    {
        var leaf: Leaf
        inTheNotes(ref desk, ref leaf)
    }

    return countOf(ref note)     // swc-expected-error {{strict_err_ended_view}}
}

// Private: the leaf goes in one of several slots, and in an object that the function made and that goes there too.
struct Slot
{
    #[Swag.View]
    leaf: maybe *const Leaf
    #[Swag.View]
    note: maybe *Note
}

struct Rack
{
    #[Swag.View]
    slots: [4] Slot
}

func directAndMade(rack: *Rack, leaf: *const Leaf, index: u64)
{
    rack.slots[index].leaf = leaf
    let made = Memory.new!{Note}()
    made.leaf = leaf
    rack.slots[index].note = made
}

func readsTheMade()->u64
{
    var rack: Rack
    if true
    {
        var leaf: Leaf
        directAndMade(ref rack, ref leaf, 1)
    }

    let note = rack.slots[1].note
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// A choice between two parameters: a clause for one says nothing of the other, in any order.
internal func ofTwoSaysFirst(a: *Note, b: *Note, leaf: *const Leaf, isA: bool)
    where a keeps leaf
{
    let goal = isA ? a : b
    goal.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
}

internal func ofTwoSaysSecond(a: *Note, b: *Note, leaf: *const Leaf, isA: bool)
    where b keeps leaf
{
    let goal = isA ? a : b
    goal.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
}

internal func ofDeskSaysNote(a: *Note, b: *Desk, leaf: *const Leaf, isA: bool)
    where a keeps leaf
{
    let goal = isA ? a : b.last
    if goal
    {
        goal.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func ofDeskSaysDesk(a: *Note, b: *Desk, leaf: *const Leaf, isA: bool)
    where b.last keeps leaf
{
    let goal = isA ? a : b.last
    if goal
    {
        goal.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func ofTwoSaysBoth(a: *Note, b: *Desk, leaf: *const Leaf, isA: bool)
    where a keeps leaf
    where b.last keeps leaf
{
    let goal = isA ? a : b.last
    if goal
    {
        goal.leaf = leaf
    }
}

func inferred(a: *Note, b: *Note, leaf: *const Leaf, isA: bool)
{
    let goal = isA ? a : b
    goal.leaf = leaf
}

func readsB()->u64
{
    var a, b: Note
    if true
    {
        var leaf: Leaf
        inferred(ref a, ref b, ref leaf, false)
        a.leaf = null
    }

    let leaf = b.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

// The same choice, for an object that the function made.
internal func madeForTwoSaysFirst(a: *Desk, b: *Desk, leaf: *const Leaf, isA: bool)
    where a.last keeps leaf
{
    let desk = isA ? a : b
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

internal func madeForTwoSaysSecond(a: *Desk, b: *Desk, leaf: *const Leaf, isA: bool)
    where b.last keeps leaf
{
    let desk = isA ? a : b
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// The note after the parameter, or the parameter itself: only the first one is said.
internal func theNextOfOne(note: *Note, other: *Note, isNext: bool)
    where note.next keeps other
{
    let goal = isNext ? note.next : note
    if goal
    {
        goal.next = other     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// Two types that lead to each other.
struct Left
{
    #[Swag.View]
    right: maybe *Right
}

struct Right
{
    #[Swag.View]
    left: maybe *Left
    #[Swag.View]
    leaf: maybe *const Leaf
}

internal func inACircle(left: *Left, leaf: *const Leaf, isFar: bool)
    where left.right.left.right keeps leaf
{
    let right = left.right
    let far   = right ? right.left : null
    let goal  = isFar ? far : left
    let last  = goal ? goal.right : null
    if last
    {
        last.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The same with another parameter that is perhaps the same object.
internal func inACircleOfTwo(other: *Left, left: *Left, leaf: *const Leaf, isFar: bool, isOther: bool)
    where left.right.left.right keeps leaf
    where other.right keeps leaf
{
    let right = left.right
    let far   = right ? right.left : null
    let goal  = isFar ? far : isOther ? other : left
    let last  = goal ? goal.right : null
    if last
    {
        last.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// What a call gave can be any of the notes.
internal func oneOf(desk: *Desk, isLast: bool)->maybe *Note
    where result from desk => isLast ? desk.last : desk.first

internal func inOneOf(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let note = oneOf(desk, false)
    if note
    {
        note.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Private: the note goes behind the notes of a list, which could have it too.
func behindTheListHere(desk: *Desk, note: *Note)
{
    if desk.notes.count != 0
    {
        desk.notes[0].next = note
    }
}

func readsBehindTheList()->u64
{
    var first: Note
    var desk:  Desk
    desk.notes.add(ref first)
    if true
    {
        var note: Note
        behindTheListHere(ref desk, ref note)
    }

    let next = first.next     // swc-expected-error {{strict_err_ended_view}}
    return next ? countOf(next) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// The field of the clause has the next note too.
struct Links
{
    #[Swag.View]
    next: maybe *Item
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Item
{
    #[Swag.View]
    links: Links
}

internal func inTheLinks(item: *Item, leaf: *const Leaf, isNext: bool)
    where item.links keeps leaf
{
    let goal = isNext ? item.links.next : item
    if goal
    {
        goal.links.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// What a call gave is behind the other field.
internal func firstOf(desk: *Desk)->maybe *Note
    where result from desk.first => desk.first

internal func inTheFirst(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let note = firstOf(desk)
    if note
    {
        note.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func inACircleOfTwoBack(left: *Left, other: *Left, leaf: *const Leaf, isFar: bool, isOther: bool)
    where other.right.left.right keeps leaf
    where left.right keeps leaf
{
    let right = other.right
    let far   = right ? right.left : null
    let goal  = isFar ? far : isOther ? other : left
    let last  = goal ? goal.right : null
    if last
    {
        last.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The note itself is not behind the next one.
internal func saidOneStepTooFar(desk: *Desk, leaf: *const Leaf)
    where desk.last.next keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// Private: something of the same pack goes in the place, and in the object that the place showed before. The callers need both. The functions are
// refused too, because the checker has one region for the two notes that the place shows one after the other.
struct Pack
{
    leaf: Leaf
    note: Note
}

internal func leafOf(pack: *const Pack)->*const Leaf
    where result from pack => ref pack.leaf

internal func noteOf(pack: *Pack)->*Note
    where result from pack => ref pack.note

func unpackFarFirst(desk: *Desk, pack: *Pack)
{
    let old = desk.last
    if old
    {
        old.leaf = leafOf(pack)     // swc-expected-error {{strict_err_escaping_view}}
    }

    desk.last = noteOf(pack)
}

func unpackNearFirst(desk: *Desk, pack: *Pack)
{
    let old = desk.last
    desk.last = noteOf(pack)
    if old
    {
        old.leaf = leafOf(pack)     // swc-expected-error {{strict_err_escaping_view}}
    }
}

func readsNear()->u64
{
    var desk: Desk
    if true
    {
        var pack: Pack
        unpackFarFirst(ref desk, ref pack)
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? countOf(last) : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readsNearToo()->u64
{
    var desk: Desk
    if true
    {
        var pack: Pack
        unpackNearFirst(ref desk, ref pack)
    }

    let last = desk.last     // swc-expected-error {{strict_err_ended_view}}
    return last ? countOf(last) : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readsAFar()->u64
{
    var note: Note
    var desk: Desk
    desk.last = ref note
    if true
    {
        var pack: Pack
        unpackNearFirst(ref desk, ref pack)
    }

    return countOf(ref note)     // swc-expected-error {{strict_err_ended_view}}
}

func readsAFarToo()->u64
{
    var note: Note
    var desk: Desk
    desk.last = ref note
    if true
    {
        var pack: Pack
        unpackFarFirst(ref desk, ref pack)
    }

    return countOf(ref note)     // swc-expected-error {{strict_err_ended_view}}
}
