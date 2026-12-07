// Exclusive state transactions reuse the ordinary CPU-side memory-map port.
// No shadow memory or extra physical RAM ports. The whole-machine coordinator
// must freeze all guest writers first; held is an acknowledgement, not a request.
//
// RNG jump (GBK_RNG_JUMP): one more writer, the frame counter, stores the
// detector's value into its IWRAM word while frame control holds the guest
// (not held: that freeze is not a Memories park). It shares this port's
// registered address and data, so the CPU-facing muxes are unchanged and the
// memory map sees an ordinary full-word CPU store: the RAM write, the IWRAM
// cache invalidation and the RNG taps all follow from that. It is taken only
// with the IWRAM port free (no DMA, no CPU read in flight), and it is not a
// state transaction: it ends without a response.
module gba_state_memory_access(
    input wire clk,reset,held,
`ifdef GBK_RNG_JUMP
    input wire jump_write,         // store jump_data into IWRAM word jump_index
    input wire [12:0] jump_index,
    input wire [31:0] jump_data,
    input wire memory_idle,        // the memory map would write an IWRAM store at once
    output wire jump_done,         // the store has reached the memory map
`endif
    input wire state_valid,state_write,
    input wire [31:0] state_addr,state_wdata,
    output wire state_ready,state_response,state_error,busy,
    output wire [31:0] state_rdata,
    input wire state_response_ready,
    input wire cpu_req,cpu_write,
    input wire [1:0] cpu_size,
    input wire [31:0] cpu_addr,cpu_wdata,
    output wire cpu_ready,
    output wire [31:0] cpu_rdata,
    output wire memory_req,memory_write,
    output wire [1:0] memory_size,
    output wire [31:0] memory_addr,memory_wdata,
    input wire memory_ready,
    input wire [31:0] memory_rdata
);
    localparam IDLE=0,ACCESS=1,REPLY=2;
    reg [1:0] phase;
    reg accepted_write,error;
    reg [31:0] accepted_addr,accepted_wdata,result;
    // Exact physical RAM spans only. Exclude mirrors, MMIO, ROM and battery
    // command interfaces; those require their own raw/protocol state endpoints.
    wire allowed=state_addr[1:0]==0 && (
        (state_addr>=32'h02000000 && state_addr<32'h02040000) ||
        (state_addr>=32'h03000000 && state_addr<32'h03008000) ||
        (state_addr>=32'h05000000 && state_addr<32'h05000400) ||
        (state_addr>=32'h06000000 && state_addr<32'h06018000) ||
        (state_addr>=32'h07000000 && state_addr<32'h07000400));
    assign busy=phase!=IDLE;
    // A state command cannot steal an already presented CPU request. An
    // invalid/not-held request is rejected without ever reaching the bus.
    assign state_ready=phase==IDLE && !cpu_req;
    assign state_response=phase==REPLY;
    assign state_error=state_response && error;
    assign state_rdata=state_response && !error ? result : 32'd0;
    assign memory_req=phase==ACCESS || (phase==IDLE && !held && cpu_req);
    assign memory_write=phase==ACCESS ? accepted_write : cpu_write;
    assign memory_addr=phase==ACCESS ? accepted_addr : cpu_addr;
    assign memory_wdata=phase==ACCESS ? accepted_wdata : cpu_wdata;
    assign memory_size=phase==ACCESS ? 2'd2 : cpu_size;
    assign cpu_ready=phase==IDLE && !held && memory_ready;
    assign cpu_rdata=memory_rdata;
`ifdef GBK_RNG_JUMP
    // The jump's store, while ACCESS: a state transaction waiting at the
    // same time goes first.
    reg jump_access=0;
    wire jump_accept=jump_write && phase==IDLE && !held && !cpu_req && !state_valid && memory_idle;
    assign jump_done=phase==ACCESS && jump_access && memory_ready;
`endif
    always @(posedge clk)begin
        if(reset)begin phase<=IDLE;accepted_write<=0;accepted_addr<=0;accepted_wdata<=0;result<=0;error<=0;end
        else case(phase)
            IDLE:if(state_valid && state_ready)begin
                error<=!held || !allowed;result<=0;
                if(!held || !allowed)phase<=REPLY;
                else begin
                    accepted_write<=state_write;accepted_addr<=state_addr;accepted_wdata<=state_wdata;phase<=ACCESS;
                end
            end
`ifdef GBK_RNG_JUMP
            else if(jump_accept)begin
                accepted_write<=1;accepted_addr<={8'h03,9'd0,jump_index,2'd0};accepted_wdata<=jump_data;phase<=ACCESS;
            end
            ACCESS:if(memory_ready)begin result<=memory_rdata;phase<=jump_access ? IDLE : REPLY;end
`else
            ACCESS:if(memory_ready)begin result<=memory_rdata;phase<=REPLY;end
`endif
            REPLY:if(state_response_ready)phase<=IDLE;
            default:begin phase<=REPLY;error<=1;end
        endcase
    end
`ifdef GBK_RNG_JUMP
    always @(posedge clk)
        if(reset)jump_access<=0;
        else if(phase==IDLE)jump_access<=jump_accept;
`endif
endmodule
