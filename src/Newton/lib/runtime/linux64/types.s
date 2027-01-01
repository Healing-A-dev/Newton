.section .rodata

    .align 8
    .quad 1025                      # ((3 + 1) << 8) | 1
.Lstr_int:    .asciz "int"

    .align 8
    .quad 1793                      # ((6 + 1) << 8) | 1
.Lstr_string: .asciz "string"

    .align 8
    .quad 1025                      # ((3 + 1) << 8) | 1
.Lstr_map:    .asciz "map"

    .align 8
    .quad 1281                      # ((4 + 1) << 8) | 1
.Lstr_list:   .asciz "list"

    .align 8
    .quad 1537                      # ((5 + 1) << 8) | 1
.Lstr_float:  .asciz "float"

    .align 8
    .quad 2049                      # ((7 + 1) << 8) | 1
.Lstr_unknown:.asciz "unknown"

.section .text

# ----------------------------------------
# STRING OPS
# ----------------------------------------

.global string_len
string_len:
    test %rdi, %rdi; jz .null_len
    test $1, %rdi; jnz .null_len

    mov -8(%rdi), %rcx
    cmpb $5, %cl
    je .Llen_view
    shr $8, %rcx
    test %rcx, %rcx
    jz .Llen_scan
    lea -1(%rcx), %rax
    ret

.Llen_scan:
    xor %rax, %rax
.len_loop: cmpb $0, (%rdi, %rax); je .len_done; inc %rax; jmp .len_loop
.Llen_view: mov 8(%rdi), %rax; ret
.len_done: ret
.null_len: xor %rax, %rax; ret

.global string_substring
string_substring:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14; push %r15
    sub $8, %rsp

    sar $1, %rsi
    sar $1, %rdx

    mov %rdi, %rbx
    mov %rsi, %r12
    mov %rdx, %r13

    mov %rbx, %rdi
    call string_len
    mov %rax, %r14

    cmp %r14, %r12
    jge .Lsub_empty

    mov %r12, %rax
    add %r13, %rax
    cmp %r14, %rax
    jle .Lsub_do
    mov %r14, %r13
    sub %r12, %r13

.Lsub_do:
    mov %r13, %rdi
    add $9, %rdi
    call _malloc

    lea 1(%r13), %rcx
    shl $8, %rcx
    or $1, %rcx
    mov %rcx, 0(%rax)
    add $8, %rax
    mov %rax, %r15
    movzbl -8(%rbx), %ecx
    cmp $5, %ecx
    jne .Lsub_copy

    mov 0(%rbx), %rbx

.Lsub_copy:
    mov %r15, %rdi
    lea (%rbx, %r12), %rsi
    mov %r13, %rcx
    test %rcx, %rcx
    jz .Lsub_term

    cld; rep movsb

.Lsub_term:
    movb $0, (%rdi)
    mov %r15, %rax
    add $8, %rsp
    pop %r15; pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.Lsub_empty:
    mov $9, %rdi
    call _malloc

    movq $257, 0(%rax)                  # ((0 + 1) << 8) | 1
    add $8, %rax
    movb $0, (%rax)
    add $8, %rsp
    pop %r15; pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.global string_concat
string_concat:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14; push %r15
    sub $8, %rsp
    mov %rdi, %rbx
    mov %rsi, %r12
    mov %rbx, %rdi
    call string_len

    mov %rax, %r13
    mov %r12, %rdi
    call string_len

    mov %rax, %r14
    lea 9(%r13, %r14), %rdi
    call _malloc

    lea 1(%r13, %r14), %rcx
    shl $8, %rcx
    or $1, %rcx
    mov %rcx, 0(%rax)
    add $8, %rax
    mov %rax, %r15
    test %rbx, %rbx
    jz .Lsc_str1_ok

    test $1, %rbx
    jnz .Lsc_str1_ok

    movzbl -8(%rbx), %ecx
    cmp $5, %ecx
    jne .Lsc_str1_ok

    mov 0(%rbx), %rbx

.Lsc_str1_ok:
    test %r12, %r12
    jz .Lsc_str2_ok

    test $1, %r12
    jnz .Lsc_str2_ok

    movzbl -8(%r12), %ecx
    cmp $5, %ecx
    jne .Lsc_str2_ok

    mov 0(%r12), %r12

