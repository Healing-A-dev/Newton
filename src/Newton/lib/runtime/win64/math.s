.extern BCryptGenRandom

.section .rodata
	FLOAT_TEN: .double 10.0

.section .text

.global int_to_string
int_to_string:
    push %rbp
    mov %rsp, %rbp
    sub $32, %rsp
    sar $1, %rdi
    mov %rdi, %rax
    test %rax, %rax
    jnz .Lits_nonzero

    mov $10, %rdi
    call _malloc

    movq $513, 0(%rax)
    add $8, %rax
    movw $0x0030, 0(%rax)
    leave
    ret

.Lits_nonzero:
    movq $0, -8(%rbp)
    cmp $0, %rax
    jge .Lits_pos
    neg %rax
    movq $1, -8(%rbp)

.Lits_pos:
    lea -10(%rbp), %rcx
    movb $0, (%rcx)
    dec %rcx

    mov $10, %r8
.Lits_loop:
    test %rax, %rax
    jz .Lits_sign
    xor %rdx, %rdx
    div %r8
    add $'0', %dl
    movb %dl, (%rcx)
    dec %rcx
    jmp .Lits_loop

.Lits_sign:
    cmpq $1, -8(%rbp)
    jne .Lits_alloc
    movb $'-', (%rcx)
    dec %rcx

.Lits_alloc:
    inc %rcx
    lea -10(%rbp), %r9
    sub %rcx, %r9
    mov %r9, %rdi
    add $9, %rdi
    push %rcx
    push %r9
    call _malloc

    pop %r9
    pop %rcx
    lea 1(%r9), %rdx
    shl $8, %rdx
    or $1, %rdx
    mov %rdx, 0(%rax)
    add $8, %rax
    mov %rax, %rdi
    mov %rcx, %rsi
    mov %r9, %rcx
    cld
    rep movsb

    movb $0, (%rdi)
    leave
    ret

.global float_to_string
float_to_string:
    push %rbp
    mov %rsp, %rbp
    push %rbx
    push %r12
    movsd (%rdi), %xmm0
    mov $40, %rdi
    call _malloc

    movq $1, (%rax)
    add $8, %rax
    mov %rax, %rbx
    mov %rax, %r12
    pxor %xmm1, %xmm1
    ucomisd %xmm1, %xmm0
    jae .FTS_pos

    movb $'-', (%rbx)
    inc %rbx
    subsd %xmm0, %xmm1
    movapd %xmm1, %xmm0

.FTS_pos:
    cvttsd2si %xmm0, %rax
    mov %rax, %r8
    mov %rax, %rcx
    mov $1, %r9
    mov $10, %rsi

.FTS_count_loop:
    cmp $10, %rcx
    jl .FTS_write_start
    xor %rdx, %rdx
    mov %rcx, %rax
    div %rsi
    mov %rax, %rcx
    inc %r9
    jmp .FTS_count_loop

.FTS_write_start:
    add %r9, %rbx
    mov %rbx, %rcx
    mov %r8, %rax

.FTS_write_loop:
    dec %rcx
    xor %rdx, %rdx
    div %rsi
    add $'0', %dl
    movb %dl, (%rcx)
    test %rax, %rax
    jnz .FTS_write_loop
    movb $'.', (%rbx)
    inc %rbx
    cvtsi2sd %r8, %xmm1
    subsd %xmm1, %xmm0
    mov $6, %rcx

.FTS_frac_loop:
    mulsd FLOAT_TEN(%rip), %xmm0
    cvttsd2si %xmm0, %rax
    add $'0', %al
    movb %al, (%rbx)
    inc %rbx
    sub $'0', %al
    cvtsi2sd %rax, %xmm1
    subsd %xmm1, %xmm0
    dec %rcx
    jnz .FTS_frac_loop
    movb $0, (%rbx)
    mov %rbx, %rcx
    sub %r12, %rcx
    inc %rcx
    shl $8, %rcx
    or $1, %rcx
    mov %rcx, -8(%r12)
    mov %r12, %rax
    pop %r12
    pop %rbx
    leave
    ret

.global runtime_to_string
runtime_to_string:
    test $1, %dil
    jnz int_to_string
    movzbl -8(%rdi), %eax
    cmp $1, %eax
    je .ret_self
    cmp $4, %eax
    je float_to_string

.ret_self:
    mov %rdi, %rax
    ret

