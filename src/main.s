; main.s - STM32F103C8T6 firmware for Krispo (ECE 3730, Fall 2026)
; Written in ARM Thumb-2 assembly for Keil uVision MDK-ARM

        AREA    KrispoData, DATA, READWRITE
        ALIGN
estop_flag      DCB     0               ; 1 = Emergency stop latched
pin_state       DCB     0               ; 0=idle, 1='A', 2='B', 3=unlocked
led_state       DCB     0               ; Current PA0 chest LED state
step_idx        DCB     0               ; Current index (0..3) in step_table
lfsr_seed       DCW     0xACE1          ; 16-bit Galois LFSR seed for GWO
        ALIGN
wolves          SPACE   12              ; 6 wolves x 16-bit Q8 fixed-point pos

        AREA    KrispoCode, CODE, READONLY
        EXPORT  __main
        EXPORT  EXTI9_5_IRQHandler

RCC_APB2ENR     EQU     0x40021018
RCC_APB1ENR     EQU     0x4002101C

GPIOA_CRL       EQU     0x40010800
GPIOA_ODR       EQU     0x4001080C

GPIOB_CRL       EQU     0x40010C00
GPIOB_CRH       EQU     0x40010C04
GPIOB_IDR       EQU     0x40010C08
GPIOB_ODR       EQU     0x40010C0C

GPIOC_CRH       EQU     0x40011004
GPIOC_ODR       EQU     0x4001100C

ADC1_SR         EQU     0x40012400
ADC1_CR2        EQU     0x40012408
ADC1_SMPR2      EQU     0x40012410
ADC1_SQR3       EQU     0x40012434
ADC1_DR         EQU     0x4001244C

TIM3_CR1        EQU     0x40000400
TIM3_CCMR1      EQU     0x40000418
TIM3_CCER       EQU     0x40000420
TIM3_PSC        EQU     0x40000428
TIM3_ARR        EQU     0x4000042C
TIM3_CCR2       EQU     0x40000438

AFIO_EXTICR2    EQU     0x4001000C
EXTI_IMR        EQU     0x40010400
EXTI_FTSR       EQU     0x4001040C
EXTI_PR         EQU     0x40010414
NVIC_ISER0      EQU     0xE000E100

step_table      DCB     0x03, 0x06, 0x0C, 0x09
keymap_table    DCB     '1','2','3','A'
                DCB     '4','5','6','B'
                DCB     '7','8','9','C'
                DCB     '*','0','#','D'
        ALIGN

; Main Entry Point

__main
        BL      hw_init                 ; Initialize SRAM, clocks, and peripherals
        BL      boot_blink              ; Blink PA0 chest LED twice on startup

main_loop
        ; 1. Check if E-Stop interrupt latched alarm state
        LDR     r0, =estop_flag
        LDRB    r1, [r0]
        CMP     r1, #1
        BEQ     handle_estop

        ; 2. Function 1: Live Slide Potentiometer (PA6) -> Arm PWM (PA7)
        BL      update_arm_pwm

        ; 3. Functions 2 & 3: Scan 4x4 Matrix Keypad
        BL      scan_keypad
        CMP     r0, #0
        BEQ     check_buttons
        BL      process_key

check_buttons
        ; 4. Function 4: Poll Blue Button (PB6, active-low) for Patrol
        LDR     r0, =GPIOB_IDR
        LDR     r1, [r0]
        TST     r1, #0x0040             ; Bit 6 = PB6
        BNE     check_gwo_btn
        BL      run_patrol
        B       main_loop

check_gwo_btn
        ; 5. Function 6: Poll White Button (PB5, active-low) for GWO Bonus
        LDR     r0, =GPIOB_IDR
        LDR     r1, [r0]
        TST     r1, #0x0020             ; Bit 5 = PB5
        BNE     main_loop
        BL      run_gwo
        B       main_loop

; Emergency Stop Recovery Loop (Waits for '*' key on Keypad)

handle_estop
        LDR     r0, =GPIOA_ODR          ; Toggle chest LED (PA0) as alarm
        LDR     r1, [r0]
        EOR     r1, r1, #0x01
        STR     r1, [r0]
        MOV     r0, #120
        BL      delay_ms

        BL      scan_keypad
        CMP     r0, #'*'                ; Clear alarm only when '*' is pressed
        BNE     main_loop

        LDR     r0, =estop_flag
        MOV     r1, #0
        STRB    r1, [r0]
        LDR     r0, =GPIOA_ODR          ; Turn off chest alarm LED
        LDR     r1, [r0]
        BIC     r1, r1, #0x01
        STR     r1, [r0]
        B       main_loop

