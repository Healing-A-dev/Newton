.section .data
    .global gc_threshold
    gc_threshold:    .quad 16777216       # Initial threshold: 16 MB (adaptive)
    .global min_heap_addr
    min_heap_addr:   .quad 0
    .global max_heap_addr
    max_heap_addr:   .quad 0

.section .bss
    .global current_brk
    current_brk:     .quad 0
    .global current_slab_end
    current_slab_end:.quad 0

    .global free_bins
    free_bins:       .space 256          # 32 segregated size-class bin heads (32 * 8 bytes)
    .global free_list_head
    free_list_head:  .quad 0
    .global gc_head
    gc_head:         .quad 0
    .global slabs_head
    slabs_head:      .quad 0

    .global bytes_allocated
    bytes_allocated: .quad 0

    # --- MARK-SWEEP GC STATE ---
    .global grey_stack
    grey_stack:      .space 2097152      # 2 MB grey stack (262,144 pointers)
    .global grey_count
    grey_count:      .quad 0
    .global grey_overflow
    grey_overflow:   .quad 0
    .global gc_phase
    gc_phase:        .quad 0

.weak __globals_start
.weak __globals_end

.section .data
.p_globals_start: .quad __globals_start
.p_globals_end:   .quad __globals_end

.section .text

# --- MEMORY ALLOCATOR ---
.global _malloc
_malloc:
    push %rbp
    mov %rsp, %rbp
    push %rbx
    push %r12
    push %r13
    sub $8, %rsp

    # --- INITIALIZE STACK BASE IF 0 ---
    mov __sys_stack_base(%rip), %rax
    test %rax, %rax
    jnz .Lmalloc_update_bytes
    mov %rsp, %rax
    add $65536, %rax
    mov %rax, __sys_stack_base(%rip)

.Lmalloc_update_bytes:
    mov bytes_allocated(%rip), %rax
    add %rdi, %rax
    mov %rax, bytes_allocated(%rip)

    # Trigger GC cycle if threshold exceeded
    cmp gc_threshold(%rip), %rax
    jl .Lmalloc_align

    push %rdi
    sub $8, %rsp
    call gc_collect
    add $8, %rsp
    pop %rdi

.Lmalloc_align:
    add $15, %rdi
    and $-16, %rdi
    test %rdi, %rdi
    jnz 1f
    mov $16, %rdi
1:
    mov %rdi, %r12
    lea 16(%r12), %r13                  # 16-byte metadata header [next | size]

    # Segregated size-class bin lookup:
    # Bins 0..30: exact sizes 32, 48, 64, ..., 512 (bin_idx = (r13 - 32) >> 4)
    # Bin 31: large blocks (> 512 bytes)
    lea -32(%r13), %rax
    shr $4, %rax
    cmp $30, %rax
    jbe .Lbin_exact
    mov $31, %rax

.Lbin_exact:
    lea free_bins(%rip), %rdx
    lea (%rdx, %rax, 8), %rbx           # %rbx = &free_bins[bin_idx]
    cmp $31, %rax
    je .Lsearch_large

    # O(1) pop from exact bin
    mov (%rbx), %rax
    test %rax, %rax
    jz .Lalloc_new
    mov (%rax), %rdx
    mov %rdx, (%rbx)
    mov %rax, %rbx
    mov %r13, 8(%rbx)                   # Store clean chunk size
    jmp .Linit_header_recycled

.Lsearch_large:
    mov $16, %r11                       # bound search to at most 16 hops
.Lsearch_loop:
    test %r11, %r11
    jz .Lalloc_new
    dec %r11
    mov (%rbx), %rax
    test %rax, %rax
    jz .Lalloc_new

    mov 8(%rax), %rcx
    btr $62, %rcx                       # strip any freed flag
    btr $63, %rcx                       # strip any mark bit
    cmp %r13, %rcx
    jge .Lrecycle

    lea 0(%rax), %rbx
    jmp .Lsearch_loop

.Lrecycle:
    mov 0(%rax), %rdx
    mov %rdx, (%rbx)
    mov %rax, %rbx
    mov %rcx, 8(%rbx)                   # Store clean size (flags stripped)
    jmp .Linit_header_recycled