.Lsc_str2_ok:
    mov %r15, %rdi
    mov %rbx, %rsi
    mov %r13, %rcx
    cld
    rep movsb

    mov %r15, %rdi
    add %r13, %rdi
    mov %r12, %rsi
    mov %r14, %rcx
    rep movsb

    mov %r15, %rdi
    add %r13, %rdi
    add %r14, %rdi
    movb $0, (%rdi)
    mov %r15, %rax
    add $8, %rsp
    pop %r15; pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.global string_ord
string_ord:
    test %rdi, %rdi
    jz .Lord_zero

    test $1, %rdi
    jnz .Lord_zero

    movzbl -8(%rdi), %ecx
    cmp $5, %ecx
    jne .Lord_read

    mov 0(%rdi), %rdi

.Lord_read:
    movzbl (%rdi), %eax
    lea 1(%rax, %rax), %rax
    ret

.Lord_zero:
    mov $1, %rax
    ret

.global string_char
string_char:
    push %rbp; mov %rsp, %rbp; push %rbx
    sub $8, %rsp
    mov %rdi, %rbx
    sar $1, %rbx
    mov $10, %rdi
    call _malloc
    movq $513, 0(%rax)                  # ((1 + 1) << 8) | 1
    add $8, %rax
    movb %bl, 0(%rax)
    movb $0, 1(%rax)
    add $8, %rsp
    pop %rbx; leave; ret

.global collection_len
collection_len:
    test %rdi, %rdi; jz .Lclz
    test $1, %rdi; jnz .Lclz
    movzbl -8(%rdi), %eax
    cmp $1, %eax; je .Ldsl
    cmp $2, %eax; je map_len
    cmp $3, %eax; je array_len
    cmp $5, %eax; je .Ldsl

.Lclz: mov $1, %rax; ret
.Ldsl: call string_len; lea 1(%rax, %rax), %rax; ret

.global collection_delete
collection_delete:
    test %rdi, %rdi; jz .Lcol_del_fail
    movzbl -8(%rdi), %eax
    cmp $2, %eax; je map_delete
    cmp $3, %eax; je array_delete

.Lcol_del_fail:
    mov $1, %rax
    ret

.global collection_get
collection_get:
    test %rdi, %rdi; jz .Lcg_zero
    test %rsi, %rsi; jnz .Lcg_do
    mov $1, %rsi

.Lcg_do:
    test $1, %rdi; jnz .Lcg_zero
    mov -8(%rdi), %rcx
    movzbl %cl, %eax
    cmp $1, %eax; je .Lcg_str
    cmp $2, %eax; je map_get
    cmp $3, %eax; je array_get
    cmp $5, %eax; je .Lcg_view

.Lcg_zero:
    mov $1, %rax; ret

.Lcg_str:
    test $1, %sil
    jz .Lcg_zero
    sar $1, %rsi
    js .Lcg_zero
    shr $8, %rcx
    test %rcx, %rcx
    jz .Lcg_str_scan
    dec %rcx
    cmp %rcx, %rsi
    jge .Lcg_zero
    movzbl (%rdi, %rsi, 1), %eax
    lea 1(%rax, %rax), %rax
    ret

.Lcg_str_scan:
    xor %rcx, %rcx
.Lcg_scan_loop:
    cmpb $0, (%rdi, %rcx)
    je .Lcg_scan_done
    inc %rcx
    jmp .Lcg_scan_loop
.Lcg_scan_done:
    cmp %rcx, %rsi
    jge .Lcg_zero
    movzbl (%rdi, %rsi, 1), %eax
    lea 1(%rax, %rax), %rax
    ret

.Lcg_view:
    test $1, %sil
    jz .Lcg_zero
    sar $1, %rsi
    js .Lcg_zero
    cmp 8(%rdi), %rsi
    jge .Lcg_zero
    mov 0(%rdi), %rcx
    movzbl (%rcx, %rsi, 1), %eax
    lea 1(%rax, %rax), %rax
    ret

.global collection_set
collection_set:
    test %rdi, %rdi; jz .csetr; movzbl -8(%rdi), %eax
    cmp $2, %eax; je map_set; cmp $3, %eax; je array_set

.csetr: ret

.global collection_get_key
collection_get_key:
    test %rdi, %rdi; jz .Lcgk_null
    movzbl -8(%rdi), %eax
    cmp $2, %eax
    je .Lcgk_map

    mov %rsi, %rax
    ret

.Lcgk_map:
    mov (%rdi), %rcx
    mov %rsi, %r9
    sar $1, %r9

.Lcgk_map_loop:
    test %rcx, %rcx; jz .Lcgk_null
    test %r9, %r9; jz .Lcgk_map_found
    dec %r9
    mov 16(%rcx), %rcx
    jmp .Lcgk_map_loop

