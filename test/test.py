# SPDX-FileCopyrightText: © 2024 Vlad
# SPDX-License-Identifier: Apache-2.0
#
# Drives the ROT13 encoder, decodes the HD44780 stream on uo_out, and checks
# that entering a 4-letter word prints it (line 1) over its ROT13 (line 2).

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles

# ui_in bit assignments (tholin namebadge pinout)
EF0 = 2   # scroll letter a..z
EF1 = 3   # commit-now (skip the wait) -> used to keep the test fast
EF2 = 4   # clear / restart

WORD = "vlad"                       # change this to test any 4-letter word


def rot13(ch):
    return chr((ord(ch.lower()) - ord("a") + 13) % 26 + ord("A"))


class LCD:
    """Minimal HD44780 model: reconstructs DDRAM from the 4-bit write stream."""
    def __init__(self):
        self.mem = [0x20] * 128     # spaces
        self.addr = 0
        self.hi = None              # pending high nibble

    def byte(self, rs, val):
        if rs == 0:                 # command
            if val & 0x80:          # set DDRAM address
                self.addr = val & 0x7F
            elif val == 0x01:       # clear display
                self.mem = [0x20] * 128
                self.addr = 0
            elif val in (0x02, 0x03):   # return home
                self.addr = 0
            # function/entry/display-control commands: no effect on content
        else:                       # data
            self.mem[self.addr & 0x7F] = val
            self.addr = (self.addr + 1) & 0x7F

    def line(self, base, n):
        return "".join(chr(self.mem[(base + i) & 0x7F]) for i in range(n))


async def lcd_monitor(dut, lcd):
    """Capture the data nibble while E is high; commit it on E's falling edge."""
    prev_e = 0
    held_nib = 0
    held_rs = 0
    while True:
        await RisingEdge(dut.clk)
        try:
            o = int(dut.uo_out.value)
        except ValueError:
            prev_e = 0
            continue
        e = (o >> 1) & 1
        nib = (o >> 2) & 0xF        # uo_out[2..5] = D4..D7 -> nibble value
        if e == 1:                  # data is valid while E is asserted
            held_nib = nib
            held_rs = o & 1
        if prev_e == 1 and e == 0:  # falling edge latches the byte
            if lcd.hi is None:
                lcd.hi = held_nib
            else:
                lcd.byte(held_rs, (lcd.hi << 4) | held_nib)
                lcd.hi = None
        prev_e = e


async def pulse(dut, bit, n=1):
    """Press a button n times (edge-detected: one press = one action)."""
    for _ in range(n):
        dut.ui_in.value = (1 << bit)
        await ClockCycles(dut.clk, 2)
        dut.ui_in.value = 0
        await ClockCycles(dut.clk, 4)


async def enter_letter(dut, ch):
    """Scroll EF0 up to letter `ch`, then commit with EF1."""
    idx = ord(ch.lower()) - ord("a")
    assert 0 <= idx <= 25, f"letters a-z only, got {ch!r}"
    await pulse(dut, EF0, idx)      # scroll a -> ch
    await pulse(dut, EF1, 1)        # commit this letter, advance
    await ClockCycles(dut.clk, 5)


@cocotb.test()
async def test_rot13(dut):
    dut._log.info("Start")
    # Slow clock (the design has no internal divider). 10 us = 100 kHz.
    cocotb.start_soon(Clock(dut.clk, 10, unit="us").start())

    lcd = LCD()
    cocotb.start_soon(lcd_monitor(dut, lcd))

    # Reset
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)

    # Enter the word, letter by letter
    for ch in WORD[:4]:
        await enter_letter(dut, ch)

    # Let the display refresh a couple of frames with the final word
    await ClockCycles(dut.clk, 800)

    expected1 = WORD[:4].upper()
    expected2 = "".join(rot13(c) for c in WORD[:4])

    line1 = lcd.line(0x00, len(expected1))
    line2 = lcd.line(0x40, len(expected2))
    dut._log.info(f"LCD  line1={line1!r}  line2={line2!r}")

    assert line1 == expected1, f"line 1: expected {expected1!r}, got {line1!r}"
    assert line2 == expected2, f"line 2: expected {expected2!r}, got {line2!r}"

    # Wrapper contract + done flag (LED0 = uo_out[6])
    assert int(dut.uio_out.value) == 0, "uio_out must be 0"
    assert int(dut.uio_oe.value) == 0, "uio_oe must be 0"
    assert (int(dut.uo_out.value) >> 6) & 1 == 1, "LED0 (done) should be high"

    dut._log.info(f"PASS: {expected1} -> {expected2}")
