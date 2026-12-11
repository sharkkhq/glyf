// user/glyf/tests/glyf_host_test.asm — Native Host Test Suite (`build/glyf_host_test`)
// Supports Linux (ELF64 on sysv_x64 / aapcs64) and macOS Apple Silicon (Mach-O on darwin_a64).
// Build: ../sapphire/sapphire build --target <sysv_x64|aapcs64|darwin_a64> -I . -o build/glyf_host_test user/glyf/tests/glyf_host_test.asm

if_abi darwin_a64
    org 0x100000000
    import "std/macho64_exe.asm" as mo_exe
    import "std/abi/darwin.asm" as dsys
else
    org 0x400000
    import "std/abi/elf64.asm" as elf
end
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
ARENA_HDR   = 0x4000
ARENA_SIZE  = ARENA_HDR + IN_CAP + OUT_CAP + OUT2_CAP + SCRATCH_CAP + POOL_CAP
assert ARENA_SIZE <= 0xffffffff

if_abi darwin_a64
ehdr:
    emit mo_exe.hdr_minimal(entry=_start, base=ehdr, text_end=file_end, file_end=file_end, uuid0=0x66796c67, uuid1=0x74736574, uuid2=0x7261645f, uuid3=0x34366177)
else
ehdr:
    emit elf.elf64_wx_header(entry=_start, base=ehdr, rx_size=text_end - ehdr, rw_off=text_end - ehdr, rw_vaddr=text_end, rw_filesz=0, rw_memsz=mem_end - text_end)
end

align 4
_start:
if_abi darwin_a64
    mov x0, 0
    movz x1, ARENA_SIZE & 0xffff
    movk x1, (ARENA_SIZE >> 16) & 0xffff, lsl 16
    mov x2, dsys.PROT_READ | dsys.PROT_WRITE
    mov x3, dsys.MAP_PRIV_ANON
    mov x4, -1
    mov x5, 0
    mov x16, dsys.SYS_MMAP
    svc 0x80
    b.cs .oom

    // Populate TestBuffers at base of zeroed mmap (x0)
    add x3, x0, ARENA_HDR
    str x3, [x0, tests.TestBuffers.in_buf]
    mov x4, IN_CAP
    str x4, [x0, tests.TestBuffers.in_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.out_buf]
    mov x4, OUT_CAP
    str x4, [x0, tests.TestBuffers.out_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.out2_buf]
    mov x4, OUT2_CAP
    str x4, [x0, tests.TestBuffers.out2_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.scratch_buf]
    mov x4, SCRATCH_CAP
    str x4, [x0, tests.TestBuffers.scratch_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.pool_buf]
    mov x4, POOL_CAP
    str x4, [x0, tests.TestBuffers.pool_cap]

    bl tests.run_all_tests
    b io.exit_process
.oom:
    mov x0, 1
    b io.exit_process
elseif_arch aarch64
    movz x0, test_bufs & 0xffff
    movk x0, (test_bufs >> 16) & 0xffff, lsl 16
    add x3, x0, 4096
    str x3, [x0, tests.TestBuffers.in_buf]
    mov x4, IN_CAP
    str x4, [x0, tests.TestBuffers.in_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.out_buf]
    mov x4, OUT_CAP
    str x4, [x0, tests.TestBuffers.out_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.out2_buf]
    mov x4, OUT2_CAP
    str x4, [x0, tests.TestBuffers.out2_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.scratch_buf]
    mov x4, SCRATCH_CAP
    str x4, [x0, tests.TestBuffers.scratch_cap]
    add x3, x3, x4
    str x3, [x0, tests.TestBuffers.pool_buf]
    mov x4, POOL_CAP
    str x4, [x0, tests.TestBuffers.pool_cap]

    bl tests.run_all_tests
    b io.exit_process
else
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
end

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

if_abi darwin_a64
    align 0x4000
file_end:
else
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
end
