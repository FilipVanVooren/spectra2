* FILE......: keyb_engine.asm
* Purpose...: Sampled per-key keyboard engine (rom0_kscan_on = 2)
*
* Design and calibration notes: stevie/WIP-keyboard-timing.md (2026-12).
*
* The console ROM KSCAN (keyb_rkscan.asm) samples the matrix once per
* frame through a single shared edge state (>83C8) and latches one key.
* That machine is proven but has two structural blind spots, measured
* with the Stevie test harness (3080 mode, 21-char probes):
*
*   - rolls: when one key's release and the next key's press happen
*     without an all-keys-up sample in between, the shared state never
*     sees a clean release and the next press produces no event
*     (10-17 of 21 chars landed);
*   - taps: a press that does not span the once-per-frame sample is not
*     reported (18 of 21 landed at hold=1 frame).
*
* This engine replaces the ROM call with a direct CRU matrix scan and
* adds, in the kernel thread's place:
*
*   - per-key edge detection: every matrix position carries its own
*     sample history, so a new key's down-edge confirms independently
*     of any other key's state (rolls work by construction);
*   - verified debounce: a state confirms only after two agreeing
*     samples with the sample before them opposite (cur=1, prev=1,
*     pp=0 for down; mirrored for up). Bounce shorter than the sample
*     spacing can never produce two agreeing samples, so it fires
*     nothing. This matches the ROM's ~5 ms immunity class (its >0498
*     transition block is 1250 DEC iterations), but verified instead
*     of merely spaced, and without a busy-wait on the consumer path;
*   - a 3-entry event ring buffer: confirmed down-edges queue
*     {code, modifier snapshot, position}. Overflow drops newest and
*     counts (human input cannot fill 3 entries within a frame; an
*     overflow is a bug indicator, peekable at kbqovf); a pop API
*     (kbqpop) for a future multi-key drain is deliberately not
*     exported yet - the resident-region size budget is tight and
*     the shim covers v1 delivery (see WIP-keyboard-timing.md §11
*     and the size notes in the commit log);
*   - a ROM-compatible delivery shim: >8375 (delivered/held code, >FF
*     when nothing is held), >837C (>20 on a delivery frame), ANYKEY
*     (CONFIG bit 11) on delivery frames, WAUX1 mirroring RKSCAN's
*     output - so unmodified consumers (Stevie's key hook, fm.resume)
*     keep working. The shim delivers one queued event per kernel
*     thread call, popping the queue head; the queue absorbs bursts
*     the once-per-frame consumer cannot keep up with. A future
*     multi-key drain (Stevie-side) pops directly via kbqpop.
*
* Two samples per frame: sample 1 runs at the frame flag (kernel
* thread, where RKSCAN ran); sample 2 runs after a bounded ~2.8 ms
* delay, but only when a transition is in progress (any key bit
* changed since the previous sample). Idle frames cost one sample.
* The bounded delay is a bring-up trade-off: production scheduling
* should move sample 2 into the TMGR housekeeping path (WIP §6.1).
*
* Scan bit order matches the console ROM's table index (realkb):
* position j = column*8 + tmp1, tmp1 = row shift count, MSB first.
* kbcur/kbprev/kbpp hold the last three samples: bits 0-15 = columns
* 0-1, 16-31 = columns 2-3, 32-47 = columns 4-5, j ascending across
* word bits 15..0. Translation indexes the tables with the same j.
* Columns are scanned in pairs (odd first into bits 7-0, then even
* into bits 15-8); the two row bytes occupy disjoint bit ranges, so
* the pair merges with ADD (the TMS9900 has no register-register OR).
*
* State lives in scratchpad >8342->836D: free after waux3 (>8340),
* zeroed by runlib at startup, and clear of the GPL/ISR regions from
* >8370 up. Do not extend past >836F.
*
* Byte-oriented operations (MOVB/LDCR/STCR/CB) use the high byte of
* the workspace word - the convention every working module in this
* tree follows (realkb's STCR/INV/ANDI sequence, RKSCAN's >8375 read,
* the ROM's own >8375/>837C writes). The shim relies on it: code bytes
* live in the high byte of their register, exactly as realkb leaves
* them, and MOVB writes them back out.
*
* Translation tables are realkb's (Simon Koppelmann's transcription of
* the console ROM layouts), copied verbatim under kbe_ labels so the
* engine is self-contained and symbol-safe if keyb_real.asm is ever
* assembled alongside. Case handling reproduces the ROM path Stevie
* runs today (mode 0 with >83C6 = >0200: letters forced upper case);
* realkb's alpha-lock-gated variant is noted at kbe.down as the
* calibration knob if mixed case is ever wanted.
*
* Not supported (Stevie does not need them, documented for honesty):
* joystick columns (ROM modes 1/2/5), virtual keyboard (skipped in
* Stevie's build), and multi-key held semantics in the shim (kbhold
* tracks the most recent confirmed key; the queue preserves the rest).
*
* The resident `kbscan` stub the kernel thread calls (and the rkscan
* alias for Stevie's fm.resume) live on the consumer side - Stevie's
* ram.resident carries them (rom0_kscan_on = 2). This module holds
* only the engine body, placed in a spare bank by the consumer's
* bank file (stevie_b9.asm).

*---------------------------------------------------------------
* Engine state (scratchpad >8342->836D, zeroed by runlib)
*---------------------------------------------------------------
kbcur   equ   >8342                     ; 3 words: current sample raw state
kbprev  equ   >8348                     ; 3 words: previous sample
kbpp    equ   >834e                     ; 3 words: sample before previous
kbque   equ   >8354                     ; 3 entries x 4 bytes:
                                        ;   +0 code word (byte in high byte)
                                        ;   +2 mods<<8 | position
kbqh    equ   >8360                     ; queue head (next delivery index)
kbqt    equ   >8362                     ; queue tail (next push index)
kbhold  equ   >8364                     ; last confirmed key code (0 = none)
kbmods  equ   >8366                     ; bit0 shift, bit1 fctn, bit2 ctrl,
                                        ; bit3 alpha lock (active-high copy)
kbcnt   equ   >8368                     ; Bit-loop counter (memory: the
                                        ; event handlers clobber tmp2-4)
kbqovf  equ   >836a                     ; Overflow counter (sticky)
kbspend equ   >836c                     ; Transition in progress: sample 2 due

kbe.delay.count       equ  700          ; ~2.8 ms at 3 MHz (DEC/JNE loop);
                                        ; the ROM's own transition block is
                                        ; 1250 iterations (~5 ms). Calibrate
                                        ; against the hold/gap probe matrix.

*---------------------------------------------------------------
* kbe.scan - Engine entry (resident kbscan stub farjumps here)
*---------------------------------------------------------------
*  BL   @KBE.SCAN
*---------------------------------------------------------------
*  Engine entry. Placed by the consumer: Stevie assembles this
*  module into a spare bank (bank 9) and calls it from the kernel
*  thread through a small resident farjump stub (the engine body is
*  too large for the resident region - see stevie
*  WIP-keyboard-timing.md §12). The stub is the resident `kbscan`
*  entry the kernel thread calls; it farjumps here and the farjump
*  stack restores the caller's bank on return, so this routine must
*  return with B *R11 (R11 = the farjump return trampoline at entry).
*  Takes sample 1, takes sample 2 when a transition is in progress
*  (bounded settle delay), then mirrors the ROM-compatible shim.
*  Clobbers tmp0-tmp4, r0-r2, r12; leaves r13-r15 untouched.
********|*****|*********************|**************************
kbe.scan:
        dect  stack
        mov   r11,*stack                ; Save return address
        dect  stack
        mov   tmp0,*stack               ; Save tmp0
        bl    @kbsample                 ; Sample 1
        mov   @kbspend,tmp0             ; Transition in progress?
        jeq   kbe.scan.nodelay
        li    tmp0,kbe.delay.count      ; Bounded settle delay before
!       dec   tmp0                      ; sample 2: key contacts need
        jne   -!                        ; milliseconds to settle; the ROM
        bl    @kbsample                 ; blocks ~5 ms per transition the
                                        ; same way. Sample 2 confirms.
kbe.scan.nodelay:
        bl    @kbshim                   ; ROM-compatible delivery shim
        mov   *stack+,tmp0              ; Pop tmp0
        mov   *stack+,r11               ; Pop r11
        b     *r11                      ; Return to caller

*---------------------------------------------------------------
* kbsample - One matrix sample: modifiers, scan, debounce, queue
*---------------------------------------------------------------
*  BL   @KBSAMPLE
*---------------------------------------------------------------
*  Entered from kbe.scan with R11 = kbe.scan's continuation; returns with
*  B *R11. Uses r0/r1 (free per registers.equ), tmp0-tmp4, r12.
********|*****|*********************|**************************
kbsample:
        dect  stack
        mov   r11,*stack                ; Save kbe.scan's continuation: the
                                        ; three bl @kbe.bitword calls below
                                        ; clobber R11 (BL semantics), so it
                                        ; must be restored before the exit's
                                        ; B *R11 - without this the return
                                        ; jumps to the last bl's continuation
                                        ; and kbsample loops forever (measured:
                                        ; boot hang, PC cycling >6110->>616A).
        ;-------------------------------------------------------
        ; Modifier state (realkb's sequence, verbatim), snapshotted
        ; active-high into kbmods. Table priority at event time is
        ; CTRL > FCTN > SHIFT > plain. CONFIG bit 10 (alpha lock) is
        ; maintained because pane.vdpdump's ALPHA indicator reads it.
        ;-------------------------------------------------------
        szc   @wbit0,config             ; Reset bit 0 in CONFIG register
        li    r12,>0024                 ; CRU address decoder
        clr   tmp2                      ; Select column 0 for the modifier
        ldcr  tmp2,>0003                ; reads (realkb's pre-select)
        clr   r12
        clr   tmp3                      ; Modifier snapshot accumulator
        tb    >0008                     ; SHIFT key?
        jeq   kbsample.fctn
        soc   @w$0001,tmp3              ; bit0 = shift
kbsample.fctn:
        tb    >0007                     ; FCTN key?
        jeq   kbsample.ctrl
        soc   @w$0002,tmp3              ; bit1 = fctn
kbsample.ctrl:
        tb    >0009                     ; CTRL key?
        jeq   kbsample.alpha
        soc   @w$0004,tmp3              ; bit2 = ctrl
kbsample.alpha:
        ; Alpha lock (realkb realk3/realk4, verbatim): P5 selects the
        ; alpha-lock column, CRU bit 7 reads it.
        szc   @wbit10,config            ; Start from alpha lock off
        sbz   >0015                     ; Set P5
        tb    >0007                     ; ALPHA-Lock key down?
        jeq   kbsample.alphaup
        soc   @wbit10,config            ; Yes, CONFIG register bit 10=1
        soc   @w$0008,tmp3              ; bit3 = alpha lock
        jmp   kbsample.alphaend
kbsample.alphaup:
        nop                             ; (bit 10 already cleared above)
kbsample.alphaend:
        sbo   >0015                     ; Reset P5
        mov   tmp3,@kbmods              ; Snapshot for event translation
        ;-------------------------------------------------------
        ; Clear the current-sample buffer, then scan the six columns
        ; in pairs (realkb's column loop, MSB-first row order).
        ;-------------------------------------------------------
        clr   @kbcur
        clr   @kbcur+2
        clr   @kbcur+4
        sbo   >0015                     ; P5 high: alpha-lock column off
        li    tmp2,3                    ; Three column pairs: (5,4)(3,2)(1,0)
        li    tmp1,5                    ; Odd column of the current pair
kbsample.pair:
        ;--- odd column (tmp1): row byte into bits 7-0 ---
        li    r12,>24                   ; CRU address for P2-P4
        swpb  tmp1
        ldcr  tmp1,3                    ; Transfer bit combination
        swpb  tmp1
        li    r12,6                     ; CRU read address >0006
        seto  tmp3
        stcr  tmp3,8                    ; Fetch 8 rows (high byte)
        inv   tmp3                      ; Pressed = 1
        andi  tmp3,>ff00                ; Keep row byte, clear low byte
        srl   tmp3,8                    ; Logical: row byte -> bits 7-0
        mov   tmp3,tmp0                 ; Pair accumulator
        ;--- even column (tmp1-1): row byte into bits 15-8 ---
        mov   tmp1,tmp4
        dec   tmp4                      ; Even column (0, 2, 4)
        li    r12,>24
        swpb  tmp4
        ldcr  tmp4,3
        swpb  tmp4
        li    r12,6
        seto  tmp3
        stcr  tmp3,8
        inv   tmp3
        andi  tmp3,>ff00                ; Row byte in bits 15-8
        a     tmp3,tmp0                 ; Merge: disjoint bits, ADD == OR
        ;--- store the word (even column number = word offset) ---
        li    tmp3,kbcur
        a     tmp4,tmp3
        mov   tmp0,*tmp3
        ;--- next pair: odd column -= 2, countdown ---
        li    tmp3,2
        s     tmp3,tmp1                 ; tmp1 -= 2
        dec   tmp2
        jne   kbsample.pair
        ;-------------------------------------------------------
        ; Debounce: compare the three samples bit by bit (lockstep
        ; shifts, carry = the bit), j = 0..47 ascending.
        ;-------------------------------------------------------
        mov   @kbcur,r0
        mov   @kbprev,r1
        mov   @kbpp,tmp0
        clr   tmp1
        bl    @kbe.bitword              ; Word 0: j 0..15
        mov   @kbcur+2,r0
        mov   @kbprev+2,r1
        mov   @kbpp+2,tmp0
        li    tmp1,16
        bl    @kbe.bitword              ; Word 1: j 16..31
        mov   @kbcur+4,r0
        mov   @kbprev+4,r1
        mov   @kbpp+4,tmp0
        li    tmp1,32
        bl    @kbe.bitword              ; Word 2: j 32..47
        ;-------------------------------------------------------
        ; Pending flag: any bit changed since the previous sample
        ; (checked before the generations shift) -> sample 2 is due.
        ;-------------------------------------------------------
        clr   @kbspend
        mov   @kbcur,tmp1
        c     @kbprev,tmp1
        jne   kbsample.pend
        mov   @kbcur+2,tmp1
        c     @kbprev+2,tmp1
        jne   kbsample.pend
        mov   @kbcur+4,tmp1
        c     @kbprev+4,tmp1
        jeq   kbsample.nopend
kbsample.pend:
        li    tmp1,1
        mov   tmp1,@kbspend
kbsample.nopend:
        ;-------------------------------------------------------
        ; Shift generations: kbpp := kbprev, kbprev := kbcur
        ;-------------------------------------------------------
        mov   @kbprev,tmp1
        mov   tmp1,@kbpp
        mov   @kbprev+2,tmp1
        mov   tmp1,@kbpp+2
        mov   @kbprev+4,tmp1
        mov   tmp1,@kbpp+4
        mov   @kbcur,tmp1
        mov   tmp1,@kbprev
        mov   @kbcur+2,tmp1
        mov   tmp1,@kbprev+2
        mov   @kbcur+4,tmp1
        mov   tmp1,@kbprev+4
        mov   *stack+,r11               ; Restore kbe.scan's continuation
        b     *r11                      ; Return (R11 = kbe.scan's cont.)

*---------------------------------------------------------------
* kbe.bitword - Debounce 16 positions of one word
*---------------------------------------------------------------
*  BL   @KBE.BITWORD
*---------------------------------------------------------------
*  I   r0    = kbcur word, r1 = kbprev word, tmp0 = kbpp word
*      tmp1  = j base (0, 16 or 32)
*  Confirmed down (cur=1, prev=1, pp=0) -> kbe.down; confirmed up
*  (cur=0, prev=0, pp=1) -> kbe.up. The event handlers may clobber
*  tmp2-tmp4, so the bit counter lives in memory (kbcnt) and the live
*  set is r0, r1, tmp0 (samples), tmp1 (j). R11 is saved around the
*  loop: BL overwrites R11 with the loop continuation, and kbsample's
*  continuation must survive the nested calls.
********|*****|*********************|**************************
kbe.bitword:
        dect  stack
        mov   r11,*stack                ; Save kbsample's continuation
        li    tmp2,16
        mov   tmp2,@kbcnt               ; Bit counter (memory)
kbebw.loop:
        sla   r0,1                      ; curbit -> C
        joc   kbebw.c1
        ;--- cur = 0 ---
        sla   r1,1                      ; prevbit -> C
        joc   kbebw.next                ; 01x: transition, nothing yet
        sla   tmp0,1                    ; ppbit -> C
        jnc   kbebw.next                ; 000: stable up
        bl    @kbe.up                   ; 001: confirmed release
        jmp   kbebw.next
kbebw.c1:
        ;--- cur = 1 ---
        sla   r1,1
        jnc   kbebw.next                ; 10x: transition, nothing yet
        sla   tmp0,1
        joc   kbebw.next                ; 111: held, confirmed earlier
        bl    @kbe.down                 ; 110: confirmed press
kbebw.next:
        inc   tmp1                      ; Next position index
        dec   @kbcnt
        jne   kbebw.loop
        mov   *stack+,r11               ; Restore continuation
        b     *r11

*---------------------------------------------------------------
* kbe.down - Confirmed press at position j: translate and queue
*---------------------------------------------------------------
*  BL   @KBE.DOWN
*---------------------------------------------------------------
*  I   tmp1  = position j (table index)
*  Clobbers tmp2-tmp4 only (r0/r1/tmp0/tmp1 are kbe.bitword's live
*  set). Translates j through the modifier-selected table, forces
*  upper case for a-z (ROM mode-0 fidelity), records kbhold, and
*  pushes {code, mods<<8|j} onto the ring queue (drop newest on
*  overflow). Table byte 0 = modifier/discard position: no event.
********|*****|*********************|**************************
kbe.down:
        ;--- Table base: CTRL > FCTN > SHIFT > plain ---
        mov   @kbmods,tmp3
        andi  tmp3,>0004
        jeq   kbe.down.noc
        li    tmp4,kbe.ctrl
        jmp   kbe.down.got
kbe.down.noc:
        andi  tmp3,>0002
        jeq   kbe.down.nof
        li    tmp4,kbe.fctn
        jmp   kbe.down.got
kbe.down.nof:
        andi  tmp3,>0001
        jeq   kbe.down.nos
        li    tmp4,kbe.shift
        jmp   kbe.down.got
kbe.down.nos:
        li    tmp4,kbe.small
kbe.down.got:
        a     tmp1,tmp4                 ; Table address + j
        movb  *tmp4,tmp3                ; Code byte (high-byte convention)
        jeq   kbe.down.exit             ; Byte 0: discard (modifier pos.)
        ;--- Case: force upper case for a-z ---
        ; Reproduce the ROM path Stevie runs today (mode 0, >83C6 =
        ; >0200: unconditional upper case). realkb instead gated this
        ; on CONFIG bit 10 (alpha lock on -> keep the table's lower
        ; case); that is the knob if mixed case is ever wanted.
        cb    tmp3,@kbe.small+42        ; ASCII < 'a'?
        jl    kbe.down.hold
        cb    tmp3,@kbe.small+40        ; ASCII > 'z'?
        jh    kbe.down.hold
        ai    tmp3,>e000                ; ASCII - 32 -> upper case
kbe.down.hold:
        mov   tmp3,@kbhold              ; Held-key code (shim >8375 source)
        ;--- Ring queue push ---
        mov   @kbqt,tmp4                ; Old tail (tmp4 free after movb)
        mov   tmp4,tmp2
        inc   tmp2                      ; Next tail
        ci    tmp2,3
        jlt   kbe.down.nw
        clr   tmp2                      ; Wrap
kbe.down.nw:
        c     tmp2,@kbqh                ; Next vs head: full?
        jne   kbe.down.push
        inc   @kbqovf                   ; Queue full: drop newest
        b     *r11
kbe.down.push:
        mov   tmp2,@kbqt                ; Advance tail
        li    tmp2,kbque
        sla   tmp4,2                    ; Old tail * 4
        a     tmp4,tmp2                 ; Entry address
        mov   tmp3,*tmp2                ; Code word
        mov   @kbmods,tmp3
        sla   tmp3,8
        a     tmp1,tmp3                 ; | position j
        ai    tmp2,2                    ; Next word: entry is {code, mods|j},
                                        ; 4 bytes - INC would land odd and
                                        ; clobber the code word (measured:
                                        ; queue read back the mods|j word)
        mov   tmp3,*tmp2                ; mods<<8 | j word
kbe.down.exit:
        b     *r11

*---------------------------------------------------------------
* kbe.up - Confirmed release at position j
*---------------------------------------------------------------
*  BL   @KBE.UP
*---------------------------------------------------------------
*  I   tmp1  = position j
*  v1 single-key held model: any confirmed release clears kbhold
*  (the shim then reports >8375 = >FF). Multi-key held semantics
*  belong to the queue-based drain, not to the shim.
********|*****|*********************|**************************
kbe.up:
        clr   @kbhold                   ; Released: no key held
        b     *r11

*---------------------------------------------------------------
* kbshim - ROM-compatible delivery shim
*---------------------------------------------------------------
*  BL   @KBSHIM
*---------------------------------------------------------------
*  Runs after the last sample of the frame. Delivers at most one
*  queued event (pop head), then mirrors the RKSCAN/ROM observable
*  state so unmodified consumers behave exactly as before:
*    >8375 = delivered code, else held code, else >FF (no key)
*    >837C = >20 on a delivery frame, else 0
*    ANYKEY (CONFIG bit 11) set on a delivery frame (consumers clear)
*    WAUX1 = (>8375 byte) << 8 (RKSCAN's verbatim sequence)
********|*****|*********************|**************************
kbshim:
        ;--- Deliver one queued event, if any ---
        clr   tmp0                      ; Delivered flag
        mov   @kbqh,tmp1
        c     tmp1,@kbqt
        jeq   kbshim.nodeliv
        li    tmp4,kbque
        sla   tmp1,2
        a     tmp1,tmp4                 ; Entry address
        mov   *tmp4,tmp2                ; Event code word
        mov   @kbqh,tmp1                ; Reload head: the SLA above shifted
                                        ; the register, so increment it now
                                        ; (INC on head*4 wrapped head to 0
                                        ; for any head>0 - measured: head
                                        ; ping-ponged 0<->1, re-delivering
                                        ; the same events forever)
        inc   tmp1
        ci    tmp1,3
        jlt   kbshim.hw
        clr   tmp1
kbshim.hw:
        mov   tmp1,@kbqh                ; Advance head
        seto  tmp0                      ; Delivered = 1
kbshim.nodeliv:
        ;--- >8375: delivered code, else held code, else >FF ---
        mov   @kbhold,tmp3
        jeq   kbshim.nokey
        mov   tmp0,tmp1
        jeq   kbshim.store              ; Not delivered: keep held code
        mov   tmp2,tmp3                 ; Delivered: use event code
        jmp   kbshim.store
kbshim.nokey:
        mov   tmp0,tmp3
        jeq   kbshim.setff
        mov   tmp2,tmp3                 ; Delivered despite kbhold = 0
        jmp   kbshim.store
kbshim.setff:
        seto  tmp3                      ; >FFFF: MOVB writes >FF
kbshim.store:
        movb  tmp3,@>8375
        ;--- >837C: >20 on delivery frames ---
        clr   tmp3
        mov   tmp0,tmp1
        jeq   kbshim.store7c
        li    tmp3,>2000                ; ROM's new-key status pattern
kbshim.store7c:
        movb  tmp3,@>837C
        ;--- ANYKEY on delivery frames ---
        mov   tmp0,tmp1
        jeq   kbshim.nowake
        soc   @wbit11,config            ; Set ANYKEY (consumers clear it)
kbshim.nowake:
        ;--- WAUX1 (RKSCAN's verbatim sequence) ---
        movb  @>8375,tmp1
        srl   tmp1,8
        mov   tmp1,@waux1
        b     *r11

*---------------------------------------------------------------
* Translation tables - realkb's, verbatim (48 bytes each:
* 6 columns x 8 rows, byte per position; 0 = discard/modifier).
* Index = j = column*8 + row shift count, MSB first.
*---------------------------------------------------------------
kbe.small:
        data  >ff00,>0000,>ff0d,>203D
        text  'xws29ol.'
        text  'ced38ik,'
        text  'vrf47ujm'
        text  'btg56yhn'
        text  'zqa10p;/'
kbe.shift:
        data  >ff00,>0000,>ff0d,>202B
        text  'XWS@(OL>'
        text  'CED#*IK<'
        text  'VRF$&UJM'
        text  'BTG%^YHN'
        text  'ZQA!)P:-'
kbe.fctn:
        data  >ff00,>0000,>ff0d,>2005
        data  >0a7e,>0804,>0f27,>c2B9
        data  >600b,>0907,>063f,>c1B8
        data  >7f5b,>7b02,>015f,>c0C3
        data  >be5d,>7d0e,>0cc6,>bfC4
        data  >5cb9,>7c03,>bc22,>bdBA
kbe.ctrl:
        data  >ff00,>0000,>ff0d,>f09D
        data  >9897,>93b2,>9f8f,>8c9B
        data  >8385,>84b3,>9e89,>8b80
        data  >9692,>86b4,>b795,>8a8D
        data  >8294,>87b5,>b698,>888E
        data  >9a91,>81b1,>b090,>9cBB