.Lcgk_map_found:
    mov 0(%rcx), %rax
    ret

.Lcgk_null:
    mov $1, %rax
    ret

.global new_array
new_array:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13
    sub $8, %rsp

    # Calculate initial capacity (in elements)
    cmp $64, %rdi
    jg .Lnew_arr_calc_cap
    mov $8, %r12                        # Default capacity: 8 elements
    jmp .Lnew_arr_alloc_buf

.Lnew_arr_calc_cap:
    sub $64, %rdi
    shr $3, %rdi                        # count = (rdi - 64) / 8
    add $4, %rdi                        # count + 4 headroom
    cmp $8, %rdi
    jge .Lnew_arr_cap_ok
    mov $8, %rdi
.Lnew_arr_cap_ok:
    mov %rdi, %r12                      # r12 = capacity (elements)

.Lnew_arr_alloc_buf:
    # Allocate data buffer chunk: tag 7, payload = (capacity * 8) + 8 bytes
    mov %r12, %rdi
    shl $3, %rdi                        # bytes = capacity * 8
    add $8, %rdi                        # +8 bytes for TAG_ARRAY_DATA
    call _malloc                        # returns rax = chunk + 16
    movq $7, 0(%rax)                    # Tag 7 = TAG_ARRAY_DATA
    lea 8(%rax), %r13                   # r13 = data_ptr (chunk + 24)

    # Zero out data buffer with tagged 0 ($1)
    mov %r13, %rdi
    mov %r12, %rcx
    mov $1, %rax
    cld
    rep stosq

    # Allocate descriptor chunk: tag 3, payload = 32 bytes (tag + len, cap, data_ptr)
    push %r13                           # Protect data_ptr across _malloc
    mov $32, %rdi
    call _malloc                        # returns rax = chunk + 16
    pop %r13
    movq $3, 0(%rax)                    # Tag 3 = TAG_ARRAY
    movq $0, 8(%rax)                    # length = 0
    mov %r12, 16(%rax)                  # capacity = r12
    mov %r13, 24(%rax)                  # data_ptr = r13
    lea 8(%rax), %rax                   # rax = user_ptr (chunk + 24)

    add $8, %rsp
    pop %r13; pop %r12; pop %rbx
    leave; ret

.global array_set
array_set:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14

    mov %rsi, %rax
    and $1, %rax
    jz .Larr_set_done
    sar $1, %rsi                        # rsi = untagged index
    cmp $0, %rsi
    jl .Larr_set_done

    mov %rdi, %rbx                      # rbx = arr
    mov %rsi, %r12                      # r12 = index
    mov %rdx, %r13                      # r13 = val

    # Check capacity at 8(%rbx)
    mov 8(%rbx), %rax
    cmp %r12, %rax
    jg .Larr_set_has_cap

    # Need to grow!
    # new_capacity = max(capacity * 2, index + 16)
    shl $1, %rax                        # capacity * 2
    lea 16(%r12), %rcx                  # index + 16
    cmp %rcx, %rax
    cmovl %rcx, %rax
    mov %rax, %r14                      # r14 = new_capacity

    # Allocate new data buffer chunk: tag 7, size = (new_capacity * 8) + 8
    mov %r14, %rdi
    shl $3, %rdi                        # new_capacity * 8 bytes
    add $8, %rdi                        # +8 bytes for TAG_ARRAY_DATA
    call _malloc                        # returns rax = chunk + 16
    movq $7, 0(%rax)
    lea 8(%rax), %rax                   # rax = new data_ptr (chunk + 24)

    # Zero-fill new buffer with $1 (tagged 0)
    push %rax
    mov %rax, %rdi
    mov %r14, %rcx
    mov $1, %rax
    cld
    rep stosq
    pop %rax

    # Copy old elements to new buffer
    mov 16(%rbx), %rsi                  # old data_ptr
    mov 0(%rbx), %rcx                   # old length
    test %rsi, %rsi
    jz .Larr_set_update_cap
    test %rcx, %rcx
    jz .Larr_set_update_cap

    push %rax
    mov %rax, %rdi                      # dst = new data_ptr
    cld
    rep movsq
    pop %rax

.Larr_set_update_cap:
    mov %r14, 8(%rbx)                   # update capacity
    mov %rax, 16(%rbx)                  # update data_ptr

.Larr_set_has_cap:
    # Update length if index >= length
    mov 0(%rbx), %rcx
    cmp %r12, %rcx
    jg .Larr_set_do_store
    lea 1(%r12), %rcx
    mov %rcx, 0(%rbx)

