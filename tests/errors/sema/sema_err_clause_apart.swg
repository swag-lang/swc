// `apart from` says that the end of a place reaches nothing that other parameters show.

struct Page
{
    items: maybe [..] u8
    count: u64
}

func good(page, other: *Page, bytes: [..] const u8)
    where ends page.items
    where page.items apart from other, bytes
{
    discard page
    discard other
    discard bytes
}

func inside(page, other: *Page)
    where ends page
    where page.items apart from other
{
    discard page
    discard other
}

func notEnded(page, other: *Page)
    where ends page.items
    where page.count apart from other     // swc-expected-error {{sema_err_clause_apart}}
{
    discard page
    discard other
}

func itself(page, other: *Page)
    where ends page.items
    where page.items apart from other, page     // swc-expected-error {{sema_err_clause_apart}}
{
    discard page
    discard other
}

func aField(page, other: *Page)
    where ends page.items
    where page.items apart from other.items     // swc-expected-error {{sema_err_clause_apart}}
{
    discard page
    discard other
}

func unknown(page: *Page)
    where ends page.items
    where page.items apart from others     // swc-expected-error {{sema_err_unknown_symbol}}
{
    discard page
}

#main
{
}
