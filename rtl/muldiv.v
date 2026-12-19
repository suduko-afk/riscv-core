// Multiply/divide unit for the M extension (stretch goal B), used from EX.
// Handshake: the core holds `req` (with funct3 and the operands) while the
// instruction is in EX; `ready` says the result is valid this cycle; `ack`
// says the instruction leaves EX now. Dropping `req` (instruction cancelled)
// aborts. Operands are copied at the first cycle, so the long forwarding
// path never feeds the multiplier or divider directly.
//   MUL, MULH, MULHSU, MULHU: 2 cycles (copy, then multiply: 1 stall cycle)
//   DIV, DIVU, REM, REMU    : 35 cycles (copy, set up, 32 x 1 bit, done);
//                             divide by zero and -2^31 / -1 take 3 cycles
module muldiv (
    input  wire        clk,
    input  wire        rst,
    input  wire        req,
    input  wire [2:0]  funct3,       // 0-3 multiply, 4-7 divide (as in the ISA)
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire        ack,
    output wire        ready,
    output reg  [31:0] result
);
    localparam IDLE = 3'd0, MUL = 3'd1, DSET = 3'd2, DRUN = 3'd3, DONE = 3'd4;

    reg [2:0]  state;
    reg [2:0]  op;
    reg [31:0] a_q, b_q;
    reg [31:0] quo, rem, dvs;          // divider: quotient, partial remainder, |divisor|
    reg        neg_q, neg_r;           // signs to apply at the end
    reg [5:0]  count;
    reg [31:0] res_q;

    wire signed_a = (op == 3'd1) || (op == 3'd2) || (op == 3'd4) || (op == 3'd6);
    wire signed_b = (op == 3'd1) || (op == 3'd4) || (op == 3'd6);

    // ---- multiply: one 33 x 33 signed product covers all four variants ----
    wire signed [32:0] ma = {signed_a & a_q[31], a_q};
    wire signed [32:0] mb = {signed_b & b_q[31], b_q};
    wire signed [65:0] prod = ma * mb;

    // ---- divide: absolute values, then one quotient bit per cycle ----
    wire        a_neg = signed_a && a_q[31];
    wire        b_neg = signed_b && b_q[31];
    wire [31:0] a_abs = a_neg ? -a_q : a_q;
    wire [31:0] b_abs = b_neg ? -b_q : b_q;
    wire        div0  = (b_q == 32'd0);
    wire        ovf   = signed_a && (a_q == 32'h8000_0000) && (b_q == 32'hFFFF_FFFF);
    wire [32:0] shifted = {rem, quo[31]};               // remainder << 1 | next bit
    wire [32:0] diff    = shifted - {1'b0, dvs};
    wire        fits    = !diff[32];                    // shifted >= divisor
    wire [31:0] rem_nx  = fits ? diff[31:0] : shifted[31:0];
    wire [31:0] quo_nx  = {quo[30:0], fits};
    wire [31:0] q_final = neg_q ? -quo_nx : quo_nx;
    wire [31:0] r_final = neg_r ? -rem_nx : rem_nx;

    assign ready = req && ((state == MUL) || (state == DONE));

    // MUL returns the low word, MULH/MULHSU/MULHU the high word
    always @(*)
        result = (state != MUL) ? res_q : (op[1:0] == 2'd0) ? prod[31:0] : prod[63:32];

    always @(posedge clk) begin
        if (rst || !req) begin
            state <= IDLE;                          // reset, or the instruction left / was cancelled
        end else begin
            case (state)
                IDLE: begin
                    op    <= funct3;
                    a_q   <= a;
                    b_q   <= b;
                    state <= funct3[2] ? DSET : MUL;
                end
                MUL: if (ack) state <= IDLE;
                DSET: begin
                    if (div0) begin                 // x / 0 = -1 (all ones), x % 0 = x
                        res_q <= op[1] ? a_q : 32'hFFFF_FFFF;
                        state <= DONE;
                    end else if (ovf) begin         // -2^31 / -1 = -2^31, remainder 0
                        res_q <= op[1] ? 32'd0 : 32'h8000_0000;
                        state <= DONE;
                    end else begin
                        quo   <= a_abs;             // dividend bits shift out of quo...
                        rem   <= 32'd0;             // ...into the remainder
                        dvs   <= b_abs;
                        neg_q <= a_neg ^ b_neg;
                        neg_r <= a_neg;             // the remainder has the dividend's sign
                        count <= 6'd32;
                        state <= DRUN;
                    end
                end
                DRUN: begin
                    quo   <= quo_nx;
                    rem   <= rem_nx;
                    count <= count - 6'd1;
                    if (count == 6'd1) begin
                        res_q <= op[1] ? r_final : q_final;
                        state <= DONE;
                    end
                end
                DONE: if (ack) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire unused = &{1'b0, prod[65:64]};
    /* verilator lint_on UNUSEDSIGNAL */

`ifdef ASSERTIONS
    // The result is only taken when it is ready, and a division ends in 32 steps.
    always @(posedge clk) begin
        if (!rst) begin
            assert (!ack || !req || ready) else $fatal(1, "SVA: muldiv: ack before ready");
            assert (state != DRUN || (count >= 6'd1 && count <= 6'd32))
                else $fatal(1, "SVA: muldiv: divider step count %0d", count);
        end
    end
`endif
endmodule
