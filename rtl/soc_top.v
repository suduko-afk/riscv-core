/* verilator lint_off UNUSEDSIGNAL */
// Phase 5 SoC: 5-stage pipelined core + 16 KB RAM + memory-mapped I/O.
//   0x0000_0000 - 0x0000_3FFF  RAM (program and data)
//   0x1000_0000  UART TXDATA   write: send the low byte. The store waits
//                              while the UART is busy, so software never polls.
//   0x1000_0004  UART STATUS   read: bit 0 = busy
//   0x1000_1000  GPIO          8-bit output register (read/write) -> gpio_out
//   0x1000_2000  test finisher ("tohost", simulation): sets done and result
//   0x0200_0000  CLINT: msip, mtimecmp, mtime (stretch goal C, see clint.v)
//   irq_ext pin  external interrupt (synchronized here)
module soc_top #(
    parameter CLK_HZ = 50_000_000,
    parameter BAUD   = 115_200
) (
    input  wire        clk,
    input  wire        rst,
    output wire        uart_tx,
    output wire [7:0]  gpio_out,
    output reg         done,
    output reg  [31:0] result,
    output wire [31:0] dbg_pc,
    output wire        trap,
    input  wire        irq_ext       // external interrupt (asynchronous, active high)
);
    wire [31:0] imem_addr, imem_rdata, dmem_addr, dmem_wdata, ram_rdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_re, imem_req, dmem_req, dmem_ready;
    reg  [31:0] dmem_rdata;

    core_pipe u_core (
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_req(imem_req), .imem_ready(1'b1), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_re(dmem_re), .dmem_req(dmem_req), .dmem_ready(dmem_ready), .dmem_rdata(dmem_rdata),
        .trap(trap),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .irq_ext(irq_ext_sync[1]), .mtime(mtime)
    );

    // ---- CLINT (timer + software interrupt) and the external interrupt pin ----
    wire        sel_clint = (dmem_addr[31:16] == 16'h0200);   // 0x0200_0000 - 0x0200_FFFF
    wire [31:0] clint_rdata;
    wire        irq_soft, irq_timer;
    wire [63:0] mtime;
    clint u_clint (
        .clk(clk), .rst(rst), .sel(sel_clint), .addr(dmem_addr[15:0]),
        .we(dmem_wstrb != 4'b0000), .wdata(dmem_wdata), .rdata(clint_rdata),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .mtime(mtime)
    );
    reg [1:0] irq_ext_sync;                 // the pin is asynchronous: 2-flop synchronizer
    always @(posedge clk) irq_ext_sync <= rst ? 2'b00 : {irq_ext_sync[0], irq_ext};


    // ---- address decoder ----
    wire sel_ram   = (dmem_addr[31:14] == 18'd0);
    wire sel_uart  = (dmem_addr[31:3]  == 29'h0200_0000);   // 0x1000_0000 - 0x1000_0007
    wire sel_gpio  = (dmem_addr[31:2]  == 30'h0400_0400);   // 0x1000_1000
    wire sel_host  = (dmem_addr[31:2]  == 30'h0400_0800);   // 0x1000_2000
    wire is_store  = dmem_req && !dmem_re && (dmem_wstrb != 4'b0000);

    // ---- RAM ----
    ram #(.WORDS(4096)) u_ram (
        .clk(clk),
        .iaddr(imem_addr), .irdata(imem_rdata),
        .daddr(dmem_addr), .dwdata(dmem_wdata), .dwstrb(sel_ram ? dmem_wstrb : 4'b0000),
        .drdata(ram_rdata)
    );

    // ---- UART TX: a store to TXDATA waits until the transmitter is free ----
    wire uart_wr = is_store && sel_uart && !dmem_addr[2];
    wire uart_ready, uart_busy;
    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_uart (
        .clk(clk), .rst(rst), .valid(uart_wr), .data(dmem_wdata[7:0]),
        .ready(uart_ready), .busy(uart_busy), .tx(uart_tx)
    );
    assign dmem_ready = !(uart_wr && !uart_ready);

    // ---- GPIO ----
    reg [7:0] gpio_q;
    always @(posedge clk) begin
        if (rst)                                   gpio_q <= 8'd0;
        else if (is_store && sel_gpio && dmem_wstrb[0]) gpio_q <= dmem_wdata[7:0];
    end
    assign gpio_out = gpio_q;

    // ---- read data ----
    always @(*) begin
        if      (sel_ram)                  dmem_rdata = ram_rdata;
        else if (sel_uart && dmem_addr[2]) dmem_rdata = {31'd0, uart_busy};
        else if (sel_gpio)                 dmem_rdata = {24'd0, gpio_q};
        else if (sel_clint)                dmem_rdata = clint_rdata;
        else                               dmem_rdata = 32'd0;
    end

    // ---- test finisher ("tohost") ----
    always @(posedge clk) begin
        if (rst) begin
            done   <= 1'b0;
            result <= 32'd0;
        end else if (is_store && sel_host && !done) begin
            done   <= 1'b1;
            result <= dmem_wdata;
        end
    end

    assign dbg_pc = imem_addr;
endmodule
