// user/glyf/cli/host_io.asm — Minimal Cross-Platform Host Syscall I/O Adapter for glyf-tool & tests
// Zero libc, 0 bytes emitted on import, contract-proven on sysv_x64, aapcs64 & darwin_a64.

if_abi darwin_a64
    import "std/abi/darwin.asm" as dsys
    HOST_AT_FDCWD   = dsys.AT_FDCWD
    HOST_O_RDONLY   = dsys.O_RDONLY
    HOST_O_WRCREAT  = dsys.O_WRCREAT
    HOST_EINTR      = dsys.EINTR
    HOST_EIO        = 5
else
    import "std/abi/linux.asm" as sys
    HOST_AT_FDCWD   = sys.AT_FDCWD
    HOST_O_RDONLY   = sys.O_RDONLY
    HOST_O_WRCREAT  = sys.O_WRCREAT
    HOST_EINTR      = sys.EINTR
    HOST_EIO        = sys.EIO
end

// hydro: function write_fd(fd: u64, ptr: *const u8, len: u64): i64
contract write_fd
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, abi.syscall_clobbers, flags
    stack_max 64
    stack_net 0
end

// hydro: function read_entire_file(path: *const u8, dst: *u8, cap: u64): i64
contract read_entire_file
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, abi.syscall_clobbers, flags
    stack_max 96
    stack_net 0
end

// hydro: function write_entire_file(path: *const u8, src: *const u8, len: u64): i64
contract write_entire_file
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, abi.syscall_clobbers, flags
    stack_max 128
    stack_net 0
end

// hydro: function clock_monotonic_ns(): u64
contract clock_monotonic_ns
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, abi.syscall_clobbers, flags
    stack_max 64
    stack_net 0
end

contract exit_process
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, abi.syscall_clobbers, flags
    stack_max 0
    noreturn
end

