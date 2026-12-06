// Serial seconds-to-duration conversion. The display retains its original
// 9999-hour limit; output packs {4'd0, days[8:0], hours[4:0], minutes[5:0]}.
module gba_playtime_format(
    input wire clk,start,
    input wire [31:0] seconds,
    output reg busy=0,
    output reg done=0,
    output reg [23:0] duration_binary=0
);
    reg [31:0] dividend=0;
    reg [6:0] remainder=0;
    reg [5:0] bit_index=0;
    reg [1:0] phase=0;
    reg [5:0] minutes=0;
    wire [7:0] divisor=phase==2 ? 8'd24 : 8'd60;
    wire [7:0] trial={remainder,dividend[31]};
    wire [7:0] residue=trial>=divisor ? trial-divisor : trial;
    wire [31:0] quotient={dividend[30:0],trial>=divisor};
    always @(posedge clk)begin
        done<=0;
        if(start && !busy)begin
            busy<=1;phase<=0;bit_index<=0;dividend<=seconds;remainder<=0;
        end else if(busy)begin
            dividend<=quotient;remainder<=residue[6:0];bit_index<=bit_index+1'b1;
            if(bit_index==31)begin
                bit_index<=0;remainder<=0;phase<=phase+1'b1;
                if(phase==1)begin
                    minutes<=residue[5:0];
                    if(quotient>9999)begin
                        duration_binary<={4'd0,9'd416,5'd15,6'd59};busy<=0;done<=1;
                    end
                end
                if(phase==2)begin
                    duration_binary<={4'd0,quotient[8:0],residue[4:0],minutes};busy<=0;done<=1;
                end
            end
        end
    end
endmodule

// Use spare block RAM for decimal digits, keeping conversion out of logic
// cells. All fields and both channels have the same one-video-clock latency.
module gba_playtime_decode(
    input wire clk,
    input wire [23:0] session_binary,total_binary,
    output reg [27:0] session_bcd=0,
    output reg [27:0] total_bcd=0
);
    (* ramstyle="M10K" *) reg [11:0] days[0:511];
    (* ramstyle="M10K" *) reg [7:0] hours[0:31];
    (* ramstyle="M10K" *) reg [7:0] minutes[0:63];
    initial begin
        for(integer n=0;n<512;n=n+1)days[n]={4'(n/100),4'((n/10)%10),4'(n%10)};
        for(integer n=0;n<32;n=n+1)hours[n]={4'(n/10),4'(n%10)};
        for(integer n=0;n<64;n=n+1)minutes[n]={4'(n/10),4'(n%10)};
    end
    always @(posedge clk)begin
        session_bcd<={days[session_binary[19:11]],hours[session_binary[10:6]],minutes[session_binary[5:0]]};
        total_bcd<={days[total_binary[19:11]],hours[total_binary[10:6]],minutes[total_binary[5:0]]};
    end
endmodule

// A compact optional clock/playtime overlay. All APF data/control gets the same
// single register stage; held/skipped pixels never advance the coordinates.
// Settings and formatted values must be held in this clock domain. Snapshot
// them at VS so changing counters/settings cannot tear a displayed frame.
// LOADING builds also draw "Loading..." and a progress bar on black while
// Play Cartridge copies the cartridge. If the boot fails the whole bar turns
// red and the text becomes "No cartridge" (load_missing: the Pocket reports no
// usable GBA cartridge) or "Check cart" (nothing could be read: an empty
// slot, which the Pocket still reports as a powered cartridge, or bad contacts).
// The frame counter is one more line, "F" (frames) or "R" (random number
// generator advances) and its digits without leading zeros, in a bottom
// corner. Sharing that corner with the clock/playtime lines, it sits directly
// above them; they keep their own place. Both boxes
// use the same font ROM and mix, and never overlap, so one lookup serves both.
module gba_playtime_overlay #(parameter bit LOADING=0)(
    input wire clk,reset,
    input wire [23:0] rgb_in,
    input wire de_in,skip_in,hs_in,vs_in,
    input wire short_frame, // 136 active lines (zoom aspect) instead of 160
    input wire [2:0] show, // wall / session / total, all off by default upstream
    input wire [2:0] corner, // 0..3: legacy corners; 4: top centre; 5: bottom centre
    input wire wall_valid,
    input wire [15:0] wall_hhmm,
    input wire [27:0] session_hhmm,total_hhmm,
    input wire [1:0] frame_corner, // frame counter: 0 off, 1 bottom left, 2 bottom right
    input wire [31:0] frame_bcd, // eight BCD digits, most significant nibble first
    input wire frame_rng, // frame_bcd counts RNG advances: prefix "R", not "F"
    input wire loading,load_failed,load_missing, // video clock; used only when LOADING
    input wire [7:0] load_progress, // 0..255 of the copy
    output wire [23:0] rgb,
    output reg de=0,
    output reg skip=0,
    output reg hs=0,
    output reg vs=0
);
    reg [8:0] x=0,y=0;
    reg previous_de=0;
    reg [1:0] line_count=0,first_line=0,second_line=0;
    reg [2:0] position=0;
    reg clock_valid=0;
    reg [15:0] wall=0;
    reg [27:0] session=0,total=0;
    function automatic [14:0] glyph(input [4:0] ch);
        case(ch)
            0:glyph=15'b111_101_101_101_111;
            1:glyph=15'b010_110_010_010_111;
            2:glyph=15'b111_001_111_100_111;
            3:glyph=15'b111_001_111_001_111;
            4:glyph=15'b101_101_111_001_001;
            5:glyph=15'b111_100_111_001_111;
            6:glyph=15'b111_100_111_101_111;
            7:glyph=15'b111_001_010_010_010;
            8:glyph=15'b111_101_111_101_111;
            9:glyph=15'b111_101_111_001_111;
            10:glyph=15'b000_010_000_010_000;
            11:glyph=15'b111_100_100_100_111; // C (current session)
            12:glyph=15'b111_010_010_010_010; // T
            13:glyph=15'b110_101_101_101_101; // N
            14:glyph=15'b001_001_111_101_111; // d
            15:glyph=15'b100_100_111_101_101; // h
            16:glyph=15'b000_000_111_111_101; // m
            17:glyph=0; // blank
            18:glyph=15'b100_100_100_100_111; // L
            19:glyph=15'b000_000_111_101_111; // o
            20:glyph=15'b000_110_001_111_111; // a
            21:glyph=15'b010_000_010_010_010; // i
            22:glyph=15'b000_000_110_101_101; // n
            23:glyph=15'b000_111_101_111_001; // g
            24:glyph=15'b000_000_000_000_010; // .
            25:glyph=15'b000_000_111_100_111; // c
            26:glyph=15'b000_000_111_100_100; // r
            27:glyph=15'b010_111_010_010_011; // t
            28:glyph=15'b000_111_111_100_111; // e
            29:glyph=15'b100_101_110_101_101; // k
            30:glyph=15'b111_100_110_100_100; // F (frame counter)
            31:glyph=15'b110_101_110_101_101; // R (RNG advance counter)
        endcase
    endfunction
    function automatic [1:0] raster_mask(input [4:0] symbol,input [2:0] px,py);
        reg [14:0] bitmap;
        begin
            bitmap=glyph(symbol);raster_mask=0;
            for(integer gy=0;gy<5;gy=gy+1)begin
                for(integer gx=0;gx<3;gx=gx+1)begin
                    if(bitmap[14-gy*3-gx])begin
                        if(px==gx+1 && py==gy+1)raster_mask[1]=1;
                        if(px>=gx && px<=gx+2 && py>=gy && py<=gy+2)raster_mask[0]=1;
                    end
                end
            end
        end
    endfunction
    // Messages are twelve 5-pixel cells: " Loading... ", "No cartridge" and
    // " Check cart ". "Loading..." keeps its original position, (95,70).
    function automatic [4:0] message_symbol(input integer bank,character);
        string text;
        begin
            text=bank==0 ? " Loading... " : bank==1 ? "No cartridge" : " Check cart ";
            case(text[character])
                "L":message_symbol=18;"o":message_symbol=19;"a":message_symbol=20;"d":message_symbol=14;
                "i":message_symbol=21;"n":message_symbol=22;"g":message_symbol=23;".":message_symbol=24;
                "N":message_symbol=13;"C":message_symbol=11;"c":message_symbol=25;"r":message_symbol=26;
                "t":message_symbol=27;"e":message_symbol=28;"h":message_symbol=15;"k":message_symbol=29;default:message_symbol=17;
            endcase
        end
    endfunction
    // 4096x2 still fills one M10K; release builds keep the 2048-entry ROM.
    (* romstyle="M10K" *) reg [1:0] font_masks[0:(LOADING ? 4095 : 2047)];
    initial begin
        for(integer n=0;n<2048;n=n+1)font_masks[n]=raster_mask(n[10:6],n[5:3],n[2:0]);
        // Upper half: one 64x8 bitmap per message, addressed {bank,row,column}.
        if(LOADING)for(integer n=0;n<2048;n=n+1)
            font_masks[2048+n]=n<1536 && n%64<60 && (n/64)%8<7 ?
                raster_mask(message_symbol(n/512,(n%64)/5),3'((n%64)%5),3'((n/64)%8)) : 2'd0;
    end
    reg [1:0] pixel_mask=0;
    reg show_loading=0,loading_failed=0,loading_missing=0;
    reg [7:0] progress=0;
    // The message is a fixed 60x7 bitmap at (90,70) in the font ROM's upper
    // half, addressed {bank, row, column}; the playtime text path is untouched.
    wire in_loading_text=x>=9'd90 && x<9'd150 && y>=9'd70 && y<9'd77;
    wire [5:0] loading_column=x[5:0]+6'd38; // x-90 mod 64
    wire [1:0] message_bank=!loading_failed ? 2'd0 : loading_missing ? 2'd1 : 2'd2;
    wire [2:0] loading_row=y[2:0]+3'd2; // y-70 mod 8
    reg mask_enabled=0;
    reg [23:0] base_rgb=0;
    // ROM and base pixel capture on the same edge. The output mux retains
    // the existing one-clock RGB/control latency without a second stage.
    always @(posedge clk)begin
        if(LOADING && show_loading)pixel_mask<=font_masks[{1'b1,message_bank,loading_row,loading_column}];
        else pixel_mask<=font_masks[{1'b0,in_frame ? frame_ch : ch,column,in_frame ? frame_row : row}];
    end
    assign rgb=mask_enabled ? (pixel_mask[1] ? 24'hffffff : pixel_mask[0] ? 24'd0 : base_rgb) : base_rgb;
    wire centred=position==4 || position==5;
    wire bottom=position==2 || position==3 || position==5;
    wire has_days=duration[27:16]!=0;
    reg [2:0] day_digits;
    always @*begin
        if(duration[27:24]!=0)day_digits=3;
        else if(duration[23:20]!=0)day_digits=2;
        else day_digits=1;
    end
    wire [4:0] text_chars=source_line==0 ? 5 : has_days ? 10+day_digits : 8;
    wire [8:0] text_width={4'd0,text_chars}*9'd5;
    wire [8:0] origin_x=centred ? (9'd240-text_width)/2 : position[0] ? 9'd238-text_width : 9'd2;
    // short_frame: the 240x136 zoom slot drops 24 lines, so the bottom moves up.
    wire [8:0] origin_y=bottom ? (short_frame ? 9'd134 : 9'd158)-{4'd0,line_count,3'd0} : 9'd2;
    // A 128-pixel bar under the text: x 56..183, y 82..85.
    wire [8:0] bar_x=x-9'd56;
    wire in_bar=y>=9'd82 && y<9'd86 && bar_x<9'd128;
    wire bar_filled=progress!=0 && bar_x[6:0]<=progress[7:1];
    // A failed boot fills the whole bar red, so a failure at 0% is visible.
    wire [23:0] loading_rgb=!in_bar ? 24'd0 : loading_failed ? 24'hff3030 : !bar_filled ? 24'h404040 : 24'hffffff;
    wire in_area=x>=origin_x && x<origin_x+text_width && y>=origin_y && y<origin_y+9'd24;
    wire [4:0] local_y=5'(y-origin_y);
    wire [1:0] line_number=local_y[4:3];
    wire [1:0] source_line=line_number==0 ? first_line : line_number==1 ? second_line : 2'd2;
    wire [6:0] local_x=7'(x-origin_x);
    // Frame counter line: "F" or "R", then the significant digits, all held
    // from VS.
    reg [1:0] frame_position=0;
    reg frame_advances=0;
    reg [31:0] frames=0;
    reg [3:0] frame_digits=1; // 1..8, leading zeros dropped
    function automatic [3:0] significant_digits(input [31:0] bcd);
        begin
            significant_digits=1;
            for(integer digit=1;digit<8;digit=digit+1)
                if(bcd[digit*4+:4]!=0)significant_digits=4'(digit+1);
        end
    endfunction
    wire frame_on=frame_position==2'd1 || frame_position==2'd2;
    wire frame_right=frame_position==2'd2;
    // Sharing a bottom corner, stack directly above the clock/playtime lines.
    wire frame_shared=frame_right ? position==3 : position==2;
    wire [8:0] frame_width={5'd0,frame_digits}*9'd5+9'd5;
    wire [8:0] frame_origin_x=frame_right ? 9'd238-frame_width : 9'd2;
    wire [8:0] frame_origin_y=(short_frame ? 9'd126 : 9'd150)-(frame_shared ? {4'd0,line_count,3'd0} : 9'd0);
    wire in_frame=frame_on && x>=frame_origin_x && x<frame_origin_x+frame_width &&
        y>=frame_origin_y && y<frame_origin_y+9'd7;
    wire [6:0] frame_local_x=7'(x-frame_origin_x);
    wire [2:0] frame_row=3'(y-frame_origin_y);
    // The font ROM already registers this address. A combinational lookup
    // shares quotient and remainder without adding a pixel of latency.
    // The two text boxes never overlap, so they share this lookup too.
    (* romstyle="MLAB" *) reg [7:0] character_columns[0:127];
    initial for(integer pixel=0;pixel<128;pixel=pixel+1)
        character_columns[pixel]={5'(pixel/5),3'(pixel%5)};
    wire [6:0] text_x=in_frame ? frame_local_x : local_x;
    wire [4:0] character=character_columns[text_x][7:3];
    wire [2:0] column=character_columns[text_x][2:0],row=local_y[2:0];
    reg [4:0] frame_ch;
    always @*begin
        frame_ch=frame_advances ? 5'd31 : 5'd30;
        // Bound the digit mux explicitly, as for the day digits.
        if(character!=0)case(frame_digits-character[3:0])
            0:frame_ch={1'b0,frames[3:0]};
            1:frame_ch={1'b0,frames[7:4]};
            2:frame_ch={1'b0,frames[11:8]};
            3:frame_ch={1'b0,frames[15:12]};
            4:frame_ch={1'b0,frames[19:16]};
            5:frame_ch={1'b0,frames[23:20]};
            6:frame_ch={1'b0,frames[27:24]};
            7:frame_ch={1'b0,frames[31:28]};
            default:frame_ch=17;
        endcase
    end
    reg [4:0] ch;
    reg line_enabled;
    reg [27:0] duration;
    wire [4:0] duration_start=has_days ? {2'd0,day_digits}+5'd3 : 5'd1;
    always @*begin
        ch=13;duration=source_line==1 ? session : total;
        line_enabled=line_number<line_count;
        if(source_line==0)begin
            case(character)
                0:ch=clock_valid ? wall[15:12] : 4'd13;
                1:ch=clock_valid ? wall[11:8] : 4'd13;
                2:ch=10;
                3:ch=clock_valid ? wall[7:4] : 4'd13;
                4:ch=clock_valid ? wall[3:0] : 4'd13;
                default:ch=15;
            endcase
        end else begin
            ch=17;
            if(character==0)ch=source_line==1 ? 11 : 12;
            else if(has_days && character<=day_digits)begin
                // Bound the digit mux explicitly; avoid a wide variable shift.
                case(day_digits-character[2:0])
                    0:ch={1'b0,duration[19:16]};
                    1:ch={1'b0,duration[23:20]};
                    2:ch={1'b0,duration[27:24]};
                    default:ch=17;
                endcase
            end else if(has_days && character=={2'd0,day_digits}+5'd1)ch=14;
            else begin
                if(character==duration_start)ch={1'b0,duration[15:12]};
                else if(character==duration_start+5'd1)ch={1'b0,duration[11:8]};
                else if(character==duration_start+5'd2)ch=15;
                else if(character==duration_start+5'd4)ch={1'b0,duration[7:4]};
                else if(character==duration_start+5'd5)ch={1'b0,duration[3:0]};
                else if(character==duration_start+5'd6)ch=16;
            end
        end
    end
    always @(posedge clk)begin
        if(reset)begin
            x<=0;y<=0;previous_de<=0;line_count<=0;show_loading<=0;frame_position<=0;
            base_rgb<=0;mask_enabled<=0;de<=0;skip<=0;hs<=0;vs<=0;
        end else begin
            de<=de_in;skip<=skip_in;hs<=hs_in;vs<=vs_in;
            // Blanking RGB carries APF scaler commands; recolor active pixels only.
            base_rgb<=show_loading && de_in ? loading_rgb : rgb_in;
            mask_enabled<=de_in && (show_loading ? in_loading_text : in_frame ||
                (in_area && row<7 && line_enabled && (source_line!=0 || character<5)));
            previous_de<=de_in;
            if(previous_de && !de_in)y<=y+1'b1;
            if(de_in && !skip_in)x<=x+1'b1;
            if(hs_in)x<=0;
            if(vs_in)begin
                x<=0;y<=0;position<=corner;
                // Pack enabled sources once per frame, off the pixel path.
                line_count<={1'b0,show[0]}+{1'b0,show[1]}+{1'b0,show[2]};
                first_line<=show[0] ? 2'd0 : show[1] ? 2'd1 : 2'd2;
                second_line<=show[0] && show[1] ? 2'd1 : 2'd2;
                clock_valid<=wall_valid;wall<=wall_hhmm;session<=session_hhmm;total<=total_hhmm;
                frame_position<=frame_corner;frames<=frame_bcd;frame_digits<=significant_digits(frame_bcd);
                frame_advances<=frame_rng;
                show_loading<=LOADING && loading;loading_failed<=LOADING && load_failed;
                loading_missing<=LOADING && load_missing;
                progress<=LOADING ? load_progress : 8'd0;
            end
        end
    end
endmodule
