* FILE......: fio_level3.asm
* Purpose...: File I/O level 3 support 


***************************************************************
* PAB  - Peripheral Access Block
********|*****|*********************|**************************
; my_pab:
;       byte  io.op.open            ;  0    - OPEN
;       byte  io.seq.inp.dis.var    ;  1    - INPUT, VARIABLE, DISPLAY
;                                   ;         Bit 13-15 used by DSR to return
;                                   ;         file error details to DSRLNK
;       data  vrecbuf               ;  2-3  - Record buffer in VDP memory
;       byte  80                    ;  4    - Record length (80 chars maximum)
;       byte  0                     ;  5    - Character count (bytes read)
;       data  >0000                 ;  6-7  - Seek record (fixed records only)
;       byte  >00                   ;  8    - Screen offset (cassette DSR only)
; -------------------------------------------------------------
;       byte  11                    ;  9    - File descriptor length
;       text 'DSK1.MYFILE'          ; 10-.. - File descriptor name 
;                                             (Device + '.' + File name)
;       even
***************************************************************


***************************************************************
* file.open - Open File for procesing
***************************************************************
*  bl   @file.open
*       data P0,P1
*--------------------------------------------------------------
*  P0 = Address of PAB in VDP RAM
*  P1 = LSB contains File type/mode
*--------------------------------------------------------------
*  bl   @xfile.open
*
*  R0 = Address of PAB in VDP RAM
*  R1 = LSB contains File type/mode
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
********|*****|*********************|**************************
file.open:
        mov   *r11+,r0              ; Get file descriptor (P0)
        mov   *r11+,r1              ; Get file type/mode
*--------------------------------------------------------------
* Initialisation
*--------------------------------------------------------------
xfile.open:
        dect  stack
        mov   r11,*stack            ; Save return address
        ;------------------------------------------------------
        ; Initialisation
        ;------------------------------------------------------        
        li    tmp0,dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savent
        clr   *tmp0+                ; Clear @dsrlnk.savver
        clr   *tmp0                 ; Clear @dsrlnk.pabflg
        ;------------------------------------------------------
        ; Set pointer to VDP disk buffer header
        ;------------------------------------------------------        
        li    tmp1,>37D7            ; \ VDP Disk buffer header
        mov   tmp1,@>8370           ; | Pointer at Fixed scratchpad
                                    ; / location
        mov   r1,@fh.filetype       ; Set file type/mode
        clr   tmp1                  ; io.op.open
        jmp   _file.record.fop      ; Do file operation



***************************************************************
* file.close - Close currently open file
***************************************************************
*  bl   @file.close
*       data P0
*--------------------------------------------------------------
*  P0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  bl   @xfile.close
*
*  R0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
********|*****|*********************|**************************
file.close:
        mov   *r11+,r0              ; Get file descriptor (P0)
*--------------------------------------------------------------
* Initialisation
*--------------------------------------------------------------
xfile.close:
        dect  stack
        mov   r11,*stack            ; Save return address
        ;------------------------------------------------------
        ; Initialisation
        ;------------------------------------------------------        
        li    tmp0,dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savent
        clr   *tmp0+                ; Clear @dsrlnk.savver
        clr   *tmp0                 ; Clear @dsrlnk.pabflg
        ;------------------------------------------------------
        ; Set pointer to VDP disk buffer header
        ;------------------------------------------------------        
        li    tmp1,>37D7            ; \ VDP Disk buffer header
        mov   tmp1,@>8370           ; | Pointer at Fixed scratchpad
                                    ; / location
        mov   r1,@fh.filetype       ; Set file type/mode
        li    tmp1,io.op.close      ; io.op.close
        jmp   _file.record.fop      ; Do file operation



***************************************************************
* file.delete - Delete file from disk
***************************************************************
*  bl   @file.delete
*       data P0
*--------------------------------------------------------------
*  P0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  bl   @xfile.delete
*
*  R0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
********|*****|*********************|**************************
file.delete:
        mov   *r11+,r0              ; Get file descriptor (P0)
*--------------------------------------------------------------
* Initialisation
*--------------------------------------------------------------
xfile.delete:
        dect  stack
        mov   r11,*stack            ; Save return address
        ;------------------------------------------------------
        ; Initialisation
        ;------------------------------------------------------        
        li    tmp0,dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savent
        clr   *tmp0+                ; Clear @dsrlnk.savver
        clr   *tmp0                 ; Clear @dsrlnk.pabflg
        ;------------------------------------------------------
        ; Set pointer to VDP disk buffer header
        ;------------------------------------------------------        
        li    tmp1,>37D7            ; \ VDP Disk buffer header
        mov   tmp1,@>8370           ; | Pointer at Fixed scratchpad
                                    ; / location
        mov   r1,@fh.filetype       ; Set file type/mode
        li    tmp1,io.op.delete     ; io.op.delete
        jmp   _file.record.fop      ; Do file operation



