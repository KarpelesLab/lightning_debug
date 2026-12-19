// Testbench for explore.v, run by explore_test.py (reticle sim or iverilog).
// Plays the host (command frames at 12 Mbaud, off the FPGA clock's phase) and
// the phone (requests on two ID lines), and prints every byte the FPGA sends
// as "TX hh" so the test can run them through explore.py's decoder.
`timescale 1ns/1ps
module explore_tb;
    reg clk = 0;
    always #41.667 clk = ~clk;

    reg ft_txd = 1;
    wire ft_rxd;
    reg [3:0] phone_low = 0;             // {a_id0, a_id1, b_id0, b_id1}
    wire [3:0] id_drv;
    wire [3:0] id_in = ~(phone_low | id_drv);
    reg [3:0] l1 = 4'b1111;
    wire pwr_en, muxa_sel, muxa_oe_n, muxb_sel, muxb_oe_n, ovf, usb;
    wire [1:0] dbg;
    explore_core dut (
        .clk(clk), .ft_txd(ft_txd), .ft_rxd(ft_rxd), .id_in(id_in), .id_drv(id_drv),
        .l1(l1), .l0(4'b0000), .btn_n(1'b1), .pwr_flt_n(1'b1), .vbus2_det(1'b1),
        .pwr_en(pwr_en), .muxa_sel(muxa_sel), .muxa_oe_n(muxa_oe_n),
        .muxb_sel(muxb_sel), .muxb_oe_n(muxb_oe_n), .ovf(ovf), .usb(usb), .dbg(dbg));

    // ---- the FPGA's 12 Mbaud output: one bit per clock ----
    reg [3:0] rn = 0;
    reg [7:0] rb = 0;
    always @(negedge clk) begin
        if (rn == 0) begin
            if (!ft_rxd) rn <= 1;
        end else if (rn <= 8) begin
            rb <= {ft_rxd, rb[7:1]};
            rn <= rn + 1;
        end else begin
            if (ft_rxd) $display("TX %02x", rb); else $display("TX framing error");
            rn <= 0;
        end
    end

    // ---- host: 83.4 ns bits, so the phase against clk drifts through every case ----
    task host_byte(input [7:0] b);
        integer i;
        begin
            ft_txd = 0; #83.4;
            for (i = 0; i < 8; i = i + 1) begin ft_txd = b[i]; #83.4; end
            ft_txd = 1; #83.4;
        end
    endtask
    task frame(input [7:0] a, input [7:0] d, input [7:0] chk);
        reg [23:0] v;
        integer i;
        begin
            v = {a, d, chk};
            for (i = 23; i >= 0; i = i - 1) host_byte(v[i] ? 8'hfc : 8'he0);
            #30000;
        end
    endtask
    task wreg(input [7:0] a, input [7:0] d);
        frame(a, d, a ^ d ^ 8'h5a);
    endtask

    // ---- phone ----
    task brk(input [3:0] m);
        begin phone_low = m; #13800; phone_low = 0; #10000; end
    endtask
    task sdq(input [3:0] m, input [7:0] b);
        integer i;
        begin
            for (i = 0; i < 8; i = i + 1) begin
                phone_low = m; if (b[i]) #1670; else #6920;
                phone_low = 0; if (b[i]) #8410; else #3160;
            end
            #15670;
        end
    endtask

    integer k;
    initial begin
        #50000;
        // slot 0: 74 -> the USB cable ID; slot 2: 76 -> 77 01 02
        wreg(3, 0);
        wreg(4, 8'h74); wreg(4, 8);
        wreg(4, 8'h75); wreg(4, 8'h10); wreg(4, 8'h0c); wreg(4, 0);
        wreg(4, 0); wreg(4, 0); wreg(4, 0); wreg(4, 8'h66);
        wreg(3, 64);
        wreg(4, 8'h76); wreg(4, 3); wreg(4, 8'h77); wreg(4, 1); wreg(4, 2);
        // responder still off: this request must go unanswered
        brk(4'b0010); sdq(4'b0010, 8'h74); sdq(4'b0010, 8'h18); sdq(4'b0010, 8'h09); sdq(4'b0010, 8'ha5);
        brk(4'b0010); #1000000;
        wreg(5, 3);                      // responder on, auto-route
        wreg(0, 1);                      // power
        // B_ID0 asks for the ID
        brk(4'b0010); sdq(4'b0010, 8'h74); sdq(4'b0010, 8'h18); sdq(4'b0010, 8'h09); sdq(4'b0010, 8'ha5);
        brk(4'b0010); #1500000;
        // A_ID1 sends a request in slot 2
        brk(4'b0100); sdq(4'b0100, 8'h76); sdq(4'b0100, 8'h55);
        brk(4'b0100); #1000000;
        // a request no slot has
        brk(4'b0100); sdq(4'b0100, 8'h72); sdq(4'b0100, 8'h71);
        brk(4'b0100); #500000;
        // a frame with a bad check byte, then mux B to FPGA by hand
        frame(1, 4, 8'h00);
        wreg(1, 8'h06);                  // A usb, B fpga
        wreg(1, 8'h0a);                  // both usb: B must stay off
        // UART on L1B_P at 115200: "Hi\n"
        for (k = 0; k < 3; k = k + 1) begin : u
            reg [7:0] c;
            integer i;
            c = (k == 0) ? "H" : (k == 1) ? "i" : 8'h0a;
            l1[1] = 0; #8680.6;
            for (i = 0; i < 8; i = i + 1) begin l1[1] = c[i]; #8680.6; end
            l1[1] = 1; #8680.6;
        end
        #500000;
        $finish;
    end
endmodule