; Hardware Initialization Subroutine

hw_init
        PUSH    {lr}
        ; Clear SRAM state variables
        MOV     r1, #0
        LDR     r0, =estop_flag
        STRB    r1, [r0]
        LDR     r0, =pin_state
        STRB    r1, [r0]
        LDR     r0, =led_state
        STRB    r1, [r0]
        LDR     r0, =step_idx
        STRB    r1, [r0]

        ; Enable APB2 clocks: AFIO, GPIOA, GPIOB, GPIOC, ADC1
        LDR     r0, =RCC_APB2ENR
        LDR     r1, =0x0000021D
        STR     r1, [r0]
        LDR     r1, [r0]

        ; Enable APB1 clock: TIM3
        LDR     r0, =RCC_APB1ENR
        MOV     r1, #0x02
        STR     r1, [r0]
        LDR     r1, [r0]

        ; Configure GPIOA: PA0..PA4 out, PA6 analog, PA7 AF-PP
        LDR     r0, =GPIOA_CRL
        LDR     r1, =0xA0222222
        STR     r1, [r0]
        LDR     r0, =GPIOA_ODR
        MOV     r1, #0x1E               ; Keypad rows PA1..PA4 idle high
        STR     r1, [r0]

        ; Configure GPIOB: PB5..PB11 pull-up inputs, PB12..PB15 outputs
        LDR     r0, =GPIOB_CRL
        LDR     r1, =0x88800000
        STR     r1, [r0]
        LDR     r0, =GPIOB_CRH
        LDR     r1, =0x22228888
        STR     r1, [r0]
        LDR     r0, =GPIOB_ODR
        LDR     r1, =0x00000FE0         ; Enable internal pull-ups on PB5..PB11
        STR     r1, [r0]

        ; Configure GPIOC: PC13 output (active-low onboard LED)
        LDR     r0, =GPIOC_CRH
        LDR     r1, =0x00200000
        STR     r1, [r0]
        LDR     r0, =GPIOC_ODR
        MOV     r1, #0x2000             ; PC13 = 1 (off)
        STR     r1, [r0]

        ; Configure ADC1 on Channel 6 (PA6)
        LDR     r0, =ADC1_SMPR2
        LDR     r1, =0x00140000         ; 55.5 cycles sample time
        STR     r1, [r0]
        LDR     r0, =ADC1_SQR3
        MOV     r1, #6
        STR     r1, [r0]
        LDR     r0, =ADC1_CR2
        MOV     r1, #0x01               ; Wake ADC1 from power-down
        STR     r1, [r0]
        MOV     r0, #5
        BL      delay_ms
        LDR     r0, =ADC1_CR2
        MOV     r1, #0x05               ; Start calibration (CAL=1, ADON=1)
        STR     r1, [r0]
cal_wait
        LDR     r1, [r0]
        TST     r1, #0x04
        BNE     cal_wait
        MOV     r1, #0x03               ; Continuous conversion mode (CONT=1, ADON=1)
        STR     r1, [r0]

        ; Configure TIM3_CH2 for 1 kHz PWM (PSC=7, ARR=999 at 8 MHz HSI)
        LDR     r0, =TIM3_PSC
        MOV     r1, #7
        STR     r1, [r0]
        LDR     r0, =TIM3_ARR
        LDR     r1, =999
        STR     r1, [r0]
        LDR     r0, =TIM3_CCR2
        MOV     r1, #0
        STR     r1, [r0]
        LDR     r0, =TIM3_CCMR1
        LDR     r1, =0x00006800         ; PWM mode 1 + preload enable
        STR     r1, [r0]
        LDR     r0, =TIM3_CCER
        MOV     r1, #0x10               ; Enable CC2E output
        STR     r1, [r0]
        LDR     r0, =TIM3_CR1
        MOV     r1, #0x01               ; Start timer
        STR     r1, [r0]

        ; Configure EXTI7 on PB7 (Falling edge)
        LDR     r0, =AFIO_EXTICR2
        LDR     r1, =0x00001000         ; Map PB7 to EXTI7
        STR     r1, [r0]
        LDR     r0, =EXTI_IMR
        MOV     r1, #0x0080
        STR     r1, [r0]
        LDR     r0, =EXTI_FTSR
        MOV     r1, #0x0080
        STR     r1, [r0]
        LDR     r0, =NVIC_ISER0
        LDR     r1, =0x00800000         ; Enable IRQ 23 (EXTI9_5)
        STR     r1, [r0]
        POP     {pc}

