// Every case drives RXD externally. Only the APB master reads the result.
task automatic apb(input bit write,input [7:0] a,input [31:0] val,output logic [31:0] result);
    sel=1;wr=write;enable=0;addr=a;data=val;
    @(negedge clk);enable=1;
    @(posedge clk);
    if(!ready || error)$fatal(1,"APB access %h",a);
    result=rd;
    @(negedge clk);sel=0;enable=0;wr=0;addr=0;data=0;
endtask
task automatic send_byte(input integer bits,parity,stops,period,input [7:0] v);
    integer i;
    bit p;
    p=(parity==2);
    rxd=0; repeat(period) @(negedge clk);
    for(i=0;i<bits;i++) begin
        rxd=v[i];p=p^v[i];repeat(period) @(negedge clk);
    end
    if(parity!=0)begin rxd=p;repeat(period) @(negedge clk);end
    rxd=1;repeat(period*stops) @(negedge clk);
endtask
task automatic drive_uart(input integer idx,output integer bad,output string metrics);
    integer d,f,bits,parity,stops,t,period,gap,width,kind,k,mode;
    logic [31:0] cfg,stat,levels,counters,tmp,x,y,after_read;
    logic [7:0] a,b;
    bad=0;k=idx/12;kind=k/6;mode=k%6;
    case (kind)
        0:begin d=26;f=32;period=434;end
        1:begin d=26;f=0;period=432;end
        2:begin d=5;f=64;period=100;end
        3:begin d=1;f=0;period=32;end
        default:begin d=0;f=0;period=16;end
    endcase
    t=d+1;
    bits=mode==4?7:8;
    parity=mode>=4?mode-3:0;
    stops=(mode==3||mode==5)?2:1;
    case(mode)
        0:a=8'h55;
        1:a=8'hff;
        2:a=8'h00;
        3:a=8'h91;
        4:a=8'h2a;
        default:a=8'ha6;
    endcase
    b=bits==7?8'h4d:8'hcd;
    width=(mode==0 || mode==1 || mode==4)?(t>1?2:1):t;
    gap=(idx%12+8)*t;
    if(idx%12==0)begin width=0;gap=0;end
    if(idx%12==11)gap=12*t+t/2;
    cfg=d|(f<<21)|((bits-5)<<16)|((parity!=0)?32'h40000:0)
        |((parity==2)?32'h80000:0)|((stops==2)?32'h80100000:0);
    rst_n=1;repeat(5)@(negedge clk);
    apb(1,8,cfg,tmp);apb(1,4,1,tmp);
    repeat(48*t)@(negedge clk);
    if(width!=0) begin
        rxd=0;repeat(width) @(negedge clk);
        rxd=1;repeat(gap-width) @(negedge clk);
    end
    send_byte(bits,parity,stops,period,a);
    send_byte(bits,parity,stops,period,b);
    repeat(3*period)@(negedge clk);
    apb(0,28,0,levels);apb(0,12,0,stat);apb(0,40,0,counters);
    x=0;y=0;
    if(levels[15:0]>0)apb(0,36,0,x);
    if(levels[15:0]>1)apb(0,36,0,y);
    apb(0,28,0,after_read);
    if(levels!==2 || stat[23:16]!==0 || counters!==0 || after_read!==0 || x!=={24'd0,a} || y!=={24'd0,b})bad++;
    metrics=$sformatf("div=%0d frac=%0d bit_clks=%0d bits=%0d parity=%0d stops=%0d width=%0d lead=%0d tx=%02h%02h rx=%02h%02h count=%0d flags=%02h counters=%08h",d,f,period,bits,parity,stops,width,gap,a,b,x[7:0],y[7:0],levels,stat[23:16],counters);
endtask