.global get_double_value
get_double_value:
    test %rdi, %rdi
    jz .Lgdv_null

    mov %rdi, %rax
    test $1, %rax
    jz .read_obj

    sar $1, %rax
    cvtsi2sd %rax, %xmm0
    ret

.read_obj:
    movsd 0(%rdi), %xmm0
    ret

.Lgdv_null:
    pxor %xmm0, %xmm0
    ret

.global runtime_add
runtime_add:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Ladd_slow
    lea -1(%rdi, %rsi), %rax
    ret

.Ladd_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    test $1, %dil
    jnz .Lcheck_float_add
    movzbl -8(%rdi), %eax
    cmp $1, %eax
    je .Ldispatch_string_concat
    cmp $5, %eax
    je .Ldispatch_string_concat
    cmp $3, %eax
    je .Ldispatch_array_concat

.Lcheck_float_add:
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    addsd %xmm1, %xmm0
    call newton_box_float
    leave
    ret

.Ldispatch_string_concat:
    call string_concat
    leave
    ret

.Ldispatch_array_concat:
    call array_concat
    leave
    ret

.global runtime_sub
runtime_sub:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Lsub_slow
    mov %rdi, %rax
    sub %rsi, %rax
    inc %rax
    ret

.Lsub_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value

    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value

    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    subsd %xmm1, %xmm0
    call newton_box_float
    leave
    ret

.global runtime_mul
runtime_mul:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Lmul_slow
    mov %rdi, %rax
    sar $1, %rax
    mov %rsi, %rcx
    sar $1, %rcx
    imul %rcx, %rax
    lea 1(%rax, %rax), %rax
    ret

.Lmul_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    mulsd %xmm1, %xmm0
    call newton_box_float
    leave
    ret

.global runtime_div
runtime_div:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    divsd %xmm1, %xmm0
    call newton_box_float
    leave
    ret

.global string_compare_fast
string_compare_fast:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13
    sub $8, %rsp
    mov %rdi, %rbx; mov %rsi, %r12
    mov %rbx, %rdi; call string_len; mov %rax, %r13
    mov %r12, %rdi; call string_len
    cmp %rax, %r13; jne .Lsc_false
    mov %rbx, %rdi; movzbl -8(%rdi), %ecx
    cmp $5, %ecx; jne .Lsc_ptr1
    mov 0(%rdi), %rdi

.Lsc_ptr1:
    mov %r12, %rsi; movzbl -8(%rsi), %ecx
    cmp $5, %ecx; jne .Lsc_ptr2
    mov 0(%rsi), %rsi

.Lsc_ptr2:
    mov %r13, %rcx
    test %rcx, %rcx; jz .Lsc_true
    cld
    shr $3, %rcx
    test %rcx, %rcx
    jz .Lsc_tail
    repe cmpsq
    jne .Lsc_false
.Lsc_tail:
    mov %r13, %rcx
    and $7, %rcx
    test %rcx, %rcx
    jz .Lsc_true
    repe cmpsb
    jne .Lsc_false

.Lsc_true: mov $1, %rax; jmp .Lsc_done
.Lsc_false: xor %eax, %eax
.Lsc_done: add $8, %rsp; pop %r13; pop %r12; pop %rbx; leave; ret

.global runtime_eq
runtime_eq:
    cmp %rdi, %rsi; je .Lreq_fast_true
    mov %rdi, %rax
    or %rsi, %rax
    test $1, %al; jnz .Lreq_fast_false
    test %rdi, %rdi; jz .Lreq_fast_false
    test %rsi, %rsi; jz .Lreq_fast_false
    movzbl -8(%rdi), %r8d
    cmp $1, %r8d; je .Lreq_str
    cmp $5, %r8d; je .Lreq_str
    mov $1, %rax
    ret

.Lreq_str:
    movzbl -8(%rsi), %r9d
    cmp $1, %r9d; je .Lreq_do_str
    cmp $5, %r9d; je .Lreq_do_str
    mov $1, %rax
    ret

.Lreq_do_str:
    push %rbp; mov %rsp, %rbp
    call string_compare_fast
    lea 1(%rax, %rax), %rax
    leave; ret

.Lreq_fast_true: mov $3, %rax; ret
.Lreq_fast_false: mov $1, %rax; ret

.global runtime_neq
runtime_neq:
    call runtime_eq
    xor $2, %rax
    ret