region text, align=16

    align 4
    write_fd:
        do
            let fd @ abi.s0, cur @ abi.s1, rem @ abi.s2, tot @ abi.s3
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
            let r0 @ abi.ret0, t0 @ abi.t0

            frame save abi.s0, abi.s1, abi.s2, abi.s3, align 16
                fd := a0
                cur := a1
                rem := a2
                tot := a2
                while rem ~= 0 do
                    a0 := fd
                    a1 := cur
                    a2 := rem
                    if_abi darwin_a64
                        mov x16, dsys.SYS_WRITE
                        svc 0x80
                        b.cc .wr_ok
                        neg x0, x0
                    .wr_ok:
                    elseif_arch aarch64
                        mov x8, sys.SYS_WRITE
                        svc 0
                    elseif_arch x86
                        mov eax, sys.SYS_WRITE
                        syscall
                    end
                    if r0 >s 0 then
                        cur += r0
                        rem -= r0
                    elseif r0 == 0 then
                        r0 = -HOST_EIO
                        goto .done
                    else
                        t0 = -HOST_EINTR
                        if r0 ~= t0 then
                            goto .done
                        end
                    end
                end
                r0 := tot
            .done:
            end
            ret
        end

    align 4
    read_entire_file:
        do
            let fd @ abi.s0, dst @ abi.s1, cap @ abi.s2, total @ abi.s3
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
            let r0 @ abi.ret0, t0 @ abi.t0

            frame save abi.s0, abi.s1, abi.s2, abi.s3, locals(probe: u8), align 16
                dst := a1
                cap := a2
                a1 := a0
                a0 = HOST_AT_FDCWD
                a2 = HOST_O_RDONLY
                a3 = 0
                if_abi darwin_a64
                    mov x16, dsys.SYS_OPENAT
                    svc 0x80
                    b.cc .open_ok
                    neg x0, x0
                .open_ok:
                elseif_arch aarch64
                    mov x8, sys.SYS_OPENAT
                    svc 0
                elseif_arch x86
                    mov r10, @a3
                    mov eax, sys.SYS_OPENAT
                    syscall
                end
                if r0 <s 0 then
                    r0 = -1
                    goto .done
                end
                fd := r0
                total = 0

                while total <u cap do
                    a0 := fd
                    a1 := dst
                    a1 += total
                    a2 := cap
                    a2 -= total
                    if_abi darwin_a64
                        mov x16, dsys.SYS_READ
                        svc 0x80
                        b.cc .rd_ok
                        neg x0, x0
                    .rd_ok:
                    elseif_arch aarch64
                        mov x8, sys.SYS_READ
                        svc 0
                    elseif_arch x86
                        mov eax, sys.SYS_READ
                        syscall
                    end
                    if r0 <s 0 then
                        t0 = -HOST_EINTR
                        if r0 ~= t0 then
                            goto .close_err
                        end
                    elseif r0 == 0 then
                        goto .close_ok
                    else
                        total += r0
                    end
                end

                // Buffer is full (total == cap): probe 1 extra byte to detect truncation
            .probe:
                a0 := fd
                addr_stack @a1, frame.probe
                a2 = 1
                if_abi darwin_a64
                    mov x16, dsys.SYS_READ
                    svc 0x80
                    b.cc .probe_ok
                    neg x0, x0
                .probe_ok:
                elseif_arch aarch64
                    mov x8, sys.SYS_READ
                    svc 0
                elseif_arch x86
                    mov eax, sys.SYS_READ
                    syscall
                end
                if r0 == 0 then
                    goto .close_ok
                elseif r0 >s 0 then
                    goto .close_err
                else
                    t0 = -HOST_EINTR
                    if r0 == t0 then
                        goto .probe
                    end
                    goto .close_err
                end

            .close_err:
                a0 := fd
                if_abi darwin_a64
                    mov x16, dsys.SYS_CLOSE
                    svc 0x80
                elseif_arch aarch64
                    mov x8, sys.SYS_CLOSE
                    svc 0
                elseif_arch x86
                    mov eax, sys.SYS_CLOSE
                    syscall
                end
                r0 = -1
                goto .done

            .close_ok:
                a0 := fd
                if_abi darwin_a64
                    mov x16, dsys.SYS_CLOSE
                    svc 0x80
                elseif_arch aarch64
                    mov x8, sys.SYS_CLOSE
                    svc 0
                elseif_arch x86
                    mov eax, sys.SYS_CLOSE
                    syscall
                end
                r0 := total
            .done:
            end
            ret
        end

    align 4
    write_entire_file:
        do
            let fd @ abi.s0, src @ abi.s1, slen @ abi.s2
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
            let r0 @ abi.ret0

            frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
                src := a1
                slen := a2
                a1 := a0
                a0 = HOST_AT_FDCWD
                a2 = HOST_O_WRCREAT
                a3 = 0x1A4 // 0644
                if_abi darwin_a64
                    mov x16, dsys.SYS_OPENAT
                    svc 0x80
                    b.cc .open_ok
                    neg x0, x0
                .open_ok:
                elseif_arch aarch64
                    mov x8, sys.SYS_OPENAT
                    svc 0
                elseif_arch x86
                    mov r10, @a3
                    mov eax, sys.SYS_OPENAT
                    syscall
                end
                if r0 <s 0 then
                    r0 = -1
                    goto .done
                end
                fd := r0

                a0 := fd
                a1 := src
                a2 := slen
                invoke write_fd
                src := r0

                a0 := fd
                if_abi darwin_a64
                    mov x16, dsys.SYS_CLOSE
                    svc 0x80
                elseif_arch aarch64
                    mov x8, sys.SYS_CLOSE
                    svc 0
                elseif_arch x86
                    mov eax, sys.SYS_CLOSE
                    syscall
                end
                if src <s 0 then
                    r0 = -1
                else
                    r0 = 0
                end
            .done:
            end
            ret
        end

    align 4
    clock_monotonic_ns:
    if_abi darwin_a64
        mrs x0, cntvct_el0
        mrs x1, cntfrq_el0
        cbz x1, .clk_zero
        udiv x2, x0, x1
        msub x3, x2, x1, x0
        movz x4, 0xca00
        movk x4, 0x3b9a, lsl 16
        mul x0, x2, x4
        mul x3, x3, x4
        udiv x3, x3, x1
        add x0, x0, x3
        ret
    .clk_zero:
        mov x0, 0
        ret
    else
        do
            let a0 @ abi.arg0, a1 @ abi.arg1
            let r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1

            frame locals(ts_sec: u64, ts_nsec: u64), align 16
                a0 = sys.CLOCK_MONOTONIC
                addr_stack @a1, frame.ts_sec
                sys_trap sys.SYS_CLOCK_GETTIME
                if r0 <s 0 then
                    r0 = 0
                else
                    t0 = mem64[stack + frame.ts_sec]
                    movi @t1, 1000000000
                    t0 *= t1
                    t1 = mem64[stack + frame.ts_nsec]
                    t0 += t1
                    r0 := t0
                end
            end
            ret
        end
    end

    align 4
    exit_process:
    if_abi darwin_a64
        mov x16, dsys.SYS_EXIT
        svc 0x80
    else
        do
            sys_trap sys.SYS_EXIT_GROUP
        end
    end
end