.Larr_set_do_store:
    mov 16(%rbx), %rax                  # data_ptr
    mov %r13, (%rax, %r12, 8)

.Larr_set_done:
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.global array_get
array_get:
    mov %rsi, %rax
    and $1, %rax
    jz .Larr_get_null
    sar $1, %rsi
    cmp $0, %rsi
    jl .Larr_get_null
    cmp 0(%rdi), %rsi                   # cmp index, length
    jge .Larr_get_null
    mov 16(%rdi), %rax                  # rax = data_ptr
    mov (%rax, %rsi, 8), %rax           # load element
    ret

.Larr_get_null:
    mov $1, %rax
    ret

.global array_len
array_len:
    mov 0(%rdi), %rax
    shl $1, %rax
    or $1, %rax
    ret

.global array_delete
array_delete:
    push %rbp; mov %rsp, %rbp
    test $1, %rsi; jz .Larr_del_out_of_bounds
    sar $1, %rsi
    cmp $0, %rsi; jl .Larr_del_out_of_bounds
    mov 0(%rdi), %rcx
    cmp %rsi, %rcx; jle .Larr_del_out_of_bounds

    mov %rcx, %r8; sub %rsi, %r8; dec %r8
    test %r8, %r8; jz .Larr_del_finish
    mov 16(%rdi), %rax                  # data_ptr
    lea (%rax, %rsi, 8), %rdx           # dest = &data_ptr[rsi]
    lea 8(%rdx), %rcx                   # src = &data_ptr[rsi+1]
.Larr_del_shift_loop:
    mov (%rcx), %r9
    mov %r9, (%rdx)
    add $8, %rcx
    add $8, %rdx
    dec %r8
    jnz .Larr_del_shift_loop

.Larr_del_finish:
    decq 0(%rdi)
    mov 0(%rdi), %rcx
    mov 16(%rdi), %rax
    movq $1, (%rax, %rcx, 8)
    mov $3, %rax                        # true
    leave; ret

.Larr_del_out_of_bounds:
    mov $1, %rax                        # false
    leave; ret

.global array_concat
array_concat:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14
    mov %rdi, %rbx                      # arr1
    mov %rsi, %r12                      # arr2
    mov 0(%rbx), %r8                    # len1
    mov 0(%r12), %r9                    # len2
    lea (%r8, %r9), %r14                # total_len = len1 + len2

    # Allocate new_array with initial capacity for total_len
    lea 64(,%r14,8), %rdi
    call new_array
    mov %rax, %r13                      # r13 = new_arr

    # Set new length
    mov %r14, 0(%r13)

    # Copy elements from arr1
    mov 0(%rbx), %rcx
    test %rcx, %rcx
    jz .Lconcat_copy_arr2
    mov 16(%rbx), %rsi                  # src = arr1->data_ptr
    mov 16(%r13), %rdi                  # dst = new_arr->data_ptr
    cld
    rep movsq

.Lconcat_copy_arr2:
    mov 0(%r12), %rcx
    test %rcx, %rcx
    jz .Lconcat_done
    mov 16(%r12), %rsi                  # src = arr2->data_ptr
    mov 16(%r13), %rdi                  # dst = new_arr->data_ptr
    mov 0(%rbx), %rax
    lea (%rdi, %rax, 8), %rdi           # dst + len1 * 8
    cld
    rep movsq

.Lconcat_done:
    mov %r13, %rax
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

# ----------------------------------------
# HASH-INDEXED MAPS (newton.h ABI-compatible)
# Descriptor (Tag 2, alloc 40B -> chunk 64B):
#   0: head_ptr (linked list of nodes, newton.h ABI)
#   8: count (uint64)
#  16: bucket_count (power of 2, or 0 for small maps)
#  24: buckets_ptr (Tag 7 buffer of bucket heads)
# Node (Tag 6, alloc 48B -> chunk 64B):
#   0: key, 8: val, 16: next_in_order, 24: hash, 32: next_in_bucket
# ----------------------------------------

# FNV-1a 64-bit key hash: input %rdi = key, output %rax = hash
# Preserves %rdi, %rsi, %rdx, %rbx, %r12-%r15
.Lhash_key:
    test $1, %dil
    jnz .Lhk_int
    test %rdi, %rdi
    jz .Lhk_int
    mov -8(%rdi), %rcx
    mov %rdi, %r8
    cmpb $5, %cl
    jne .Lhk_str
    mov 8(%rdi), %rcx
    mov 0(%rdi), %r8
    jmp .Lhk_fnv_len
