#global #[Swag.StrictSafety]
#global public
using Core

// A call through an interface follows the clauses of the interface, so that the method that implements it says no more than these.
struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Page
{
    #[Swag.View]
    shown: maybe *const Leaf
    own:   Leaf
}

interface IMaker
{
    mtd pick(a, b: *const Leaf)->*const Leaf
        where result from a

    mtd none(a: *const Leaf)->*Page
        where result from nothing

    mtd keeps(a, b: *const Leaf)->*Page
        where result keeps a

    mtd plain(a: *const Leaf, page: *const Page)->*const Leaf
    mtd own(a: *const Leaf)->*const Leaf
}

struct Maker
{
    count: u64
    leaf:  Leaf
}

impl IMaker for Maker
{
    mtd impl pick(a, b: *const Leaf)->*const Leaf     // swc-expected-error {{strict_err_missing_clause}}
        where result from b
    {
        discard a
        return b
    }

    mtd impl none(a: *const Leaf)->*Page     // swc-expected-error {{strict_err_missing_clause}}
        where result keeps a
    {
        let page = Memory.new!{Page}()
        page.shown = a
        return page
    }

    mtd impl keeps(a, b: *const Leaf)->*Page     // swc-expected-error {{strict_err_missing_clause}}
        where result keeps b
    {
        discard a
        let page = Memory.new!{Page}()
        page.shown = b
        return page
    }

    mtd impl plain(a: *const Leaf, page: *const Page)->*const Leaf     // swc-expected-error {{strict_err_missing_clause}}
        where result from page
    {
        discard a
        return ref page.own
    }

    mtd impl own(a: *const Leaf)->*const Leaf
        where result from me
    {
        discard a
        return ref .leaf
    }
}

struct Book
{
    #[Swag.Owns]
    books: Array!{*Leaf}
    #[Swag.View]
    shown: maybe *const Leaf
    count: u64
}

impl Book
{
    mtd opDrop()
        where ends .books
        where drops Leaf
    {
        while .books.count
        {
            Memory.delete(.books.popBack())
        }
    }
}

interface IEnd
{
    mtd finish(book: *Book)
        where ends book.books

    mtd both(book, other: *Book)
        where ends book.books

    mtd put(book: *Book, a, b: *const Leaf)
        where book.shown keeps a
}

struct Ender
{
    count: u64
}

impl IEnd for Ender
{
    mtd impl finish(book: *Book)     // swc-expected-error {{strict_err_missing_clause}}
        where ends book.books
        where drops Leaf
    {
        while book.books.count
        {
            Memory.delete(book.books.popBack())
        }
    }

    mtd impl both(book, other: *Book)     // swc-expected-error {{strict_err_missing_clause}}
        where ends book.books
        where ends other.books
    {
        book.books.clear()
        other.books.clear()
    }

    mtd impl put(book: *Book, a, b: *const Leaf)     // swc-expected-error {{strict_err_missing_clause}}
        where book.shown keeps b
    {
        book.count = a.count
        book.shown = b
    }
}
