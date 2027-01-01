// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// A Z80 (NMOS) that asks for one operation of its bus at a time: a fetch, an access, or some clocks
// of work inside. The machine around it decides how long that takes. T-states are only a number at
// len_o, so nothing here depends on their speed.
//
// The machine answers with ready_i, and rdata_i in the same clock. Some clocks later comes the next
// operation. Before each instruction, the CPU waits for start_i, and then looks at int_i and nmi_i.
//
// All flags are right, also the undocumented ones, with MEMPTR ("WZ") and Q, which some depend on.
// In interrupt mode 0, the byte on the bus must be an RST.

module cpu_z80 (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        sega_i,         // start as the BIOS of a Master System leaves the CPU
  input  logic        start_i,
  output logic        first_o,        // it waits for start_i
  input  logic        int_i,
  input  logic        nmi_i,          // its rising edge counts

  // Held until ready_i
  output logic        valid_o,
  output logic [2:0]  op_o,           // 0 fetch, 1 read, 2 write, 3 input, 4 output, 5 work, 6 int
  output logic [3:0]  len_o,          // T-states
  output logic [15:0] addr_o,
  output logic [15:0] refresh_o,      // on the bus in the second half of a fetch
  output logic [7:0]  wdata_o,
  input  logic        ready_i,
  input  logic [7:0]  rdata_i
);

  typedef enum logic [2:0] {OpFetch, OpRead, OpWrite, OpIn, OpOut, OpWork, OpInt} op_e;

  typedef enum logic [6:0] {
    StClear, StStart, StInt, StNmi, StNmiWork, StFetch, StDecode, StExec,
    // The address of an operand in memory, and the operand
    StMemAddr, StDisp, StDispWork, StDispAdd, StDispWz, StCbOp, StCbWork, StMemOp, StImmN,
    StImmWork, StMemRead, StMemLoad, StMemWork, StMemMod, StMemWrite, StMemCopy,
    // Values in the instruction
    StImmLo, StImmHi, StPairWrite,
    // Registers
    StRegRead, StRegWrite, StAlu, StIncWork, StIncPair, StAddWork, StAddGet, StAddWz, StAdd,
    StExDe, StExHl, StExTmp, StIrWork, StIr, StSpHl,
    // Jumps
    StJumpTest, StDjnzWork, StDjnz, StJumpWork, StJumpAdd, StWzPc, StNear, StFar, StJumpTmp,
    // Memory at an address: A, or two bytes
    StNnAddr, StPairAddr, StAccMem, StAccWz, StPairGet, StPair1, StPair2, StPair3, StPair4, StPop,
    StRetWork, StPushWork, StPushGet, StPush, StPush1, StPush2, StPush3, StPush4, StVector,
    StExWork, StEx1, StEx2, StEx3, StExWork2, StEx4, StWzTmp,
    // Ports
    StPortN, StPortC, StPort, StPortWz, StPortFlags,
    // Digits
    StRrd, StRrdRead, StRrdWork, StRrdMod, StRrdWrite, StRrdWz,
    // Blocks
    StBlWork, StBlHl, StBlRead, StBlDe, StBlBc, StBlB, StBlIn, StBlOut, StBlWrite, StBlWork2,
    StBlStep, StBlStepDe, StBlStepWz, StBlCount, StBlFlags, StBlAgain, StBlPc, StBlWz
  } state_e;

  typedef enum logic [1:0] {PgMain, PgCb, PgIndexCb, PgEd} page_e;

  state_e      state_q, state_d;
  page_e       page_q;
  logic [7:0]  op_q;
  logic [1:0]  index_q;               // IX, IY or neither: 2, 3, 0

  logic [15:0] pc_q, addr_q, last_q;
  logic [7:0]  hi_q, lo_q;            // a value on its way
  logic [7:0]  a_q, f_q, i_q, r_q;
  logic [15:0] af2_q;
  logic        exx_q;                 // the other BC, DE and HL
  logic        iff1_q, iff2_q, ei_q, halted_q;
  logic [1:0]  im_q;
  logic [7:0]  q_q;                   // the flags of the last instruction, if it changed them
  logic [1:0]  last_flags_q;          // bits 5 and 3 of it, for SCF and CCF
  logic        changed_q;             // this one has
  logic        ir_read_q;             // the last instruction was LD A,I or LD A,R
  logic        nmi_last_q;
  logic        vector_q;              // an interrupt in mode 2
  logic        more_q;
  logic [3:0]  clear_q;

  logic [1:0]  x;
  logic [2:0]  y, z;
  assign {x, y, z} = op_q;

  // The flags' bits: sign, zero, 5, half, 3, parity, subtract, carry
  localparam int unsigned FlZ = 6;
  localparam int unsigned FlH = 4;
  localparam int unsigned FlP = 2;
  localparam int unsigned FlN = 1;
  localparam int unsigned FlC = 0;

  /////////////////////
  // Register file   //
  /////////////////////

  // 0 BC, 1 DE, 2 HL, 4 to 6 the other set, 8 IX, 9 IY, 10 SP, 11 WZ
  localparam logic [3:0] RegSp = 4'd10;
  localparam logic [3:0] RegWz = 4'd11;

  logic [15:0] regs [16];
  logic [3:0]  raddr, waddr;
  logic [15:0] rdata, wdata;
  logic [1:0]  reg_we;
  logic        reg_byte;              // write the byte v8, not the sum

  assign rdata = regs[raddr];
  always_ff @(posedge clk_i) begin
    for (int unsigned i = 0; i < 2; i++) begin
      if (reg_we[i]) regs[waddr][8*i+:8] <= wdata[8*i+:8];
    end
  end

  logic [3:0] reg_bc, reg_de, reg_hl, reg_hlx;
  assign reg_bc  = {1'b0, exx_q, 2'd0};
  assign reg_de  = {1'b0, exx_q, 2'd1};
  assign reg_hl  = {1'b0, exx_q, 2'd2};
  assign reg_hlx = index_q[1] ? {3'b100, index_q[0]} : reg_hl;

  // BC, DE, HL and SP
  function automatic logic [3:0] pair(logic [1:0] p, logic exx, logic [3:0] hlx);
    unique case (p)
      2'd2:    return hlx;
      2'd3:    return RegSp;
      default: return {1'b0, exx, p};
    endcase
  endfunction
  // Where B, C, D, E, H and L are
  function automatic logic [3:0] byte_pair(logic [1:0] r, logic exx, logic [3:0] hlx);
    return (r == 2'd2) ? hlx : {1'b0, exx, r};
  endfunction

  ///////////
  // Adder //
  ///////////

  typedef enum logic [1:0] {XReg, XAddr, XPc, XTmp} x_e;
  typedef enum logic [2:0] {YZero, YOne, YLess1, YLess2, YLess256, YDisp, YReg, YNotReg} y_e;

  x_e          x_sel;
  y_e          y_sel;
  logic        carry_in;
  logic [15:0] add_x, add_y, sum;
  logic        sum_carry, sum_half, sum_over;

  always_comb begin
    unique case (x_sel)
      XReg:    add_x = rdata;
      XAddr:   add_x = addr_q;
      XPc:     add_x = pc_q;
      default: add_x = {hi_q, lo_q};
    endcase
    unique case (y_sel)
      YZero:    add_y = '0;
      YOne:     add_y = 16'd1;
      YLess1:   add_y = 16'hFFFF;
      YLess2:   add_y = 16'hFFFE;
      YLess256: add_y = 16'hFF00;
      YDisp:    add_y = {{8{lo_q[7]}}, lo_q};
      YReg:     add_y = rdata;
      default:  add_y = ~rdata;
    endcase
    {sum_carry, sum} = {1'b0, add_x} + {1'b0, add_y} + {16'd0, carry_in};
    sum_half = add_x[12] ^ add_y[12] ^ sum[12];
    sum_over = (add_x[15] == add_y[15]) & (add_x[15] != sum[15]);
  end

  ////////////////
  // Arithmetic //
  ////////////////

  function automatic logic parity(logic [7:0] v);
    return ~^v;
  endfunction
  // S, Z, 5 and 3 of a result, with the other flags 0
  function automatic logic [7:0] result_flags(logic [7:0] v);
    return {v[7], v == '0, v[5], 1'b0, v[3], 3'd0};
  endfunction

  logic [7:0] alu_x, alu_y, alu_r;
  logic       alu_sub, alu_cin, alu_carry, alu_half, alu_over;

  always_comb begin
    logic [7:0] other;
    other = alu_sub ? ~alu_y : alu_y;
    {alu_carry, alu_r} = {1'b0, alu_x} + {1'b0, other} + {8'd0, alu_sub ^ alu_cin};
    alu_carry = alu_carry ^ alu_sub;
    alu_half  = alu_x[4] ^ alu_y[4] ^ alu_r[4];
    alu_over  = (alu_x[7] == other[7]) & (alu_x[7] != alu_r[7]);
  end

  // The eight operations with A
  logic [7:0] acc_r, acc_f;
  always_comb begin
    acc_r = alu_r;
    acc_f = result_flags(alu_r) | {3'd0, alu_half, 1'b0, alu_over, alu_sub, alu_carry};
    unique case (y)
      3'd4: acc_r = a_q & lo_q;
      3'd5: acc_r = a_q ^ lo_q;
      3'd6: acc_r = a_q | lo_q;
      3'd7: {acc_r, acc_f[5], acc_f[3]} = {a_q, lo_q[5], lo_q[3]};
      default: ;
    endcase
    if (y inside {3'd4, 3'd5, 3'd6}) begin
      acc_f = result_flags(acc_r) | {3'd0, y == 3'd4, 1'b0, parity(acc_r), 2'd0};
    end
  end

  // Shifts and rotations of lo_q or A, and changes of a bit
  logic [7:0] shift_x, shift_r, bit_mask, cb_r, cb_f;
  logic       shift_c;
  always_comb begin
    shift_x = (state_q == StExec) ? a_q : lo_q;
    shift_c = y[0] ? shift_x[0] : shift_x[7];
    unique case (y)
      3'd0:    shift_r = {shift_x[6:0], shift_x[7]};
      3'd1:    shift_r = {shift_x[0], shift_x[7:1]};
      3'd2:    shift_r = {shift_x[6:0], f_q[FlC]};
      3'd3:    shift_r = {f_q[FlC], shift_x[7:1]};
      3'd4:    shift_r = {shift_x[6:0], 1'b0};
      3'd5:    shift_r = {shift_x[7], shift_x[7:1]};
      3'd6:    shift_r = {shift_x[6:0], 1'b1};
      default: shift_r = {1'b0, shift_x[7:1]};
    endcase
    bit_mask = 8'd1 << y;
    cb_f     = f_q;
    unique case (x)
      2'd0: begin
        cb_r = shift_r;
        cb_f = result_flags(shift_r) | {5'd0, parity(shift_r), 1'b0, shift_c};
      end
      2'd1: begin
        // A bit in memory shows bits 5 and 3 of MEMPTR.
        cb_r = lo_q;
        cb_f = {(y == 3'd7) & lo_q[7], (lo_q & bit_mask) == '0, lo_q[5], 1'b1, lo_q[3],
                (lo_q & bit_mask) == '0, 1'b0, f_q[FlC]};
        if (state_q == StMemMod) {cb_f[5], cb_f[3]} = {rdata[13], rdata[11]};
      end
      2'd2:    cb_r = lo_q & ~bit_mask;
      default: cb_r = lo_q | bit_mask;
    endcase
  end

  // DAA
  logic [7:0] fix;
  logic       fix_high;
  assign fix_high = f_q[FlC] | (a_q > 8'h99);
  assign fix      = {1'b0, {2{fix_high}}, 2'd0, {2{f_q[FlH] | (a_q[3:0] > 4'd9)}}, 1'b0};

  // Blocks: LDI, CPI, INI and OUTI, which decrement with y[0] and repeat with y[1]
  logic [7:0] block_f;
  logic [3:0] block_n;
  logic       again;
  always_comb begin
    logic odd;
    odd     = 1'b0;
    block_n = alu_r[3:0] - {3'd0, alu_half & (z == 3'd1)};
    unique case (z[1:0])
      2'd0: begin
        block_f = {f_q[7:6], block_n[1], 1'b0, block_n[3], more_q, 1'b0, f_q[FlC]};
        again   = more_q;
      end
      2'd1: begin
        block_f = {alu_r[7], alu_r == '0, block_n[1], alu_half, block_n[3], more_q, 1'b1, f_q[FlC]};
        again   = more_q & (alu_r != '0);
      end
      default: begin
        // hi_q has B.
        block_f = result_flags(hi_q) | {3'd0, alu_carry, 2'd0, lo_q[7], alu_carry};
        again   = (hi_q != '0);
        odd     = ^{alu_r[2:0], hi_q};
        if (again && y[1]) begin
          if (!alu_carry) begin
            odd = odd ^ (^hi_q[2:0]);
          end else if (lo_q[7]) begin
            odd          = odd ^ (^(hi_q[2:0] - 3'd1));
            block_f[FlH] = (hi_q[3:0] == '0);
          end else begin
            odd          = odd ^ (^(hi_q[2:0] + 3'd1));
            block_f[FlH] = (hi_q[3:0] == '1);
          end
        end
        block_f[FlP] = ~odd;
      end
    endcase
    again = again & y[1];
  end

  logic condition;
  always_comb begin
    logic flag;
    unique case (y[2:1])
      2'd0:    flag = f_q[FlZ];
      2'd1:    flag = f_q[FlC];
      2'd2:    flag = f_q[FlP];
      default: flag = f_q[7];
    endcase
    condition = (flag == y[0]);
    // JR has its conditions, Z and C, in other bits.
    if (page_q == PgMain && x == 2'd0) begin
      condition = ((y[1] ? f_q[FlC] : f_q[FlZ]) == y[0]) | (y == 3'd3);
    end
  end

  /////////////////////////
  // One byte's register //
  /////////////////////////

  // A register by its number. H and L are never a part of IX or IY beside an operand in memory.
  logic [2:0] src;
  logic [3:0] byte_hlx;
  logic [7:0] src_value, v8;
  logic       in_memory, byte_we;
  logic [2:0] dst;

  assign in_memory = (page_q == PgIndexCb) |
                     ((page_q == PgMain) & (x == 2'd1) & ((y == 3'd6) | (z == 3'd6)));
  assign byte_hlx  = in_memory ? reg_hl : reg_hlx;
  assign src_value = (src == 3'd7) ? a_q : src[0] ? rdata[7:0] : rdata[15:8];
  logic wz_acc;
  always_comb begin
    wdata = reg_byte ? {v8, v8} : sum;
    if (state_q == StClear && sega_i && clear_q == RegSp) wdata = 16'hDFF0;
    if (wz_acc) wdata[15:8] = a_q;
  end

  /////////////
  // Control //
  /////////////

  logic        serve_int, serve_nmi, done;
  logic        lo_bus, hi_bus, lo_v8, tmp_sum, addr_sum, pc_sum, a_v8, f_we;
  logic [7:0]  f_new;
  logic        pair_af, store, ld_pair;

  assign serve_nmi = nmi_i & ~nmi_last_q;
  assign serve_int = int_i & iff1_q & ~ei_q;
  assign first_o   = (state_q == StStart);

  // Two bytes to memory, and not from there
  assign ld_pair = (page_q == PgEd) ? (x == 2'd1) & (z == 3'd3) : (x == 2'd0) & (z == 3'd2);
  assign store   = ld_pair & ~y[0];
  assign pair_af = (page_q == PgMain) & (x == 2'd3) & (y == 3'd6) & (z inside {3'd1, 3'd5});

  logic op_uses_memory;
  always_comb begin
    unique case (page_q)
      PgMain: begin
        unique case (x)
          2'd0:    op_uses_memory = (y == 3'd6) & (z inside {3'd4, 3'd5, 3'd6});
          2'd1:    op_uses_memory = (y == 3'd6) ^ (z == 3'd6);
          2'd2:    op_uses_memory = (z == 3'd6);
          default: op_uses_memory = 1'b0;
        endcase
      end
      PgCb:    op_uses_memory = (z == 3'd6);
      default: op_uses_memory = 1'b0;
    endcase
  end

  always_comb begin
    state_d  = state_q;
    done     = 1'b0;
    raddr    = reg_hlx;
    waddr    = reg_hlx;
    reg_we   = '0;
    reg_byte = 1'b0;
    byte_we  = 1'b0;
    src      = z;
    dst      = y;
    v8       = lo_q;
    x_sel    = XReg;
    y_sel    = YZero;
    carry_in = 1'b0;
    lo_bus   = 1'b0;
    hi_bus   = 1'b0;
    lo_v8    = 1'b0;
    tmp_sum  = 1'b0;
    addr_sum = 1'b0;
    pc_sum   = 1'b0;
    a_v8     = 1'b0;
    wz_acc   = 1'b0;
    f_we     = 1'b0;
    f_new    = acc_f;
    alu_x    = a_q;
    alu_y    = lo_q;
    alu_sub  = (y inside {3'd2, 3'd3, 3'd7});
    alu_cin  = f_q[FlC] & (y inside {3'd1, 3'd3});
    valid_o  = 1'b0;
    op_o     = OpWork;
    len_o    = 4'd1;
    addr_o   = last_q;
    wdata_o  = lo_q;

    unique case (state_q)
      StClear: begin
        // All registers are 0 at first, except SP.
        waddr    = clear_q;
        reg_we   = '1;
        reg_byte = 1'b1;
        v8       = (clear_q == RegSp) ? 8'hFF : 8'h00;
        if (clear_q == '1) state_d = StStart;
      end
      StStart: begin
        if (start_i) state_d = serve_nmi ? StNmi : serve_int ? StInt : StFetch;
      end
      StInt: begin
        // hi_q and lo_q get the address of the program in modes 0 and 1.
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpInt, 4'd7, pc_q};
        if (ready_i) state_d = StPush;
      end
      StNmi: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpFetch, 4'd4, pc_q};
        if (ready_i) state_d = StNmiWork;
      end
      StNmiWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = StPush;
      end
      StFetch: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpFetch, 4'd4, pc_q};
        {x_sel, y_sel} = {XPc, YOne};
        pc_sum = ready_i & ~halted_q;
        if (ready_i) begin
          state_d = StDecode;
          if (halted_q) {state_d, done} = {StStart, 1'b1};
        end
      end

      StDecode: begin
        state_d = StExec;
        if (op_uses_memory) state_d = StMemAddr;
        if (page_q == PgMain) begin
          if (op_q inside {8'hDD, 8'hFD, 8'hED}) state_d = StFetch;
          if (op_q == 8'hCB) state_d = index_q[1] ? StDisp : StFetch;
        end
      end

      StExec: begin
        // The first step of everything without an operand in memory
        state_d = StStart;
        done    = 1'b1;
        unique case (page_q)
          PgMain: begin
            unique case (x)
              2'd0: begin
                unique case (z)
                  3'd0: begin
                    if (y == 3'd2) {state_d, done} = {StDjnzWork, 1'b0};
                    if (y > 3'd2) {state_d, done} = {StImmLo, 1'b0};
                  end
                  3'd1: {state_d, done} = {y[0] ? StAddWork : StImmLo, 1'b0};
                  3'd2: {state_d, done} = {y[2] ? StImmLo : StPairAddr, 1'b0};
                  3'd3: {state_d, done} = {StIncWork, 1'b0};
                  3'd6: {state_d, done} = {StImmLo, 1'b0};
                  3'd7: begin
                    f_we = 1'b1;
                    a_v8 = 1'b1;
                    unique case (y)
                      3'd4: begin
                        alu_y   = fix;
                        alu_sub = f_q[FlN];
                        alu_cin = 1'b0;
                        v8      = alu_r;
                        f_new   = result_flags(alu_r) |
                                  {3'd0,
                                   f_q[FlN] ? f_q[FlH] & (a_q[3:0] < 4'd6) : (a_q[3:0] > 4'd9),
                                   1'b0, parity(alu_r), f_q[FlN], fix_high};
                      end
                      3'd5: begin
                        v8    = ~a_q;
                        f_new = {f_q[7:6], v8[5], 1'b1, v8[3], f_q[FlP], 1'b1, f_q[FlC]};
                      end
                      3'd6, 3'd7: begin
                        v8    = a_q;
                        f_new = {f_q[7:6], 1'b0, y[0] & f_q[FlC], 1'b0, f_q[FlP], 1'b0,
                                 ~(y[0] & f_q[FlC])};
                        f_new[5] = (last_flags_q[1] ^ f_q[5]) | a_q[5];
                        f_new[3] = (last_flags_q[0] ^ f_q[3]) | a_q[3];
                      end
                      default: begin
                        v8    = shift_r;
                        f_new = {f_q[7:6], v8[5], 1'b0, v8[3], f_q[FlP], 1'b0, shift_c};
                      end
                    endcase
                  end
                  default: {state_d, done} = {StRegRead, 1'b0};
                endcase
              end
              2'd1: if (op_q != 8'h76) {state_d, done} = {StRegRead, 1'b0};
              2'd2: {state_d, done} = {StRegRead, 1'b0};
              default: begin
                unique case (z)
                  3'd0: {state_d, done} = {StRetWork, 1'b0};
                  3'd1: begin
                    if (!y[0] || y == 3'd1) {state_d, done} = {StPop, 1'b0};
                    if (y == 3'd5) pc_sum = 1'b1;
                    if (y == 3'd7) {state_d, done} = {StIncWork, 1'b0};
                  end
                  3'd2, 3'd4, 3'd6: {state_d, done} = {StImmLo, 1'b0};
                  3'd3: begin
                    if (y < 3'd4) {state_d, done} = {StImmLo, 1'b0};
                    if (y == 3'd4) {state_d, done} = {StPop, 1'b0};
                    if (y == 3'd5) {state_d, done} = {StExDe, 1'b0};
                  end
                  3'd5: {state_d, done} = {y[0] ? StImmLo : StPushWork, 1'b0};
                  default: {state_d, done} = {StPushWork, 1'b0};
                endcase
              end
            endcase
          end
          PgCb: {state_d, done} = {StRegRead, 1'b0};
          default: begin
            if (x == 2'd1) begin
              unique case (z)
                3'd0, 3'd1: {state_d, done} = {StPortC, 1'b0};
                3'd2: {state_d, done} = {StAddWork, 1'b0};
                3'd3: {state_d, done} = {StImmLo, 1'b0};
                3'd4: begin
                  // NEG
                  alu_x   = '0;
                  alu_y   = a_q;
                  alu_sub = 1'b1;
                  alu_cin = 1'b0;
                  v8      = alu_r;
                  a_v8    = 1'b1;
                  f_we    = 1'b1;
                  f_new   = result_flags(alu_r) |
                            {3'd0, alu_half, 1'b0, alu_over, 1'b1, alu_carry};
                end
                3'd5: {state_d, done} = {StPop, 1'b0};
                3'd7: begin
                  if (y < 3'd4) {state_d, done} = {StIrWork, 1'b0};
                  else if (y < 3'd6) {state_d, done} = {StRrd, 1'b0};
                end
                default: ;
              endcase
            end else if (x == 2'd2 && y[2] && !z[2]) begin
              {state_d, done} = {z[1] ? StBlWork : StBlHl, 1'b0};
            end
          end
        endcase
      end

      ////////////////////
      // Memory operand //
      ////////////////////

      StMemAddr: begin
        addr_sum = 1'b1;
        state_d  = index_q[1] ? StDisp : StMemOp;
      end
      StDisp: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, pc_q};
        {x_sel, y_sel} = {XPc, YOne};
        pc_sum = ready_i;
        lo_bus = ready_i;
        if (ready_i) begin
          state_d = StDispWork;
          if (op_q == 8'hCB || (x == 2'd0 && z == 3'd6)) state_d = StDispAdd;
        end
      end
      StDispWork: begin
        {valid_o, len_o} = {1'b1, 4'd5};
        if (ready_i) state_d = StDispAdd;
      end
      StDispAdd: begin
        y_sel    = YDisp;
        addr_sum = 1'b1;
        state_d  = StDispWz;
      end
      StDispWz: begin
        x_sel   = XAddr;
        waddr   = RegWz;
        reg_we  = '1;
        state_d = (op_q == 8'hCB) ? StCbOp : StMemOp;
      end
      StCbOp: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, pc_q};
        {x_sel, y_sel} = {XPc, YOne};
        pc_sum = ready_i;
        if (ready_i) state_d = StCbWork;
      end
      StCbWork: begin
        {valid_o, len_o} = {1'b1, 4'd2};
        if (ready_i) state_d = StMemRead;
      end
      StMemOp: begin
        state_d = StMemRead;
        if (page_q == PgMain) begin
          if (x == 2'd0 && z == 3'd6) state_d = StImmN;
          if (x == 2'd1 && y == 3'd6) begin
            raddr   = byte_pair(z[2:1], exx_q, reg_hl);
            v8      = src_value;
            lo_v8   = 1'b1;
            state_d = StMemWrite;
          end
        end
      end
      StImmN: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, pc_q};
        {x_sel, y_sel} = {XPc, YOne};
        pc_sum = ready_i;
        lo_bus = ready_i;
        if (ready_i) state_d = index_q[1] ? StImmWork : StMemWrite;
      end
      StImmWork: begin
        {valid_o, len_o} = {1'b1, 4'd2};
        if (ready_i) state_d = StMemWrite;
      end
      StMemRead: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, addr_q};
        lo_bus = ready_i;
        if (ready_i) state_d = (page_q == PgMain && x != 2'd0) ? StMemLoad : StMemWork;
      end
      StMemLoad: begin
        {state_d, done} = {StStart, 1'b1};
        if (x == 2'd1) byte_we = 1'b1;
        else {v8, a_v8, f_we} = {acc_r, 2'b11};
      end
      StMemWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = StMemMod;
      end
      StMemMod: begin
        raddr = RegWz;
        lo_v8 = 1'b1;
        f_we  = 1'b1;
        if (page_q == PgMain) begin
          {alu_x, alu_y, alu_sub, alu_cin} = {lo_q, 8'd0, z[0], 1'b1};
          v8    = alu_r;
          f_new = result_flags(alu_r) |
                  {3'd0, alu_half, 1'b0, alu_over, alu_sub, f_q[FlC]};
        end else begin
          v8    = cb_r;
          f_new = cb_f;
          f_we  = ~x[1];
        end
        state_d = StMemWrite;
        if (page_q != PgMain && x == 2'd1) {state_d, done} = {StStart, 1'b1};
      end
      StMemWrite: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        if (ready_i) begin
          {state_d, done} = {StStart, 1'b1};
          if (page_q == PgIndexCb && z != 3'd6) {state_d, done} = {StMemCopy, 1'b0};
        end
      end
      StMemCopy: begin
        dst     = z;
        byte_we = 1'b1;
        {state_d, done} = {StStart, 1'b1};
      end

      //////////////////////////////
      // Values after the opcode  //
      //////////////////////////////

      StImmLo: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, pc_q};
        {x_sel, y_sel} = {XPc, YOne};
        pc_sum = ready_i;
        lo_bus = ready_i;
        if (ready_i) begin
          state_d = StImmHi;
          if (page_q == PgMain) begin
            if (x == 2'd0 && z == 3'd0) state_d = (y == 3'd2) ? StDjnz : StJumpTest;
            if (x == 2'd0 && z == 3'd6) state_d = StRegWrite;
            if (x == 2'd3 && z == 3'd6) state_d = StAlu;
            if (x == 2'd3 && z == 3'd3 && y != 3'd0) state_d = StPortN;
          end
        end
      end
      StImmHi: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, pc_q};
        {x_sel, y_sel} = {XPc, YOne};
        pc_sum = ready_i;
        hi_bus = ready_i;
        if (ready_i) state_d = ld_pair ? StNnAddr : (x == 2'd0) ? StPairWrite : StNear;
      end
      StPairWrite: begin
        // PUSH and POP know AF instead of SP.
        x_sel = XTmp;
        waddr = pair(y[2:1], exx_q, reg_hlx);
        if (pair_af) {v8, a_v8, f_we, f_new} = {hi_q, 2'b11, lo_q};
        else reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end

      ///////////////
      // Registers //
      ///////////////

      StRegRead: begin
        // INC and DEC have their register in y.
        src     = (page_q == PgMain && x == 2'd0) ? y : z;
        raddr   = byte_pair(src[2:1], exx_q, byte_hlx);
        v8      = src_value;
        lo_v8   = 1'b1;
        state_d = (page_q == PgMain && x == 2'd2) ? StAlu : StRegWrite;
      end
      StRegWrite: begin
        byte_we = 1'b1;
        if (page_q == PgCb) begin
          dst     = z;
          v8      = cb_r;
          f_new   = cb_f;
          f_we    = ~x[1];
          byte_we = (x != 2'd1);
        end else if (x == 2'd0 && z != 3'd6) begin
          {alu_x, alu_y, alu_sub, alu_cin} = {lo_q, 8'd0, z[0], 1'b1};
          v8    = alu_r;
          f_we  = 1'b1;
          f_new = result_flags(alu_r) |
                  {3'd0, alu_half, 1'b0, alu_over, alu_sub, f_q[FlC]};
        end
        {state_d, done} = {StStart, 1'b1};
      end
      StAlu: begin
        {v8, a_v8, f_we} = {acc_r, 2'b11};
        {state_d, done}  = {StStart, 1'b1};
      end
      StIncWork: begin
        {valid_o, len_o} = {1'b1, 4'd2};
        if (ready_i) state_d = (x == 2'd3) ? StSpHl : StIncPair;
      end
      StIncPair: begin
        raddr  = pair(y[2:1], exx_q, reg_hlx);
        waddr  = raddr;
        y_sel  = y[0] ? YLess1 : YOne;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end
      StSpHl: begin
        waddr  = RegSp;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end
      StAddWork: begin
        {valid_o, len_o} = {1'b1, 4'd7};
        if (ready_i) state_d = StAddGet;
      end
      StAddGet: begin
        tmp_sum = 1'b1;
        state_d = StAddWz;
      end
      StAddWz: begin
        {x_sel, y_sel} = {XTmp, YOne};
        waddr   = RegWz;
        reg_we  = '1;
        state_d = StAdd;
      end
      StAdd: begin
        raddr  = pair(y[2:1], exx_q, reg_hlx);
        x_sel  = XTmp;
        y_sel  = YReg;
        reg_we = '1;
        f_we   = 1'b1;
        f_new  = {f_q[7:6], sum[13], sum_half, sum[11], f_q[FlP], 1'b0, sum_carry};
        if (page_q == PgEd) begin
          carry_in = f_q[FlC];
          f_new    = {sum[15], sum == '0, sum[13], sum_half, sum[11], sum_over, 1'b0, sum_carry};
          if (!y[0]) begin
            y_sel    = YNotReg;
            carry_in = ~f_q[FlC];
            f_new[FlH] = ~sum_half;
            f_new[FlN] = 1'b1;
            f_new[FlC] = ~sum_carry;
          end
        end
        {state_d, done} = {StStart, 1'b1};
      end
      StExDe: begin
        raddr   = reg_de;
        tmp_sum = 1'b1;
        state_d = StExHl;
      end
      StExHl: begin
        raddr   = reg_hl;
        waddr   = reg_de;
        reg_we  = '1;
        state_d = StExTmp;
      end
      StExTmp: begin
        x_sel  = XTmp;
        waddr  = reg_hl;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end
      StIrWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = StIr;
      end
      StIr: begin
        if (y[1]) begin
          v8    = y[0] ? r_q : i_q;
          a_v8  = 1'b1;
          f_we  = 1'b1;
          f_new = result_flags(v8) | {5'd0, iff2_q, 1'b0, f_q[FlC]};
        end
        {state_d, done} = {StStart, 1'b1};
      end

      ///////////
      // Jumps //
      ///////////

      StDjnzWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = StImmLo;
      end
      StDjnz: begin
        raddr  = reg_bc;
        waddr  = reg_bc;
        y_sel  = YLess256;
        reg_we = '1;
        if (sum[15:8] != '0) state_d = StJumpWork;
        else {state_d, done} = {StStart, 1'b1};
      end
      StJumpTest: begin
        if (condition) state_d = StJumpWork;
        else {state_d, done} = {StStart, 1'b1};
      end
      StJumpWork: begin
        {valid_o, len_o} = {1'b1, 4'd5};
        if (ready_i) state_d = StJumpAdd;
      end
      StJumpAdd: begin
        {x_sel, y_sel} = {XPc, YDisp};
        pc_sum  = 1'b1;
        state_d = StWzPc;
      end
      StWzPc: begin
        x_sel  = XPc;
        waddr  = RegWz;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end
      StNear: begin
        // JP and CALL set MEMPTR even if they do not jump.
        x_sel  = XTmp;
        waddr  = RegWz;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
        if (z[0] || condition) {state_d, done} = {(z[2] ? StPushWork : StFar), 1'b0};
      end
      StFar: begin
        x_sel  = XTmp;
        pc_sum = 1'b1;
        {state_d, done} = {StStart, 1'b1};
      end
      StJumpTmp: begin
        x_sel   = XTmp;
        pc_sum  = 1'b1;
        state_d = StWzPc;
      end

      /////////////////////////
      // A or a pair, memory //
      /////////////////////////

      StNnAddr: begin
        x_sel    = XTmp;
        addr_sum = 1'b1;
        state_d  = StPair1;
        if (store) state_d = StPairGet;
        if (page_q == PgMain && y[1]) state_d = StAccMem;
      end
      StPairAddr: begin
        raddr    = pair(y[2:1], exx_q, reg_hlx);
        addr_sum = 1'b1;
        state_d  = StAccMem;
      end
      StAccMem: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, y[0] ? OpRead : OpWrite, 4'd3, addr_q};
        wdata_o = a_q;
        lo_bus  = ready_i;
        if (ready_i) state_d = StAccWz;
      end
      StAccWz: begin
        // MEMPTR is the next address, but storing puts A into its high byte.
        {x_sel, y_sel} = {XAddr, YOne};
        waddr  = RegWz;
        reg_we = '1;
        wz_acc = ~y[0];
        a_v8   = y[0];
        {state_d, done} = {StStart, 1'b1};
      end
      StPairGet: begin
        raddr   = pair(y[2:1], exx_q, reg_hlx);
        tmp_sum = 1'b1;
        state_d = StPair1;
      end
      StPair1: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, store ? OpWrite : OpRead, 4'd3, addr_q};
        lo_bus = ready_i & ~store;
        if (ready_i) state_d = StPair2;
      end
      StPair2: begin
        {x_sel, y_sel} = {XAddr, YOne};
        addr_sum = 1'b1;
        state_d  = StPair3;
      end
      StPair3: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, store ? OpWrite : OpRead, 4'd3, addr_q};
        wdata_o = hi_q;
        hi_bus  = ready_i & ~store;
        if (ready_i) state_d = StPair4;
      end
      StPair4: begin
        x_sel   = XAddr;
        waddr   = RegWz;
        reg_we  = '1;
        state_d = StPairWrite;
        if (vector_q) begin
          state_d = StJumpTmp;
        end else if (!ld_pair) begin
          // SP now is after the two bytes, but EX (SP),HL puts two others there.
          y_sel   = YOne;
          waddr   = RegSp;
          state_d = (page_q == PgEd || z == 3'd0 || y[0]) ? StJumpTmp : StPairWrite;
          if (z == 3'd3) {reg_we, state_d} = {2'b00, StExWork};
        end else if (store) begin
          {state_d, done} = {StStart, 1'b1};
        end
      end
      StRetWork: begin
        valid_o = 1'b1;
        if (ready_i) begin
          if (condition) state_d = StPop;
          else {state_d, done} = {StStart, 1'b1};
        end
      end
      StPop: begin
        raddr    = RegSp;
        addr_sum = 1'b1;
        state_d  = StPair1;
      end

      StPushWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = (z == 3'd5 && !y[0]) ? StPushGet : StPush;
      end
      StPushGet: begin
        raddr   = pair(y[2:1], exx_q, reg_hlx);
        tmp_sum = 1'b1;
        state_d = StPush;
      end
      StPush: begin
        raddr    = RegSp;
        y_sel    = YLess1;
        addr_sum = 1'b1;
        state_d  = StPush1;
      end
      StPush1: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        wdata_o = (z == 3'd5 && !y[0]) ? hi_q : pc_q[15:8];
        if (ready_i) state_d = StPush2;
      end
      StPush2: begin
        {x_sel, y_sel} = {XAddr, YLess1};
        addr_sum = 1'b1;
        state_d  = StPush3;
      end
      StPush3: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        wdata_o = (z == 3'd5 && !y[0]) ? lo_q : pc_q[7:0];
        if (ready_i) state_d = StPush4;
      end
      StPush4: begin
        x_sel   = XAddr;
        waddr   = RegSp;
        reg_we  = '1;
        state_d = vector_q ? StVector : StJumpTmp;
        if (z == 3'd5 && !y[0]) {state_d, done} = {StStart, 1'b1};
      end
      StVector: begin
        // The address of the interrupt program is in memory, at hi_q and lo_q.
        x_sel    = XTmp;
        addr_sum = 1'b1;
        state_d  = StPair1;
      end

      StExWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = StEx1;
      end
      StEx1: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        wdata_o = rdata[15:8];
        if (ready_i) state_d = StEx2;
      end
      StEx2: begin
        {x_sel, y_sel} = {XAddr, YLess1};
        addr_sum = 1'b1;
        state_d  = StEx3;
      end
      StEx3: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        wdata_o = rdata[7:0];
        if (ready_i) state_d = StExWork2;
      end
      StExWork2: begin
        {valid_o, len_o} = {1'b1, 4'd2};
        if (ready_i) state_d = StEx4;
      end
      StEx4: begin
        x_sel   = XTmp;
        reg_we  = '1;
        state_d = StWzTmp;
      end
      StWzTmp: begin
        x_sel  = XTmp;
        waddr  = RegWz;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end

      ///////////
      // Ports //
      ///////////

      StPortN: begin
        addr_sum = 1'b1;              // A and the byte, see below
        state_d  = StPort;
      end
      StPortC: begin
        raddr    = reg_bc;
        addr_sum = 1'b1;
        state_d  = StPort;
      end
      StPort: begin
        // IN and OUT with a number are 0xDB and 0xD3, and those with C are 0x40 and 0x41 and so on.
        logic is_in;
        is_in = (page_q == PgMain) ? y[0] : ~z[0];
        {valid_o, op_o, len_o, addr_o} = {1'b1, is_in ? OpIn : OpOut, 4'd4, addr_q};
        src     = y;
        raddr   = byte_pair(y[2:1], exx_q, reg_hl);
        wdata_o = src_value;
        if (page_q == PgMain) wdata_o = a_q;
        else if (y == 3'd6) wdata_o = '0;
        lo_bus = ready_i;
        if (ready_i) state_d = (page_q == PgMain) ? StAccWz : StPortWz;
      end
      StPortWz: begin
        {x_sel, y_sel} = {XAddr, YOne};
        waddr   = RegWz;
        reg_we  = '1;
        state_d = StPortFlags;
      end
      StPortFlags: begin
        if (!z[0]) begin
          byte_we = (y != 3'd6);
          f_we    = 1'b1;
          f_new   = result_flags(lo_q) | {5'd0, parity(lo_q), 1'b0, f_q[FlC]};
        end
        {state_d, done} = {StStart, 1'b1};
      end

      /////////////////
      // RRD and RLD //
      /////////////////

      StRrd: begin
        addr_sum = 1'b1;
        state_d  = StRrdRead;
      end
      StRrdRead: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, addr_q};
        lo_bus = ready_i;
        if (ready_i) state_d = StRrdWork;
      end
      StRrdWork: begin
        {valid_o, len_o} = {1'b1, 4'd4};
        if (ready_i) state_d = StRrdMod;
      end
      StRrdMod: begin
        // The new low digit of A. hi_q keeps the new byte.
        v8      = {a_q[7:4], y[0] ? lo_q[7:4] : lo_q[3:0]};
        a_v8    = 1'b1;
        f_we    = 1'b1;
        f_new   = result_flags(v8) | {5'd0, parity(v8), 1'b0, f_q[FlC]};
        state_d = StRrdWrite;
      end
      StRrdWrite: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        wdata_o = hi_q;
        if (ready_i) state_d = StRrdWz;
      end
      StRrdWz: begin
        {x_sel, y_sel} = {XAddr, YOne};
        waddr  = RegWz;
        reg_we = '1;
        {state_d, done} = {StStart, 1'b1};
      end

      ////////////
      // Blocks //
      ////////////

      StBlWork: begin
        valid_o = 1'b1;
        if (ready_i) state_d = z[0] ? StBlHl : StBlBc;
      end
      StBlHl: begin
        addr_sum = 1'b1;
        state_d  = (z == 3'd2) ? StBlWrite : StBlRead;
      end
      StBlRead: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpRead, 4'd3, addr_q};
        lo_bus = ready_i;
        if (ready_i) state_d = z[1] ? StBlB : z[0] ? StBlWork2 : StBlDe;
      end
      StBlDe: begin
        raddr    = reg_de;
        addr_sum = 1'b1;
        state_d  = StBlWrite;
      end
      StBlBc: begin
        raddr    = reg_bc;
        addr_sum = 1'b1;
        state_d  = z[0] ? StBlOut : StBlIn;
      end
      StBlB: begin
        raddr   = reg_bc;
        waddr   = reg_bc;
        y_sel   = YLess256;
        reg_we  = '1;                 // hi_q takes it as well
        state_d = z[0] ? StBlBc : StBlFlags;
      end
      StBlIn: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpIn, 4'd4, addr_q};
        lo_bus = ready_i;
        if (ready_i) state_d = StBlStepWz;
      end
      StBlOut: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpOut, 4'd4, addr_q};
        if (ready_i) state_d = StBlStepWz;
      end
      StBlWrite: begin
        {valid_o, op_o, len_o, addr_o} = {1'b1, OpWrite, 4'd3, addr_q};
        if (ready_i) state_d = z[1] ? StBlStep : StBlWork2;
      end
      StBlWork2: begin
        {valid_o, len_o} = {1'b1, z[0] ? 4'd5 : 4'd2};
        if (ready_i) state_d = StBlStep;
      end
      StBlStep: begin
        y_sel   = y[0] ? YLess1 : YOne;
        reg_we  = '1;
        state_d = StBlFlags;
        unique case (z[1:0])
          2'd0:    state_d = StBlStepDe;
          2'd1:    state_d = StBlStepWz;
          2'd2:    state_d = StBlB;
          default: ;
        endcase
      end
      StBlStepDe: begin
        raddr   = reg_de;
        waddr   = reg_de;
        y_sel   = y[0] ? YLess1 : YOne;
        reg_we  = '1;
        state_d = StBlCount;
      end
      StBlStepWz: begin
        // For CPI, MEMPTR itself. For INI and OUTI, the port.
        raddr   = RegWz;
        waddr   = RegWz;
        x_sel   = z[1] ? XAddr : XReg;
        y_sel   = y[0] ? YLess1 : YOne;
        reg_we  = '1;
        state_d = !z[1] ? StBlCount : z[0] ? StBlStep : StBlHl;
      end
      StBlCount: begin
        raddr   = reg_bc;
        waddr   = reg_bc;
        y_sel   = YLess1;
        reg_we  = '1;
        state_d = StBlFlags;
      end
      StBlFlags: begin
        // LDI adds A, CPI compares, INI adds C + 1 or C - 1, and OUTI adds L.
        raddr = z[0] ? reg_hl : RegWz;
        {alu_sub, alu_cin} = {z == 3'd1, 1'b0};
        if (z[1]) {alu_x, alu_y} = {lo_q, rdata[7:0]};
        f_we  = 1'b1;
        f_new = block_f;
        if (again) state_d = StBlAgain;
        else {state_d, done} = {StStart, 1'b1};
      end
      StBlAgain: begin
        {valid_o, len_o} = {1'b1, 4'd5};
        if (ready_i) state_d = StBlPc;
      end
      StBlPc: begin
        {x_sel, y_sel} = {XPc, YLess2};
        pc_sum  = 1'b1;
        state_d = StBlWz;
      end
      StBlWz: begin
        {x_sel, y_sel} = {XPc, YOne};
        waddr  = RegWz;
        reg_we = '1;
        f_we   = 1'b1;
        f_new  = {f_q[7:6], pc_q[13], f_q[4], pc_q[11], f_q[2:0]};
        {state_d, done} = {StStart, 1'b1};
      end

      default: state_d = StClear;
    endcase

    if (byte_we && dst != 3'd7) begin
      waddr    = byte_pair(dst[2:1], exx_q, byte_hlx);
      reg_we   = dst[0] ? 2'b01 : 2'b10;
      reg_byte = 1'b1;
    end
  end

  assign refresh_o = {i_q, r_q};

  logic unused;
  assign unused = ^{block_n[2], block_n[0], q_q[7:6], q_q[4], q_q[2:0]};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= StClear;
      page_q       <= PgMain;
      op_q         <= '0;
      index_q      <= '0;
      pc_q         <= '0;
      addr_q       <= '0;
      last_q       <= '0;
      hi_q         <= '0;
      lo_q         <= '0;
      a_q          <= '1;
      f_q          <= '1;
      i_q          <= '0;
      r_q          <= '0;
      af2_q        <= '1;
      exx_q        <= 1'b0;
      iff1_q       <= 1'b0;
      iff2_q       <= 1'b0;
      ei_q         <= 1'b0;
      halted_q     <= 1'b0;
      im_q         <= '0;
      q_q          <= '0;
      last_flags_q <= '0;
      changed_q    <= 1'b0;
      ir_read_q    <= 1'b0;
      nmi_last_q   <= 1'b0;
      vector_q     <= 1'b0;
      more_q       <= 1'b0;
      clear_q      <= '0;
    end else begin
      state_q <= state_d;
      if (state_q == StClear) begin
        clear_q <= clear_q + 4'd1;
        im_q    <= {1'b0, sega_i};
      end

      if (addr_sum) addr_q <= (state_q == StPortN) ? {a_q, lo_q} : sum;
      if (pc_sum) pc_q <= sum;
      if (lo_bus) lo_q <= rdata_i;
      if (hi_bus) hi_q <= rdata_i;
      if (lo_v8) lo_q <= v8;
      if (tmp_sum) {hi_q, lo_q} <= sum;
      if (a_v8) a_q <= v8;
      if (byte_we && dst == 3'd7) a_q <= v8;
      if (f_we) begin
        f_q       <= f_new;
        changed_q <= ~pair_af;        // POP AF does not count
      end
      if (state_q == StPushGet && pair_af) {hi_q, lo_q} <= {a_q, f_q};
      if (state_q == StBlB) hi_q <= sum[15:8];
      if (state_q == StBlCount) more_q <= (sum != '0);
      if (state_q == StRrdMod) hi_q <= y[0] ? {lo_q[3:0], a_q[3:0]} : {a_q[3:0], lo_q[7:4]};

      if (valid_o && ready_i) begin
        last_q <= addr_o;
        if (op_o inside {OpFetch, OpInt}) begin
          last_q   <= {i_q, r_q};
          r_q[6:0] <= r_q[6:0] + 7'd1;
        end
      end
      if (state_q == StFetch && ready_i) op_q <= rdata_i;
      if (state_q == StCbOp && ready_i) begin
        op_q   <= rdata_i;
        page_q <= PgIndexCb;
      end

      if (state_q == StStart && start_i) begin
        nmi_last_q   <= nmi_i;
        page_q       <= PgMain;
        index_q      <= '0;
        last_flags_q <= {q_q[5], q_q[3]};
        changed_q    <= 1'b0;
        vector_q     <= 1'b0;
        ei_q         <= 1'b0;
        ir_read_q    <= 1'b0;
        if (serve_nmi || serve_int) begin
          // From here on, it is like an RST.
          op_q     <= 8'hFF;
          halted_q <= 1'b0;
          iff1_q   <= 1'b0;
          if (!serve_nmi) iff2_q <= 1'b0;
          if (ir_read_q) f_q[FlP] <= 1'b0;
        end
      end
      if (state_q == StInt && ready_i) begin
        vector_q     <= im_q[1];
        {hi_q, lo_q} <= im_q[1] ? {i_q, rdata_i} : im_q[0] ? 16'h0038 : {10'd0, rdata_i[5:3], 3'd0};
      end
      if (state_q == StNmi && ready_i) {hi_q, lo_q} <= 16'h0066;

      if (state_q == StDecode && page_q == PgMain) begin
        unique case (op_q)
          8'hDD, 8'hFD: begin
            index_q      <= {1'b1, op_q[5]};
            last_flags_q <= '0;
          end
          8'hED: begin
            index_q <= '0;
            page_q  <= PgEd;
          end
          8'hCB: if (!index_q[1]) page_q <= PgCb;
          default: ;
        endcase
      end
      if (state_q == StExec && page_q == PgMain) begin
        unique case (op_q)
          8'h08: {a_q, f_q, af2_q} <= {af2_q, a_q, f_q};
          8'h76: halted_q <= 1'b1;
          8'hC7, 8'hCF, 8'hD7, 8'hDF, 8'hE7, 8'hEF, 8'hF7, 8'hFF: begin
            {hi_q, lo_q} <= {10'd0, y, 3'd0};
          end
          8'hD9: exx_q <= ~exx_q;
          8'hF3: {iff1_q, iff2_q} <= 2'b00;
          8'hFB: {iff1_q, iff2_q, ei_q} <= 3'b111;
          default: ;
        endcase
      end
      if (state_q == StExec && page_q == PgEd && x == 2'd1) begin
        if (z == 3'd5) iff1_q <= iff2_q;
        if (z == 3'd6) im_q <= y[1] ? {y[0], ~y[0]} : 2'd0;
      end
      if (state_q == StIr) begin
        if (y == 3'd0) i_q <= a_q;
        if (y == 3'd1) r_q <= a_q;
        ir_read_q <= y[1];
      end
      if (done) q_q <= (f_we && !pair_af) ? f_new : changed_q ? f_q : 8'd0;
    end
  end

endmodule