.global runtime_gt
runtime_gt:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Lgt_slow
    xor %eax, %eax
    cmp %rsi, %rdi
    setg %al
    lea 1(%rax, %rax), %rax
    ret

.Lgt_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    ucomisd %xmm1, %xmm0
    ja .Ltrue
    jmp .Lfalse

.global runtime_lt
runtime_lt:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Llt_slow
    xor %eax, %eax
    cmp %rsi, %rdi
    setl %al
    lea 1(%rax, %rax), %rax
    ret

.Llt_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    ucomisd %xmm1, %xmm0
    jb .Ltrue
    jmp .Lfalse

.global runtime_ge
runtime_ge:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Lge_slow
    xor %eax, %eax
    cmp %rsi, %rdi
    setge %al
    lea 1(%rax, %rax), %rax
    ret

.Lge_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    ucomisd %xmm1, %xmm0
    jae .Ltrue
    jmp .Lfalse

.global runtime_le
runtime_le:
    mov %rdi, %rax
    and %rsi, %rax
    test $1, %al
    jz .Lle_slow
    xor %eax, %eax
    cmp %rsi, %rdi
    setle %al
    lea 1(%rax, %rax), %rax
    ret

.Lle_slow:
    push %rbp
    mov %rsp, %rbp
    sub $16, %rsp
    mov %rsi, -8(%rbp)
    call get_double_value
    movsd %xmm0, -16(%rbp)
    mov -8(%rbp), %rdi
    call get_double_value
    movsd %xmm0, %xmm1
    movsd -16(%rbp), %xmm0
    ucomisd %xmm1, %xmm0
    jbe .Ltrue
    jmp .Lfalse

.Ltrue:
    mov $3, %rax
    leave
    ret

.Lfalse:
    mov $1, %rax
    leave
    ret


.global runtime_and
runtime_and:
    mov %rdi, %rax
    and %rsi, %rax
    ret

.global runtime_or
runtime_or:
    mov %rdi, %rax
    or %rsi, %rax
    ret

.global runtime_not
runtime_not:
    mov %rsi, %rax
    xor $2, %rax
    ret

.global runtime_to_int
runtime_to_int:
    push %rbp
    mov %rsp, %rbp
    mov %rdi, %rax
    test $1, %al
    jnz .ret_int

    movzbl -8(%rdi), %ecx
    cmp $1, %ecx
    je .parse_string
    call get_double_value

    cvttsd2siq %xmm0, %rax
    shl $1, %rax
    or $1, %rax
    jmp .ret_int

.parse_string:
    xor %rax, %rax
    xor %r9, %r9
    xor %rcx, %rcx
    mov $10, %r8
    movzx (%rdi), %rdx
    cmp $'-', %rdx
    jne .ps_loop
    mov $1, %r9
    inc %rcx

.ps_loop:
    movzx (%rdi, %rcx), %rdx
    test %rdx, %rdx
    jz .ps_done

    cmp $'0', %rdx
    jl .ps_done

    cmp $'9', %rdx
    jg .ps_done

    sub $'0', %rdx
    imul %r8, %rax
    add %rdx, %rax
    inc %rcx
    jmp .ps_loop

.ps_done:
    test %r9, %r9
    jz .ps_tag
    neg %rax

.ps_tag:
    shl $1, %rax
    or $1, %rax

.ret_int:
    leave
    ret

.global runtime_to_float
runtime_to_float:
    push %rbp
    mov %rsp, %rbp
    test $1, %rdi
    jz .is_ptr

    sar $1, %rdi
    cvtsi2sd %rdi, %xmm0
    call newton_box_float
    leave
    ret

.is_ptr:
    mov %rdi, %rax
    leave
    ret

.global runtime_xor
runtime_xor:
    mov %rdi, %rax
    xor %rsi, %rax
    or $1, %rax
    ret

.global runtime_random
runtime_random:
    push %rbp; mov %rsp, %rbp
    sub $48, %rsp
    and $-16, %rsp
    sar $1, %rdi
    cmp $0, %rdi
    jle .Lrand_zero

    mov %rdi, 32(%rsp)
    mov $0, %rcx
    lea 40(%rsp), %rdx
    mov $8, %r8
    mov $2, %r9
    call BCryptGenRandom

    mov 40(%rsp), %rax
    btr $63, %rax
    xor %rdx, %rdx
    mov 32(%rsp), %rcx
    div %rcx
    mov %rdx, %rax
    shl $1, %rax
    or $1, %rax
    leave; ret

