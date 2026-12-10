// user/glyf/cli/glyf_host.asm — Standalone Linux x86_64 Host CLI Executable (`build/glyf-tool`)
// Build: .kyogre-pinned/kyogre build --target sysv_x64 -I . -o build/glyf-tool user/glyf/cli/glyf_host.asm

org 0x400000

import "std/abi/elf64.asm" as elf
import "std/hash/crc32c.asm" as crc32c
import "std/compress/deflate.asm" as deflate
import "user/glyf/core/format.asm" as fmt
import "user/glyf/core/cff.asm" as cff
import "user/glyf/core/sfnt.asm" as sfnt
import "user/glyf/core/convert.asm" as conv
import "user/glyf/cli/host_io.asm" as io
import "user/glyf/cli/cli_core.asm" as cli

IN_CAP      = 64 * 1024 * 1024
OUT_CAP     = 64 * 1024 * 1024
SCRATCH_CAP = 16 * 1024 * 1024
POOL_CAP    = 64 * 1024 * 1024

ehdr:
    emit elf.elf64_wx_header(entry=_start, base=ehdr, rx_size=text_end - ehdr, rw_off=text_end - ehdr, rw_vaddr=text_end, rw_filesz=0, rw_memsz=mem_end - text_end)

_start:
    // Linux x86_64 initial stack: [rsp] = argc, [rsp+8] = argv[0], rsp is 16-byte aligned
    mov rdi, qword [rsp]
    lea rsi, [rsp + 8]
    and rsp, -16

    lea rdx, [rip + cli_bufs]
    lea rax, [rip + in_buf]
    mov qword [rdx + cli.CliBuffers.in_buf], rax
    mov qword [rdx + cli.CliBuffers.in_cap], IN_CAP
    lea rax, [rip + out_buf]
    mov qword [rdx + cli.CliBuffers.out_buf], rax
    mov qword [rdx + cli.CliBuffers.out_cap], OUT_CAP
    lea rax, [rip + scratch_buf]
    mov qword [rdx + cli.CliBuffers.scratch_buf], rax
    mov qword [rdx + cli.CliBuffers.scratch_cap], SCRATCH_CAP
    lea rax, [rip + pool_buf]
    mov qword [rdx + cli.CliBuffers.pool_buf], rax
    mov qword [rdx + cli.CliBuffers.pool_cap], POOL_CAP

    call cli.run_cli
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
emit cli.text

align 8
emit crc32c.rodata
emit deflate.rodata
emit conv.rodata
emit cli.rodata

align 4096
text_end:

// ============================================================================
// BSS (RW, nobits — demand-paged lazily by Linux)
// ============================================================================

cli_bufs    = text_end
in_buf      = cli_bufs + 4096
out_buf     = in_buf + IN_CAP
scratch_buf = out_buf + OUT_CAP
pool_buf    = scratch_buf + SCRATCH_CAP
mem_end     = pool_buf + POOL_CAP