.Lhk_str:
    shr $8, %rcx
    test %rcx, %rcx
    jz .Lhk_fnv_null
    dec %rcx
.Lhk_fnv_len:
    movabs $0xcbf29ce484222325, %rax
    movabs $0x100000001b3, %r9
    test %rcx, %rcx
    jz .Lhk_done
.Lhk_len_loop:
    movzbl (%r8), %r10d
    xor %r10, %rax
    imul %r9, %rax
    inc %r8
    dec %rcx
    jnz .Lhk_len_loop
    ret
.Lhk_fnv_null:
    movabs $0xcbf29ce484222325, %rax
    movabs $0x100000001b3, %r9
.Lhk_null_loop:
    movzbl (%r8), %r10d
    test %r10d, %r10d
    jz .Lhk_done
    xor %r10, %rax
    imul %r9, %rax
    inc %r8
    jmp .Lhk_null_loop
.Lhk_int:
    mov %rdi, %rax
    mov %rax, %rcx
    shr $16, %rcx
    xor %rcx, %rax
    movabs $0x100000001b3, %r9
    imul %r9, %rax
.Lhk_done:
    ret

# _map_rehash(%rdi = map, %rsi = new_bucket_count)
_map_rehash:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12
    mov %rdi, %rbx                      # map
    mov %rsi, %r12                      # new_bucket_count

    mov %r12, %rdi
    shl $3, %rdi
    add $8, %rdi                        # +8 for TAG_ARRAY_DATA (7)
    call _malloc
    movq $7, 0(%rax)
    lea 8(%rax), %r8                    # r8 = new buckets_ptr

    # Zero all buckets
    mov %r8, %rdi
    mov %r12, %rcx
    xor %rax, %rax
    cld
    rep stosq

    mov %r12, 16(%rbx)                  # bucket_count
    mov %r8, 24(%rbx)                   # buckets_ptr
    lea -1(%r12), %r9                   # mask = bucket_count - 1

    mov 0(%rbx), %rcx                   # walk head_ptr
.Lmr_loop:
    test %rcx, %rcx
    jz .Lmr_done
    mov 24(%rcx), %rax                  # cached hash
    and %r9, %rax                       # bucket idx
    mov (%r8, %rax, 8), %rdx            # old bucket head
    mov %rdx, 32(%rcx)                  # node->next_in_bucket = old
    mov %rcx, (%r8, %rax, 8)            # buckets[idx] = node
    mov 16(%rcx), %rcx                  # node = node->next_in_order
    jmp .Lmr_loop
.Lmr_done:
    pop %r12; pop %rbx
    leave; ret

.global new_map
new_map:
    push %rbp; mov %rsp, %rbp
    mov $40, %rdi
    call _malloc
    movq $2, 0(%rax)
    add $8, %rax
    movq $0, 0(%rax)                    # head_ptr
    movq $0, 8(%rax)                    # count
    movq $0, 16(%rax)                   # bucket_count
    movq $0, 24(%rax)                   # buckets_ptr
    leave; ret

.global map_len
map_len:
    mov -16(%rdi), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Lml_legacy
    mov 8(%rdi), %rax
    lea 1(%rax, %rax), %rax
    ret
.Lml_legacy:
    mov (%rdi), %rcx; xor %rax, %rax
.Lml: test %rcx, %rcx; jz .mld; inc %rax; mov 16(%rcx), %rcx; jmp .Lml
.mld: lea 1(%rax, %rax), %rax; ret

.global map_get
map_get:
    test $1, %sil
    jnz .Lmap_get_index

    # Check if modern hash-enabled map with allocated buckets
    mov -16(%rdi), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Lmap_get_linear
    mov 24(%rdi), %r8
    test %r8, %r8
    jz .Lmap_get_linear

    # O(1) hash lookup
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14
    mov %rdi, %rbx                      # map
    mov %rsi, %r13                      # key
    mov %rsi, %rdi
    call .Lhash_key
    mov %rax, %r14                      # hash
    mov 16(%rbx), %rcx                  # bucket_count
    dec %rcx                            # mask
    and %rax, %rcx                      # bucket idx
    mov 24(%rbx), %rax                  # buckets_ptr
    mov (%rax, %rcx, 8), %r12           # node = buckets[idx]

