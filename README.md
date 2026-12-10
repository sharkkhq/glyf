# glyf

**GLYF** — Clean, portable font container & freestanding dual-arch Kyogre/Hydro font conversion toolchain (`TTF` / `OTF` / `WOFF` → `.glyf`).

Part of the **Ruby OS / Emerald Desktop** ecosystem (`https://github.com/sharkkhq/ruby`).

## Philosophy

GLYF is for fonts what VEX is for vector graphics:
- Native little-endian, 4/8-byte aligned structs with compile-time `assert` proofs.
- Zero OpenType/TrueType historical gremlins (no hinting bytecode VM, no big-endian table maze, no embedded display LUTs).
- Full Unicode (`U+0000..U+10FFFF`) via O(1) ASCII + sorted run table.
- Authoritative flat quadratic Bézier outlines at all sizes, with optional kerning and optional MTSDF acceleration.
- CRC32C-verified, strictly bounds-checked against untrusted font files.

## Mounting in Ruby

Mounted as a git submodule (`sharkkhq/glyf`) at `user/glyf` inside `sharkkhq/ruby`.

## License

MIT