.Lalloc_new:
    mov current_brk(%rip), %rbx
    test %rbx, %rbx
    jz .Lnew_slab

    lea (%rbx, %r13), %rdi
    cmp current_slab_end(%rip), %rdi
    jae .Lnew_slab

    mov %rdi, current_brk(%rip)
    mov %r13, 8(%rbx)
    jmp .Linit_header_fresh             # Fresh OS mmap memory is already zeroed!

.Lnew_slab:
    mov $2097152, %rsi                  # 2 MB default slab
    lea 16(%r13), %rcx
    cmp %rsi, %rcx
    jle .Ldo_mmap
    mov %rcx, %rsi

.Ldo_mmap:
    push %rsi
    mov $9, %rax                        # sys_mmap
    mov $0, %rdi                        # addr = NULL
    mov $3, %rdx                        # PROT_READ | PROT_WRITE
    mov $34, %r10                       # MAP_PRIVATE | MAP_ANONYMOUS
    mov $-1, %r8                        # fd = -1
    mov $0, %r9                         # offset = 0
    syscall
    pop %rsi

    # Update global heap address bounds
    mov min_heap_addr(%rip), %rdx
    test %rdx, %rdx
    jz .Lfirst_slab_min
    cmp %rax, %rdx
    jbe .Lcheck_max_bound
.Lfirst_slab_min:
    mov %rax, min_heap_addr(%rip)
.Lcheck_max_bound:
    lea (%rax, %rsi), %rcx              # rcx = slab_end
    mov max_heap_addr(%rip), %rdx
    cmp %rcx, %rdx
    jae .Llink_slab
    mov %rcx, max_heap_addr(%rip)

.Llink_slab:
    mov slabs_head(%rip), %rdx
    mov %rdx, 0(%rax)
    mov %rax, slabs_head(%rip)
    mov %rcx, 8(%rax)                   # 8(slab) = slab_end

    lea 16(%rax), %rbx                  # rbx = first object header in slab
    lea (%rbx, %r13), %rdi
    mov %rdi, current_brk(%rip)
    mov %rcx, current_slab_end(%rip)
    mov %r13, 8(%rbx)
    # Fall through directly to .Linit_header_fresh (mmap pages are kernel-zeroed!)

.Linit_header_fresh:
    mov gc_head(%rip), %rax
    mov %rax, 0(%rbx)
    mov %rbx, gc_head(%rip)
    lea 16(%rbx), %rax                  # User pointer = rbx + 16
    add $8, %rsp
    pop %r13
    pop %r12
    pop %rbx
    leave
    ret

.Linit_header_recycled:
    mov gc_head(%rip), %rax
    mov %rax, 0(%rbx)
    mov %rbx, gc_head(%rip)
    lea 16(%rbx), %rax                  # User pointer = rbx + 16

    # Zero-initialize recycled payload 8 bytes at a time (8x faster than rep stosb)
    mov %rax, %rdi
    mov 8(%rbx), %rcx
    sub $16, %rcx
    shr $3, %rcx
    push %rax
    xor %eax, %eax
    cld
    rep stosq
    pop %rax

    add $8, %rsp
    pop %r13
    pop %r12
    pop %rbx
    leave
    ret

.global _free
_free:
    test %rdi, %rdi
    jz .Lfree_done
    mov %rdi, %rax
    and $15, %rax
    cmp $8, %rax
    je .Lfree_user
    sub $16, %rdi                       # Malloc pointer (chunk + 16)
    jmp .Lfree_chunk
.Lfree_user:
    sub $24, %rdi                       # User pointer (chunk + 24)
.Lfree_chunk:
    btsq $62, 8(%rdi)                   # Mark bit 62: manually freed
    btrq $63, 8(%rdi)                   # Ensure unmark; gc_sweep reclaims to free_bins
.Lfree_done:
    ret

# --- FAST HEAP POINTER VALIDATION (conservative roots) ---
.global is_heap_ptr
is_heap_ptr:
    test %rdi, %rdi
    jz .Lihp_false
    test $1, %dil
    jnz .Lihp_false

    # Newton user pointers are always chunk + 24 (16-byte aligned chunk => ptr & 15 == 8)
    mov %rdi, %rax
    and $15, %eax
    cmp $8, %eax
    jne .Lihp_false

    # O(1) global heap address bounds check
    cmp min_heap_addr(%rip), %rdi
    jb .Lihp_false
    cmp max_heap_addr(%rip), %rdi
    jae .Lihp_false

    # Verify pointer falls inside one of the allocated slabs
    mov slabs_head(%rip), %rcx
