// Game Pak EEPROM as a byte device, for the shared save controller
// (gba_gamepak_save). It answers the same operations as gba_gamepak_flash:
//
// READ     returns one byte. The 64-bit block holding it is read from the chip
//          into a buffer once; later bytes of that block come from the buffer.
//          Byte k of a block is the k-th byte the chip sends (MSB first), the
//          same layout the working save and the SD files already use.
// ERASE    does nothing (EEPROM has no erase) and completes at once.
// PROGRAM  places one byte in the buffer. Bytes arrive in order 0..7 of one
//          block; the eighth sends the block (10, block address at the chip's
//          own width, 64 data bits, 0), then polls until the chip has reported
//          busy and then ready. The buffer is then dropped, so a following
//          read comes from the chip again (the controller's verify pass).
// IDENTIFY measures the capacity. Every read request carries 14 address bits;
//          a 512-byte chip answers using the first six, so wide blocks 0..63
//          all return its block 0. If they all match block 0 and block 0 is
//          not blank, the chip is narrow (512 B, 6-bit addresses); otherwise
//          it is 8 KiB (14-bit). A blank chip reads as 8 KiB, which is exact.
//
// Errors: a poll that never sees busy then ready within POLL_LIMIT reads, or a
// program byte out of order, completes with error.
module gba_gamepak_eeprom #(
    parameter integer WAIT_CYCLES=20,
    parameter integer POLL_LIMIT=65535
)(
    input wire clk,enable,request,
    input wire [1:0] operation,
    input wire [12:0] address,
    input wire [7:0] write_data,
    input wire serial_in,
    output wire ready,
    output reg done=0,
    output reg error=0,
    output reg [7:0] read_data=0,
    output reg narrow=0,
    output wire [23:0] pin_address_data,
    output wire high_drive,ad_drive,cs1_n,cs2_n,rd_n,wr_n
);
    localparam READ=0, IDENTIFY=1, PROGRAM=2, ERASE=3;
    // Request handling.
    localparam IDLE=0, DECODE=1, SKIP=2, SERVE=3, SESSION=4;
    // Pin phases of one chip-select session.
    localparam P_ADDRESS=0, P_LATCH=1, P_SETUP=2, P_STROBE=3, P_HOLD=4, P_END=5;
    // What the current session does.
    localparam S_READ_COMMAND=0, S_RECEIVE=1, S_WRITE=2, S_POLL=3;
    localparam TICK_BITS=$clog2(WAIT_CYCLES+1);
    localparam POLL_BITS=$clog2(POLL_LIMIT+1);

    reg [2:0] state=IDLE;
    reg [2:0] pin_phase=P_ADDRESS;
    reg [1:0] session=S_READ_COMMAND;
    reg [TICK_BITS-1:0] ticks=0;
    reg [6:0] count=0;
    reg [1:0] job=READ;
    reg [12:0] job_address=0;
    reg [7:0] job_data=0;
    reg [63:0] buffer=0;
    reg [9:0] buffer_block=0;
    reg [2:0] position=0;
    reg buffer_valid=0;
    reg sizing=0,size_blank=1,size_differ=0,poll_busy=0;
    reg [9:0] size_block=0;
    reg [POLL_BITS-1:0] polls=0;
    reg select_n=1,read_n=1,write_n=1,drive_ad=0,drive_address=0;

    wire [9:0] job_block=narrow ? {4'd0,job_address[8:3]} : job_address[12:3];
    wire [2:0] job_offset=job_address[2:0];
    // The block a session addresses: the sizing scan, or the requested block.
    wire [9:0] session_block=sizing ? size_block : buffer_block;
    // Read requests always carry 14 address bits: 11, address, 0.
    wire [15:0] read_address=(narrow && !sizing) ? {session_block[5:0],10'd0} : {4'd0,session_block,2'd0};
    wire read_bit=count>=16 || read_address[count[3:0]];
    // Writes use the chip's own width: 73 bits (6-bit) or 81 bits (14-bit),
    // counted down; the header ends at 66, data is 65..2, the stop bit is 1.
    wire [15:0] write_header=narrow ? {2'b10,session_block[5:0],8'd0} : {2'b10,4'd0,session_block};
    wire [3:0] header_bit=narrow ? 4'(count-7'd58) : 4'(count-7'd66);
    wire write_bit=count>=66 ? write_header[header_bit] : count>=2 ? buffer[63] : 1'b0;
    wire sending=session==S_READ_COMMAND || session==S_WRITE;
    wire command_bit=session==S_WRITE ? write_bit : read_bit;

    assign ready=enable && state==IDLE;
    // The top address window also selects EEPROM on 32 MiB Game Paks.
    assign pin_address_data={8'hff,{9{drive_address}},6'd0,!drive_address && command_bit};
    assign high_drive=enable && state==SESSION;
    assign ad_drive=enable && drive_ad;
    assign cs1_n=!enable || select_n;
    assign cs2_n=1'b1;
    assign rd_n=!enable || read_n;
    assign wr_n=!enable || write_n;

    wire phase_due=ticks==0;
    wire data_bit=session==S_RECEIVE && count<=64;

    task open_session(input [1:0] kind,input [6:0] bits);
        begin
            session<=kind;count<=bits;state<=SESSION;pin_phase<=P_ADDRESS;
            select_n<=1;read_n<=1;write_n<=1;drive_ad<=1;drive_address<=1;
            ticks<=TICK_BITS'(WAIT_CYCLES-1);
        end
    endtask
    task complete(input bit failed);
        begin
            done<=1;error<=failed;state<=IDLE;
            select_n<=1;read_n<=1;write_n<=1;drive_ad<=0;drive_address<=0;
        end
    endtask
    task wait_phase(input [2:0] next);
        begin pin_phase<=next;ticks<=TICK_BITS'(WAIT_CYCLES-1);end
    endtask

    always @(posedge clk)begin
        done<=0;
        if(state==SESSION && !phase_due)ticks<=ticks-1'b1;
        if(!enable)begin
            state<=IDLE;error<=0;buffer_valid<=0;sizing<=0;
            select_n<=1;read_n<=1;write_n<=1;drive_ad<=0;drive_address<=0;
        end else case(state)
            IDLE:if(request)begin
                job<=operation;job_address<=address;job_data<=write_data;state<=DECODE;
            end
            DECODE:case(job)
                READ:if(buffer_valid && buffer_block==job_block && position==job_offset)state<=SERVE;
                    else begin
                        buffer_block<=job_block;buffer_valid<=0;position<=0;
                        open_session(S_READ_COMMAND,7'd17);
                    end
                PROGRAM:if(job_offset!=0 && (buffer_block!=job_block || position!=job_offset))complete(1);
                    else begin
                        // The block is rebuilt from the programmed bytes.
                        buffer<={buffer[55:0],job_data};buffer_block<=job_block;buffer_valid<=0;
                        position<=job_offset+1'b1;
                        if(job_offset==7)open_session(S_WRITE,narrow ? 7'd73 : 7'd81);
                        else complete(0);
                    end
                IDENTIFY:begin
                    narrow<=0;sizing<=1;size_block<=0;size_blank<=1;size_differ<=0;buffer_valid<=0;
                    open_session(S_READ_COMMAND,7'd17);
                end
                default:complete(0);
            endcase
            // Step a freshly read block to the requested byte.
            SKIP:if(position==job_offset)state<=SERVE;
                else begin buffer<={buffer[55:0],buffer[63:56]};position<=position+1'b1;end
            SERVE:begin
                read_data<=buffer[63:56];buffer<={buffer[55:0],buffer[63:56]};position<=position+1'b1;complete(0);
            end
            SESSION:if(phase_due)case(pin_phase)
                P_ADDRESS:begin select_n<=0;wait_phase(P_LATCH);end
                P_LATCH:begin drive_address<=0;drive_ad<=sending;wait_phase(P_SETUP);end
                P_SETUP:begin read_n<=sending;write_n<=!sending;wait_phase(P_STROBE);end
                P_STROBE:begin
                    read_n<=1;write_n<=1;wait_phase(P_HOLD);
                    if(session==S_POLL)begin
                        if(!serial_in)poll_busy<=1;
                        else if(poll_busy)wait_phase(P_END);
                    end else if(data_bit)begin
                        if(sizing && size_block!=0)begin
                            buffer<={buffer[62:0],buffer[63]};
                            if(serial_in!=buffer[63])size_differ<=1;
                        end else begin
                            buffer<={buffer[62:0],serial_in};
                            if(sizing)size_blank<=size_blank && serial_in;
                        end
                    end
                end
                P_HOLD:begin
                    if(session==S_WRITE && count<=65 && count>=2)buffer<={buffer[62:0],buffer[63]};
                    if(session==S_POLL)begin
                        if(polls==POLL_BITS'(POLL_LIMIT))complete(1);
                        else begin polls<=polls+1'b1;wait_phase(P_SETUP);end
                    end else if(count==1)begin
                        select_n<=1;drive_ad<=0;wait_phase(P_END);
                    end else begin count<=count-1'b1;wait_phase(P_SETUP);end
                end
                P_END:begin
                    select_n<=1;drive_ad<=0;
                    case(session)
                        S_READ_COMMAND:open_session(S_RECEIVE,7'd68);
                        S_WRITE:begin polls<=0;poll_busy<=0;open_session(S_POLL,7'd0);end
                        S_POLL:begin buffer_valid<=0;complete(0);end
                        default:if(sizing)begin
                                if(size_block!=63)begin
                                    size_block<=size_block+1'b1;open_session(S_READ_COMMAND,7'd17);
                                end else begin
                                    sizing<=0;narrow<=!size_differ && !size_blank;complete(0);
                                end
                            end else begin
                                buffer_valid<=1;
                                if(job_offset==0)begin
                                    state<=SERVE;select_n<=1;read_n<=1;write_n<=1;drive_ad<=0;drive_address<=0;
                                end else begin
                                    state<=SKIP;select_n<=1;read_n<=1;write_n<=1;drive_ad<=0;drive_address<=0;
                                end
                            end
                    endcase
                end
                default:complete(1);
            endcase
            default:state<=IDLE;
        endcase
    end
    initial if(WAIT_CYCLES<1 || POLL_LIMIT<1)$error("Invalid EEPROM engine configuration");
endmodule
