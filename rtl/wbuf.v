// Write buffer (stretch goal): a FIFO between the D-cache and main memory.
// Upstream (D-cache) side and downstream (memory) side both use the same
// valid/ready request + resp_valid protocol as mem_model.
//   write: taken into the FIFO at once if there is room, acknowledged on the
//          next cycle; the FIFO writes it to memory in the background
//   read : waits until the FIFO is empty (so a refill never reads stale data),
//          then passes straight through to memory
module wbuf #(
    parameter DEPTH      = 2,                  // entries, >= 1
    parameter LINE_BYTES = 16
) (
    input  wire                    clk,
    input  wire                    rst,
    // upstream: from the D-cache
    input  wire                    up_req_valid,
    output wire                    up_req_ready,
    input  wire                    up_req_we,
    input  wire [31:0]             up_req_addr,
    input  wire [31:0]             up_req_wdata,
    input  wire [3:0]              up_req_wstrb,
    output wire                    up_resp_valid,
    output wire [LINE_BYTES*8-1:0] up_resp_data,
    // downstream: to main memory
    output wire                    dn_req_valid,
    input  wire                    dn_req_ready,
    output wire                    dn_req_we,
    output wire [31:0]             dn_req_addr,
    output wire [31:0]             dn_req_wdata,
    output wire [3:0]              dn_req_wstrb,
    input  wire                    dn_resp_valid,
    input  wire [LINE_BYTES*8-1:0] dn_resp_data
);
    localparam PW = (DEPTH > 1) ? $clog2(DEPTH) : 1;

    reg [31:0]   q_addr  [0:DEPTH-1];
    reg [31:0]   q_wdata [0:DEPTH-1];
    reg [3:0]    q_wstrb [0:DEPTH-1];
    reg [PW-1:0] head, tail;
    reg [PW:0]   count;
    reg          ack_q;          // write acknowledge for the D-cache, next cycle
    reg          dn_busy;        // a downstream request is in flight
    reg          dn_is_write;    // ...and it is a write from the FIFO

    wire empty = (count == 0);
    wire full  = (count == DEPTH[PW:0]);

    // Upstream: writes go into the FIFO; reads wait until it is empty.
    wire up_read = up_req_valid && !up_req_we;
    wire push    = up_req_valid && up_req_we && !full;
    assign up_req_ready = up_req_we ? !full : (empty && !dn_busy && dn_req_ready);

    // Downstream: drain the FIFO first, otherwise pass a read through.
    wire drain = !empty && !dn_busy;
    assign dn_req_valid = drain || (empty && !dn_busy && up_read);
    assign dn_req_we    = drain;
    assign dn_req_addr  = drain ? q_addr[head]  : up_req_addr;
    assign dn_req_wdata = drain ? q_wdata[head] : up_req_wdata;
    assign dn_req_wstrb = drain ? q_wstrb[head] : up_req_wstrb;
    wire   dn_fire      = dn_req_valid && dn_req_ready;
    wire   pop          = dn_resp_valid && dn_is_write;

    assign up_resp_valid = ack_q || (dn_resp_valid && !dn_is_write);
    assign up_resp_data  = dn_resp_data;

    always @(posedge clk) begin
        if (rst) begin
            head <= 0; tail <= 0; count <= 0;
            ack_q <= 1'b0; dn_busy <= 1'b0; dn_is_write <= 1'b0;
        end else begin
            ack_q <= push;
            if (push) begin
                q_addr[tail]  <= up_req_addr;
                q_wdata[tail] <= up_req_wdata;
                q_wstrb[tail] <= up_req_wstrb;
                tail <= (tail == DEPTH[PW-1:0] - 1'b1) ? {PW{1'b0}} : tail + 1'b1;
            end
            if (pop)
                head <= (head == DEPTH[PW-1:0] - 1'b1) ? {PW{1'b0}} : head + 1'b1;
            count <= count + {{PW{1'b0}}, push} - {{PW{1'b0}}, pop};
            if (dn_fire) begin
                dn_busy     <= 1'b1;
                dn_is_write <= drain;
            end else if (dn_resp_valid) begin
                dn_busy     <= 1'b0;
            end
        end
    end

`ifdef ASSERTIONS
    // The FIFO never overflows or underflows, and no read overtakes a
    // buffered write (that would return stale data to the cache).
    always @(posedge clk) begin
        if (!rst) begin
            assert (count <= DEPTH) else $fatal(1, "SVA: write buffer overflow");
            assert (!(pop && empty)) else $fatal(1, "SVA: write buffer underflow");
            assert (!(dn_fire && !drain && !empty))
                else $fatal(1, "SVA: read passed a buffered write");
        end
    end
`endif
endmodule