.Lihp_loop:
    test %rcx, %rcx
    jz .Lihp_false
    lea 24(%rcx), %rax
    cmp %rax, %rdi
    jb .Lihp_next
    cmp 8(%rcx), %rdi
    jae .Lihp_next

    # Check low-byte type tag at user_ptr - 8 (must be 1..7)
    movzbl -8(%rdi), %edx
    cmp $1, %edx
    jl .Lihp_next
    cmp $7, %edx
    jg .Lihp_next

    # Check chunk size at user_ptr - 16 (32 <= size <= 1GB, multiple of 16)
    mov -16(%rdi), %rdx
    btr $62, %rdx
    btr $63, %rdx
    cmp $32, %rdx
    jl .Lihp_next
    cmp $1073741824, %rdx
    jg .Lihp_next
    test $15, %edx
    jnz .Lihp_next

    mov $1, %eax
    ret

.Lihp_next:
    mov 0(%rcx), %rcx
    jmp .Lihp_loop

.Lihp_false:
    xor %eax, %eax
    ret

# --- FAST INTERNAL MARKER (skips slabs_head walk for heap child pointers) ---
# Input: %rdi = candidate Newton value (int, null, .rodata ptr, or heap user_ptr)
# Preserves: %rbx, %r12-%r15, %rsi, %rcx
make_grey_fast:
    test %rdi, %rdi
    jz .Lmgf_done
    test $1, %dil
    jnz .Lmgf_done
    mov %rdi, %rax
    and $15, %eax
    cmp $8, %eax
    jne .Lmgf_done
    cmp min_heap_addr(%rip), %rdi
    jb .Lmgf_done
    cmp max_heap_addr(%rip), %rdi
    jae .Lmgf_done

    mov -16(%rdi), %rax
    bt $63, %rax
    jc .Lmgf_done                       # Already marked

    btsq $63, -16(%rdi)                 # Set mark bit 63

    # Leaf immediate blackening: strings (1), floats (4), raw buffers (7) have no children!
    movzbl -8(%rdi), %eax
    cmp $1, %eax
    je .Lmgf_done
    cmp $4, %eax
    je .Lmgf_done
    cmp $7, %eax
    je .Lmgf_done

    # Container object (2=map, 3=array, 5=view, 6=map_node): push to grey_stack
    mov grey_count(%rip), %rdx
    cmp $262140, %rdx
    jge .Lmgf_overflow
    lea grey_stack(%rip), %r8
    mov %rdi, (%r8, %rdx, 8)
    inc %rdx
    mov %rdx, grey_count(%rip)
.Lmgf_done:
    ret
.Lmgf_overflow:
    movq $1, grey_overflow(%rip)
    ret

# --- CONSERVATIVE ROOT MARKER ---
.global make_grey_conservative
make_grey_conservative:
    jmp make_grey

.global make_grey
make_grey:
    cmpq $0, gc_phase(%rip)
    jz .Lmg_ret
    test %rdi, %rdi
    jz .Lmg_ret
    test $1, %dil
    jnz .Lmg_ret

    push %rdi
    call is_heap_ptr
    pop %rdi
    test %eax, %eax
    jz .Lmg_ret

    mov -16(%rdi), %rax
    bt $63, %rax
    jc .Lmg_ret                         # Already marked

    btsq $63, -16(%rdi)                 # Mark bit 63

    # Leaf immediate blackening: strings (1), floats (4), raw buffers (7)
    movzbl -8(%rdi), %eax
    cmp $1, %eax
    je .Lmg_ret
    cmp $4, %eax
    je .Lmg_ret
    cmp $7, %eax
    je .Lmg_ret

    mov grey_count(%rip), %rdx
    cmp $262140, %rdx
    jge .Lmg_overflow

    lea grey_stack(%rip), %r8
    mov %rdi, (%r8, %rdx, 8)
    inc %rdx
    mov %rdx, grey_count(%rip)
.Lmg_ret:
    ret
.Lmg_overflow:
    movq $1, grey_overflow(%rip)
    ret