.Lrand_zero:
    mov $1, %rax
    leave; ret

.global runtime_mod
runtime_mod:
    sar $1, %rdi
    sar $1, %rsi
    mov %rdi, %rax
    cqo
    idiv %rsi
    lea 1(%rdx, %rdx), %rax
    ret

.global runtime_shr
runtime_shr:
    sar $1, %rdi
    sar $1, %rsi
    mov %rsi, %rcx
    mov %rdi, %rax
    sar %cl, %rax
    lea 1(%rax, %rax), %rax
    ret

.global runtime_shl
runtime_shl:
    sar $1, %rdi
    sar $1, %rsi
    mov %rsi, %rcx
    mov %rdi, %rax
    shl %cl, %rax
    lea 1(%rax, %rax), %rax
    ret

.global newton_to_int
newton_to_int:
    test %rdi, %rdi; jz .Lnti_zero
    test $1, %dil; jnz .Lnti_already_int
    mov -8(%rdi), %rcx
    cmpb $1, %cl; je .Lnti_type1
    cmpb $5, %cl; je .Lnti_type5
    cmpb $4, %cl; je .Lnti_type4
    jmp .Lnti_zero

.Lnti_already_int:
    mov %rdi, %rax
    ret

.Lnti_type4:
    movsd 0(%rdi), %xmm0
    cvttsd2siq %xmm0, %rax
    jmp .Lnti_ret

.Lnti_type1:
    mov %rdi, %rsi
    shr $8, %rcx
    test %rcx, %rcx
    jz .Lnti_t1_scan
    lea -1(%rcx), %r8
    jmp .Lnti_parse
.Lnti_t1_scan:
    xor %r8, %r8
.Lnti_t1_len:
    cmpb $0, (%rsi, %r8); je .Lnti_parse
    inc %r8; jmp .Lnti_t1_len

.Lnti_type5:
    mov 0(%rdi), %rsi
    mov 8(%rdi), %r8

.Lnti_parse:
    xor %rax, %rax
    xor %r9, %r9
    xor %r10, %r10
    test %r8, %r8; jz .Lnti_zero
    cmpb $45, (%rsi, %r9)
    jne .Lnti_loop
    mov $1, %r10
    inc %r9

.Lnti_loop:
    cmp %r8, %r9; jge .Lnti_done
    movzx (%rsi, %r9), %rcx
    cmp $48, %rcx; jl .Lnti_done
    cmp $57, %rcx; jg .Lnti_done
    sub $48, %rcx
    imul $10, %rax
    add %rcx, %rax
    inc %r9
    jmp .Lnti_loop

.Lnti_done:
    test %r10, %r10; jz .Lnti_ret
    neg %rax

.Lnti_ret:
    lea 1(%rax, %rax), %rax
    ret

.Lnti_zero:
    mov $1, %rax
    ret

.global newton_sizeof
newton_sizeof:
    test %rdi, %rdi; jz .Lns_zero
    test $1, %dil; jnz .Lns_zero
    mov -8(%rdi), %rcx
    cmpb $1, %cl; je .Lns_type1
    cmpb $3, %cl; je .Lns_type3_arr
    cmpb $2, %cl; je map_len
    cmpb $5, %cl; je .Lns_type5
    jmp .Lns_zero

.Lns_type3_arr:
    mov 0(%rdi), %rax
    lea 1(%rax, %rax), %rax
    ret

.Lns_type1:
    shr $8, %rcx
    test %rcx, %rcx
    jz .Lns_t1_scan
    lea -1(%rcx), %rax
    lea 1(%rax, %rax), %rax
    ret
.Lns_t1_scan:
    xor %rax, %rax
.Lns_t1_loop:
    cmpb $0, (%rdi, %rax); je .Lns_ret
    inc %rax; jmp .Lns_t1_loop

.Lns_type5:
    mov 8(%rdi), %rax

.Lns_ret:
    lea 1(%rax, %rax), %rax
    ret

.Lns_zero:
    mov $1, %rax
    ret

.global newton_inc
newton_inc:
    test %rdi, %rdi; jnz .Lni_do
    mov $3, %rax
    ret
.Lni_do:
    lea 2(%rdi), %rax
    ret