; Function 1: Live Slide Potentiometer to Arm PWM

update_arm_pwm
        LDR     r0, =ADC1_DR
        LDR     r1, [r0]
        LDR     r2, =0x0FFF
        AND     r1, r1, r2
        CMP     r1, #180                ; Deadzone cutoff
        BLT     arm_stop
        MOV     r2, #1000
        MUL     r1, r1, r2
        LSR     r1, r1, #12
        LDR     r0, =TIM3_CCR2
        STR     r1, [r0]
        BX      lr
arm_stop
        MOV     r1, #0
        LDR     r0, =TIM3_CCR2
        STR     r1, [r0]
        BX      lr

; Function 2: Stepper Motor Head Rotation (r0 = steps, r1 = dir: 0=CW, 1=CCW)

step_head
        PUSH    {r4-r7, lr}
        MOV     r4, r0                  ; Remaining step count
        MOV     r5, r1                  ; Direction
step_loop
        CMP     r4, #0
        BEQ     step_done
        LDR     r0, =estop_flag         ; Abort immediately if E-Stop pressed
        LDRB    r0, [r0]
        CMP     r0, #1
        BEQ     step_done

        LDR     r6, =step_idx
        LDRB    r7, [r6]
        CMP     r5, #0
        ADDEQ   r7, r7, #1
        SUBNE   r7, r7, #1
        AND     r7, r7, #0x03
        STRB    r7, [r6]

        LDR     r2, =step_table
        LDRB    r3, [r2, r7]
        LSL     r3, r3, #12
        LDR     r0, =GPIOB_ODR
        LDR     r1, [r0]
        BIC     r1, r1, #0xF000
        ORR     r1, r1, r3
        STR     r1, [r0]

        MOV     r0, #3                  ; 3 ms per full step
        BL      delay_ms
        SUBS    r4, r4, #1
        B       step_loop
step_done
        LDR     r0, =GPIOB_ODR          ; De-energize coils when idle
        LDR     r1, [r0]
        BIC     r1, r1, #0xF000
        STR     r1, [r0]
        POP     {r4-r7, pc}

; Function 3: 4x4 Keypad Scanner & Command Decoder

scan_keypad
        PUSH    {r4-r7, lr}
        MOV     r4, #0                  ; Row index 0..3
row_loop
        CMP     r4, #4
        BEQ     no_key
        ; Drive active row (PA1..PA4) low, others high
        MOV     r5, #0x1E
        MOV     r6, #2
        LSL     r6, r6, r4              ; 1 << (row + 1)
        BIC     r5, r5, r6
        LDR     r0, =GPIOA_ODR
        LDR     r1, [r0]
        BIC     r1, r1, #0x1E
        ORR     r1, r1, r5
        STR     r1, [r0]

        MOV     r0, #2                  ; Settling time
        BL      delay_ms

        LDR     r0, =GPIOB_IDR
        LDR     r1, [r0]
        LSR     r1, r1, #8              ; Columns are on PB8..PB11
        AND     r1, r1, #0x0F
        CMP     r1, #0x0F
        BNE     key_found
        ADD     r4, r4, #1
        B       row_loop

key_found
        MOV     r7, #0                  ; Column index 0..3
col_loop
        TST     r1, #0x01
        BEQ     decode_key
        LSR     r1, r1, #1
        ADD     r7, r7, #1
        CMP     r7, #4
        BLT     col_loop
        B       no_key

decode_key
        LSL     r4, r4, #2              ; index = row*4 + col
        ADD     r4, r4, r7
        LDR     r2, =keymap_table
        LDRB    r6, [r2, r4]
        MOV     r0, #35                 ; Debounce delay
        BL      delay_ms
        MOV     r0, r6
        POP     {r4-r7, pc}

no_key
        MOV     r0, #0
        POP     {r4-r7, pc}

process_key
        PUSH    {r4, lr}
        MOV     r4, r0
        CMP     r4, #'1'
        BEQ     cmd_head_cw
        CMP     r4, #'2'
        BEQ     cmd_head_ccw
        CMP     r4, #'3'
        BEQ     cmd_toggle_led
        B       check_pin

cmd_head_cw
        LDR     r0, =1024               ; 180 degrees CW
        MOV     r1, #0
        BL      step_head
        POP     {r4, pc}