# --- SINGLE-STEP MARKER (kept exported for compatibility) ---
.global gc_step
gc_step:
    push %rbp
    mov %rsp, %rbp
    push %rbx
    push %r12

    mov grey_count(%rip), %rcx
    test %rcx, %rcx
    jz .Lstep_empty

    dec %rcx
    mov %rcx, grey_count(%rip)
    lea grey_stack(%rip), %r8
    mov (%r8, %rcx, 8), %rbx            # rbx = object user pointer

    movzbl -8(%rbx), %edx
    cmp $3, %edx
    je .Lstep_array
    cmp $2, %edx
    je .Lstep_map
    cmp $6, %edx
    je .Lstep_map_node
    cmp $5, %edx
    je .Lstep_string_view
    jmp .Lstep_done

.Lstep_array:
    mov 16(%rbx), %rsi                  # data_ptr
    test %rsi, %rsi
    jz .Lstep_done
    btsq $63, -16(%rsi)                 # Mark Tag 7 data buffer directly!
    mov 0(%rbx), %rcx                   # length
    test %rcx, %rcx
    jz .Lstep_done
.Lsa_loop:
    mov (%rsi), %rdi
    call make_grey_fast
    add $8, %rsi
    dec %rcx
    jnz .Lsa_loop
    jmp .Lstep_done

.Lstep_map:
    # Mark buckets_ptr directly if hash-indexed map (chunk_size >= 48)
    mov -16(%rbx), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Lsm_nodes
    mov 24(%rbx), %rsi
    test %rsi, %rsi
    jz .Lsm_nodes
    btsq $63, -16(%rsi)
.Lsm_nodes:
    mov 0(%rbx), %r12                   # Head of map nodes
.Lsm_loop:
    test %r12, %r12
    jz .Lstep_done
    btsq $63, -16(%r12)                 # Mark map node directly!
    mov 0(%r12), %rdi
    call make_grey_fast                 # Mark key
    mov 8(%r12), %rdi
    call make_grey_fast                 # Mark val
    mov 16(%r12), %r12
    jmp .Lsm_loop

.Lstep_map_node:
    mov 0(%rbx), %rdi
    call make_grey_fast
    mov 8(%rbx), %rdi
    call make_grey_fast
    mov 16(%rbx), %rdi
    call make_grey_fast
    jmp .Lstep_done

.Lstep_string_view:
    mov 0(%rbx), %rdi
    call make_grey_fast
    jmp .Lstep_done

.Lstep_empty:
    movq $0, gc_phase(%rip)
.Lstep_done:
    pop %r12
    pop %rbx
    leave
    ret

.global seed_roots
seed_roots:
    push %rbp
    mov %rsp, %rbp
    push %rbx
    push %r12

    mov __sys_stack_base(%rip), %r12
    mov %rsp, %rbx

.Lseed_loop:
    cmp %rbx, %r12
    jbe .Lseed_done
    mov (%rbx), %rdi
    test $1, %dil
    jnz .Lseed_next
    test %rdi, %rdi
    jz .Lseed_next
    call make_grey

.Lseed_next:
    add $8, %rbx
    jmp .Lseed_loop

.Lseed_done:
    # Scan exact global variables section if GravityVM provided __globals_start..__globals_end
    mov .p_globals_start(%rip), %rbx
    mov .p_globals_end(%rip), %r12
    test %rbx, %rbx
    jz .Lseed_globals_fallback
    cmp %rbx, %r12
    jae .Lseed_globals_loop

.Lseed_globals_fallback:
    lea gc_threshold(%rip), %r12
    mov %r12, %rbx
    sub $32768, %rbx

.Lseed_globals_loop:
    cmp %rbx, %r12
    jbe .Lseed_all_done
    mov (%rbx), %rdi
    test $1, %dil
    jnz .Lseed_globals_next
    test %rdi, %rdi
    jz .Lseed_globals_next
    call make_grey

.Lseed_globals_next:
    add $8, %rbx
    jmp .Lseed_globals_loop

.Lseed_all_done:
    pop %r12
    pop %rbx
    leave
    ret

# --- UNLINK & MUNMAP DEDICATED LARGE SLAB (> 2 MB) ---
# Input: %rdi = slab_start (chunk - 16), %rsi = slab_size (chunk_size + 16)
# Preserves: %rbx, %r12
.Lfree_large_slab:
    lea slabs_head(%rip), %r8
