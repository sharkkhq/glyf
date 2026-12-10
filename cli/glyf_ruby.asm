// user/glyf/cli/glyf_ruby.asm — Native Dual-Arch Ruby OS GLYF v2 Converter & Confined RPC Worker
// Artifact: /System/Commands/glyf.exe (100% PIC, Dual-Arch sysv_x64 + aapcs64, --no-simd, --emit gex, Strict W^X)
//
// Reuses user/glyf/core/{format,cff,sfnt,convert}.asm directly with zero duplication.
//
// Execution Modes (selected automatically by inspecting Slot 3 via SYS_HANDLE_INSPECT):
//   Mode A — Confined RPC Worker (Slot 3 == OBJ_CHANNEL_END):
//     Receives one GlyfRequest + up to 4 RO VmObj handles via SYS_CHAN_RECV + Port wait (0% idle CPU),
//     dispatches OP_CONVERT / OP_VERIFY / OP_MERGE, trims & seals produced GLYF v2 packs read-only
//     (VMO_SEAL_FLAG_READ_ONLY), attenuates handle rights, sends GlyfReply back on Slot 3, cleans up, exits 0.
//   Mode B — Interactive Shell Self-Check (Slot 3 != OBJ_CHANNEL_END, e.g. `run /System/Commands/glyf.exe`):
//     Prints architecture, GLYF v2 spec version, supported import formats, and Slot 3..7 confinement self-audit,
//     then exits 0.

import "l0/types.asm" as typ
import "l0/mm_types.asm" as mm
import "l0/sys_types.asm" as st
import "l0/ipc_types.asm" as ipc
import "l0/syscalls.asm" as sc
import "l0/errors.asm" as err
import "std/hash/crc32c.asm" as crc32c
import "std/compress/deflate.asm" as deflate
import "user/lib/system_calls.asm" as usys
import "user/lib/console_messages.asm" as pcon
import "user/glyf/core/format.asm" as fmt
import "user/glyf/core/cff.asm" as cff
import "user/glyf/core/sfnt.asm" as sfnt
import "user/glyf/core/convert.asm" as conv
import "user/glyf/core/ipc_proto.asm" as proto

if_arch x86
    bits 64
end

export _start

// ---- Worker Buffer Sizing & Console Constants ----
SCRATCH_MIN_BYTES       = 4194304           // 4 MiB minimum convert scratch
SCRATCH_MAX_BYTES       = 8388608           // 8 MiB maximum convert scratch
WORK_OUT_FALLBACK_BYTES = 2097152           // 2 MiB fallback output arena under tight Job quota
WORK_OUT_BASE_BYTES     = 4194304           // 4 MiB default output arena
WORK_OUT_MAX_BYTES      = 8388608           // 8 MiB maximum convert output arena
WORK_OUT_EXTRA_BYTES    = 1048576           // 1 MiB headroom over 2x input size

CON_WRITE_CHUNK_MAX     = 4096
CON_WRITE_MAX_RETRY     = 1024
CON_CSTR_MAX_LEN        = 4095

// ============================================================================
// Machine-Checked Contracts (Dual-Arch sysv_x64 + aapcs64, --no-simd)
// ============================================================================

contract align_up_page
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.arg0, abi.ret0, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract close_handle_if_valid
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 32
    stack_net 0
end

contract unmap_and_close_vmo
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 96
    stack_net 0
end

contract alloc_rw_vmo
    inputs    abi.arg0
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 96
    stack_net 0
end

contract wait_channel_signal
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract recv_request
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 288
    stack_net 0
end

contract send_reply
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract send_error_reply
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract publish_output_vmo
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract handle_convert
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 768
    stack_net 0
end

contract handle_verify
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract handle_merge
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 768
    stack_net 0
end

contract handle_convert_system
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 1024
    stack_net 0
end

contract run_worker
    inputs    none
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 1280
    stack_net 0
end

contract write_console_all
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract write_console_cstr
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 96
    stack_net 0
end

contract inspect_slot_char
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 32
    stack_net 0
end

contract run_self_check
    inputs    none
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 224
    stack_net 0
end

// ============================================================================
// Read-Only Data (Strict W^X: SEG_RO)
// ============================================================================

region rodata, alloc, align=8
    if_arch x86
        msg_banner: byte "[glyf.exe] Ruby GLYF v2 font converter (arch=x86_64, PIC, W^X, zero-SIMD)\n", 0
    elseif_arch aarch64
        msg_banner: byte "[glyf.exe] Ruby GLYF v2 font converter (arch=aarch64, PIC, W^X, zero-SIMD)\n", 0
    end
    msg_formats:    byte "[glyf.exe] formats: TTF/glyf+GPOS, OTF/CFF, WOFF1 -> GLYF v2 (CRC32C)\n", 0
    msg_mode:       byte "[glyf.exe] mode: interactive self-check (Slot 3 ChannelEnd enables confined RPC worker)\n", 0
    msg_audit:      byte "[glyf.exe] confinement s3=? s4=? s5=? s6=? s7=?\n", 0

    align 8
    emit crc32c.rodata
    emit deflate.rodata
    emit conv.rodata
end

// ============================================================================
// Executable Text (Strict W^X: SEG_RX)
// ============================================================================