cmd_head_ccw
        LDR     r0, =1024               ; 180 degrees CCW
        MOV     r1, #1
        BL      step_head
        POP     {r4, pc}

cmd_toggle_led
        LDR     r0, =GPIOA_ODR
        LDR     r1, [r0]
        EOR     r1, r1, #0x01
        STR     r1, [r0]
        POP     {r4, pc}

check_pin
        LDR     r1, =pin_state
        LDRB    r2, [r1]
        CMP     r2, #0
        BEQ     pin_s0
        CMP     r2, #1
        BEQ     pin_s1
        CMP     r2, #2
        BEQ     pin_s2
        MOV     r2, #0
        STRB    r2, [r1]
        POP     {r4, pc}
pin_s0
        CMP     r4, #'A'
        MOVEQ   r2, #1
        MOVNE   r2, #0
        STRB    r2, [r1]
        POP     {r4, pc}
pin_s1
        CMP     r4, #'B'
        MOVEQ   r2, #2
        MOVNE   r2, #0
        STRB    r2, [r1]
        POP     {r4, pc}
pin_s2
        CMP     r4, #'C'
        BNE     pin_reset
        MOV     r2, #0
        STRB    r2, [r1]
        BL      unlock_salute
        POP     {r4, pc}
pin_reset
        MOV     r2, #0
        STRB    r2, [r1]
        POP     {r4, pc}

unlock_salute
        PUSH    {r4, lr}
        MOV     r4, #4                  ; 4 LED blinks
salute_blink
        LDR     r0, =GPIOA_ODR
        LDR     r1, [r0]
        ORR     r1, r1, #0x01
        STR     r1, [r0]
        MOV     r0, #100
        BL      delay_ms
        LDR     r0, =GPIOA_ODR
        LDR     r1, [r0]
        BIC     r1, r1, #0x01
        STR     r1, [r0]
        MOV     r0, #100
        BL      delay_ms
        SUBS    r4, r4, #1
        BNE     salute_blink

        LDR     r0, =TIM3_CCR2          ; Arm wave
        LDR     r1, =750
        STR     r1, [r0]
        MOV     r0, #400
        BL      delay_ms
        LDR     r0, =TIM3_CCR2
        MOV     r1, #0
        STR     r1, [r0]

        LDR     r0, =256                ; 45-degree head salute
        MOV     r1, #0
        BL      step_head
        POP     {r4, pc}

; Function 4: Autonomous Patrol Sequence (Blue Button PB6)

run_patrol
        PUSH    {lr}
        BL      boot_blink
        ; Stage 1: 40% arm speed, 90 deg CW head sweep
        LDR     r0, =TIM3_CCR2
        LDR     r1, =400
        STR     r1, [r0]
        LDR     r0, =512
        MOV     r1, #0
        BL      step_head

        ; Stage 2: 75% arm speed, 180 deg CCW head sweep
        LDR     r0, =TIM3_CCR2
        LDR     r1, =750
        STR     r1, [r0]
        LDR     r0, =1024
        MOV     r1, #1
        BL      step_head

        ; Stage 3: 100% arm speed, 90 deg CW return to center
        LDR     r0, =TIM3_CCR2
        LDR     r1, =999
        STR     r1, [r0]
        LDR     r0, =512
        MOV     r1, #0
        BL      step_head

        LDR     r0, =TIM3_CCR2
        MOV     r1, #0
        STR     r1, [r0]
        POP     {pc}

; Function 5: Hardware Emergency Stop ISR (Yellow Button PB7 -> EXTI7)

EXTI9_5_IRQHandler
        LDR     r0, =EXTI_PR
        MOV     r1, #0x0080
        STR     r1, [r0]
        LDR     r0, =TIM3_CCR2
        MOV     r1, #0
        STR     r1, [r0]
        LDR     r0, =GPIOB_ODR
        LDR     r1, [r0]
        BIC     r1, r1, #0xF000
        STR     r1, [r0]
        LDR     r0, =estop_flag
        MOV     r1, #1
        STRB    r1, [r0]
        BX      lr

; Function 6 (Bonus): Grey Wolf Optimization (White Button PB5, Q8 Fixed-Point)