.Lfls_find:
    mov (%r8), %r9
    test %r9, %r9
    jz .Lfls_do_unmap
    cmp %rdi, %r9
    je .Lfls_unlink
    mov %r9, %r8
    jmp .Lfls_find
.Lfls_unlink:
    mov 0(%r9), %r10
    mov %r10, (%r8)
    # If current_slab_end pointed to this slab's end, clear bump cursor
    mov 8(%r9), %r10
    cmp current_slab_end(%rip), %r10
    jne .Lfls_do_unmap
    movq $0, current_brk(%rip)
    movq $0, current_slab_end(%rip)
.Lfls_do_unmap:
    mov $11, %rax                       # sys_munmap
    syscall
    ret

# --- SWEEP STAGE ---
.global gc_sweep
gc_sweep:
    push %rbp
    mov %rsp, %rbp
    push %rbx
    push %r12
    xor %r12, %r12                      # r12 = live_bytes
    lea gc_head(%rip), %rbx

.Lsweep_loop:
    mov (%rbx), %rax
    test %rax, %rax
    jz .Lsweep_done

    mov 8(%rax), %rcx                   # size + flags
    bt $63, %rcx
    jc .Lsweep_unmark                   # Object is marked (alive!)

    # Object is dead: unlink from gc_head
    mov 0(%rax), %rdx
    mov %rdx, (%rbx)

    btr $62, %rcx
    btr $63, %rcx

    # Dedicated large slab (> 2MB - 16): return directly to OS via munmap!
    cmp $2097136, %rcx
    ja .Lsweep_return_os

    mov %rcx, 8(%rax)
    lea -32(%rcx), %r8
    shr $4, %r8
    cmp $30, %r8
    jbe .Lsweep_push_bin
    mov $31, %r8

.Lsweep_push_bin:
    lea free_bins(%rip), %r9
    lea (%r9, %r8, 8), %r9
    mov (%r9), %r10
    mov %r10, 0(%rax)
    mov %rax, (%r9)
    jmp .Lsweep_loop

.Lsweep_return_os:
    lea -16(%rax), %rdi                 # slab_start
    lea 16(%rcx), %rsi                  # slab_size
    call .Lfree_large_slab
    jmp .Lsweep_loop

.Lsweep_unmark:
    btr $63, %rcx                       # Clear mark bit
    mov %rcx, 8(%rax)                   # Store clean size
    add %rcx, %r12                      # live_bytes += size
    lea 0(%rax), %rbx                   # Advance rbx to &current->next
    jmp .Lsweep_loop

.Lsweep_done:
    # Adaptive threshold: max(16MB, live_bytes * 2)
    shl $1, %r12
    cmp $16777216, %r12
    jge .Lset_thresh
    mov $16777216, %r12
.Lset_thresh:
    mov %r12, gc_threshold(%rip)
    movq $0, bytes_allocated(%rip)
    pop %r12
    pop %rbx
    leave
    ret

# --- FORCE FULL COLLECTION (with inlined mark worklist & overflow recovery) ---
.global gc_collect
gc_collect:
    push %rbp
    mov %rsp, %rbp
    push %rax
    push %rbx
    push %rcx
    push %rdx
    push %rsi
    push %rdi
    push %r8
    push %r9
    push %r10
    push %r11
    push %r12
    push %r13
    push %r14
    push %r15
    sub $8, %rsp

    movq $1, gc_phase(%rip)
    movq $0, grey_count(%rip)
    movq $0, grey_overflow(%rip)
    call seed_roots

    lea grey_stack(%rip), %r14

.Lforce_mark_loop:
    mov grey_count(%rip), %rcx
    test %rcx, %rcx
    jz .Lcheck_overflow

    dec %rcx
    mov %rcx, grey_count(%rip)
    mov (%r14, %rcx, 8), %rbx           # rbx = popped container user_ptr

    movzbl -8(%rbx), %edx
    cmp $3, %edx
    je .Lfm_array
    cmp $2, %edx
    je .Lfm_map
    cmp $6, %edx
    je .Lfm_map_node
    cmp $5, %edx
    je .Lfm_string_view
    jmp .Lforce_mark_loop

