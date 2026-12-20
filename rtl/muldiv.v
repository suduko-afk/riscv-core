// Multiply/divide unit for the M extension (stretch goal B), used from EX.
// Handshake: the core holds `req` (with funct3 and the operands) while the
// instruction is in EX; `ready` says the result is valid this cycle; `ack`
// says the instruction leaves EX now. Dropping `req` (instruction cancelled)
// aborts. Operands are copied at the first cycle, so the long forwarding
// path never feeds the multiplier or divider directly.
//   MUL, MULH, MULHSU, MULHU: 2 + MUL_PIPE cycles (1 + MUL_PIPE stall cycles)
//   DIV, DIVU, REM, REMU    : 35 cycles (copy, set up, 32 x 1 bit, done);
//                             divide by zero and -2^31 / -1 take 3 cycles
// MUL_PIPE (step 5, measured in docs/mext.md):
//   0: the 33 x 33 product goes straight to the pipeline's EX/MEM register.
//      The multiplier (4 DSP blocks + an adder chain) becomes the core's
//      critical path.
//   1: the product is registered here first. Barely helps: the multiplier
//      itself is still one long path.
//   2 (default): four 17 x 17 partial products (one DSP block each) are
//      registered, then added and registered: two short paths.
module muldiv #(
    parameter MUL_PIPE = 2
) (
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
    localparam IDLE = 3'd0, MUL = 3'd1, DSET = 3'd2, DRUN = 3'd3, DONE = 3'd4, MUL2 = 3'd5;

    reg [2:0]  state;
    reg [2:0]  op;
    reg [31:0] a_q, b_q;
    reg        xa_q, xb_q;             // 33rd operand bits: sign if the op is signed, else 0
    reg [31:0] quo, rem, dvs;          // divider: quotient, partial remainder, |divisor|
    reg        neg_q, neg_r;           // signs to apply at the end
    reg [5:0]  count;
    reg [31:0] res_q;

    // which operands are signed: MULH, MULHSU, DIV, REM (a); MULH, DIV, REM (b)
    function sgn_a(input [2:0] f); sgn_a = (f == 3'd1) || (f == 3'd2) || (f == 3'd4) || (f == 3'd6); endfunction
    function sgn_b(input [2:0] f); sgn_b = (f == 3'd1) || (f == 3'd4) || (f == 3'd6); endfunction
    wire signed_a = sgn_a(op);

    // ---- multiply: one 33 x 33 signed product covers all four variants ----
    wire signed [32:0] ma = {xa_q, a_q};
    wire signed [32:0] mb = {xb_q, b_q};
    wire signed [65:0] prod = ma * mb;                  // MUL_PIPE 0 and 1
    // MUL_PIPE 2: ma = ah * 2^16 + al, with al = the low 16 bits (unsigned)
    wire signed [16:0] al = {1'b0, a_q[15:0]}, ah = ma[32:16];
    wire signed [16:0] bl = {1'b0, b_q[15:0]}, bh = mb[32:16];
    reg  signed [33:0] pp_ll, pp_lh, pp_hl, pp_hh;      // registered partial products
    wire signed [65:0] x_ll = {{32{pp_ll[33]}}, pp_ll}, x_lh = {{32{pp_lh[33]}}, pp_lh};
    wire signed [65:0] x_hl = {{32{pp_hl[33]}}, pp_hl}, x_hh = {{32{pp_hh[33]}}, pp_hh};
    wire signed [65:0] prod_pp = x_ll + (x_lh <<< 16) + (x_hl <<< 16) + (x_hh <<< 32);

    // ---- divide: absolute values, then one quotient bit per cycle ----
    wire        a_neg = xa_q;
    wire        b_neg = xb_q;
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

    // MUL returns the low word, MULH/MULHSU/MULHU the high word
    wire [31:0] mul_res = (op[1:0] == 2'd0) ? prod[31:0]    : prod[63:32];
    wire [31:0] pp_res  = (op[1:0] == 2'd0) ? prod_pp[31:0] : prod_pp[63:32];

    assign ready = req && ((state == MUL && MUL_PIPE == 0) || (state == DONE));

    always @(*)
        result = (MUL_PIPE == 0 && state == MUL) ? mul_res : res_q;

    always @(posedge clk) begin
        if (rst || !req) begin
            state <= IDLE;                          // reset, or the instruction left / was cancelled
        end else begin
            case (state)
                IDLE: begin
                    op    <= funct3;
                    a_q   <= a;
                    b_q   <= b;
                    xa_q  <= sgn_a(funct3) & a[31];
                    xb_q  <= sgn_b(funct3) & b[31];
                    state <= funct3[2] ? DSET : MUL;
                end
                MUL: if (MUL_PIPE == 0) begin
                         if (ack) state <= IDLE;
                     end else if (MUL_PIPE == 1) begin
                         res_q <= mul_res;          // registered product
                         state <= DONE;
                     end else begin
                         pp_ll <= al * bl;          // one 18 x 18 DSP block each
                         pp_lh <= al * bh;
                         pp_hl <= ah * bl;
                         pp_hh <= ah * bh;
                         state <= MUL2;
                     end
                MUL2: begin
                    res_q <= pp_res;                // add the partial products
                    state <= DONE;
                end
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
    wire unused = &{1'b0, prod[65:64], prod_pp[65:64]};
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