***************************************************************
* file.record.read - Read record from file
***************************************************************
*  bl   @file.record.read
*       data P0
*--------------------------------------------------------------
*  P0 = Address of PAB in VDP RAM (without +9 offset!)
*--------------------------------------------------------------
*  bl   @xfile.record.read
*
*  R0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
********|*****|*********************|**************************
file.record.read:
        mov   *r11+,r0              ; Get file descriptor (P0)
*--------------------------------------------------------------
* Initialisation
*--------------------------------------------------------------
        dect  stack
        mov   r11,*stack            ; Save return address

        li    tmp1,io.op.read       ; io.op.read
        jmp   _file.record.fop      ; Do file operation
        


***************************************************************
* file.record.write - Write record to file
***************************************************************
*  bl   @file.record.write
*       data P0
*--------------------------------------------------------------
*  P0 = Address of PAB in VDP RAM (without +9 offset!)
*--------------------------------------------------------------
*  bl   @xfile.record.write
*
*  R0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
********|*****|*********************|**************************
file.record.write:
        mov   *r11+,r0              ; Get file descriptor (P0)
*--------------------------------------------------------------
* Initialisation
*--------------------------------------------------------------
        dect  stack
        mov   r11,*stack            ; Save return address

        mov   r0,tmp0               ; VDP write address (PAB byte 0)
        ai    tmp0,5                ; Position to PAB byte 5

        mov   @fh.reclen,tmp1       ; Get record length

        bl    @xvputb               ; Write character count to PAB
                                    ; \ i  tmp0 = VDP target address
                                    ; / i  tmp1 = Byte to write

        li    tmp1,io.op.write      ; io.op.write
        jmp   _file.record.fop      ; Do file operation


***************************************************************
* file.load - Load binary file into VDP memory
***************************************************************
*  bl   @file.load
*       data P0
*--------------------------------------------------------------
*  P0 = Address of PAB in VDP RAM (without +9 offset!)
*--------------------------------------------------------------
*  bl   @xfile.load
*
*  R0 = Address of PAB in VDP RAM
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
********|*****|*********************|**************************
file.load:
        mov   *r11+,r0              ; Get file descriptor (P0)
*--------------------------------------------------------------
* Initialisation
*--------------------------------------------------------------
xfile.load:
        dect  stack
        mov   r11,*stack            ; Save return address
        ;------------------------------------------------------
        ; Initialisation
        ;------------------------------------------------------        
        li    tmp0,dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savcru
        clr   *tmp0+                ; Clear @dsrlnk.savent
        clr   *tmp0+                ; Clear @dsrlnk.savver
        clr   *tmp0                 ; Clear @dsrlnk.pabflg
        ;------------------------------------------------------
        ; Set pointer to VDP disk buffer header
        ;------------------------------------------------------        
        li    tmp1,>37D7            ; \ VDP Disk buffer header
        mov   tmp1,@>8370           ; | Pointer at Fixed scratchpad
                                    ; / location
        mov   r1,@fh.filetype       ; Set file type/mode
        li    tmp1,io.op.load       ; io.op.load
        jmp   _file.record.fop      ; Do file operation


file.record.seek:
        bl     @cpu.crash           ; Not implemented, crash instead

file.image.save:
        bl     @cpu.crash           ; Not implemented, crash instead

file.rename:
        bl     @cpu.crash           ; Not implemented, crash instead

file.status:        
        bl     @cpu.crash           ; Not implemented, crash instead



