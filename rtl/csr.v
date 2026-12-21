// Machine-mode CSR file (stretch goal C): Zicsr registers, trap entry, MRET
// and the cycle/instret counters. Used by core_pipe at its commit point (MEM).
// docs/spec.md lists every CSR and its reset value. In short:
//   mstatus (MIE, MPIE; MPP reads 3), misa (read-only here), mie, mip,
//   mtvec (direct or vectored, bit 1 reads 0), mscratch, mepc (bits 1:0 read 0),
//   mcause, mtval, mcycle(h), minstret(h), the read-only cycle/time/instret(h)
//   and mvendorid/marchid/mimpid/mhartid/mconfigptr (all 0).
// Read/write port: the CSR instruction in MEM reads `rdata` and, if `we`,
// writes old | src, old & ~src or src (CSRRS, CSRRC, CSRRW) at the clock edge.
// Check port: ID asks whether a CSR exists, to raise "illegal instruction"
// early. A write to a read-only CSR (addr[11:10] = 3) is caught in ID too.
module csr (
    input  wire        clk,
    input  wire        rst,
    // read / write (MEM stage)
    input  wire [11:0] addr,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire [1:0]  op,          // funct3[1:0]: 01 write, 10 set, 11 clear
    input  wire [31:0] src,         // rs1 value or zimm
    // does a CSR exist (ID stage)
    input  wire [11:0] chk_addr,
    output reg         chk_ok,
    // traps and MRET (MEM stage)
    input  wire        trap,        // take a trap now: save state, disable interrupts
    input  wire [31:0] trap_pc,
    input  wire [31:0] trap_cause,
    input  wire [31:0] trap_tval,
    input  wire        mret,
    input  wire        instret_inc, // an instruction committed this cycle
    // interrupt sources (mip) and the CLINT's mtime
    input  wire        irq_soft,
    input  wire        irq_timer,
    input  wire        irq_ext,
    input  wire [63:0] mtime,
    output wire [31:0] mtvec_o,
    output wire [31:0] mepc_o,
    output wire        mstatus_mie,
    output wire [31:0] mie_o,
    output wire [31:0] mip_o
);
    localparam [31:0] MISA = 32'h4000_1100;          // RV32, I, M

    reg        mie_bit, mpie;                        // mstatus.MIE, mstatus.MPIE
    reg [31:0] mie_r, mtvec, mscratch, mepc, mcause, mtval;
    reg [63:0] mcycle, minstret;

    wire [31:0] mstatus = {19'd0, 2'b11, 3'd0, mpie, 3'd0, mie_bit, 3'd0};
    wire [31:0] mip     = {20'd0, irq_ext, 3'd0, irq_timer, 3'd0, irq_soft, 3'd0};

    assign mtvec_o     = mtvec;
    assign mepc_o      = mepc;
    assign mstatus_mie = mie_bit;
    assign mie_o       = mie_r;
    assign mip_o       = mip;

    always @(*) begin
        case (addr)
            12'h300: rdata = mstatus;
            12'h301: rdata = MISA;
            12'h304: rdata = mie_r;
            12'h305: rdata = mtvec;
            12'h340: rdata = mscratch;
            12'h341: rdata = mepc;
            12'h342: rdata = mcause;
            12'h343: rdata = mtval;
            12'h344: rdata = mip;
            12'hB00, 12'hC00: rdata = mcycle[31:0];
            12'hB80, 12'hC80: rdata = mcycle[63:32];
            12'hB02, 12'hC02: rdata = minstret[31:0];
            12'hB82, 12'hC82: rdata = minstret[63:32];
            12'hC01: rdata = mtime[31:0];
            12'hC81: rdata = mtime[63:32];
            default: rdata = 32'd0;                  // mvendorid ... mconfigptr
        endcase
    end

    always @(*) begin
        case (chk_addr)
            12'h300, 12'h301, 12'h304, 12'h305, 12'h340, 12'h341, 12'h342, 12'h343, 12'h344,
            12'hB00, 12'hB80, 12'hB02, 12'hB82,
            12'hC00, 12'hC80, 12'hC01, 12'hC81, 12'hC02, 12'hC82,
            12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15: chk_ok = 1'b1;
            default: chk_ok = 1'b0;
        endcase
    end

    reg [31:0] wdata;
    always @(*) begin
        case (op)
            2'b01:   wdata = src;
            2'b10:   wdata = rdata | src;
            default: wdata = rdata & ~src;
        endcase
    end
    wire wr_instret = we && (addr == 12'hB02 || addr == 12'hB82);
    wire wr_cycle   = we && (addr == 12'hB00 || addr == 12'hB80);

    always @(posedge clk) begin
        if (rst) begin
            mie_bit  <= 1'b0;
            mpie     <= 1'b0;
            mie_r    <= 32'd0;
            mtvec    <= 32'd0;
            mscratch <= 32'd0;
            mepc     <= 32'd0;
            mcause   <= 32'd0;
            mtval    <= 32'd0;
            mcycle   <= 64'd0;
            minstret <= 64'd0;
        end else begin
            // counters: a write replaces this cycle's increment
            if (!wr_cycle)
                mcycle <= mcycle + 64'd1;
            if (instret_inc && !wr_instret)
                minstret <= minstret + 64'd1;

            if (trap) begin
                mepc     <= trap_pc;
                mcause   <= trap_cause;
                mtval    <= trap_tval;
                mpie     <= mie_bit;
                mie_bit  <= 1'b0;
            end else if (mret) begin
                mie_bit  <= mpie;
                mpie     <= 1'b1;
            end else if (we) begin
                case (addr)
                    12'h300: begin mie_bit <= wdata[3]; mpie <= wdata[7]; end
                    12'h304: mie_r    <= wdata & 32'h0000_0888;   // MSIE, MTIE, MEIE
                    12'h305: mtvec    <= {wdata[31:2], 1'b0, wdata[0]};
                    12'h340: mscratch <= wdata;
                    12'h341: mepc     <= {wdata[31:2], 2'b00};
                    12'h342: mcause   <= wdata;
                    12'h343: mtval    <= wdata;
                    12'hB00: mcycle[31:0]    <= wdata;
                    12'hB80: mcycle[63:32]   <= wdata;
                    12'hB02: minstret[31:0]  <= wdata;
                    12'hB82: minstret[63:32] <= wdata;
                    default: ;                       // misa, mip: writes ignored
                endcase
            end
        end
    end
endmodule
