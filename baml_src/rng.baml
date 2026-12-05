const PCG_MULTIPLIER: bigint = 0x2360_ED05_1FC6_5DA4_4385_DF64_9FCC_F645n;
const MASK_128: bigint = (1n << 128) - 1n;
const MASK_64: bigint = (1n << 64) - 1n;
const MASK_32: bigint = 0xFFFF_FFFFn;
const FNV_OFFSET_64: bigint = 0xcbf2_9ce4_8422_2325n;
const FNV_PRIME_64: bigint = 0x0100_0000_01b3n;
const INV_2_POW_53: float = 1.0 / 9007199254740992.0;

/// Bit-exact port of Rust `rand_pcg::Pcg64Mcg` (`Mcg128Xsl64`).
class Pcg64Mcg {
    state: bigint,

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
        let init_state = ((seed_u32 << 64) | h | 1n) & MASK_128;
        Pcg64Mcg { state: init_state }
    }

    function next_u64(self) -> bigint {
        self.state = (self.state * PCG_MULTIPLIER) & MASK_128;
        let s = self.state;
        let rot = (s >> 122).to_int() catch (e) {
            baml.errors.InvalidArgument => 0,
        };
        let xsl = ((s >> 64) ^ (s & MASK_64)) & MASK_64;
        if (rot == 0) {
            xsl
        } else {
            ((xsl >> rot) | ((xsl << (64 - rot)) & MASK_64)) & MASK_64
        }
    }

    /// Unit-interval sample with 53 bits of precision, matching Rust engine.
    function uniform(self) -> float {
        let bits53 = (self.next_u64() >> 11).to_int() catch (e) {
            baml.errors.InvalidArgument => 0,
        };
        (bits53 + 0.0) * INV_2_POW_53
    }
}
