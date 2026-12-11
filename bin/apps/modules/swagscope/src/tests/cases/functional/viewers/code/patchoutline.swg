#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Viewers.Code

// File and hunk offsets point into the original patch even when its line endings are CRLF.
#test
{
    var source = String.from("diff --git a/a.txt b/a.txt\r\n--- a/a.txt\r\n+++ b/a.txt\r\n@@ -1 +1 @@\r\n--- removed text\r\n+++ added text\r\n")
    source += "diff --git a/old.txt b/new.txt\r\nsimilarity index 100%\r\nrename from old.txt\r\nrename to new.txt\r\n"
    source += "diff --git a/deleted.txt b/deleted.txt\r\n--- a/deleted.txt\r\n+++ /dev/null\r\n@@ -5 +0,0 @@ removed lines\r\n-last\r\n"
    let headings = expect patchOutlineHeadings(source)
    Swag.require(headings.count == 5)
    Swag.require(headings[0].title == "a.txt" and headings[0].sourceOffset == 0)
    Swag.require(headings[1].title == "@@ -1 +1 @@" and headings[1].level == 2)
    Swag.require(headings[1].sourceOffset == Utf8.indexOf(source, "@@ -1"))
    Swag.require(headings[2].title == "new.txt" and headings[2].level == 1)
    Swag.require(headings[3].title == "deleted.txt" and headings[3].level == 1)
    Swag.require(headings[4].sourceOffset == Utf8.indexOf(source, "@@ -5"))
}

// Independent traditional unified sections preserve paths with spaces and ignore invalid ranges.
#test
{
    var source = String.from("--- old one.txt\t2000-01-01\n+++ new one.txt\t2000-01-02\n@@ -x +1 @@\n@@ -1,0 +1 @@\n+entry\n")
    source += "--- old two.txt\n+++ new two.txt\n@@ -1 +1,0 @@ section\n-entry\n"
    let headings = expect patchOutlineHeadings(source)
    Swag.require(headings.count == 4 and
                 headings[0].title == "new one.txt" and
                 headings[2].title == "new two.txt")
    Swag.require(headings[2].sourceOffset == Utf8.indexOf(source, "--- old two.txt"))
    Swag.require(headings[3].title == "@@ -1 +1,0 @@ section" and headings[3].level == 2)
}