.Lfm_array:
    mov 16(%rbx), %rsi                  # data_ptr
    test %rsi, %rsi
    jz .Lforce_mark_loop
    btsq $63, -16(%rsi)                 # Mark Tag 7 buffer directly
    mov 0(%rbx), %rcx                   # length
    test %rcx, %rcx
    jz .Lforce_mark_loop
.Lfma_loop:
    mov (%rsi), %rdi
    call make_grey_fast
    add $8, %rsi
    dec %rcx
    jnz .Lfma_loop
    jmp .Lforce_mark_loop

.Lfm_map:
    mov -16(%rbx), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Lfmm_nodes
    mov 24(%rbx), %rsi                  # buckets_ptr
    test %rsi, %rsi
    jz .Lfmm_nodes
    btsq $63, -16(%rsi)                 # Mark Tag 7 buckets buffer directly
.Lfmm_nodes:
    mov 0(%rbx), %r12                   # head_ptr
.Lfmm_loop:
    test %r12, %r12
    jz .Lforce_mark_loop
    btsq $63, -16(%r12)                 # Mark node directly (never pushed to grey_stack!)
    mov 0(%r12), %rdi
    call make_grey_fast                 # Mark key
    mov 8(%r12), %rdi
    call make_grey_fast                 # Mark val
    mov 16(%r12), %r12
    jmp .Lfmm_loop

.Lfm_map_node:
    mov 0(%rbx), %rdi
    call make_grey_fast
    mov 8(%rbx), %rdi
    call make_grey_fast
    mov 16(%rbx), %rdi
    call make_grey_fast
    jmp .Lforce_mark_loop

.Lfm_string_view:
    mov 0(%rbx), %rdi
    call make_grey_fast
    jmp .Lforce_mark_loop

.Lcheck_overflow:
    cmpq $0, grey_overflow(%rip)
    jz .Lforce_sweep

    # Overflow recovery: scan marked containers on gc_head inline until fixpoint
    movq $0, grey_overflow(%rip)
    mov gc_head(%rip), %r13
.Lovf_scan:
    test %r13, %r13
    jz .Lforce_mark_loop
    mov 8(%r13), %rax
    bt $63, %rax
    jnc .Lovf_next
    lea 24(%r13), %rbx                  # user_ptr = chunk + 24
    movzbl -8(%rbx), %edx
    cmp $3, %edx
    je .Lovf_array
    cmp $2, %edx
    je .Lovf_map
    cmp $5, %edx
    je .Lovf_view
    cmp $6, %edx
    je .Lovf_node
    jmp .Lovf_next

.Lovf_array:
    mov 16(%rbx), %rsi
    test %rsi, %rsi
    jz .Lovf_next
    btsq $63, -16(%rsi)
    mov 0(%rbx), %rcx
    test %rcx, %rcx
    jz .Lovf_next
.Lovf_arr_l:
    mov (%rsi), %rdi
    call make_grey_fast
    add $8, %rsi
    dec %rcx
    jnz .Lovf_arr_l
    jmp .Lovf_next

.Lovf_map:
    mov -16(%rbx), %rax
    btr $63, %rax
    cmp $48, %rax
    jb .Lovf_m_nodes
    mov 24(%rbx), %rsi
    test %rsi, %rsi
    jz .Lovf_m_nodes
    btsq $63, -16(%rsi)
.Lovf_m_nodes:
    mov 0(%rbx), %r12
.Lovf_m_l:
    test %r12, %r12
    jz .Lovf_next
    btsq $63, -16(%r12)
    mov 0(%r12), %rdi
    call make_grey_fast
    mov 8(%r12), %rdi
    call make_grey_fast
    mov 16(%r12), %r12
    jmp .Lovf_m_l

.Lovf_node:
    mov 0(%rbx), %rdi
    call make_grey_fast
    mov 8(%rbx), %rdi
    call make_grey_fast
    mov 16(%rbx), %rdi
    call make_grey_fast
    jmp .Lovf_next

.Lovf_view:
    mov 0(%rbx), %rdi
    call make_grey_fast

.Lovf_next:
    mov 0(%r13), %r13
    jmp .Lovf_scan

.Lforce_sweep:
    call gc_sweep
    movq $0, gc_phase(%rip)
    movq $0, grey_count(%rip)
    add $8, %rsp
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rdi
    pop %rsi
    pop %rdx
    pop %rcx
    pop %rbx
    pop %rax
    leave
    ret
