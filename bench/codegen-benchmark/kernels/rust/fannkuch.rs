const N: usize = 10;
fn main() {
    let mut perm1 = [0i32; N];
    let mut count = [0i32; N];
    let mut perm = [0i32; N];
    let (mut most, mut r, mut sum, mut index) = (0i32, N, 0i64, 0i64);
    for i in 0..N { perm1[i] = i as i32; }
    loop {
        while r != 1 { count[r - 1] = r as i32; r -= 1; }
        for i in 0..N { perm[i] = perm1[i]; }
        let mut flips = 0i32;
        let mut k = perm[0] as usize;
        while k != 0 {
            let (mut i, mut j) = (0usize, k);
            while i < j { perm.swap(i, j); i += 1; j -= 1; }
            flips += 1;
            k = perm[0] as usize;
        }
        most = most.max(flips);
        sum += (if index % 2 == 0 { flips } else { -flips }) as i64;
        loop {
            if r == N { println!("{} {}", sum, most); return; }
            let first = perm1[0];
            for i in 0..r { perm1[i] = perm1[i + 1]; }
            perm1[r] = first;
            count[r] -= 1;
            if count[r] > 0 { break; }
            r += 1;
        }
        index += 1;
    }
}
