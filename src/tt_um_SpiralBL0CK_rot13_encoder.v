
/*
 * Copyright (c) 2024 Vlad
 * SPDX-License-Identifier: Apache-2.0
 */
 
`default_nettype none
`timescale 1ns/1ps
  
// ======================================================================
// Top module (required by Tiny Tapeout). Instantiates the rot_encoder
// design below and maps it onto the TT pins.
// ======================================================================
module tt_um_SpiralBL0CK_rot13_encoder (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (1=output)
    input  wire       ena,      // design selected (can be ignored)
    input  wire       clk,      // clock
    input  wire       rst_n     // reset, active-low
);
 
    wire rs, e, d4, d5, d6, d7, led0, led1;
 
    // Instantiate the design
    rot_encoder #(
        .TIMEOUT_CYCLES(32'd40000)      // = seconds * f_clk (~10 s at 4 kHz)
    ) rot0 (
        .clk   (clk),
        .rst_n (rst_n),                 // rot_encoder inverts it internally
        .ef0   (ui_in[2]),              // scroll a..z
        .ef1   (ui_in[3]),              // commit now
        .ef2   (ui_in[4]),              // clear
        .rs    (rs),
        .e     (e),
        .d4    (d4),
        .d5    (d5),
        .d6    (d6),
        .d7    (d7),
        .led0  (led0),
        .led1  (led1)
    );
 
    // tholin LCD pinout: uo[0]=RS, uo[1]=E, uo[2..5]=D4..D7, uo[6]=LED0, uo[7]=LED1
    assign uo_out  = {led1, led0, d7, d6, d5, d4, e, rs};
 
    // Bidirectional pins are unused: drive as inputs, tie outputs to 0
    assign uio_out = 8'b0;
    assign uio_oe  = 8'b0;
 
    // Tie off unused inputs to prevent warnings
    wire _unused = &{ena, uio_in, ui_in[7:5], ui_in[1:0], 1'b0};
 
endmodule


// ======================================================================
// ROT13 encoder core: single-button letter entry + HD44780 (4-bit) LCD
// writer. Runs from a slow clock (no internal divider), tholin-namebadge
// style. Natural ports; wrapped above for Tiny Tapeout.
// ======================================================================
module rot_encoder #(
    parameter [31:0] TIMEOUT_CYCLES = 32'd40000   // = desired_seconds * f_clk
)(
    input  wire clk,
    input  wire rst_n,      // active-low reset (inverted internally)
    input  wire ef0,        // scroll current letter a..z
    input  wire ef1,        // commit now (optional)
    input  wire ef2,        // clear / restart (optional)
    output wire rs,         // LCD register select
    output reg  e,          // LCD enable
    output wire d4,
    output wire d5,
    output wire d6,
    output wire d7,
    output wire led0,       // word complete (done)
    output wire led1        // position bit 0
);
 
    wire RST = ~rst_n;      // internal active-high reset
 
    // ---- buttons: synchronize + rising-edge detect ----
    reg ef0_s, ef0_p, ef1_s, ef1_p, ef2_s, ef2_p;
    always @(posedge clk) begin
        if (RST) begin
            ef0_s <= 1'b0; ef0_p <= 1'b0;
            ef1_s <= 1'b0; ef1_p <= 1'b0;
            ef2_s <= 1'b0; ef2_p <= 1'b0;
        end else begin
            ef0_s <= ef0; ef0_p <= ef0_s;
            ef1_s <= ef1; ef1_p <= ef1_s;
            ef2_s <= ef2; ef2_p <= ef2_s;
        end
    end
    wire inc        = ef0_s & ~ef0_p;
    wire commit_now = ef1_s & ~ef1_p;
    wire clr        = ef2_s & ~ef2_p;
 
    // ---- letter-entry FSM: build a 4-letter word by index (0..25) ----
    reg [4:0]  idx;
    reg [1:0]  pos;
    reg [4:0]  w0, w1, w2, w3;
    reg        done;
    reg [31:0] tmo;
 
    wire tmo_expire = (tmo >= TIMEOUT_CYCLES);
    wire commit     = (commit_now | tmo_expire) & ~done;
 
    always @(posedge clk) begin
        if (RST || clr) begin
            idx <= 0; pos <= 0; done <= 1'b0;
            w0 <= 0; w1 <= 0; w2 <= 0; w3 <= 0; tmo <= 0;
        end else if (done) begin
            if (inc) begin
                idx <= 0; pos <= 0; done <= 1'b0;
                w0 <= 0; w1 <= 0; w2 <= 0; w3 <= 0; tmo <= 0;
            end
        end else if (inc) begin
            idx <= (idx == 5'd25) ? 5'd0 : idx + 5'd1;
            tmo <= 0;
        end else if (commit) begin
            case (pos)
                2'd0: w0 <= idx;  2'd1: w1 <= idx;
                2'd2: w2 <= idx;  2'd3: w3 <= idx;
            endcase
            idx <= 0; tmo <= 0;
            if (pos == 2'd3) done <= 1'b1;
            else            pos  <= pos + 2'd1;
        end else begin
            tmo <= tmo + 32'd1;
        end
    end
 
    assign led0 = done;
    assign led1 = pos[0];
 
    // ---- alphabet + ROT13 ----
    function [7:0] up;  input [4:0] a; up  = 8'h41 + {3'b000, a};                endfunction
    function [4:0] rot; input [4:0] n; rot = (n < 5'd13) ? n + 5'd13 : n - 5'd13; endfunction
 
    function [4:0] wsel; input [1:0] c;
        case (c) 2'd0: wsel = w0; 2'd1: wsel = w1; 2'd2: wsel = w2; default: wsel = w3; endcase
    endfunction
 
    function [7:0] line1; input [5:0] c;
        if      (c > 6'd3)                 line1 = 8'h20;
        else if (done || c < {4'b0, pos})  line1 = up(wsel(c[1:0]));
        else if (c == {4'b0, pos})         line1 = up(idx);
        else                               line1 = 8'h20;
    endfunction
    function [7:0] line2; input [5:0] c;
        if      (c > 6'd3)                 line2 = 8'h20;
        else if (done || c < {4'b0, pos})  line2 = up(rot(wsel(c[1:0])));
        else if (c == {4'b0, pos})         line2 = up(rot(idx));
        else                               line2 = 8'h20;
    endfunction
 
    // ---- HD44780 writer (4-bit), no clock divider ----
    reg  [5:0] pc;
    reg  [2:0] step;
    reg        cur_rs;
    reg  [7:0] cur_byte;
    reg  [3:0] nib_r;
 
    wire [5:0] col1 = pc - 6'd7;
    wire [5:0] col2 = pc - 6'd28;
 
    always @(*) begin
        cur_rs   = 1'b0;
        cur_byte = 8'h00;
        case (pc)
            6'd0:  cur_byte = 8'h33;
            6'd1:  cur_byte = 8'h32;
            6'd2:  cur_byte = 8'h28;
            6'd3:  cur_byte = 8'h0C;
            6'd4:  cur_byte = 8'h06;
            6'd5:  cur_byte = 8'h01;
            6'd6:  cur_byte = 8'h80;
            6'd27: cur_byte = 8'hC0;
            default: begin
                if (pc >= 6'd7 && pc <= 6'd26)       begin cur_rs = 1'b1; cur_byte = line1(col1); end
                else if (pc >= 6'd28 && pc <= 6'd47) begin cur_rs = 1'b1; cur_byte = line2(col2); end
            end
        endcase
    end
 
    assign {d7, d6, d5, d4} = nib_r;
    assign rs = cur_rs;
 
    always @(posedge clk) begin
        if (RST) begin
            pc <= 6'd0; step <= 3'd0; e <= 1'b0; nib_r <= 4'd0;
        end else begin
            case (step)
                3'd0: begin nib_r <= cur_byte[7:4]; e <= 1'b0; end
                3'd1:       e <= 1'b1;
                3'd2:       e <= 1'b0;
                3'd3: begin nib_r <= cur_byte[3:0]; e <= 1'b0; end
                3'd4:       e <= 1'b1;
                3'd5:       e <= 1'b0;
                default:    e <= 1'b0;
            endcase
            if (step == 3'd5) begin
                step <= 3'd0;
                pc   <= (pc == 6'd47) ? 6'd6 : pc + 6'd1;
            end else
                step <= step + 3'd1;
        end
    end
 
endmodule
 