region text, exec, align=16

    // align_up_page(arg0=bytes) -> ret0=page_aligned_bytes (minimum 4096; 0 on overflow)
    align 4
    align_up_page:
        do
            let n @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1
            if n == 0 then
                r0 = typ.PAGE_SIZE
                ret
            end
            movi @t0, typ.PAGE_MASK
            if n >u t0 then
                r0 = 0
                ret
            end
            r0 := n
            r0 += 4095
            r0 &= t0
            ret
        end

    // close_handle_if_valid(arg0=handle)
    align 4
    close_handle_if_valid:
        do
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            if a0 == 0 then
                ret
            end
            frame save abi.lr, align 16
                a1 := a0
                a0 = sc.SYS_HANDLE_CLOSE
                a2 = 0
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
            end
            ret
        end

    // unmap_and_close_vmo(arg0=vmo_h, arg1=mapped_va, arg2=mapped_len)
    align 4
    unmap_and_close_vmo:
        do
            let vh @ abi.s0, va @ abi.s1, mlen @ abi.s2
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
                vh := a0
                va := a1
                mlen := a2
                if va ~= 0 then
                    if mlen ~= 0 then
                        a0 = sc.SYS_VM_UNMAP
                        movi @a1, pcon.H_SLOT_SELF_SPACE
                        a2 := va
                        a3 := mlen
                        a4 = 0
                        a5 = 0
                        invoke usys.u_syscall5
                    end
                end
                if vh ~= 0 then
                    a0 := vh
                    invoke close_handle_if_valid
                end
            end
            ret
        end

    // alloc_rw_vmo(arg0=aligned_bytes) -> (ret0=va, ret1=vmo_h) or (0, 0) on error
    align 4
    alloc_rw_vmo:
        do
            let sz @ abi.s0, vh @ abi.s1
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1
            frame save abi.lr, abi.s0, abi.s1, align 16
                sz := a0
                vh = 0
                if sz == 0 then
                    r0 = 0
                    r1 = 0
                    goto .done
                end
                a0 = sc.SYS_VMOBJ_CREATE
                movi @a1, pcon.H_SLOT_SELF_JOB
                a2 := sz
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                if r1 ~= err.OK then
                    r0 = 0
                    r1 = 0
                    goto .done
                end
                vh := r0

                movi @a0, pcon.H_SLOT_SELF_SPACE
                a1 = 0
                a2 := vh
                a3 = 0
                a4 := sz
                a5 = mm.VM_PROT_READ | mm.VM_PROT_WRITE
                invoke usys.u_sys_vm_map
                if r1 ~= err.OK then
                    a0 := vh
                    invoke close_handle_if_valid
                    r0 = 0
                    r1 = 0
                    goto .done
                end
                r1 := vh
            .done:
            end
            ret
        end

    // wait_channel_signal(arg0=channel_h, arg1=sig_mask) -> (ret0=err, ret1=ready_mask)
    // Uses a scoped 2-slot Port so kernel PortBindRec / cq_reserved credits are released immediately.
    align 4
    wait_channel_signal:
        do
            let ch_h @ abi.s0, sigs @ abi.s1, port_h @ abi.s2, res_err @ abi.s3, ready_mask @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ev: u8[ipc.PortEvent.SIZE]), align 16
                ch_h := a0
                sigs := a1
                port_h = 0
                ready_mask = 0

                a0 = sc.SYS_PORT_CREATE
                movi @a1, pcon.H_SLOT_SELF_JOB
                a2 = 2
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                if r1 ~= err.OK then
                    res_err := r1
                    goto .done
                end
                port_h := r0

                a0 = sc.SYS_PORT_BIND
                a1 := port_h
                a2 := ch_h
                a3 := sigs
                a4 = 1
                a5 = 0
                invoke usys.u_syscall5
                if r1 ~= err.OK then
                    res_err := r1
                    goto .close_port
                end

                a0 = sc.SYS_PORT_WAIT
                a1 := port_h
                addr_stack @a2, frame.ev
                a3 = 1
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                if r1 ~= err.OK then
                    res_err := r1
                    goto .close_port
                end

                addr_stack @t0, frame.ev
                ready_mask = mem64[t0 + ipc.PortEvent.result0]
                res_err = err.OK

            .close_port:
                if port_h ~= 0 then
                    a0 := port_h
                    invoke close_handle_if_valid
                end
            .done:
                r0 := res_err
                r1 := ready_mask
            end
            ret
        end

    // recv_request(arg0=channel_h, arg1=req_ptr, arg2=handles_ptr) -> (ret0=bytes|(hcnt<<32), ret1=err)
    // Blocks cleanly on Port (0% idle CPU) when channel queue is temporarily empty.
    align 4
    recv_request:
        do
            let ch_h @ abi.s0, req_p @ abi.s1, h_p @ abi.s2, ready_m @ abi.s3
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(desc: u8[ipc.ChanMsgDesc.SIZE]), align 16
                ch_h := a0
                req_p := a1
                h_p := a2

            .recv_try:
                addr_stack @t0, frame.desc
                mem64[t0 + ipc.ChanMsgDesc.bytes_ptr] = req_p
                t1 = proto.GlyfRequest.SIZE
                mem32[t0 + ipc.ChanMsgDesc.bytes_len] = t1:32
                mem64[t0 + ipc.ChanMsgDesc.handles_ptr] = h_p
                t1 = proto.MAX_MERGE_INPUTS
                mem32[t0 + ipc.ChanMsgDesc.handles_len] = t1:32
                t1 = 0
                mem32[t0 + ipc.ChanMsgDesc.flags] = t1:32
                mem32[t0 + ipc.ChanMsgDesc.pad] = t1:32

                a0 = sc.SYS_CHAN_RECV
                a1 := ch_h
                addr_stack @a2, frame.desc
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                movi @t0, err.ERR_AGAIN
                if r1 ~= t0 then
                    goto .done
                end

                a0 := ch_h
                a1 = ipc.SIG_READABLE | ipc.SIG_PEER_CLOSED
                invoke wait_channel_signal
                if r0 ~= err.OK then
                    r1 := r0
                    r0 = 0
                    goto .done
                end
                ready_m := r1

                // Always re-attempt recv before checking peer_closed so a message sent right before close is received.
                addr_stack @t0, frame.desc
                mem64[t0 + ipc.ChanMsgDesc.bytes_ptr] = req_p
                t1 = proto.GlyfRequest.SIZE
                mem32[t0 + ipc.ChanMsgDesc.bytes_len] = t1:32
                mem64[t0 + ipc.ChanMsgDesc.handles_ptr] = h_p
                t1 = proto.MAX_MERGE_INPUTS
                mem32[t0 + ipc.ChanMsgDesc.handles_len] = t1:32
                t1 = 0
                mem32[t0 + ipc.ChanMsgDesc.flags] = t1:32
                mem32[t0 + ipc.ChanMsgDesc.pad] = t1:32

                a0 = sc.SYS_CHAN_RECV
                a1 := ch_h
                addr_stack @a2, frame.desc
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                movi @t0, err.ERR_AGAIN
                if r1 == t0 then
                    t0 := ready_m
                    t0 &= ipc.SIG_PEER_CLOSED
                    if t0 ~= 0 then
                        r0 = 0
                        movi @r1, err.ERR_PEER_CLOSED
                        goto .done
                    end
                    goto .recv_try
                end
            .done:
            end
            ret
        end

    // send_reply(arg0=channel_h, arg1=reply_ptr, arg2=optional_vmo_h) -> ret0=err
    // When optional_vmo_h != 0 (already permanently sealed VMO_F_SEALED_RO), duplicates and transfers
    // with READ|MAP|INSPECT|DUP|TRANSFER (stripping WRITE|EXEC|CONTROL) so callers can share/chain it.
    align 4
    send_reply:
        do
            let ch_h @ abi.s0, rep_p @ abi.s1, vmo_h @ abi.s2, dup_h @ abi.s3, send_err @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(desc: u8[ipc.ChanMsgDesc.SIZE], grant: u8[st.HandleGrant.SIZE]), align 16
                ch_h := a0
                rep_p := a1
                vmo_h := a2
                dup_h = 0

                if vmo_h ~= 0 then
                    a0 = sc.SYS_HANDLE_DUP
                    a1 := vmo_h
                    movi @a2, typ.RIGHT_READ | typ.RIGHT_MAP | typ.RIGHT_INSPECT | typ.RIGHT_DUP | typ.RIGHT_TRANSFER
                    a3 = 0
                    a4 = 0
                    a5 = 0
                    invoke usys.u_syscall5
                    if r1 ~= err.OK then
                        r0 := r1
                        goto .done
                    end
                    dup_h := r0
                end

            .send_try:
                addr_stack @t0, frame.desc
                mem64[t0 + ipc.ChanMsgDesc.bytes_ptr] = rep_p
                t1 = proto.GlyfReply.SIZE
                mem32[t0 + ipc.ChanMsgDesc.bytes_len] = t1:32
                if dup_h ~= 0 then
                    addr_stack @a0, frame.grant
                    mem64[a0 + st.HandleGrant.src_handle] = dup_h
                    t1 = 0
                    mem32[a0 + st.HandleGrant.dst_slot] = t1:32
                    movi @t1, typ.RIGHT_READ | typ.RIGHT_MAP | typ.RIGHT_INSPECT | typ.RIGHT_DUP | typ.RIGHT_TRANSFER
                    mem32[a0 + st.HandleGrant.rights_mask] = t1:32
                    t1 = st.GRANT_MOVE
                    mem32[a0 + st.HandleGrant.flags] = t1:32
                    t1 = 0
                    mem32[a0 + st.HandleGrant.pad] = t1:32
                    mem64[t0 + ipc.ChanMsgDesc.handles_ptr] = a0
                    t1 = 1
                    mem32[t0 + ipc.ChanMsgDesc.handles_len] = t1:32
                else
                    t1 = 0
                    mem64[t0 + ipc.ChanMsgDesc.handles_ptr] = t1
                    mem32[t0 + ipc.ChanMsgDesc.handles_len] = t1:32
                end
                t1 = 0
                mem32[t0 + ipc.ChanMsgDesc.flags] = t1:32
                mem32[t0 + ipc.ChanMsgDesc.pad] = t1:32

                a0 = sc.SYS_CHAN_SEND
                a1 := ch_h
                addr_stack @a2, frame.desc
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                movi @t0, err.ERR_AGAIN
                if r1 == t0 then
                    a0 := ch_h
                    a1 = ipc.SIG_WRITABLE | ipc.SIG_PEER_CLOSED
                    invoke wait_channel_signal
                    if r0 ~= err.OK then
                        send_err := r0
                        goto .fail_close_dup
                    end
                    t0 := r1
                    t0 &= ipc.SIG_PEER_CLOSED
                    if t0 ~= 0 then
                        movi @send_err, err.ERR_PEER_CLOSED
                        goto .fail_close_dup
                    end
                    goto .send_try
                end
                if r1 ~= err.OK then
                    send_err := r1
                    goto .fail_close_dup
                end
                // Ownership of dup_h moved atomically into the kernel channel queue!
                r0 = err.OK
                goto .done

            .fail_close_dup:
                if dup_h ~= 0 then
                    a0 := dup_h
                    invoke close_handle_if_valid
                end
                r0 := send_err
            .done:
            end
            ret
        end

    // send_error_reply(arg0=channel_h, arg1=status_u32)
    align 4
    send_error_reply:
        do
            let ch_h @ abi.s0, st_code @ abi.s1
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
            let t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, locals(rep: u8[proto.GlyfReply.SIZE]), align 16
                ch_h := a0
                st_code := a1
                addr_stack @a0, frame.rep
                a1 = proto.GlyfReply.SIZE
                invoke conv.zero_bytes

                addr_stack @t0, frame.rep
                movi @t1, proto.GLYF_MAGIC
                mem32[t0 + proto.GlyfReply.magic] = t1:32
                mem32[t0 + proto.GlyfReply.status] = st_code:32

                a0 := ch_h
                a1 := t0
                a2 = 0
                invoke send_reply
            end
            ret
        end

    // publish_output_vmo(arg0=channel_h, arg1=work_vmo, arg2=work_va, arg3=work_sz, arg4=out_bytes)
    // Takes ownership of (work_vmo, work_va, work_sz), trims into exact page-sized VmObj when smaller,
    // unmaps all RW mappings, seals immutable RO (VMO_SEAL_FLAG_READ_ONLY), and sends GlyfReply + RO VmObj.
    align 4
    publish_output_vmo:
        do
            let ch_h @ abi.s0, work_vmo @ abi.s1, work_va @ abi.s2, work_sz @ abi.s3, out_bytes @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rep: u8[proto.GlyfReply.SIZE], final_vmo: u64, final_va: u64, exact_sz: u64, face_cnt: u64, pack_crc: u64), align 16
                ch_h := a0
                work_vmo := a1
                work_va := a2
                work_sz := a3
                out_bytes := a4
                t0 = 0
                mem64[stack + frame.final_vmo] = t0
                mem64[stack + frame.final_va] = t0
                mem64[stack + frame.exact_sz] = t0

                // Validate produced pack size bounds before reading FileHeader
                if out_bytes <u fmt.FILE_HEADER_SIZE then
                    a0 := work_vmo
                    a1 := work_va
                    a2 := work_sz
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = fmt.ERR_BAD_PACK
                    invoke send_error_reply
                    goto .done
                end
                if out_bytes >u work_sz then
                    a0 := work_vmo
                    a1 := work_va
                    a2 := work_sz
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = fmt.ERR_BAD_PACK
                    invoke send_error_reply
                    goto .done
                end

                // Extract verified face_count and crc32c from produced GLYF FileHeader
                t0 = mem16[work_va + fmt.FileHeader.face_count]
                mem64[stack + frame.face_cnt] = t0
                t1:32 = mem32[work_va + fmt.FileHeader.crc32c]
                mem64[stack + frame.pack_crc] = t1

                a0 := out_bytes
                invoke align_up_page
                if r0 == 0 then
                    a0 := work_vmo
                    a1 := work_va
                    a2 := work_sz
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = fmt.ERR_BAD_PACK
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.exact_sz] = r0

                if r0 == work_sz then
                    // Work buffer is already exact page-aligned size: unmap RW & seal directly!
                    a0 = sc.SYS_VM_UNMAP
                    movi @a1, pcon.H_SLOT_SELF_SPACE
                    a2 := work_va
                    a3 := work_sz
                    a4 = 0
                    a5 = 0
                    invoke usys.u_syscall5
                    work_va = 0
                    mem64[stack + frame.final_vmo] = work_vmo
                    work_vmo = 0
                else
                    // Allocate exact-sized trimmed VmObj, copy out_bytes, drop larger work_vmo immediately
                    a0 := r0
                    invoke alloc_rw_vmo
                    if r0 == 0 then
                        a0 := work_vmo
                        a1 := work_va
                        a2 := work_sz
                        invoke unmap_and_close_vmo
                        a0 := ch_h
                        a1 = fmt.ERR_BUFFER_TOO_SMALL
                        invoke send_error_reply
                        goto .done
                    end
                    mem64[stack + frame.final_va] = r0
                    mem64[stack + frame.final_vmo] = r1

                    a0 := r0
                    a1 := work_va
                    a2 := out_bytes
                    invoke conv.copy_bytes

                    // Release oversized work buffer before sealing & sending
                    a0 := work_vmo
                    a1 := work_va
                    a2 := work_sz
                    invoke unmap_and_close_vmo
                    work_vmo = 0
                    work_va = 0

                    // Unmap our RW mapping of final_vmo before sealing immutable RO
                    a0 = sc.SYS_VM_UNMAP
                    movi @a1, pcon.H_SLOT_SELF_SPACE
                    a2 = mem64[stack + frame.final_va]
                    a3 = mem64[stack + frame.exact_sz]
                    a4 = 0
                    a5 = 0
                    invoke usys.u_syscall5
                    t0 = 0
                    mem64[stack + frame.final_va] = t0
                end

                // Permanently seal output VmObj immutable read-only NX (VMO_F_SEALED_RO)
                a0 = sc.SYS_VMOBJ_SEAL_EXEC
                a1 = mem64[stack + frame.final_vmo]
                a2 = mm.VMO_SEAL_FLAG_READ_ONLY
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                if r1 ~= err.OK then
                    a0 = mem64[stack + frame.final_vmo]
                    invoke close_handle_if_valid
                    a0 := ch_h
                    a1 = fmt.ERR_BAD_PACK
                    invoke send_error_reply
                    goto .done
                end

                // Build GlyfReply and send with attenuated RO VmObj handle
                addr_stack @a0, frame.rep
                a1 = proto.GlyfReply.SIZE
                invoke conv.zero_bytes

                addr_stack @t0, frame.rep
                movi @t1, proto.GLYF_MAGIC
                mem32[t0 + proto.GlyfReply.magic] = t1:32
                t1 = fmt.OK
                mem32[t0 + proto.GlyfReply.status] = t1:32
                mem64[t0 + proto.GlyfReply.out_len] = out_bytes
                t1 = mem64[stack + frame.face_cnt]
                mem32[t0 + proto.GlyfReply.face_count] = t1:32
                t1 = mem64[stack + frame.pack_crc]
                mem32[t0 + proto.GlyfReply.crc32c] = t1:32

                a0 := ch_h
                a1 := t0
                a2 = mem64[stack + frame.final_vmo]
                invoke send_reply

                // Close our own handle reference to final_vmo (receiver owns the moved attenuated dup)
                a0 = mem64[stack + frame.final_vmo]
                invoke close_handle_if_valid
            .done:
            end
            ret
        end

    // handle_convert(arg0=channel_h, arg1=req_ptr, arg2=in_va, arg3=in_len)
    align 4
    handle_convert:
        do
            let ch_h @ abi.s0, req_p @ abi.s1, in_va @ abi.s2, in_len @ abi.s3, conv_st @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(params: u8[conv.ConvertParams.SIZE], scr_vmo: u64, scr_va: u64, scr_sz: u64, out_vmo: u64, out_va: u64, out_sz: u64), align 16
                ch_h := a0
                req_p := a1
                in_va := a2
                in_len := a3
                t0 = 0
                mem64[stack + frame.scr_vmo] = t0
                mem64[stack + frame.scr_va] = t0
                mem64[stack + frame.scr_sz] = t0
                mem64[stack + frame.out_vmo] = t0
                mem64[stack + frame.out_va] = t0
                mem64[stack + frame.out_sz] = t0

                // 1. Allocate scratch arena: clamp(align_up(in_len + 4 MiB), 4 MiB, 8 MiB) with 4 MiB fallback
                a0 := in_len
                movi @t0, SCRATCH_MIN_BYTES
                a0 += t0
                invoke align_up_page
                movi @t0, SCRATCH_MAX_BYTES
                if r0 >u t0 then
                    r0 := t0
                end
                movi @t0, SCRATCH_MIN_BYTES
                if r0 <u t0 then
                    r0 := t0
                end
                mem64[stack + frame.scr_sz] = r0
                a0 := r0
                invoke alloc_rw_vmo
                if r0 == 0 then
                    t0 = mem64[stack + frame.scr_sz]
                    movi @t1, SCRATCH_MIN_BYTES
                    if t0 >u t1 then
                        mem64[stack + frame.scr_sz] = t1
                        a0 := t1
                        invoke alloc_rw_vmo
                    end
                end
                if r0 == 0 then
                    a0 := ch_h
                    a1 = fmt.ERR_SCRATCH_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.scr_va] = r0
                mem64[stack + frame.scr_vmo] = r1

                // 2. Allocate work output arena: clamp(align_up(in_len*2 + 1 MiB), 4 MiB, 8 MiB) with 4 MiB / 2 MiB fallback
                a0 := in_len
                a0 <<= 1
                movi @t0, WORK_OUT_EXTRA_BYTES
                a0 += t0
                invoke align_up_page
                movi @t0, WORK_OUT_MAX_BYTES
                if r0 >u t0 then
                    r0 := t0
                end
                movi @t0, WORK_OUT_BASE_BYTES
                if r0 <u t0 then
                    r0 := t0
                end
                mem64[stack + frame.out_sz] = r0
                a0 := r0
                invoke alloc_rw_vmo
                if r0 == 0 then
                    t0 = mem64[stack + frame.out_sz]
                    movi @t1, WORK_OUT_BASE_BYTES
                    if t0 >u t1 then
                        mem64[stack + frame.out_sz] = t1
                        a0 := t1
                        invoke alloc_rw_vmo
                    end
                end
                if r0 == 0 then
                    movi @t1, WORK_OUT_FALLBACK_BYTES
                    mem64[stack + frame.out_sz] = t1
                    a0 := t1
                    invoke alloc_rw_vmo
                end
                if r0 == 0 then
                    a0 = mem64[stack + frame.scr_vmo]
                    a1 = mem64[stack + frame.scr_va]
                    a2 = mem64[stack + frame.scr_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = fmt.ERR_BUFFER_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.out_va] = r0
                mem64[stack + frame.out_vmo] = r1

                // 3. Populate ConvertParams and run core convert.convert_font
                addr_stack @a0, frame.params
                a1 = conv.ConvertParams.SIZE
                invoke conv.zero_bytes

                addr_stack @t0, frame.params
                mem64[t0 + conv.ConvertParams.src] = in_va
                mem64[t0 + conv.ConvertParams.src_len] = in_len
                t1 = mem64[stack + frame.out_va]
                mem64[t0 + conv.ConvertParams.dst] = t1
                t1 = mem64[stack + frame.out_sz]
                mem64[t0 + conv.ConvertParams.dst_cap] = t1
                t1 = mem64[stack + frame.scr_va]
                mem64[t0 + conv.ConvertParams.scratch] = t1
                t1 = mem64[stack + frame.scr_sz]
                mem64[t0 + conv.ConvertParams.scratch_cap] = t1

                // Copy ConvertOptions from GlyfRequest (family/style left 0 -> auto-extract from name table)
                t1 = mem16[req_p + proto.GlyfRequest.repertoire]
                mem32[t0 + conv.ConvertParams.options + conv.ConvertOptions.repertoire] = t1:32
                t1 = mem8[req_p + proto.GlyfRequest.role]
                mem8[t0 + conv.ConvertParams.options + conv.ConvertOptions.role] = t1
                t1 = mem8[req_p + proto.GlyfRequest.slant]
                mem8[t0 + conv.ConvertParams.options + conv.ConvertOptions.slant] = t1
                t1 = mem16[req_p + proto.GlyfRequest.weight]
                mem16[t0 + conv.ConvertParams.options + conv.ConvertOptions.weight] = t1

                a0 := t0
                invoke conv.convert_font
                conv_st := r0

                // 4. Immediately release scratch VmObj to reclaim Job memory quota before exact-sized trim!
                a0 = mem64[stack + frame.scr_vmo]
                a1 = mem64[stack + frame.scr_va]
                a2 = mem64[stack + frame.scr_sz]
                invoke unmap_and_close_vmo

                if conv_st ~= fmt.OK then
                    a0 = mem64[stack + frame.out_vmo]
                    a1 = mem64[stack + frame.out_va]
                    a2 = mem64[stack + frame.out_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 := conv_st
                    invoke send_error_reply
                    goto .done
                end

                // 5. Trim, seal RO, and send GlyfReply + attenuated RO out_vmo
                addr_stack @t0, frame.params
                a4 = mem64[t0 + conv.ConvertParams.out_bytes]
                a0 := ch_h
                a1 = mem64[stack + frame.out_vmo]
                a2 = mem64[stack + frame.out_va]
                a3 = mem64[stack + frame.out_sz]
                invoke publish_output_vmo
            .done:
            end
            ret
        end

    // handle_verify(arg0=channel_h, arg1=in_va, arg2=in_len)
    align 4
    handle_verify:
        do
            let ch_h @ abi.s0, in_va @ abi.s1, in_len @ abi.s2, pack_crc @ abi.s3, face_cnt @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
            let r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rep: u8[proto.GlyfReply.SIZE]), align 16
                ch_h := a0
                in_va := a1
                in_len := a2

                a0 := in_va
                a1 := in_len
                invoke fmt.verify_pack
                if r0 ~= fmt.OK then
                    a1 := r0
                    a0 := ch_h
                    invoke send_error_reply
                    goto .done
                end

                face_cnt = mem16[in_va + fmt.FileHeader.face_count]
                t0:32 = mem32[in_va + fmt.FileHeader.flags]
                t0 &= fmt.PACK_FLAG_HAS_CRC
                if t0 ~= 0 then
                    pack_crc:32 = mem32[in_va + fmt.FileHeader.crc32c]
                else
                    a0 := in_va
                    a1 := in_len
                    invoke fmt.compute_pack_crc32c
                    pack_crc := r0
                end

                addr_stack @a0, frame.rep
                a1 = proto.GlyfReply.SIZE
                invoke conv.zero_bytes

                addr_stack @t0, frame.rep
                movi @t1, proto.GLYF_MAGIC
                mem32[t0 + proto.GlyfReply.magic] = t1:32
                t1 = fmt.OK
                mem32[t0 + proto.GlyfReply.status] = t1:32
                mem32[t0 + proto.GlyfReply.face_count] = face_cnt:32
                mem32[t0 + proto.GlyfReply.crc32c] = pack_crc:32

                a0 := ch_h
                a1 := t0
                a2 = 0
                invoke send_reply
            .done:
            end
            ret
        end

    // handle_merge(arg0=channel_h, arg1=in_vas_ptr, arg2=in_lens_ptr, arg3=count)
    align 4
    handle_merge:
        do
            let ch_h @ abi.s0, vas_p @ abi.s1, lens_p @ abi.s2, cnt @ abi.s3, sum_len @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inputs: u8[proto.MAX_MERGE_INPUTS * conv.MergeInput.SIZE], mparams: u8[conv.MergeParams.SIZE], out_vmo: u64, out_va: u64, out_sz: u64), align 16
                ch_h := a0
                vas_p := a1
                lens_p := a2
                cnt := a3
                sum_len = 0

                // Build MergeInput[0..cnt-1] and compute exact upper-bound output capacity
                a0 = 0
                while a0 <u cnt do
                    t0 := a0
                    t0 <<= 3
                    a1 = mem64[vas_p + t0]
                    a2 = mem64[lens_p + t0]
                    sum_len += a2

                    t0 := a0
                    t0 <<= 4                        // MergeInput.SIZE == 16
                    addr_stack @t1, frame.inputs
                    t1 += t0
                    mem64[t1 + conv.MergeInput.data] = a1
                    mem64[t1 + conv.MergeInput.len] = a2
                    a0 += 1
                end

                a0 := sum_len
                movi @t0, typ.PAGE_SIZE
                a0 += t0
                invoke align_up_page
                if r0 == 0 then
                    a0 := ch_h
                    a1 = fmt.ERR_BUFFER_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.out_sz] = r0

                a0 := r0
                invoke alloc_rw_vmo
                if r0 == 0 then
                    a0 := ch_h
                    a1 = fmt.ERR_BUFFER_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.out_va] = r0
                mem64[stack + frame.out_vmo] = r1

                addr_stack @t0, frame.mparams
                addr_stack @t1, frame.inputs
                mem64[t0 + conv.MergeParams.inputs] = t1
                mem64[t0 + conv.MergeParams.input_count] = cnt
                mem64[t0 + conv.MergeParams.dst] = r0
                t1 = mem64[stack + frame.out_sz]
                mem64[t0 + conv.MergeParams.dst_cap] = t1
                t1 = 0
                mem64[t0 + conv.MergeParams.out_bytes] = t1

                a0 := t0
                invoke conv.merge_packs
                if r0 ~= fmt.OK then
                    sum_len := r0
                    a0 = mem64[stack + frame.out_vmo]
                    a1 = mem64[stack + frame.out_va]
                    a2 = mem64[stack + frame.out_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 := sum_len
                    invoke send_error_reply
                    goto .done
                end

                addr_stack @t0, frame.mparams
                a4 = mem64[t0 + conv.MergeParams.out_bytes]
                a0 := ch_h
                a1 = mem64[stack + frame.out_vmo]
                a2 = mem64[stack + frame.out_va]
                a3 = mem64[stack + frame.out_sz]
                invoke publish_output_vmo
            .done:
            end
            ret
        end

    // handle_convert_system(arg0=channel_h, arg1=req_ptr, arg2=in0_va, arg3=in0_len, arg4=in1_va, arg5=in1_len)
    // Input 0: raw .ttf/.otf/.woff OR already-compiled GLYF v2 pack.
    // Input 1: verified RO default 5-face system GLYF v2 pack.
    // Produces a canonical 5-face sealed RO GLYF v2 pack via conv.synthesize_system_pack.
    align 4
    handle_convert_system:
        do
            let ch_h @ abi.s0, req_p @ abi.s1, in0_va @ abi.s2, in0_len @ abi.s3, def_va @ abi.s4, def_len @ abi.s5
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(params: u8[conv.ConvertParams.SIZE], sparams: u8[conv.SystemPackParams.SIZE], scr_vmo: u64, scr_va: u64, scr_sz: u64, tmp_vmo: u64, tmp_va: u64, tmp_sz: u64, out_vmo: u64, out_va: u64, out_sz: u64, cust_va: u64, cust_len: u64, st_save: u64), align 16
                ch_h := a0
                req_p := a1
                in0_va := a2
                in0_len := a3
                def_va := a4
                def_len := a5
                t0 = 0
                mem64[stack + frame.scr_vmo] = t0
                mem64[stack + frame.scr_va] = t0
                mem64[stack + frame.scr_sz] = t0
                mem64[stack + frame.tmp_vmo] = t0
                mem64[stack + frame.tmp_va] = t0
                mem64[stack + frame.tmp_sz] = t0
                mem64[stack + frame.out_vmo] = t0
                mem64[stack + frame.out_va] = t0
                mem64[stack + frame.out_sz] = t0
                mem64[stack + frame.cust_va] = t0
                mem64[stack + frame.cust_len] = t0

                // 1. Check whether input 0 is already a GLYF v2 pack ("GLYF" LE at +0)
                if in0_len >=u fmt.FILE_HEADER_SIZE then
                    t0:32 = mem32[in0_va + 0]
                    movi @t1, proto.GLYF_MAGIC
                    if t0:32 == t1:32 then
                        a0 := in0_va
                        a1 := in0_len
                        invoke fmt.verify_pack
                        if r0 ~= fmt.OK then
                            a1 := r0
                            a0 := ch_h
                            invoke send_error_reply
                            goto .done
                        end
                        mem64[stack + frame.cust_va] = in0_va
                        mem64[stack + frame.cust_len] = in0_len
                        goto .do_synthesize
                    end
                end

                // 2. Otherwise convert raw TTF/OTF/WOFF1 -> temporary single-face GLYF v2 pack
                a0 := in0_len
                movi @t0, SCRATCH_MIN_BYTES
                a0 += t0
                invoke align_up_page
                movi @t0, SCRATCH_MAX_BYTES
                if r0 >u t0 then
                    r0 := t0
                end
                movi @t0, SCRATCH_MIN_BYTES
                if r0 <u t0 then
                    r0 := t0
                end
                mem64[stack + frame.scr_sz] = r0
                a0 := r0
                invoke alloc_rw_vmo
                if r0 == 0 then
                    t0 = mem64[stack + frame.scr_sz]
                    movi @t1, SCRATCH_MIN_BYTES
                    if t0 >u t1 then
                        mem64[stack + frame.scr_sz] = t1
                        a0 := t1
                        invoke alloc_rw_vmo
                    end
                end
                if r0 == 0 then
                    a0 := ch_h
                    a1 = fmt.ERR_SCRATCH_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.scr_va] = r0
                mem64[stack + frame.scr_vmo] = r1

                a0 := in0_len
                a0 <<= 1
                movi @t0, WORK_OUT_EXTRA_BYTES
                a0 += t0
                invoke align_up_page
                movi @t0, WORK_OUT_MAX_BYTES
                if r0 >u t0 then
                    r0 := t0
                end
                movi @t0, WORK_OUT_BASE_BYTES
                if r0 <u t0 then
                    r0 := t0
                end
                mem64[stack + frame.tmp_sz] = r0
                a0 := r0
                invoke alloc_rw_vmo
                if r0 == 0 then
                    t0 = mem64[stack + frame.tmp_sz]
                    movi @t1, WORK_OUT_BASE_BYTES
                    if t0 >u t1 then
                        mem64[stack + frame.tmp_sz] = t1
                        a0 := t1
                        invoke alloc_rw_vmo
                    end
                end
                if r0 == 0 then
                    movi @t1, WORK_OUT_FALLBACK_BYTES
                    mem64[stack + frame.tmp_sz] = t1
                    a0 := t1
                    invoke alloc_rw_vmo
                end
                if r0 == 0 then
                    a0 = mem64[stack + frame.scr_vmo]
                    a1 = mem64[stack + frame.scr_va]
                    a2 = mem64[stack + frame.scr_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = fmt.ERR_BUFFER_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.tmp_va] = r0
                mem64[stack + frame.tmp_vmo] = r1

                addr_stack @a0, frame.params
                a1 = conv.ConvertParams.SIZE
                invoke conv.zero_bytes

                addr_stack @t0, frame.params
                mem64[t0 + conv.ConvertParams.src] = in0_va
                mem64[t0 + conv.ConvertParams.src_len] = in0_len
                t1 = mem64[stack + frame.tmp_va]
                mem64[t0 + conv.ConvertParams.dst] = t1
                t1 = mem64[stack + frame.tmp_sz]
                mem64[t0 + conv.ConvertParams.dst_cap] = t1
                t1 = mem64[stack + frame.scr_va]
                mem64[t0 + conv.ConvertParams.scratch] = t1
                t1 = mem64[stack + frame.scr_sz]
                mem64[t0 + conv.ConvertParams.scratch_cap] = t1

                t1 = mem16[req_p + proto.GlyfRequest.repertoire]
                mem32[t0 + conv.ConvertParams.options + conv.ConvertOptions.repertoire] = t1:32
                t1 = mem8[req_p + proto.GlyfRequest.role]
                mem8[t0 + conv.ConvertParams.options + conv.ConvertOptions.role] = t1
                t1 = mem8[req_p + proto.GlyfRequest.slant]
                mem8[t0 + conv.ConvertParams.options + conv.ConvertOptions.slant] = t1
                t1 = mem16[req_p + proto.GlyfRequest.weight]
                mem16[t0 + conv.ConvertParams.options + conv.ConvertOptions.weight] = t1

                a0 := t0
                invoke conv.convert_font
                mem64[stack + frame.st_save] = r0

                // Immediately release scratch VmObj to reclaim Job quota before synthesis
                a0 = mem64[stack + frame.scr_vmo]
                a1 = mem64[stack + frame.scr_va]
                a2 = mem64[stack + frame.scr_sz]
                invoke unmap_and_close_vmo
                t0 = 0
                mem64[stack + frame.scr_vmo] = t0
                mem64[stack + frame.scr_va] = t0
                mem64[stack + frame.scr_sz] = t0

                t0 = mem64[stack + frame.st_save]
                if t0 ~= fmt.OK then
                    a0 = mem64[stack + frame.tmp_vmo]
                    a1 = mem64[stack + frame.tmp_va]
                    a2 = mem64[stack + frame.tmp_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = mem64[stack + frame.st_save]
                    invoke send_error_reply
                    goto .done
                end

                t0 = mem64[stack + frame.tmp_va]
                mem64[stack + frame.cust_va] = t0
                addr_stack @t1, frame.params
                t0 = mem64[t1 + conv.ConvertParams.out_bytes]
                mem64[stack + frame.cust_len] = t0

            .do_synthesize:
                // 3. Allocate synthesis output arena: min(align_up(cust_len*5 + def_len + 4 KiB), MAX_INPUT_BYTES)
                a0 = mem64[stack + frame.cust_len]
                t0 := a0
                a0 <<= 2
                a0 += t0                        // cust_len * 5
                a0 += def_len
                movi @t0, typ.PAGE_SIZE
                a0 += t0
                invoke align_up_page
                movi @t0, proto.MAX_INPUT_BYTES
                if r0 == 0 then
                    r0 := t0
                elseif r0 >u t0 then
                    r0 := t0
                end
                mem64[stack + frame.out_sz] = r0
                a0 := r0
                invoke alloc_rw_vmo
                if r0 == 0 then
                    movi @t1, WORK_OUT_MAX_BYTES
                    t0 = mem64[stack + frame.out_sz]
                    if t0 >u t1 then
                        mem64[stack + frame.out_sz] = t1
                        a0 := t1
                        invoke alloc_rw_vmo
                    end
                end
                if r0 == 0 then
                    movi @t1, WORK_OUT_BASE_BYTES
                    t0 = mem64[stack + frame.out_sz]
                    if t0 >u t1 then
                        mem64[stack + frame.out_sz] = t1
                        a0 := t1
                        invoke alloc_rw_vmo
                    end
                end
                if r0 == 0 then
                    movi @t1, WORK_OUT_FALLBACK_BYTES
                    mem64[stack + frame.out_sz] = t1
                    a0 := t1
                    invoke alloc_rw_vmo
                end
                if r0 == 0 then
                    a0 = mem64[stack + frame.tmp_vmo]
                    a1 = mem64[stack + frame.tmp_va]
                    a2 = mem64[stack + frame.tmp_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = fmt.ERR_BUFFER_TOO_SMALL
                    invoke send_error_reply
                    goto .done
                end
                mem64[stack + frame.out_va] = r0
                mem64[stack + frame.out_vmo] = r1

                // 4. Populate SystemPackParams & synthesize canonical 5-face pack
                addr_stack @a0, frame.sparams
                a1 = conv.SystemPackParams.SIZE
                invoke conv.zero_bytes

                addr_stack @t0, frame.sparams
                t1 = mem64[stack + frame.cust_va]
                mem64[t0 + conv.SystemPackParams.custom_data] = t1
                t1 = mem64[stack + frame.cust_len]
                mem64[t0 + conv.SystemPackParams.custom_len] = t1
                mem64[t0 + conv.SystemPackParams.default_data] = def_va
                mem64[t0 + conv.SystemPackParams.default_len] = def_len
                t1 = mem64[stack + frame.out_va]
                mem64[t0 + conv.SystemPackParams.dst] = t1
                t1 = mem64[stack + frame.out_sz]
                mem64[t0 + conv.SystemPackParams.dst_cap] = t1
                t1 = mem8[req_p + proto.GlyfRequest.role]
                mem8[t0 + conv.SystemPackParams.role_hint] = t1

                a0 := t0
                invoke conv.synthesize_system_pack
                mem64[stack + frame.st_save] = r0

                // 5. Release temporary converted GLYF buffer immediately before trimming/sealing
                a0 = mem64[stack + frame.tmp_vmo]
                a1 = mem64[stack + frame.tmp_va]
                a2 = mem64[stack + frame.tmp_sz]
                invoke unmap_and_close_vmo
                t0 = 0
                mem64[stack + frame.tmp_vmo] = t0
                mem64[stack + frame.tmp_va] = t0
                mem64[stack + frame.tmp_sz] = t0

                t0 = mem64[stack + frame.st_save]
                if t0 ~= fmt.OK then
                    a0 = mem64[stack + frame.out_vmo]
                    a1 = mem64[stack + frame.out_va]
                    a2 = mem64[stack + frame.out_sz]
                    invoke unmap_and_close_vmo
                    a0 := ch_h
                    a1 = mem64[stack + frame.st_save]
                    invoke send_error_reply
                    goto .done
                end

                // 6. Trim, seal RO, and send GlyfReply + attenuated RO out_vmo
                addr_stack @t0, frame.sparams
                a4 = mem64[t0 + conv.SystemPackParams.out_bytes]
                a0 := ch_h
                a1 = mem64[stack + frame.out_vmo]
                a2 = mem64[stack + frame.out_va]
                a3 = mem64[stack + frame.out_sz]
                invoke publish_output_vmo
            .done:
            end
            ret
        end

    // run_worker() — Mode A: Confined single-shot RPC worker on HANDLE_GLYF_CTL (Slot 3)
    align 4
    run_worker:
        do
            let ch_h @ abi.s0, rx_hcnt @ abi.s1, op @ abi.s2, idx @ abi.s3, err_code @ abi.s4
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(req: u8[proto.GlyfRequest.SIZE], rx_h: u64[proto.MAX_MERGE_INPUTS], in_va: u64[proto.MAX_MERGE_INPUTS], in_aln: u64[proto.MAX_MERGE_INPUTS], in_len: u64[proto.MAX_MERGE_INPUTS]), align 16
                movi @ch_h, proto.HANDLE_GLYF_CTL
                rx_hcnt = 0

                // Zero tracking arrays so cleanup path is always safe
                addr_stack @a0, frame.rx_h
                a1 = proto.MAX_MERGE_INPUTS * 8
                invoke conv.zero_bytes
                addr_stack @a0, frame.in_va
                a1 = proto.MAX_MERGE_INPUTS * 8
                invoke conv.zero_bytes
                addr_stack @a0, frame.in_aln
                a1 = proto.MAX_MERGE_INPUTS * 8
                invoke conv.zero_bytes
                addr_stack @a0, frame.in_len
                a1 = proto.MAX_MERGE_INPUTS * 8
                invoke conv.zero_bytes

                // 1. Receive one GlyfRequest + up to 4 VmObj handles
                a0 := ch_h
                addr_stack @a1, frame.req
                addr_stack @a2, frame.rx_h
                invoke recv_request
                if r1 ~= err.OK then
                    movi @t0, err.ERR_PEER_CLOSED
                    if r1 == t0 then
                        goto .cleanup
                    end
                    // Malformed or oversized message (e.g., ERR_RANGE): send structured error reply
                    a0 := ch_h
                    a1 = fmt.ERR_INVALID_ARG
                    invoke send_error_reply
                    goto .cleanup
                end

                // Unpack ret0 = rx_bytes | (rx_hcnt << 32)
                t0 := r0
                movi @t1, 0xffffffff
                t0 &= t1
                rx_hcnt := r0
                rx_hcnt >>= 32

                // 2. Validate request size, magic, flags, opcode, handle count, and field bounds
                if t0 ~= proto.GlyfRequest.SIZE then
                    err_code = fmt.ERR_INVALID_ARG
                    goto .reply_err
                end

                addr_stack @t0, frame.req
                t1:32 = mem32[t0 + proto.GlyfRequest.magic]
                movi @a0, proto.GLYF_MAGIC
                if t1 ~= a0 then
                    err_code = fmt.ERR_BAD_MAGIC
                    goto .reply_err
                end

                t1:32 = mem32[t0 + proto.GlyfRequest.flags]
                if t1 ~= 0 then
                    err_code = fmt.ERR_INVALID_ARG
                    goto .reply_err
                end

                op = mem16[t0 + proto.GlyfRequest.op]

                // Snapshot in_len0..3 into frame.in_len[0..3]
                addr_stack @t1, frame.in_len
                a0 = mem64[t0 + proto.GlyfRequest.in_len0]
                mem64[t1 + 0] = a0
                a0 = mem64[t0 + proto.GlyfRequest.in_len1]
                mem64[t1 + 8] = a0
                a0 = mem64[t0 + proto.GlyfRequest.in_len2]
                mem64[t1 + 16] = a0
                a0 = mem64[t0 + proto.GlyfRequest.in_len3]
                mem64[t1 + 24] = a0

                if op == proto.OP_CONVERT then
                    if rx_hcnt ~= 1 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    // Validate ConvertOptions fields
                    a0 = mem16[t0 + proto.GlyfRequest.repertoire]
                    if a0 >u conv.REP_SYSTEM_UI then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    a0 = mem8[t0 + proto.GlyfRequest.role]
                    if a0 ~= conv.ROLE_AUTO then
                        if a0 >u fmt.ROLE_MAX then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                    end
                    a0 = mem8[t0 + proto.GlyfRequest.slant]
                    if a0 ~= conv.SLANT_AUTO then
                        if a0 >u fmt.SLANT_MAX then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                    end
                    a0 = mem16[t0 + proto.GlyfRequest.weight]
                    if a0 ~= conv.WEIGHT_AUTO then
                        if a0 <u fmt.MIN_WEIGHT then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                        if a0 >u fmt.MAX_WEIGHT then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                    end
                elseif op == proto.OP_VERIFY then
                    if rx_hcnt ~= 1 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                elseif op == proto.OP_MERGE then
                    if rx_hcnt == 0 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    if rx_hcnt >u proto.MAX_MERGE_INPUTS then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                elseif op == proto.OP_CONVERT_SYSTEM then
                    if rx_hcnt ~= 2 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    a0 = mem16[t0 + proto.GlyfRequest.repertoire]
                    if a0 >u conv.REP_SYSTEM_UI then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    a0 = mem8[t0 + proto.GlyfRequest.role]
                    if a0 ~= conv.ROLE_AUTO then
                        if a0 >u fmt.ROLE_MAX then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                    end
                    a0 = mem8[t0 + proto.GlyfRequest.slant]
                    if a0 ~= conv.SLANT_AUTO then
                        if a0 >u fmt.SLANT_MAX then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                    end
                    a0 = mem16[t0 + proto.GlyfRequest.weight]
                    if a0 ~= conv.WEIGHT_AUTO then
                        if a0 <u fmt.MIN_WEIGHT then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                        if a0 >u fmt.MAX_WEIGHT then
                            err_code = fmt.ERR_INVALID_ARG
                            goto .reply_err
                        end
                    end
                else
                    err_code = fmt.ERR_INVALID_ARG
                    goto .reply_err
                end

                // Reject non-zero trailing in_len slots beyond attached handle count
                idx := rx_hcnt
                while idx <u proto.MAX_MERGE_INPUTS do
                    t0 := idx
                    t0 <<= 3
                    addr_stack @t1, frame.in_len
                    a0 = mem64[t1 + t0]
                    if a0 ~= 0 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    idx += 1
                end

                // 3. Validate each input length <= MAX_INPUT_BYTES & map input VmObj read-only
                //    (SYS_VM_MAP atomically enforces OBJ_VMOBJ, RIGHT_READ|RIGHT_MAP, and VMO size bounds)
                idx = 0
                while idx <u rx_hcnt do
                    t0 := idx
                    t0 <<= 3
                    addr_stack @t1, frame.in_len
                    a0 = mem64[t1 + t0]
                    if a0 == 0 then
                        err_code = fmt.ERR_TRUNCATED
                        goto .reply_err
                    end
                    movi @a1, proto.MAX_INPUT_BYTES
                    if a0 >u a1 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    if op == proto.OP_VERIFY then
                        if a0 <u fmt.FILE_HEADER_SIZE then
                            err_code = fmt.ERR_TRUNCATED
                            goto .reply_err
                        end
                    elseif op == proto.OP_MERGE then
                        if a0 <u fmt.FILE_HEADER_SIZE then
                            err_code = fmt.ERR_TRUNCATED
                            goto .reply_err
                        end
                    elseif op == proto.OP_CONVERT_SYSTEM then
                        if idx == 1 then
                            if a0 <u fmt.FILE_HEADER_SIZE then
                                err_code = fmt.ERR_TRUNCATED
                                goto .reply_err
                            end
                        end
                    end

                    // Compute page-aligned mapping length & map input VmObj read-only
                    invoke align_up_page
                    if r0 == 0 then
                        err_code = fmt.ERR_INVALID_ARG
                        goto .reply_err
                    end
                    t0 := idx
                    t0 <<= 3
                    addr_stack @t1, frame.in_aln
                    mem64[t1 + t0] = r0

                    addr_stack @t1, frame.rx_h
                    a2 = mem64[t1 + t0]
                    a4 := r0
                    movi @a0, pcon.H_SLOT_SELF_SPACE
                    a1 = 0
                    a3 = 0
                    a5 = mm.VM_PROT_READ
                    invoke usys.u_sys_vm_map
                    if r1 ~= err.OK then
                        movi @t0, err.ERR_RANGE
                        if r1 == t0 then
                            err_code = fmt.ERR_TRUNCATED
                        else
                            err_code = fmt.ERR_INVALID_ARG
                        end
                        goto .reply_err
                    end
                    t0 := idx
                    t0 <<= 3
                    addr_stack @t1, frame.in_va
                    mem64[t1 + t0] = r0

                    idx += 1
                end

                // 4. Dispatch validated operation
                if op == proto.OP_CONVERT then
                    a0 := ch_h
                    addr_stack @a1, frame.req
                    addr_stack @t0, frame.in_va
                    a2 = mem64[t0 + 0]
                    addr_stack @t1, frame.in_len
                    a3 = mem64[t1 + 0]
                    invoke handle_convert
                elseif op == proto.OP_VERIFY then
                    a0 := ch_h
                    addr_stack @t0, frame.in_va
                    a1 = mem64[t0 + 0]
                    addr_stack @t1, frame.in_len
                    a2 = mem64[t1 + 0]
                    invoke handle_verify
                elseif op == proto.OP_CONVERT_SYSTEM then
                    a0 := ch_h
                    addr_stack @a1, frame.req
                    addr_stack @t0, frame.in_va
                    a2 = mem64[t0 + 0]
                    a4 = mem64[t0 + 8]
                    addr_stack @t1, frame.in_len
                    a3 = mem64[t1 + 0]
                    a5 = mem64[t1 + 8]
                    invoke handle_convert_system
                else
                    a0 := ch_h
                    addr_stack @a1, frame.in_va
                    addr_stack @a2, frame.in_len
                    a3 := rx_hcnt
                    invoke handle_merge
                end
                goto .cleanup

            .reply_err:
                a0 := ch_h
                a1 := err_code
                invoke send_error_reply

            .cleanup:
                idx = 0
                while idx <u proto.MAX_MERGE_INPUTS do
                    t0 := idx
                    t0 <<= 3
                    addr_stack @t1, frame.rx_h
                    a0 = mem64[t1 + t0]
                    addr_stack @t1, frame.in_va
                    a1 = mem64[t1 + t0]
                    addr_stack @t1, frame.in_aln
                    a2 = mem64[t1 + t0]
                    invoke unmap_and_close_vmo
                    idx += 1
                end
            end
            ret
        end

    // ========================================================================
    // Mode B: Interactive Shell Self-Check (Zero-SIMD Console Output + Audit)
    // ========================================================================

    // write_console_all(arg0=ptr, arg1=len)
    // Writes bounded chunks to H_PANE_CONSOLE (Slot 4) with bounded ERR_AGAIN retries.
    align 4
    write_console_all:
        do
            let ptr @ abi.s0, rem @ abi.s1, retries @ abi.s2, chunk @ abi.s3
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0
            frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
                ptr := a0
                rem := a1
                retries = 0
                while rem ~= 0 do
                    chunk := rem
                    movi @t0, CON_WRITE_CHUNK_MAX
                    if chunk >u t0 then
                        chunk := t0
                    end
                    a0 = sc.SYS_STREAM_WRITE
                    movi @a1, pcon.H_PANE_CONSOLE
                    a2 := ptr
                    a3 := chunk
                    a4 = 0
                    a5 = 0
                    invoke usys.u_syscall5
                    if r1 == err.OK then
                        if r0 == 0 then
                            break
                        end
                        ptr += r0
                        rem -= r0
                        retries = 0
                    else
                        movi @t0, err.ERR_AGAIN
                        if r1 == t0 then
                            retries += 1
                            movi @t0, CON_WRITE_MAX_RETRY
                            if retries >u t0 then
                                break
                            end
                            a0 = sc.SYS_THREAD_YIELD
                            a1 = 0
                            a2 = 0
                            a3 = 0
                            a4 = 0
                            a5 = 0
                            invoke usys.u_syscall5
                        else
                            break
                        end
                    end
                end
            end
            ret
        end

    // write_console_cstr(arg0=cstr)
    align 4
    write_console_cstr:
        do
            let s @ abi.s0
            let a0 @ abi.arg0, a1 @ abi.arg1, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, align 16
                s := a0
                a1 = 0
                movi @t1, CON_CSTR_MAX_LEN
                while a1 <u t1 do
                    t0 = mem8[s + a1]
                    if t0 == 0 then
                        break
                    end
                    a1 += 1
                end
                if a1 ~= 0 then
                    a0 := s
                    invoke write_console_all
                end
            end
            ret
        end

    // inspect_slot_char(arg0=slot_idx) -> ret0 = ASCII tag ('-', 'S', 'C', 'V', 'P', 'D', 'F', '?')
    align 4
    inspect_slot_char:
        do
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1, t0 @ abi.t0
            frame save abi.lr, align 16
                a1 := a0
                movi @t0, 1 << 16
                a1 |= t0                        // gen=1 | slot_idx
                a0 = sc.SYS_HANDLE_INSPECT
                a2 = 0
                a3 = 0
                a4 = 0
                a5 = 0
                invoke usys.u_syscall5
                if r1 ~= err.OK then
                    r0 = '-'
                else
                    r0 &= 0xffff
                    if r0 == typ.OBJ_BYTE_STREAM then
                        r0 = 'S'
                    elseif r0 == typ.OBJ_CHANNEL_END then
                        r0 = 'C'
                    elseif r0 == typ.OBJ_VMOBJ then
                        r0 = 'V'
                    elseif r0 == typ.OBJ_PORT then
                        r0 = 'P'
                    elseif r0 == typ.OBJ_DIR then
                        r0 = 'D'
                    elseif r0 == typ.OBJ_FILE then
                        r0 = 'F'
                    else
                        r0 = '?'
                    end
                end
            end
            ret
        end

    // run_self_check() — Mode B: Prints banner, supported formats, and Slot 3..7 confinement self-audit
    align 4
    run_self_check:
        do
            let i @ abi.s0, n @ abi.s1
            let a0 @ abi.arg0, a1 @ abi.arg1
            let r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1
            frame save abi.lr, abi.s0, abi.s1, locals(audit_buf: u8[64]), align 16
                addr @a0, msg_banner
                invoke write_console_cstr
                addr @a0, msg_formats
                invoke write_console_cstr
                addr @a0, msg_mode
                invoke write_console_cstr

                // Copy audit template "[glyf.exe] confinement s3=? s4=? s5=? s6=? s7=?\n"
                // '?' offsets are 26, 31, 36, 41, 46 (= 26 + i * 5)
                addr @t0, msg_audit
                addr_stack @t1, frame.audit_buf
                n = 0
                while n <u 63 do
                    a0 = mem8[t0 + n]
                    mem8[t1 + n] = a0
                    if a0 == 0 then
                        break
                    end
                    n += 1
                end

                i = 0
                while i <u 5 do
                    a0 := i
                    a0 += 3
                    invoke inspect_slot_char
                    t0 := i
                    t1 = 5
                    t0 *= t1
                    t0 += 26
                    addr_stack @t1, frame.audit_buf
                    mem8[t1 + t0] = r0
                    i += 1
                end

                addr_stack @a0, frame.audit_buf
                a1 := n
                invoke write_console_all
            end
            ret
        end

    // ========================================================================
    // Entry Point (_start)
    // ========================================================================

    align 4
    _start:
        do
            let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
            let r0 @ abi.ret0, r1 @ abi.ret1

            // Probe Slot 3 (HANDLE_GLYF_CTL): ChannelEnd -> Mode A (RPC worker), else Mode B (self-check)
            a0 = sc.SYS_HANDLE_INSPECT
            movi @a1, proto.HANDLE_GLYF_CTL
            a2 = 0
            a3 = 0
            a4 = 0
            a5 = 0
            invoke usys.u_syscall5
            if r1 == err.OK then
                r0 &= 0xffff
                if r0 == typ.OBJ_CHANNEL_END then
                    invoke run_worker
                    goto .exit_ok
                end
            end

            invoke run_self_check

        .exit_ok:
            a0 = sc.SYS_PROC_EXIT
            a1 = 0
            a2 = 0
            a3 = 0
            a4 = 0
            a5 = 0
            invoke usys.u_syscall5
        .spin:
            a0 = sc.SYS_THREAD_YIELD
            a1 = 0
            a2 = 0
            a3 = 0
            a4 = 0
            a5 = 0
            invoke usys.u_syscall5
            goto .spin
        end

    // Emit shared runtime & GLYF v2 core modules (zero duplication)
    emit usys.text
    emit crc32c.text
    emit deflate.text
    emit fmt.text
    emit cff.text
    emit sfnt.text
    emit conv.text
end