.Lmg_hash_loop:
    test %r12, %r12
    jz .Lmg_hash_null
    cmp %r13, 0(%r12)                   # 1-cycle pointer-equality fast check
    je .Lmg_hash_found
    cmp %r14, 24(%r12)                  # 1-cycle hash rejection
    jne .Lmg_hash_next
    mov 0(%r12), %rdi
    mov %r13, %rsi
    call runtime_eq
    cmp $3, %rax
    je .Lmg_hash_found
.Lmg_hash_next:
    mov 32(%r12), %r12
    jmp .Lmg_hash_loop

.Lmg_hash_found:
    mov 8(%r12), %rax
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.Lmg_hash_null:
    mov $1, %rax
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.Lmap_get_linear:
    mov (%rdi), %rcx
.Lmap_g:
    test %rcx, %rcx; jz .Lmap_null
    cmp %rsi, 0(%rcx); je .Lmap_g_fnd   # 1-cycle pointer-equality fast check
    mov 0(%rcx), %r8
    push %rdi; push %rsi; push %rcx
    mov %r8, %rdi
    call runtime_eq
    pop %rcx; pop %rsi; pop %rdi
    cmp $3, %rax; je .Lmap_g_fnd
    mov 16(%rcx), %rcx; jmp .Lmap_g

.Lmap_g_fnd:
    mov 8(%rcx), %rax; ret

.Lmap_get_index:
    mov (%rdi), %rcx
    mov %rsi, %r9; sar $1, %r9
.Lmap_idx_loop:
    test %rcx, %rcx; jz .Lmap_null
    test %r9, %r9; jz .Lmap_g_fnd
    dec %r9; mov 16(%rcx), %rcx; jmp .Lmap_idx_loop

.Lmap_null:
    mov $1, %rax; ret

.global map_set
map_set:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14
    mov %rdi, %rbx                      # map
    mov %rsi, %r12                      # key
    mov %rdx, %r13                      # val

    # Check legacy 16-byte map (chunk_size < 48)
    mov -16(%rbx), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Lms_legacy

    # Compute key hash
    mov %r12, %rdi
    call .Lhash_key
    mov %rax, %r14                      # hash

    mov 24(%rbx), %rax                  # buckets_ptr
    test %rax, %rax
    jz .Lms_small_search

    # Search hash bucket chain
    mov 16(%rbx), %rcx
    dec %rcx
    and %r14, %rcx
    mov (%rax, %rcx, 8), %rcx           # node = buckets[idx]
.Lms_hash_loop:
    test %rcx, %rcx
    jz .Lms_new_node
    cmp %r12, 0(%rcx)
    je .Lms_found
    cmp %r14, 24(%rcx)
    jne .Lms_hash_next
    push %rcx
    mov 0(%rcx), %rdi
    mov %r12, %rsi
    call _keys_equal
    pop %rcx
    test %rax, %rax
    jz .Lms_found
.Lms_hash_next:
    mov 32(%rcx), %rcx
    jmp .Lms_hash_loop

.Lms_small_search:
    mov 0(%rbx), %rcx                   # head_ptr
.Lms_small_loop:
    test %rcx, %rcx
    jz .Lms_new_node
    cmp %r12, 0(%rcx)
    je .Lms_found
    cmp %r14, 24(%rcx)
    jne .Lms_small_next
    push %rcx
    mov 0(%rcx), %rdi
    mov %r12, %rsi
    call _keys_equal
    pop %rcx
    test %rax, %rax
    jz .Lms_found
.Lms_small_next:
    mov 16(%rcx), %rcx
    jmp .Lms_small_loop

.Lms_found:
    mov %r13, 8(%rcx)
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.Lms_new_node:
    mov $48, %rdi                       # 8(tag) + 40(key, val, next, hash, next_in_bucket)
    call _malloc
    movq $6, 0(%rax)
    add $8, %rax
    mov %r12, 0(%rax)                   # key
    mov %r13, 8(%rax)                   # val
    mov 0(%rbx), %rcx
    mov %rcx, 16(%rax)                  # next_in_order = old head
    mov %r14, 24(%rax)                  # cached hash
    movq $0, 32(%rax)                   # next_in_bucket = 0
    mov %rax, 0(%rbx)                   # head_ptr = node

    mov 8(%rbx), %rcx
    inc %rcx
    mov %rcx, 8(%rbx)                   # count++

    mov 24(%rbx), %r8                   # buckets_ptr
    test %r8, %r8
    jz .Lms_check_promote

    # Insert into hash bucket
    mov 16(%rbx), %r9                   # bucket_count
    lea -1(%r9), %r10
    and %r14, %r10                      # bucket idx
    mov (%r8, %r10, 8), %rdx
    mov %rdx, 32(%rax)
    mov %rax, (%r8, %r10, 8)

    # Load factor check: rehash if count * 4 >= bucket_count * 3
    lea (,%rcx,4), %r10                 # count * 4
    lea (%r9, %r9, 2), %r11             # bucket_count * 3
    cmp %r11, %r10
    jl .Lms_done
    mov %rbx, %rdi
    lea (%r9, %r9), %rsi                # bucket_count * 2
    call _map_rehash
    jmp .Lms_done

