// user/glyf/tests/glyf_host_test.asm — Native Linux x86_64 Host Test Suite (`build/glyf_host_test`)
// Build: .kyogre-pinned/kyogre build --target sysv_x64 -I . -o build/glyf_host_test user/glyf/tests/glyf_host_test.asm

org 0x400000

import "std/abi/elf64.asm" as elf
import "std/hash/crc32c.asm" as crc32c
import "std/compress/deflate.asm" as deflate
import "user/glyf/core/format.asm" as fmt
import "user/glyf/core/cff.asm" as cff
import "user/glyf/core/sfnt.asm" as sfnt
import "user/glyf/core/convert.asm" as conv
import "user/glyf/cli/host_io.asm" as io
import "user/glyf/tests/test_core.asm" as tests

IN_CAP      = 16 * 1024 * 1024
OUT_CAP     = 16 * 1024 * 1024
OUT2_CAP    = 16 * 1024 * 1024
SCRATCH_CAP = 16 * 1024 * 1024
POOL_CAP    = 16 * 1024 * 1024

ehdr:
    emit elf.elf64_wx_header(entry=_start, base=ehdr, rx_size=text_end - ehdr, rw_off=text_end - ehdr, rw_vaddr=text_end, rw_filesz=0, rw_memsz=mem_end - text_end)

_start:
    and rsp, -16
    lea rdi, [rip + test_bufs]
    lea rax, [rip + in_buf]
    mov qword [rdi + tests.TestBuffers.in_buf], rax
    mov qword [rdi + tests.TestBuffers.in_cap], IN_CAP
    lea rax, [rip + out_buf]
    mov qword [rdi + tests.TestBuffers.out_buf], rax
    mov qword [rdi + tests.TestBuffers.out_cap], OUT_CAP
    lea rax, [rip + out2_buf]
    mov qword [rdi + tests.TestBuffers.out2_buf], rax
    mov qword [rdi + tests.TestBuffers.out2_cap], OUT2_CAP
    lea rax, [rip + scratch_buf]
    mov qword [rdi + tests.TestBuffers.scratch_buf], rax
    mov qword [rdi + tests.TestBuffers.scratch_cap], SCRATCH_CAP
    lea rax, [rip + pool_buf]
    mov qword [rdi + tests.TestBuffers.pool_buf], rax
    mov qword [rdi + tests.TestBuffers.pool_cap], POOL_CAP

    call tests.run_all_tests
    mov rdi, rax
    call io.exit_process

// ============================================================================
// Emitted Freestanding Code & Read-Only Data
// ============================================================================

emit crc32c.text
emit deflate.text
emit fmt.text
emit cff.text
emit sfnt.text
emit conv.text
emit io.text
emit tests.text

align 8
emit crc32c.rodata
emit deflate.rodata
emit conv.rodata
emit tests.rodata

align 4096
text_end:

// ============================================================================
// BSS (RW, nobits)
// ============================================================================

test_bufs   = text_end
in_buf      = test_bufs + 4096
out_buf     = in_buf + IN_CAP
out2_buf    = out_buf + OUT_CAP
scratch_buf = out2_buf + OUT2_CAP
pool_buf    = scratch_buf + SCRATCH_CAP
mem_end     = pool_buf + POOL_CAP
