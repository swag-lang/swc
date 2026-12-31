#global #[Swag.StrictSafety]
#global private

// Loops whose iterations can run on several threads.

// Runs every index once, whatever the bounds, and sees what the captures name.
#test
{
    let source =
        #raw """
            func fill(count: u64)->u64
            {
            var values: [40] u64
            let factor = 3_u64
            parallel for |ref values, factor| index in count
            {
               if index == 2 { continue }
               for inner in 10 { if inner == 1 { break }
                   values[index] += index * factor }
            }
            var sum = 0_u64
            for value in values { sum += value }
            return sum
            }
            #main
            {
            Swag.print(fill(0), " ", fill(1), " ", fill(5), " ", fill(40), "\n")
            var hits: [12] u8
            var started = 0_u64
            parallel for |ref hits| i in 2 until 5 { hits[i] += 1 }
            parallel for |ref hits| i in 7 to 8 { hits[i] += 2 }
            parallel for |ref hits| i in 6 until 6 { hits[i] += 4 }
            parallel for |ref started| 8 { discard Swag.atomicAdd(ref started, 1) }
            parallel for || _ in 3 { }
            for hit in hits { Swag.print(hit) }
            Swag.print(" ", started, "\n")
            var table: [4, 4] u64
            parallel for |ref table| row in 4
            {
               let base = row * 10
               parallel for |ref table, row, base| column in 4 { table[row, column] = base + column }
            }
            Swag.print(table[3, 2], " ", table[0, 3], "\n")
            }
            """
    expectOutput(source, "0 0 24 2334\n001110022000 8\n32 3\n")
}

// A failure stops the loop, and goes where the statement says.
#test
{
    let source =
        #raw """
            struct Wrong { index: u64 }
            func run(values: [..] u64, last: u64) fail
            {
            try parallel for |values, last| index in 8
            {
               if index == last { fail Wrong{index} }
               values[index] = index + 1
            }
            Swag.print("done ")
            }
            #main
            {
            var values: [8] u64
            catch run(values, 5) as e { Swag.print((assume cast(Wrong, e)).index, " ") }
            Swag.print(values[5], values[4], "\n")
            catch run(values, 9) { Swag.print("no") }
            expect parallel for |ref values| index in 8 { values[index] = index }
            Swag.print(values[7], "\n")
            }
            """
    expectOutput(source, "5 05\ndone 7\n")
}

#test
{
    let source =
        """
            func f()->u64
            {
                parallel for || index in 10
                {
                    if index == 5 { break }
                    if index == 6 { return 0 }
                }
                parallel for || index in 1.5 { discard index }
                return 1
            }
            #main { }
            """
    let expected =
        """
            5:25 sema_err_break_leaves_parallel_for: 'break' cannot leave a 'parallel for' body; [help] a partition that stops early skips indices the loop runs exactly once, so record each partition's result separately or synchronize shared writes, then select the result after the loop
            6:25 sema_err_return_leaves_parallel_for: 'return' cannot leave a 'parallel for' body; [help] a 'return' here would end one partition and leave the others running, so collect per-index results or synchronize shared writes, then return after the loop
            8:30 sema_err_cannot_cast: cannot cast from 'float' to 'u64'
            8:30 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}
