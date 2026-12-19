// Lightning protocol explorer: capture + a responder the host programs at run time.
//
// One bitstream for trying things on the phone without rebuilding:
//   - every edge on the 4 ID lines, the 4 L1 lanes and the 4 L0 lanes (L0 is
//     only visible while that side's mux is in the FPGA position) streams to
//     the host, with the board's own state in the same record;
//   - a table of up to 8 replies, loaded by the host, answers the phone's ID
//     line requests: a request whose first byte equals a slot's key gets that
//     slot's bytes back, on the line that asked;
//   - power, the lane muxes and the responder are registers the host writes.
// Host side: gateware/explore.py.
//
// Everything powers up off: Lightning power off, muxes disconnected, responder
// disabled. No register starts at one, so this builds with reticle as well as
// yosys (signals that idle high are kept inverted).
//
// ---- FPGA -> host (FT2232H channel B, 12 Mbaud 8N1, one bit per clock) ----
// Record = 6 bytes, the first with bit 7 set and the others clear, carrying
// 42 bits {s[28:0], d[12:0]}, most significant first, 7 bits a byte.
//   d = 12 MHz ticks since the previous record. A record is written on every
//       change of s, and when d would overflow (a heartbeat, every 0.68 ms).
//   s[28:25] ID pins   a_id0 a_id1 b_id0 b_id1
//   s[24:21] L1 pins   l1a_p l1a_n l1b_p l1b_n
//   s[20:17] L0 pins   l0a_p l0a_n l0b_p l0b_n
//   s[16:13] the FPGA is pulling that ID line low (same order as the pins)
//   s[12]    pwr_en      s[11] pwr_flt_n    s[10] vbus2_det    s[9] btn_n
//   s[8:7]   mux A mode  s[6:5] mux B mode  (0 off, 1 FPGA, 2 USB-C #2)
//   s[4]     responder enabled
//   s[3]     auto-route: the side that gets answered goes to USB-C #2
//   s[2]     ack: toggles when a command frame is accepted
//   s[1]     nak: toggles when a command frame fails its check byte
//   s[0]     a record was dropped (FIFO full); stays set until cleared
//
// ---- host -> FPGA (same UART, same 12 Mbaud) ----
// The FPGA samples at 12 MHz, one sample a bit, so it cannot read 12 Mbaud
// bytes. It reads the width of each low instead: the host sends one byte per
// command bit, 0xFC for a 1 (start bit + 2 zeros = 3 bit times low) and 0xE0
// for a 0 (6 low). Seen here as 2-4 and 5-7 samples. A frame is 24 bits, most
// significant first: address, data, check = address ^ data ^ 0x5A. A frame
// starts after the line has been idle for 255 samples (21 us).
//   reg 0  bit 0: Lightning power (the button still forces it off)
//   reg 1  mux modes: bits 1:0 mux A, bits 3:2 mux B (0 off, 1 FPGA, 2 USB).
//          Both on USB is refused: mux B stays off.
//   reg 2  bit 0: clear the dropped-record flag
//   reg 3  table address
//   reg 4  write a table byte at the table address, then increment it
//   reg 5  responder: bit 0 enable, bit 1 auto-route the side that was
//          answered to USB-C #2 (sets the mux modes when a reply ends)
//   reg 6  bits 3:0: hold that ID line low (a_id0 a_id1 b_id0 b_id1), for as
//          long as the bit is set
//   reg 7  bits 3:0: do not answer requests on that ID line (same order)
// Reply table: 8 slots of 32 bytes; slot n starts at address 32*n:
//   [0] key (the request's first byte)  [1] length, 1-30, 0 = slot unused
//   [2..] the reply, first byte first (the host appends the CRC)
//
// ---- ID line timing (README "Lightning ID protocol") ----
// Bit = low pulse on a 10.08 us period: 1 = 1.67 us low, 0 = 6.92 us low, LSB
// first, 15.67 us high after each byte; a low > 10.8 us is a break. A request
// is the bytes between two breaks; the reply starts 8 us after the second.
module explore (
    input  wire clk12,
    input  wire ft_txd, output wire ft_rxd, input wire ft_rts_n, output wire ft_cts_n,
    output wire flash_mosi, output wire flash_sck, output wire flash_cs_n, input wire flash_miso,
    output wire muxa_sel, output wire muxa_oe_n, output wire muxb_sel, output wire muxb_oe_n,
    output wire pwr_en, input wire pwr_flt_n,
    input  wire l0a_p, l0a_n, l0b_p, l0b_n, l1a_p, l1a_n, l1b_p, l1b_n,
    inout  wire a_id0, a_id1, b_id0, b_id1,
    input  wire btn_n, vbus2_det,
    output wire exp0, exp1, exp2, exp3, exp5, exp6,
    output wire led_r, led_g, led_b
);
    assign flash_cs_n = 1'b1;
    assign flash_sck  = 1'b0;
    assign flash_mosi = 1'b0;
    assign ft_cts_n   = 1'b0;

    wire [3:0] id_drv;
    wire ovf, usb;
    wire [1:0] dbg;
    explore_core core (
        .clk(clk12), .ft_txd(ft_txd), .ft_rxd(ft_rxd),
        .id_in({a_id0, a_id1, b_id0, b_id1}), .id_drv(id_drv),
        .l1({l1a_p, l1a_n, l1b_p, l1b_n}), .l0({l0a_p, l0a_n, l0b_p, l0b_n}),
        .btn_n(btn_n), .pwr_flt_n(pwr_flt_n), .vbus2_det(vbus2_det),
        .pwr_en(pwr_en),
        .muxa_sel(muxa_sel), .muxa_oe_n(muxa_oe_n), .muxb_sel(muxb_sel), .muxb_oe_n(muxb_oe_n),
        .ovf(ovf), .usb(usb), .dbg(dbg));

    // open drain: pull low or let go
    assign a_id0 = id_drv[3] ? 1'b0 : 1'bz;
    assign a_id1 = id_drv[2] ? 1'b0 : 1'bz;
    assign b_id0 = id_drv[1] ? 1'b0 : 1'bz;
    assign b_id1 = id_drv[0] ? 1'b0 : 1'bz;

    // J5, for a scope: EXP0 = replying, EXP1 = a request is waiting for the responder
    assign {exp0, exp1} = dbg;
    assign {exp2, exp3, exp5, exp6} = 4'b0;

    // LED: red = a record was dropped, green = Lightning power, blue = a side is on USB-C #2
    SB_RGBA_DRV #(.CURRENT_MODE("0b1"), .RGB0_CURRENT("0b000001"),
                  .RGB1_CURRENT("0b000001"), .RGB2_CURRENT("0b000001")) rgb (
        .CURREN(1'b1), .RGBLEDEN(1'b1),
        .RGB0PWM(ovf), .RGB1PWM(pwr_en), .RGB2PWM(usb),
        .RGB0(led_r), .RGB1(led_g), .RGB2(led_b));

    wire _unused = &{1'b0, ft_rts_n, flash_miso};
endmodule

// Everything but the pads, so a testbench can drive the ID lines without tristates.
module explore_core (
    input  wire clk,
    input  wire ft_txd, output wire ft_rxd,
    input  wire [3:0] id_in,             // {a_id0, a_id1, b_id0, b_id1}
    output wire [3:0] id_drv,            // 1 = pull that line low
    input  wire [3:0] l1, input wire [3:0] l0,
    input  wire btn_n, input wire pwr_flt_n, input wire vbus2_det,
    output wire pwr_en,
    output wire muxa_sel, output wire muxa_oe_n, output wire muxb_sel, output wire muxb_oe_n,
    output wire ovf, output wire usb, output wire [1:0] dbg
);
    // ---------------- command receiver: one bit per low pulse ----------------
    reg [1:0] cs = 0;                    // synchroniser, 1 = line low
    always @(posedge clk) cs <= {cs[0], ~ft_txd};
    wire clo = cs[1];
    reg clo_d = 0;
    reg [3:0] clw = 0;                   // width of the current low, saturating
    reg [7:0] chw = 0;                   // width of the current high, saturating
    reg [4:0] cn = 0;                    // bits so far, 0..23
    reg [22:0] csh = 0;
    reg cbad = 0;                        // ignore everything until the next idle gap
    reg cw = 0;                          // strobe: write cd to register ca
    reg [7:0] ca = 0, cd = 0;
    reg ack = 0, nak = 0;
    wire [23:0] cfr = {csh, (clw < 4'd5)};
    always @(posedge clk) begin
        cw <= 0;
        clo_d <= clo;
        if (clo) begin
            chw <= 0;
            clw <= !clo_d ? 4'd1 : (clw == 4'd15) ? clw : clw + 4'd1;
        end else begin
            if (chw != 8'hff) chw <= chw + 8'd1;
            if (chw == 8'hfe) begin cn <= 0; cbad <= 0; end
            if (clo_d) begin             // a low just ended
                if (clw >= 4'd8) cbad <= 1;
                else if (clw >= 4'd2 && !cbad) begin
                    csh <= cfr[22:0];
                    cn <= cn + 5'd1;
                    if (cn == 5'd23) begin
                        cbad <= 1;
                        if (cfr[7:0] == (cfr[23:16] ^ cfr[15:8] ^ 8'h5a)) begin
                            cw <= 1; ca <= cfr[23:16]; cd <= cfr[15:8]; ack <= ~ack;
                        end else
                            nak <= ~nak;
                    end
                end
            end
        end
    end

    // ---------------- ID line receivers ----------------
    wire [3:0] req;
    wire [7:0] first [0:3];
    reg  [2:0] st = 0;
    reg  [3:0] deaf = 0;                 // lines the responder ignores
    reg  [1:0] ln = 0;                   // the line being answered (index into id_in)
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : rx
        sdq_rx r (.clk(clk), .line(id_in[g]), .hold(!ren || deaf[g] || (st != 0 && ln == g)),
                  .req(req[g]), .first(first[g]));
    end endgenerate
    wire [1:0] pick = req[3] ? 2'd3 : req[2] ? 2'd2 : req[1] ? 2'd1 : 2'd0;

    // ---------------- reply table ----------------
    reg [7:0] tmem [0:255];
    reg [7:0] ta = 0;
    always @(posedge clk) if (cw && ca == 8'd4) tmem[ta] <= cd;
    wire [7:0] raddr;
    reg [7:0] rd = 0;
    always @(posedge clk) rd <= tmem[raddr];

    // ---------------- responder ----------------
    localparam T_PER = 121, T_ONE = 20, T_ZERO = 83, T_BYTEGAP = 150, T_WAIT = 96;
    localparam S_IDLE = 0, S_KEY = 1, S_CMP = 2, S_LEN = 3, S_WAIT = 4, S_TX = 5;
    reg pwr = 0, ren = 0, auto = 0;
    reg [1:0] ma = 0, mb = 0;
    reg [3:0] force_low = 0;
    reg [7:0] key = 0;
    reg [2:0] slot = 0;
    reg [7:0] t = 0;                     // ticks since the request was taken
    reg [8:0] tt = 0;                    // ticks into the current bit
    reg [4:0] bi = 0, len = 0;           // reply byte index, reply length
    reg [2:0] bn = 0;                    // bit in the byte
    reg drv = 0;
    reg dropped = 0;
    wire fifo_drop;
    wire [4:0] bsel = bi + 5'd2;
    assign raddr = (st == S_WAIT || st == S_TX) ? {slot, bsel} : {slot, 4'b0, st == S_CMP};
    always @(posedge clk) begin
        if (fifo_drop) dropped <= 1;
        if (cw) case (ca)
            8'd0: pwr <= cd[0];
            8'd1: {mb, ma} <= cd[3:0];
            8'd2: if (cd[0]) dropped <= 0;
            8'd3: ta <= cd;
            8'd4: ta <= ta + 8'd1;
            8'd5: {auto, ren} <= cd[1:0];
            8'd6: force_low <= cd[3:0];
            8'd7: deaf <= cd[3:0];
            default: ;
        endcase
        t <= t + 8'd1;
        case (st)
            S_IDLE: if (ren && |req) begin
                ln <= pick; key <= first[pick]; slot <= 0; t <= 0; st <= S_KEY;
            end
            S_KEY: st <= S_CMP;          // rd is the slot's key in S_CMP
            S_CMP:
                if (rd == key) st <= S_LEN;
                else if (slot == 3'd7) st <= S_IDLE;
                else begin slot <= slot + 3'd1; st <= S_KEY; end
            S_LEN:                       // rd is the slot's length
                if (rd != 0 && rd <= 8'd30) begin
                    len <= rd[4:0]; bi <= 0; st <= S_WAIT;
                end else if (slot == 3'd7) st <= S_IDLE;
                else begin slot <= slot + 3'd1; st <= S_KEY; end
            S_WAIT: if (t >= T_WAIT - 1) begin st <= S_TX; tt <= 0; bn <= 0; end
            S_TX: begin
                tt <= tt + 9'd1;
                drv <= (tt < (rd[bn] ? T_ONE : T_ZERO));
                if (tt == ((bn == 3'd7) ? T_PER + T_BYTEGAP - 1 : T_PER - 1)) begin
                    tt <= 0;
                    bn <= bn + 3'd1;
                    if (bn == 3'd7) begin
                        if (bi == len - 5'd1) begin
                            st <= S_IDLE;
                            if (auto) begin                // lines 3,2 are side A
                                ma <= ln[1] ? 2'd2 : 2'd0;
                                mb <= ln[1] ? 2'd0 : 2'd2;
                            end
                        end else
                            bi <= bi + 5'd1;
                    end
                end
            end
            default: st <= S_IDLE;
        endcase
    end
    assign id_drv = (drv ? (4'b0001 << ln) : 4'b0000) | force_low;
    wire [1:0] mb_eff = (ma == 2'd2 && mb == 2'd2) ? 2'd0 : mb;
    assign muxa_oe_n = (ma == 2'd0);
    assign muxa_sel  = (ma == 2'd2);
    assign muxb_oe_n = (mb_eff == 2'd0);
    assign muxb_sel  = (mb_eff == 2'd2);
    assign pwr_en = pwr & btn_n;
    assign ovf = dropped;
    assign usb = (ma == 2'd2) || (mb_eff == 2'd2);
    assign dbg = {st != 0, |req};

    // ---------------- sampling ----------------
    reg [28:0] s1 = 0, s2 = 0, prev = 0;
    always @(posedge clk) begin
        s1 <= {id_in, l1, l0, id_drv, pwr_en, pwr_flt_n, vbus2_det, btn_n,
               ma, mb_eff, ren, auto, ack, nak, dropped};
        s2 <= s1;
    end
    reg [12:0] delta = 0;
    wire change = (s2 != prev);
    wire hb = (delta == 13'h1fff);
    reg  wr = 0;
    reg  [41:0] wdata = 0;
    always @(posedge clk) begin
        wr <= 0;
        if (change || hb) begin
            wr <= 1;
            wdata <= {s2, delta};
            prev <= s2;
            delta <= 1;
        end else
            delta <= delta + 13'd1;
    end

    // ---------------- FIFO (inferred block RAM) ----------------
    reg [41:0] mem [0:1023];
    reg [9:0] wp = 0, rp = 0;
    wire full  = (wp + 10'd1 == rp);
    wire empty = (wp == rp);
    assign fifo_drop = wr && full;
    always @(posedge clk)
        if (wr && !full) begin mem[wp] <= wdata; wp <= wp + 10'd1; end
    reg [41:0] rdata = 0;
    always @(posedge clk) rdata <= mem[rp];

    // ---------------- 12 Mbaud transmitter ----------------
    reg [9:0] shn = 0;                   // inverted shift register: idle = all zero
    reg [3:0] bits = 0;
    reg [2:0] idx = 0;
    reg [41:0] ev = 0;
    reg busy = 0, load = 0;
    assign ft_rxd = ~shn[0];
    wire [6:0] ev7 = ev[41:35];
    always @(posedge clk) begin
        load <= 0;
        if (bits != 0) begin
            shn <= {1'b0, shn[9:1]};
            bits <= bits - 4'd1;
        end else if (busy) begin
            shn <= {1'b0, ~{(idx == 3'd0), ev7}, 1'b1};
            bits <= 4'd9;
            ev <= {ev[34:0], 7'b0};
            idx <= idx + 3'd1;
            if (idx == 3'd5) busy <= 0;
        end else if (load) begin
            ev <= rdata; busy <= 1; idx <= 0;
        end else if (!empty) begin
            rp <= rp + 10'd1; load <= 1; // rdata (mem[rp]) is valid next clock
        end
    end
endmodule

// One ID line: find the phone's requests. `req` rises at the break that ends a
// request of at least one whole byte, with `first` holding its first byte, and
// falls at the next falling edge or when `hold` is set (we are answering, or
// the responder is off: a request from before it was enabled is not answered).
module sdq_rx (
    input wire clk, input wire line, input wire hold,
    output reg req = 0, output reg [7:0] first = 0
);
    localparam T_BRK = 130, T_BIT = 48;
    reg [1:0] lo = 0;                    // synchroniser, 1 = line low
    always @(posedge clk) lo <= {lo[0], ~line};
    wire l = lo[1];
    reg lp = 0;
    reg [7:0] w = 0;                     // width of the current low, saturating
    reg [7:0] sh = 0;
    reg [2:0] nb = 0;                    // bits in the current byte
    reg have = 0;                        // a whole byte since the last break
    wire [7:0] byte_now = {(w < T_BIT), sh[7:1]};
    always @(posedge clk) begin
        lp <= l;
        if (hold) begin
            req <= 0; have <= 0; nb <= 0; w <= 0;
        end else begin
            if (l) w <= (w == 8'hff) ? w : w + 8'd1;
            if (!lp && l) begin w <= 8'd1; req <= 0; end        // falling edge
            if (lp && !l) begin                                 // rising edge: classify the low
                if (w > T_BRK) begin
                    req <= have; have <= 0; nb <= 0;
                end else begin
                    sh <= byte_now;
                    nb <= nb + 3'd1;
                    if (nb == 3'd7) begin
                        if (!have) first <= byte_now;
                        have <= 1;
                    end
                end
            end
        end
    end
endmodule
