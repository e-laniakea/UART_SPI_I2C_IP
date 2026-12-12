// Included inside a temporary copy of do254_sync_fifo for white-box induction.
// An arbitrary stable slot is sufficient: this proof holds for every choice
// of slot, for every trace. Empty FIFO data and unused RAM are unconstrained.
initial assume (!rst_n);
(* anyconst *) reg [ADDR_W-1:0] slot;
reg [DATA_WIDTH-1:0] word;
reg [ADDR_W-1:0] head;
reg [CNT_W-1:0] used;
reg over, under;
wire [ADDR_W-1:0] tail = head + used[ADDR_W-1:0];
wire [ADDR_W-1:0] distance = slot - head;
wire push = wr_en && used < DEPTH;
wire pop  = rd_en && used > 0;

// Reference queue tracks the number of accepted words and the oldest slot.
// Simultaneous read/write honors the pre-edge full and empty flags.
always @(posedge clk) begin
    if (!rst_n || flush) begin
        used <= 0;
        head <= 0;
        over <= 0;
        under <= 0;
    end else begin
        used <= used + push - pop;
        head <= head + pop;
        if (push && tail == slot) word <= din;
        over <= wr_en && !push;
        under <= rd_en && !pop;
    end
end

always @* begin
    assert (count <= DEPTH);
    assert (count == (rst_n ? used : 0));
    assert (full == (rst_n && used == DEPTH));
    assert (empty == (!rst_n || used == 0));
    assert (almost_full == (rst_n && used >= ALMOST_FULL_THRESH));
    assert (almost_empty == (!rst_n || used <= ALMOST_EMPTY_THRESH));
    assert (overflow == (rst_n && over));
    assert (underflow == (rst_n && under));
    assert (rptr == (rst_n ? head : 0));
    assert (wptr == (rst_n ? tail : 0));
    if (rst_n && distance < used) assert (mem[slot] == word);
    if (rst_n && used != 0 && slot == head) assert (dout == word);
end