.Lms_check_promote:
    cmp $6, %rcx
    jl .Lms_done
    mov %rbx, %rdi
    mov $16, %rsi
    call _map_rehash

.Lms_done:
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

# Legacy 16-byte map fallback (before GravityVM NEWMAP upgrade)
.Lms_legacy:
    mov 0(%rbx), %rcx
.Lms_leg_loop:
    test %rcx, %rcx
    jz .Lms_leg_new
    cmp %r12, 0(%rcx)
    je .Lms_found
    push %rcx
    mov 0(%rcx), %rdi
    mov %r12, %rsi
    call _keys_equal
    pop %rcx
    test %rax, %rax
    jz .Lms_found
    mov 16(%rcx), %rcx
    jmp .Lms_leg_loop

.Lms_leg_new:
    mov $32, %rdi
    call _malloc
    movq $6, 0(%rax)
    add $8, %rax
    mov %r12, 0(%rax)
    mov %r13, 8(%rax)
    mov 0(%rbx), %rcx
    mov %rcx, 16(%rax)
    mov %rax, 0(%rbx)
    pop %r14; pop %r13; pop %r12; pop %rbx
    leave; ret

.global map_delete
map_delete:
    push %rbp; mov %rsp, %rbp
    push %rbx; push %r12; push %r13; push %r14
    mov %rdi, %r14                      # map
    mov %rsi, %r13                      # key
    mov %r14, %r12                      # prev_ptr = &map->head_ptr
    mov (%r14), %rbx                    # curr = map->head_ptr

.Ldel_loop:
    test %rbx, %rbx; jz .Ldel_not_found
    cmp %r13, 0(%rbx); je .Ldel_found
    mov 0(%rbx), %rdi; mov %r13, %rsi; call runtime_eq
    cmp $3, %rax; je .Ldel_found
    lea 16(%rbx), %r12; mov 16(%rbx), %rbx; jmp .Ldel_loop

.Ldel_found:
    mov 16(%rbx), %rax
    mov %rax, (%r12)                    # unlink from next_in_order

    # If modern map, decrement count and unlink from bucket chain
    mov -16(%r14), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Ldel_ret_true
    decq 8(%r14)                        # count--
    mov 24(%r14), %r8                   # buckets_ptr
    test %r8, %r8
    jz .Ldel_ret_true
    mov 16(%r14), %rcx                  # bucket_count
    dec %rcx
    and 24(%rbx), %rcx                  # idx = node->hash & mask
    lea (%r8, %rcx, 8), %rdx            # prev_b = &buckets[idx]
.Ldel_b_loop:
    mov (%rdx), %rax
    test %rax, %rax
    jz .Ldel_ret_true
    cmp %rbx, %rax
    je .Ldel_b_unlink
    lea 32(%rax), %rdx
    jmp .Ldel_b_loop
.Ldel_b_unlink:
    mov 32(%rbx), %rax
    mov %rax, (%rdx)

.Ldel_ret_true:
    mov $3, %rax
    jmp .Ldel_done

.Ldel_not_found:
    mov $1, %rax

.Ldel_done:
    pop %r14; pop %r13; pop %r12; pop %rbx; leave; ret

.global map_head
map_head:
    test %rdi, %rdi; jz .Lmh_null
    mov 0(%rdi), %rax
    ret

.Lmh_null:
    xor %rax, %rax; ret

.global node_key
node_key:
    test %rdi, %rdi; jz .Lnk_null
    mov 0(%rdi), %rax
    ret

.Lnk_null:
    xor %rax, %rax; ret

.global node_val
node_val:
    test %rdi, %rdi; jz .Lnv_null
    mov 8(%rdi), %rax
    ret

.Lnv_null:
    xor %rax, %rax; ret

.global node_next
node_next:
    test %rdi, %rdi; jz .Lnn_null
    mov 16(%rdi), %rax
    ret

.Lnn_null:
    xor %rax, %rax; ret

.global newton_ptr_to_int
newton_ptr_to_int:
    mov %rdi, %rax
    shl $1, %rax
    or $1, %rax
    ret

