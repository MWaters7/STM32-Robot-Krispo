# STM32-Robot-Krispo
Project for my embedded systems course. A robot written entirely in assembly.

# Krispo (STM32F103 Robot)

ECE 3730 project. Written in ARM Thumb-2 assembly in Keil uVision for a STM32F103C8T6 Blue Pill.

Demo video: https://youtu.be/5dZrfMYrdd8

## Contents
- `src/main.s` has the full assembly firmware (startup init, main loop, keypad scan, stepper and DC motor control, E-Stop interrupt, and fixed-point Grey Wolf Optimization).
- `docs/ECE3730_Waters_Krispo_Report.pdf` has the block diagram, schematic, pin map, BOM, bench test numbers, and project writeup.