run_gwo
        PUSH    {r4-r11, lr}
        ; Sample ADC1 target and normalize to [0..255]
        LDR     r0, =ADC1_DR
        LDR     r4, [r0]
        LDR     r1, =0x0FFF
        AND     r4, r4, r1
        LSR     r4, r4, #4              ; r4 = Target T (0..255)

        ; Initialize 6 wolves in Q8 format across [0..255]
        LDR     r5, =wolves
        MOV     r0, #20
        STRH    r0, [r5, #0]
        MOV     r0, #68
        STRH    r0, [r5, #2]
        MOV     r0, #115
        STRH    r0, [r5, #4]
        MOV     r0, #162
        STRH    r0, [r5, #6]
        MOV     r0, #205
        STRH    r0, [r5, #8]
        MOV     r0, #245
        STRH    r0, [r5, #10]

        MOV     r6, #0                  ; Iteration t = 0..15
gwo_iter
        CMP     r6, #16
        BEQ     gwo_apply

        ; Find Alpha wolf (minimum |Xi - T|)
        MOV     r7, #0                  ; Index i
        LDR     r8, =0x7FFF             ; Best fitness
        MOV     r9, #128                ; Alpha position
find_alpha
        CMP     r7, #6
        BEQ     update_pack
        LSL     r0, r7, #1
        LDRH    r1, [r5, r0]
        SUBS    r2, r1, r4
        RSBMI   r2, r2, #0              ; |Xi - T|
        CMP     r2, r8
        MOVLT   r8, r2
        MOVLT   r9, r1
        ADD     r7, r7, #1
        B       find_alpha

update_pack
        ; Encircling coefficient a = 256 - (t * 16) in Q8
        MOV     r10, #256
        LSL     r0, r6, #4
        SUB     r10, r10, r0

        MOV     r7, #0
wolf_loop
        CMP     r7, #6
        BEQ     pulse_pc13
        BL      lfsr_next               ; r0 = pseudo-random byte 0..255
        SUB     r1, r0, #128            ; Signed perturbation
        MUL     r1, r1, r10
        ASR     r1, r1, #8              ; Scale by a
        LSL     r2, r7, #1
        LDRH    r3, [r5, r2]
        ADD     r3, r3, r9              ; Move toward Alpha leader
        ASR     r3, r3, #1
        ADD     r3, r3, r1
        CMP     r3, #0
        MOVLT   r3, #0
        CMP     r3, #255
        MOVGT   r3, #255
        STRH    r3, [r5, r2]
        ADD     r7, r7, #1
        B       wolf_loop

pulse_pc13
        LDR     r0, =GPIOC_ODR          ; Pulse onboard PC13 LED each iteration
        LDR     r1, [r0]
        EOR     r1, r1, #0x2000
        STR     r1, [r0]
        MOV     r0, #45
        BL      delay_ms
        ADD     r6, r6, #1
        B       gwo_iter

gwo_apply
        ; Map final Alpha position r9 (0..255) to PWM and Head Angle
        MOV     r0, #999
        MUL     r1, r9, r0
        LSR     r1, r1, #8
        LDR     r0, =TIM3_CCR2
        STR     r1, [r0]

        LSL     r0, r9, #2              ; 0..1020 stepper steps (0..180 deg)
        MOV     r1, #0
        BL      step_head

        LDR     r0, =TIM3_CCR2          ; Stop arm after demonstration move
        MOV     r1, #0
        STR     r1, [r0]
        POP     {r4-r11, pc}

; Utility Subroutines (LFSR Random Generator, Boot Blink, Millisecond Delay)

lfsr_next
        LDR     r1, =lfsr_seed
        LDRH    r0, [r1]
        LSRS    r0, r0, #1
        LDR     r2, =0xB400
        EORCS   r0, r0, r2
        STRH    r0, [r1]
        AND     r0, r0, #0xFF
        BX      lr

boot_blink
        PUSH    {r4, lr}
        MOV     r4, #2
bb_loop
        LDR     r0, =GPIOA_ODR
        LDR     r1, [r0]
        ORR     r1, r1, #0x01
        STR     r1, [r0]
        MOV     r0, #120
        BL      delay_ms
        LDR     r0, =GPIOA_ODR
        LDR     r1, [r0]
        BIC     r1, r1, #0x01
        STR     r1, [r0]
        MOV     r0, #120
        BL      delay_ms
        SUBS    r4, r4, #1
        BNE     bb_loop
        POP     {r4, pc}

delay_ms
        LDR     r1, =2000               ; ~1 ms at 8 MHz HSI
d_inner
        SUBS    r1, r1, #1
        BNE     d_inner
        SUBS    r0, r0, #1
        BNE     delay_ms
        BX      lr

        END
