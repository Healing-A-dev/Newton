# --- WINDOWS SYSTEM FFI (win_sys.s) ---
.extern ExitProcess
.extern GetEnvironmentVariableA
.extern CreateProcessA
.extern WaitForSingleObject
.extern GetExitCodeProcess
.extern CloseHandle
.extern _malloc

.section .bss
    .global __sys_stack_base
    __sys_stack_base: .quad 0

    .global __argc
    __argc:           .quad 0

    .global __sys_argv
    __sys_argv:       .quad 0

    .align 8
    env_buffer:       .space 8192
    cmd_buffer:       .space 8192
    startup_info:     .space 104
    proc_info:        .space 24

.section .rodata
    .Lcmd_prefix: .asciz "cmd.exe /c "
 	.Lempty_string: .string ""

.section .text

# --- PROCESS EXIT ---
.global sys_newton_exit
sys_newton_exit:
    push %rbp; mov %rsp, %rbp
    sub $32, %rsp
    and $-16, %rsp
    mov $0, %rcx
    call ExitProcess
    leave; ret

# --- ARGUMENTS ---
.global sys_argc
sys_argc:
    push %rbp; mov %rsp, %rbp
    mov __argc(%rip), %rax
    shl $1, %rax
    or $1, %rax
    leave; ret

# --- ENVIRONMENT VARIABLES ---
.global sys_getenv
sys_getenv:
    push %rbp; mov %rsp, %rbp
    push %r12
    sub $48, %rsp
    and $-16, %rsp
    test %rdi, %rdi
    jz .Lenv_fail
    mov %rdi, %rax
    and $1, %rax
    jnz .Lenv_fail
    movzbl -8(%rdi), %ecx
    cmp $5, %ecx
    jne .Lenv_ok
    mov 0(%rdi), %rdi

.Lenv_ok:
    mov %rdi, %rcx
    lea env_buffer(%rip), %rdx
    mov $8192, %r8
    call GetEnvironmentVariableA

    test %rax, %rax
    jz .Lenv_fail

    mov %rax, %r12
    mov %r12, %rdi
    add $9, %rdi
    call _malloc

    lea 1(%r12), %rcx
    shl $8, %rcx
    or $1, %rcx
    mov %rcx, 0(%rax)
    add $8, %rax
    mov %rax, %rdi
    lea env_buffer(%rip), %rsi
    mov %r12, %rcx
    rep movsb

    movb $0, (%rdi)
    sub %r12, %rdi
    mov %rdi, %rax
    jmp .Lenv_ret

.Lenv_fail:
    mov $1, %rax

.Lenv_ret:
    lea -8(%rbp), %rsp; pop %r12
    leave; ret

# --- PROCESS EXECUTION (CreateProcessA) ---
.global sys_exec
sys_exec:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14
    sub $112, %rsp
    and $-16, %rsp

    test %rdi, %rdi
    jz .Lexec_fail
    test $1, %rdi
    jnz .Lexec_fail

    mov %rdi, %r12
    mov $-1, %r13
    movzbl -8(%rdi), %eax
    cmp $5, %eax
    jne .Lexec_prep_buf
    mov 0(%rdi), %r12
    mov 8(%rdi), %r13

.Lexec_prep_buf:
    lea cmd_buffer(%rip), %rdi
    lea .Lcmd_prefix(%rip), %rsi

.Lcopy_prefix:
    movb (%rsi), %al
    test %al, %al
    jz .Lcopy_user_init
    movb %al, (%rdi)
    inc %rdi; inc %rsi
    jmp .Lcopy_prefix

.Lcopy_user_init:
    mov $8176, %r14
    cmp $0, %r13
    jl .Lcopy_user_cstr
    cmp %r14, %r13
    jle .Lcopy_user_slice
    mov %r14, %r13

.Lcopy_user_slice:
    test %r13, %r13
    jz .Lcopy_done
    movb (%r12), %al
    movb %al, (%rdi)
    inc %rdi; inc %r12; dec %r13
    jmp .Lcopy_user_slice

.Lcopy_user_cstr:
    test %r14, %r14
    jz .Lcopy_done
    movb (%r12), %al
    test %al, %al
    jz .Lcopy_done
    movb %al, (%rdi)
    inc %rdi; inc %r12; dec %r14
    jmp .Lcopy_user_cstr

.Lcopy_done:
    movb $0, (%rdi)
    lea startup_info(%rip), %rdi
    mov $104, %rcx
    xor %rax, %rax
    rep stosb

    lea startup_info(%rip), %rdi
    movl $104, (%rdi)
    mov $0, %rcx
    lea cmd_buffer(%rip), %rdx
    mov $0, %r8
    mov $0, %r9
    movq $0, 32(%rsp)
    movq $0, 40(%rsp)
    movq $0, 48(%rsp)
    movq $0, 56(%rsp)
    lea startup_info(%rip), %rax
    mov %rax, 64(%rsp)
    lea proc_info(%rip), %rax
    mov %rax, 72(%rsp)
    call CreateProcessA

    test %rax, %rax
    jz .Lexec_fail

    lea proc_info(%rip), %rbx
    mov 0(%rbx), %rcx
    mov $0xFFFFFFFF, %rdx
    call WaitForSingleObject

    movl $0, 88(%rsp)
    lea proc_info(%rip), %rbx
    mov 0(%rbx), %rcx
    lea 88(%rsp), %rdx
    call GetExitCodeProcess
    movl 88(%rsp), %r13d

    lea proc_info(%rip), %rbx
    mov 0(%rbx), %rcx
    call CloseHandle

    lea proc_info(%rip), %rbx
    mov 8(%rbx), %rcx
    call CloseHandle

    mov %r13d, %eax
    movslq %eax, %rax
    jmp .Lexec_ret

.Lexec_fail:
    mov $-1, %rax

.Lexec_ret:
    shl $1, %rax
    or $1, %rax
    lea -32(%rbp), %rsp
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.global sys_argv
sys_argv:
    push %rbp
    mov %rsp, %rbp
    sub $32, %rsp
    mov %rdi, %rax
    shr $1, %rax
    inc %rax
    mov __argc(%rip), %r8
    cmp %r8, %rax
    jge .Largv_out_of_bounds

    mov __sys_argv(%rip), %rdx
    mov (%rdx, %rax, 8), %rdi
    call string_new

    add $32, %rsp
    leave
    ret

.Largv_out_of_bounds:
    lea .Lempty_string(%rip), %rdi
    call string_new
    add $32, %rsp
    leave
    ret
