// The other half of 'run_shared_variable_first.swg'.

#global internal

// Read by the first half, so that neither half is checked without the other.
const FirstDigit = 1

#run
{
    g_SharedByTwoFiles = g_SharedByTwoFiles * 10 + 2
}
