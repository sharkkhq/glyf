// user/glyf/core/check_all.asm — Dual-Arch Contract & --no-simd Proof Gate for GLYF Core Library
import "std/hash/crc32c.asm" as crc32c
import "std/compress/deflate.asm" as deflate
import "user/glyf/core/format.asm" as fmt
import "user/glyf/core/cff.asm" as cff
import "user/glyf/core/sfnt.asm" as sfnt
import "user/glyf/core/convert.asm" as convert

org 0x100000
emit crc32c.text
emit deflate.text
emit fmt.text
emit cff.text
emit sfnt.text
emit convert.text

align 8
emit crc32c.rodata
emit deflate.rodata
emit convert.rodata