.global newton_peek_qword
newton_peek_qword:
    sar $1, %rsi
    mov (%rdi, %rsi), %rax
    shl $1, %rax
    or $1, %rax
    ret

.global get_type_str
get_type_str:
    test $1, %dil
    jnz .Lti
    test %rdi, %rdi
    jz .Ltu
    movzbl -8(%rdi), %eax
    cmp $1, %eax; je .Lts
    cmp $5, %eax; je .Lts
    cmp $2, %eax; je .Ltm
    cmp $3, %eax; je .Ltl
    cmp $4, %eax; je .Ltf

.Ltu: lea .Lstr_unknown(%rip), %rax; ret
.Lti: lea .Lstr_int(%rip), %rax; ret
.Lts: lea .Lstr_string(%rip), %rax; ret
.Ltm: lea .Lstr_map(%rip), %rax; ret
.Ltl: lea .Lstr_list(%rip), %rax; ret
.Ltf: lea .Lstr_float(%rip), %rax; ret

.global string_new
string_new:
    push %rbp; mov %rsp, %rbp; push %rbx; push %r12
    mov %rdi, %rbx; xor %rcx, %rcx

.snl: cmpb $0, (%rbx, %rcx); je .sna; inc %rcx; jmp .snl
.sna: mov %rcx, %r12
    mov %rcx, %rdi; add $9, %rdi; call _malloc
    lea 1(%r12), %rcx
    shl $8, %rcx
    or $1, %rcx
    mov %rcx, 0(%rax)
    add $8, %rax
    mov %rax, %rdi
    mov %rbx, %rsi
    mov %r12, %rcx
    cld
    rep movsb
    movb $0, (%rdi)
    sub %r12, %rdi
    mov %rdi, %rax
    pop %r12; pop %rbx; leave; ret

.global newton_strcmp
newton_strcmp: xor %rax, %rax; .nsc: movb (%rdi), %al; movb (%rsi), %cl; cmp %al, %cl; jne .nsd; test %al, %al; jz .nsm; inc %rdi; inc %rsi; jmp .nsc; .nsd: mov $1, %rax; ret; .nsm: xor %rax, %rax; ret

.global _keys_equal
_keys_equal:
    cmp %rdi, %rsi
    je .Lke_true

    test $1, %dil
    jnz .Lke_false

    test $1, %sil
    jnz .Lke_false
    jmp newton_strcmp

.Lke_true:
    mov $0, %rax
    ret

.Lke_false:
    mov $1, %rax
    ret

.global runtime_get_arg
runtime_get_arg:
    push %rbp; mov %rsp, %rbp; push %rbx; push %r12; push %r13
    sub $8, %rsp
    sar $1, %rdi; inc %rdi; cmp __argc(%rip), %rdi; jge .Largv_null
    mov __sys_argv(%rip), %rax; mov (%rax, %rdi, 8), %rbx; xor %rcx, %rcx

.Largv_len: cmpb $0, (%rbx, %rcx); je .Largv_alloc; inc %rcx; jmp .Largv_len
.Largv_alloc: mov %rcx, %r12; mov %rcx, %rdi; add $9, %rdi; call _malloc
    lea 1(%r12), %rcx
    shl $8, %rcx
    or $1, %rcx
    mov %rcx, 0(%rax)
    add $8, %rax; mov %rax, %rdi; mov %rbx, %rsi; mov %r12, %rcx; cld; rep movsb
    movb $0, (%rdi); sub %r12, %rdi; mov %rdi, %rax
    add $8, %rsp
    pop %r13; pop %r12; pop %rbx; leave; ret

.Largv_null: mov $1, %rax; add $8, %rsp; pop %r13; pop %r12; pop %rbx; leave; ret

.global newton_box_float
newton_box_float:
    push %rbp; mov %rsp, %rbp; sub $16, %rsp; movsd %xmm0, (%rsp); mov $16, %rdi; call _malloc
    movsd (%rsp), %xmm0; add $16, %rsp; movq $4, 0(%rax); movsd %xmm0, 8(%rax); add $8, %rax; leave; ret

.global F_alloc_array
F_alloc_array:
    push %rbp; mov %rsp, %rbp
    mov 16(%rbp), %rdi
    sar $1, %rdi
    shl $3, %rdi
    add $64, %rdi
    call new_array
    leave; ret

.global alloc_flat_array
alloc_flat_array:
    push %rbp; mov %rsp, %rbp
    sar $1, %rdi
    shl $3, %rdi
    add $64, %rdi
    call new_array
    leave; ret