***************************************************************
* _file.record.fop - File operation
***************************************************************
* Called internally via JMP/B by file operations
*--------------------------------------------------------------
*  Input:
*  r0   = Address of PAB in VDP RAM
*  r1   = File type/mode
*  tmp1 = File operation opcode
*
*  @fh.offsetopcode = >00  Data buffer in VDP RAM
*  @fh.offsetopcode = >40  Data buffer in CPU RAM
*--------------------------------------------------------------
*  Output:
*  tmp0 LSB = DSR status code (VDP PAB byte 1 bits 5-7), right aligned
*  tmp1 LSB = Copy of VDP PAB byte 5 after operation
*  tmp2 LSB = Copy of status register after operation
*--------------------------------------------------------------
*  Register usage:
*  r0, r1, tmp0, tmp1, tmp2
*--------------------------------------------------------------
*  Remarks
*  Private, only to be called from inside fio_level3 module
*  via jump or branch instruction.
*
*  Uses @waux1 for backup/restore of memory word @>8322
********|*****|*********************|**************************
_file.record.fop:
        ;------------------------------------------------------
        ; Write to PAB required?
        ;------------------------------------------------------   
        mov   r0,@fh.pab.ptr        ; Backup of pointer to current VDP PAB 
        ;------------------------------------------------------
        ; Set file opcode in VDP PAB
        ;------------------------------------------------------   
        mov   r0,tmp0               ; VDP write address (PAB byte 0)

        a     @fh.offsetopcode,tmp1 ; Inject offset for file I/O opcode
                                    ; >00 = Data buffer in VDP RAM
                                    ; >40 = Data buffer in CPU RAM

        bl    @xvputb               ; Write file I/O opcode to VDP
                                    ; \ i  tmp0 = VDP target address
                                    ; / i  tmp1 = Byte to write
        ;------------------------------------------------------
        ; Set file type/mode in VDP PAB
        ;------------------------------------------------------ 
        mov   r0,tmp0               ; VDP write address (PAB byte 0)
        inc   tmp0                  ; Next byte in PAB
        mov   @fh.filetype,tmp1     ; Get file type/mode

        bl    @xvputb               ; Write file type/mode to VDP
                                    ; \ i  tmp0 = VDP target address
                                    ; / i  tmp1 = Byte to write
        ;------------------------------------------------------
        ; Prepare for DSRLNK
        ;------------------------------------------------------ 
!       ai    r0,9                  ; Move to file descriptor length
        mov   r0,@>8356             ; Pass file descriptor to DSRLNK
*--------------------------------------------------------------
* Call DSRLINK for doing file operation
*--------------------------------------------------------------
        mov   @>8322,@waux1         ; Save word at @>8322

        mov   @dsrlnk.savcru,tmp0   ; Call optimized or standard version?
        jgt   _file.record.fop.optimized
                                    ; Optimized version

        ;------------------------------------------------------
        ; First IO call. Call standard DSRLNK
        ;------------------------------------------------------
        blwp  @dsrlnk               ; Call DSRLNK
              data >8               ; \ i  p0 = >8 (DSR)
                                    ; / o  status in VDP PAB byte 1
        jmp  _file.record.fop.pab   ; Return PAB to caller

        ;------------------------------------------------------
        ; Recurring IO call. Call optimized DSRLNK
        ;------------------------------------------------------
_file.record.fop.optimized:        
        blwp  @dsrlnk.reuse         ; Call DSRLNK

*--------------------------------------------------------------
* Return PAB details to caller
*--------------------------------------------------------------
_file.record.fop.pab:
        stst  tmp2                  ; Store status register contents in tmp2
                                    ; Upon DSRLNK return status register EQ bit
                                    ; 1 = No file error
                                    ; 0 = File error occured

        mov   @waux1,@>8322         ; Restore word at @>8322
*--------------------------------------------------------------
* Get PAB byte 5 from VDP ram into tmp1 (character count)
*--------------------------------------------------------------        
        mov   @fh.pab.ptr,tmp0      ; Get VDP address of current PAB
        ai    tmp0,5                ; Get address of VDP PAB byte 5
        bl    @xvgetb               ; VDP read PAB status byte into tmp0
        mov   tmp0,tmp1             ; Move to destination
*--------------------------------------------------------------
* Get PAB byte 1 from VDP ram into tmp0 (status code)
*--------------------------------------------------------------
; The status is read from the PAB itself, not from what DSRLNK left
; in a register: a DSR that reports an error by returning without
; "INCT R11" makes dsrlnk continue its scan of the DSR chain, and it
; then ends up reporting error 0 (bad device name) instead of the
; code the DSR wrote. Reading the PAB always gives the real code.
;
; The opcode and mode bytes are rewritten for every operation, so the
; status byte starts out clean: bits 5-7 hold this operation's result.
        mov   @fh.pab.ptr,tmp0      ; Get VDP address of current PAB
        inc   tmp0                  ; Get address of VDP PAB byte 1
        bl    @xvgetb               ; VDP read PAB status byte into tmp0

        andi  tmp0,>00e0            ; Only bits 5-7 are the status code
        srl   tmp0,5                ; Right justify the status code
*--------------------------------------------------------------
* Exit
*--------------------------------------------------------------
; If an error occured during the IO operation, then the 
; equal bit in the saved status register (=tmp2) is set to 1.
; 
; Upon return from this IO call you should basically test with:
;       coc   @wbit2,tmp2           ; Equal bit set?
;       jeq   my_file_io_handler    ; Yes, IO error occured
;
; Then look for details in the status code of VDP PAB byte 1, which
; is returned right aligned in tmp0:
;
;       ci    tmp0,io.err.<code>    ; Check for error pattern
;       jeq   my_error_handler
*--------------------------------------------------------------
_file.record.fop.exit:
        mov   *stack+,r11           ; Pop R11
        b     *r11                  ; Return to caller
