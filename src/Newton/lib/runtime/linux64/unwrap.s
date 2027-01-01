.section .rodata

.align 8
.quad 1
.Lstr_unwrap_file: .asciz "<Runtime Unwrap>"

.align 8
.quad 1
.Lstr_unwrap_code: .asciz "Unwrapped a fatal error result"

.section .data
.Lerr_tag: .asciz "error"
.Lok_tag:  .asciz "ok"

.section .text

.global runtime_auto_unwrap
runtime_auto_unwrap:
    mov %rdi, %rax
    test $1, %al
    jnz .Lret_fast
    test %rdi, %rdi
    jz .Lret_fast
    cmpb $3, -8(%rdi)
    jne .Lret_fast
    cmpq $1, 0(%rdi)
    jl .Lret_fast
    mov 16(%rdi), %rcx
    mov 0(%rcx), %rdx
    test $1, %dl
    jnz .Lret_fast
    test %rdx, %rdx
    jz .Lret_fast
    cmpb $1, -8(%rdx)
    jne .Lret_fast
    # Fast inline check for "ok\0"
    cmpb $'o', 0(%rdx)
    jne .Lcheck_err_fast
    cmpb $'k', 1(%rdx)
    jne .Lret_fast
    cmpb $0, 2(%rdx)
    jne .Lret_fast
    # Unwrap ["ok", val] in O(1) without a stack frame!
    cmpq $2, 0(%rdi)
    jl .Lok_null
    mov 8(%rcx), %rax
    ret
.Lok_null:
    mov $1, %rax
    ret

.Lcheck_err_fast:
    cmpb $'e', 0(%rdx)
    jne .Lret_fast
    cmpb $'r', 1(%rdx)
    jne .Lret_fast
    cmpb $'r', 2(%rdx)
    jne .Lret_fast
    cmpb $'o', 3(%rdx)
    jne .Lret_fast
    cmpb $'r', 4(%rdx)
    jne .Lret_fast
    cmpb $0, 5(%rdx)
    jne .Lret_fast

    # Fatal error tuple ["error", msg]
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov $1, %rcx
    cmpq $2, 0(%rdi)
    jl .Lerr_log
    mov 16(%rdi), %rax
    mov 8(%rax), %rcx
.Lerr_log:
    lea .Lstr_unwrap_file(%rip), %rdi
    lea .Lstr_unwrap_code(%rip), %rdx
    call sys_log_err
    mov $3, %rdi
    call exit_program

.Lret_fast:
    ret
