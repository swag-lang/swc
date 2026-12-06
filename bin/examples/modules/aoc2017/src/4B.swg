/*
--- Part Two ---
For added security, yet another system policy has been put in place. Now, a valid passphrase must contain no two words that are anagrams of each other - that is, a passphrase is invalid if any word's letters can be rearranged to form any other word in the passphrase.

For example:

abcde fghij is a valid passphrase.
abcde xyz ecdab is not valid - the letters from the third word can be rearranged to form the first word.
a ab abc abd abf abj is a valid passphrase, because all letters need to be used when forming another word.
iiii oiii ooii oooi oooo is valid.
oiii ioii iioi iiio is not valid - any of these words can be rearranged to form any other word.
Under this new system policy, how many passphrases are valid?
*/

using Core

func day4B()
{
    let dataPath = Path.combine(Path.directoryName(#file), "4.txt")
    let lines    = expect File.readAllLines(dataPath)

    var total = 0
    for l in lines
    {
        let s = Tokenize.split(deref l, " ")

        // The set owns its keys: 'str' is rebuilt on every word and released with the
        // iteration, so a set of views would be left pointing at freed buffers.
        var set: HashSet!{String}

        for w in s
        {
            var str: String = w
            Slice.sort(str.toSlice())
            set.add(str)
        }

        if set.count == s.count
        {
            total += 1
        }
    }

    Swag.assert(total == 186)
}
