// Branch predictor (stretch goal A): a direct-mapped branch target buffer
// (BTB) with a 2-bit saturating counter per entry.
//   lookup (IF, combinational): hit and counter >= 2 -> predict taken to the
//          stored target, otherwise predict not taken (pc + 4)
//   update (EX, at the clock edge) for every resolved branch/jump:
//          taken + miss  -> allocate: tag, target, counter 2 (jumps: 3)
//          taken + hit   -> new target, counter + 1 (saturates at 3)
//          not taken+hit -> counter - 1 (saturates at 0)
//          not taken+miss-> nothing (only taken branches get an entry)
// The tag is the rest of the PC, so a hit is never a different instruction.
module bpred #(
    parameter ENTRIES = 16                   // power of 2, >= 2
) (
    input  wire        clk,
    input  wire        rst,
    // lookup
    input  wire [31:0] if_pc,
    output wire        pred_taken,
    output wire [31:0] pred_target,
    // update
    input  wire        upd_valid,            // a branch or jump resolved in EX
    input  wire [31:0] upd_pc,
    input  wire        upd_jump,             // JAL/JALR: always taken
    input  wire        upd_taken,
    input  wire [31:0] upd_target
);
    localparam IW = $clog2(ENTRIES);         // index bits: pc[IW+1:2]
    localparam TW = 30 - IW;                 // tag bits:   pc[31:IW+2]

    reg          valid [0:ENTRIES-1];
    reg [TW-1:0] tag   [0:ENTRIES-1];
    reg [29:0]   target[0:ENTRIES-1];        // word address (bits 1:0 are 0)
    reg [1:0]    ctr   [0:ENTRIES-1];

    // ---- lookup ----
    wire [IW-1:0] ri  = if_pc[IW+1:2];
    wire          hit = valid[ri] && (tag[ri] == if_pc[31:IW+2]);
    assign pred_taken  = hit && ctr[ri][1];
    assign pred_target = {target[ri], 2'b00};

    // ---- update ----
    wire [IW-1:0] wi    = upd_pc[IW+1:2];
    wire          w_hit = valid[wi] && (tag[wi] == upd_pc[31:IW+2]);

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < ENTRIES; i = i + 1)
                valid[i] <= 1'b0;
        end else if (upd_valid) begin
            if (upd_taken) begin
                valid[wi]  <= 1'b1;
                tag[wi]    <= upd_pc[31:IW+2];
                target[wi] <= upd_target[31:2];
                if (!w_hit)
                    ctr[wi] <= upd_jump ? 2'd3 : 2'd2;
                else if (ctr[wi] != 2'd3)
                    ctr[wi] <= ctr[wi] + 2'd1;
            end else if (w_hit && ctr[wi] != 2'd0) begin
                ctr[wi] <= ctr[wi] - 2'd1;
            end
        end
    end

    // bits 1:0 of the PCs and targets are always 0 (no compressed instructions)
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused = &{1'b0, if_pc[1:0], upd_pc[1:0], upd_target[1:0]};
    /* verilator lint_on UNUSEDSIGNAL */

`ifdef ASSERTIONS
    always @(posedge clk) begin
        if (!rst && upd_valid)
            assert (!upd_jump || upd_taken) else $fatal(1, "SVA: bpred: jump not taken");
    end
`endif
endmodule
