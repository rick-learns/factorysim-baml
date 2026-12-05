const MASK_128: bigint = (1n << 128) - 1n;
const MASK_64: bigint = (1n << 64) - 1n;
const MASK_32: bigint = 0xFFFF_FFFFn;
const FNV_OFFSET_64: bigint = 0xcbf2_9ce4_8422_2325n;
const FNV_PRIME_64: bigint = 0x0100_0000_01b3n;
const INV_2_POW_53: float = 1.0 / 9007199254740992.0;

// 0x2360_ED05_1FC6_5DA4_4385_DF64_9FCC_F645 split into four 26-bit limbs + 24-bit top limb.
const M0 = 63764037;
const M1 = 24631591;
const M2 = 31081528;
const M3 = 1343257;
const M4 = 2318573;

// M^2 mod 2^128 split into four 26-bit limbs + 24-bit top limb (for skipping two draws).
const M2_0 = 14724761;
const M2_1 = 62290632;
const M2_2 = 54773033;
const M2_3 = 24083877;
const M2_4 = 1555683;

const LIMB26_MASK = 67108863;
const LIMB24_MASK = 16777215;

/// Bit-exact port of Rust `rand_pcg::Pcg64Mcg` (`Mcg128Xsl64`) using five
/// little-endian 26-bit `int` limbs (with 24-bit top limb) so hot-loop draws
/// stay strictly inside 63-bit signed `int` without `bigint` heap allocations.
class Pcg64Mcg {
    l0: int,
    l1: int,
    l2: int,
    l3: int,
    l4: int,
    upper: int,
    lower: int,

    function from_station(seed: int, id: string) -> Pcg64Mcg {
        let h = FNV_OFFSET_64;
        let bytes = id.to_utf8();
        let i = 0;
        let n = bytes.length();
        while (i < n) {
            let b = 0n + bytes[i];
            h = ((h ^ b) * FNV_PRIME_64) & MASK_64;
            i += 1;
        }
        let seed_u32 = (0n + seed) & MASK_32;
        let init = ((seed_u32 << 64) | h | 1n) & MASK_128;
        Pcg64Mcg {
            l0: ((init >> 0) & 67108863n).to_int() catch (e) {
                baml.errors.InvalidArgument => 0,
            },
            l1: ((init >> 26) & 67108863n).to_int() catch (e) {
                baml.errors.InvalidArgument => 0,
            },
            l2: ((init >> 52) & 67108863n).to_int() catch (e) {
                baml.errors.InvalidArgument => 0,
            },
            l3: ((init >> 78) & 67108863n).to_int() catch (e) {
                baml.errors.InvalidArgument => 0,
            },
            l4: ((init >> 104) & 16777215n).to_int() catch (e) {
                baml.errors.InvalidArgument => 0,
            },
            upper: 0,
            lower: 0,
        }
    }

    /// Advance the 128-bit MCG state by 1 or 2 steps without computing XSL-RR output.
    function skip(self, twice: bool) -> void {
        let s0 = self.l0;
        let s1 = self.l1;
        let s2 = self.l2;
        let s3 = self.l3;
        let s4 = self.l4;
        let c0 = if (twice) { M2_0 } else { M0 };
        let c1 = if (twice) { M2_1 } else { M1 };
        let c2 = if (twice) { M2_2 } else { M2 };
        let c3 = if (twice) { M2_3 } else { M3 };
        let c4 = if (twice) { M2_4 } else { M4 };
        let t0 = s0 * c0;
        let t1 = (t0 >> 26) + s0 * c1 + s1 * c0;
        let t2 = (t1 >> 26) + s0 * c2 + s1 * c1 + s2 * c0;
        let t3 = (t2 >> 26) + s0 * c3 + s1 * c2 + s2 * c1 + s3 * c0;
        let t4 = (t3 >> 26) + s0 * c4 + s1 * c3 + s2 * c2 + s3 * c1 + s4 * c0;
        self.l0 = t0 & LIMB26_MASK;
        self.l1 = t1 & LIMB26_MASK;
        self.l2 = t2 & LIMB26_MASK;
        self.l3 = t3 & LIMB26_MASK;
        self.l4 = t4 & LIMB24_MASK;
    }

    function advance_output(self) -> void {
        let s0 = self.l0;
        let s1 = self.l1;
        let s2 = self.l2;
        let s3 = self.l3;
        let s4 = self.l4;
        let t0 = s0 * M0;
        let t1 = (t0 >> 26) + s0 * M1 + s1 * M0;
        let t2 = (t1 >> 26) + s0 * M2 + s1 * M1 + s2 * M0;
        let t3 = (t2 >> 26) + s0 * M3 + s1 * M2 + s2 * M1 + s3 * M0;
        let t4 = (t3 >> 26) + s0 * M4 + s1 * M3 + s2 * M2 + s3 * M1 + s4 * M0;
        let a0 = t0 & LIMB26_MASK;
        let a1 = t1 & LIMB26_MASK;
        let a2 = t2 & LIMB26_MASK;
        let a3 = t3 & LIMB26_MASK;
        let a4 = t4 & LIMB24_MASK;
        self.l0 = a0;
        self.l1 = a1;
        self.l2 = a2;
        self.l3 = a3;
        self.l4 = a4;

        let lo = (a0 | ((a1 & 63) << 26)) ^ ((a2 >> 12) | ((a3 & 262143) << 14));
        let hi = ((a1 >> 6) | ((a2 & 4095) << 20)) ^ ((a3 >> 18) | (a4 << 8));
        let rot = a4 >> 18;
        if (rot >= 32) {
            let tmp = lo;
            lo = hi;
            hi = tmp;
        }
        let r = rot & 31;
        let mask = (1 << r) - 1;
        let shift = 32 - r;
        self.upper = (hi >> r) | ((lo & mask) << shift);
        self.lower = (lo >> r) | ((hi & mask) << shift);
    }

    function next_u64(self) -> bigint {
        self.advance_output();
        ((0n + self.upper) << 32) | (0n + self.lower)
    }

    /// Unit-interval sample with 53 bits of precision, matching Rust engine.
    function uniform(self) -> float {
        self.advance_output();
        (((self.upper << 21) | (self.lower >> 11)) + 0.0) * INV_2_POW_53
    }
}
