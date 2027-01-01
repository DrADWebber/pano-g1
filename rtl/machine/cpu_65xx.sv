// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// 6502 family CPU, exact to the bus cycle.
//
//   Cmos = 0   NMOS 6502 and 6510, with the undocumented instructions
//   Cmos = 1   65SC02, without the WDC and Rockwell additions
//   Bcd = 0    without decimal arithmetic, as in the 2A03 of the NES. The flag D is still there
//
// Every clock with ce_i = 1 is one bus cycle. The address and the write data are valid all through it, and
// rdata_i must be at its end. Leave out ce_i to wait for memory. rdy_i = 0 stops the CPU at its next read, as
// the pin of the real one does.

module cpu_65xx #(
  parameter bit Cmos = 1'b0,
  parameter bit Bcd  = 1'b1
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        ce_i,
  input  logic        rdy_i,
  input  logic        irq_i,
  input  logic        nmi_i,   // acts on its rising edge
  output logic [15:0] addr_o,
  output logic        we_o,
  output logic [7:0]  wdata_o,
  input  logic [7:0]  rdata_i,
  output logic        sync_o   // the first cycle of an instruction
);

  // What the undocumented ANE and LXA mix into A. It differs from chip to chip.
  localparam logic [7:0] Magic = 8'hEE;

  typedef enum logic [4:0] {
    MdImp, MdImm, MdZp, MdZpx, MdZpy, MdAbs, MdAbx, MdAby, MdIzx, MdIzy, MdIzp, MdRel,
    MdBrk, MdJsr, MdRts, MdRti, MdJmp, MdJmi, MdJax, MdPush, MdPull, MdJam, MdNop3, MdNop4
  } mode_e;

  typedef enum logic [1:0] {ClRead, ClWrite, ClRmw} class_e;

  typedef enum logic [4:0] {
    OpNop, OpLoad, OpOra, OpAnd, OpEor, OpAdc, OpSbc, OpCmp, OpBit, OpBitImm, OpFlag, OpTxs,
    OpLas, OpAnc, OpAlr, OpArr, OpSbx, OpAne, OpLxa, OpPlp
  } alu_e;

  typedef enum logic [2:0] {ShNone, ShAsl, ShRol, ShLsr, ShRor, ShDec, ShInc, ShTest} shift_e;

  typedef enum logic [2:0] {SrMem, SrA, SrX, SrY, SrS} src_e;

  typedef struct packed {
    mode_e      mode;
    class_e     cls;
    alu_e       alu;
    shift_e     sh;
    src_e       src;      // operand of an implied instruction, or what CMP compares
    logic [2:0] dst;      // {Y, X, A}: loaded; for a store, what is stored (all of them combined)
    logic       high;     // the stores that also depend on the high byte of the address
  } dec_t;

  typedef enum logic [4:0] {
    StFetch, StOper, StZpIdx, StPtrLo, StPtrHi, StAbsHi, StIdx, StAccess, StRmw1, StRmw2, StDec,
    StInd1, StIndDummy, StInd2, StBranch1, StBranch2, StJsr1, StJsr2, StPushH, StPushL, StPushP,
    StVecLo, StVecHi, StPush, StStack, StPullV, StPullP, StPullL, StPullH, StRts, StJam
  } state_e;

  state_e      state_q, state_d;
  logic [7:0]  ir_q, a_q, x_q, y_q, s_q, m_q, r_q, lo_q;
  logic [7:0]  ea_lo_q, ea_hi_q;
  logic        carry_q;                      // out of the low byte of an address
  logic [15:0] pc_q;
  logic        n_q, v_q, d_q, i_q, z_q, c_q;
  logic        bcd;                          // decimal arithmetic
  assign bcd = Bcd & d_q;
  logic        int_q, rst_q;                 // this BRK is an interrupt, or a reset
  logic        nmi_vec_q;
  logic        nmi_line_q, nmi_pend_q, int_now_q, int_prev_q, take_q;
  logic [3:0]  jam_q;

  ////////////
  // Decode //
  ////////////

  dec_t dec;

  function automatic mode_e group1_mode(logic [2:0] bbb);
    unique case (bbb)
      3'd0:    return MdIzx;
      3'd1:    return MdZp;
      3'd2:    return MdImm;
      3'd3:    return MdAbs;
      3'd4:    return MdIzy;
      3'd5:    return MdZpx;
      3'd6:    return MdAby;
      default: return MdAbx;
    endcase
  endfunction

  always_comb begin
    dec = '{mode: MdImp, cls: ClRead, alu: OpNop, sh: ShNone, src: SrMem, dst: 3'b000, high: 1'b0};

    if (ir_q[1:0] == 2'b01 || (Cmos && ir_q[4:0] == 5'h12)) begin
      dec.mode = (ir_q[1:0] == 2'b01) ? group1_mode(ir_q[4:2]) : MdIzp;
      unique case (ir_q[7:5])
        3'd0: dec.alu = OpOra;
        3'd1: dec.alu = OpAnd;
        3'd2: dec.alu = OpEor;
        3'd3: dec.alu = OpAdc;
        3'd4: begin
          dec.cls = ClWrite;
          dec.dst = 3'b001;
        end
        3'd5: begin
          dec.alu = OpLoad;
          dec.dst = 3'b001;
        end
        3'd6: begin
          dec.alu = OpCmp;
          dec.src = SrA;
        end
        default: dec.alu = OpSbc;
      endcase
      if (ir_q == 8'h89) begin
        dec.cls = ClRead;
        dec.alu = Cmos ? OpBitImm : OpNop;
      end

    end else if (ir_q[1:0] == 2'b10) begin
      unique case (ir_q[4:2])
        3'd1: dec.mode = MdZp;
        3'd3: dec.mode = MdAbs;
        3'd5: dec.mode = (ir_q[7:6] == 2'b10) ? MdZpy : MdZpx;
        3'd7: dec.mode = (ir_q[7:6] == 2'b10) ? MdAby : MdAbx;
        3'd0: dec.mode = (Cmos || ir_q[7]) ? MdImm : MdJam;
        3'd4: dec.mode = MdJam;
        default: dec.mode = MdImp;
      endcase
      if (ir_q[2]) begin
        dec.cls = ClRmw;
        unique case (ir_q[7:5])
          3'd0: dec.sh = ShAsl;
          3'd1: dec.sh = ShRol;
          3'd2: dec.sh = ShLsr;
          3'd3: dec.sh = ShRor;
          3'd4: begin
            dec.cls = ClWrite;
            dec.dst = 3'b010;
          end
          3'd5: begin
            dec.cls = ClRead;
            dec.alu = OpLoad;
            dec.dst = 3'b010;
          end
          3'd6: dec.sh = ShDec;
          default: dec.sh = ShInc;
        endcase
        if (ir_q == 8'h9E) begin
          dec.high = ~Cmos;
          dec.mode = Cmos ? MdAbx : MdAby;
          dec.dst  = Cmos ? 3'b000 : 3'b010;
        end
      end else begin
        unique case (ir_q)
          8'hA2: begin
            dec.alu = OpLoad;
            dec.dst = 3'b010;
          end
          8'h0A, 8'h2A, 8'h4A, 8'h6A: begin
            dec.src = SrA;
            dec.dst = 3'b001;
            dec.sh  = ir_q[6] ? (ir_q[5] ? ShRor : ShLsr) : (ir_q[5] ? ShRol : ShAsl);
          end
          8'h8A: begin
            dec.alu = OpLoad;
            dec.src = SrX;
            dec.dst = 3'b001;
          end
          8'hAA: begin
            dec.alu = OpLoad;
            dec.src = SrA;
            dec.dst = 3'b010;
          end
          8'hBA: begin
            dec.alu = OpLoad;
            dec.src = SrS;
            dec.dst = 3'b010;
          end
          8'h9A: dec.alu = OpTxs;
          8'hCA: begin
            dec.sh  = ShDec;
            dec.src = SrX;
            dec.dst = 3'b010;
          end
          8'h1A, 8'h3A: begin
            if (Cmos) begin
              dec.sh  = ir_q[5] ? ShDec : ShInc;
              dec.src = SrA;
              dec.dst = 3'b001;
            end
          end
          8'h5A, 8'hDA: begin
            if (Cmos) begin
              dec.mode = MdPush;
              dec.dst  = ir_q[7] ? 3'b010 : 3'b100;
            end
          end
          8'h7A, 8'hFA: begin
            if (Cmos) begin
              dec.mode = MdPull;
              dec.alu  = OpLoad;
              dec.dst  = ir_q[7] ? 3'b010 : 3'b100;
            end
          end
          default: ;
        endcase
      end

    end else if (ir_q[1:0] == 2'b00) begin
      unique case (ir_q[4:2])
        3'd0: dec.mode = MdImm;
        3'd1: dec.mode = MdZp;
        3'd3: dec.mode = MdAbs;
        3'd5: dec.mode = MdZpx;
        3'd7: dec.mode = MdAbx;
        3'd4: dec.mode = MdRel;
        default: dec.mode = MdImp;
      endcase
      unique case (ir_q)
        8'h00: dec.mode = MdBrk;
        8'h20: dec.mode = MdJsr;
        8'h40: dec.mode = MdRti;
        8'h60: dec.mode = MdRts;
        8'h4C: dec.mode = MdJmp;
        8'h6C: dec.mode = MdJmi;
        8'h80: dec.mode = Cmos ? MdRel : MdImm;
        8'h08: dec.mode = MdPush;
        8'h48: begin
          dec.mode = MdPush;
          dec.dst  = 3'b001;
        end
        8'h28: begin
          dec.mode = MdPull;
          dec.alu  = OpPlp;
        end
        8'h68: begin
          dec.mode = MdPull;
          dec.alu  = OpLoad;
          dec.dst  = 3'b001;
        end
        8'h18, 8'h38, 8'h58, 8'h78, 8'hB8, 8'hD8, 8'hF8: dec.alu = OpFlag;
        8'h98: begin
          dec.alu = OpLoad;
          dec.src = SrY;
          dec.dst = 3'b001;
        end
        8'hA8: begin
          dec.alu = OpLoad;
          dec.src = SrA;
          dec.dst = 3'b100;
        end
        8'h88, 8'hC8: begin
          dec.sh  = ir_q[6] ? ShInc : ShDec;
          dec.src = SrY;
          dec.dst = 3'b100;
        end
        8'hE8: begin
          dec.sh  = ShInc;
          dec.src = SrX;
          dec.dst = 3'b010;
        end
        8'h24, 8'h2C: dec.alu = OpBit;
        8'h34, 8'h3C: dec.alu = Cmos ? OpBit : OpNop;
        8'h84, 8'h8C, 8'h94: begin
          dec.cls = ClWrite;
          dec.dst = 3'b100;
        end
        8'hA0, 8'hA4, 8'hAC, 8'hB4, 8'hBC: begin
          dec.alu = OpLoad;
          dec.dst = 3'b100;
        end
        8'hC0, 8'hC4, 8'hCC: begin
          dec.alu = OpCmp;
          dec.src = SrY;
        end
        8'hE0, 8'hE4, 8'hEC: begin
          dec.alu = OpCmp;
          dec.src = SrX;
        end
        8'h9C: begin
          dec.cls  = ClWrite;
          dec.high = ~Cmos;
          dec.mode = Cmos ? MdAbs : MdAbx;
          dec.dst  = Cmos ? 3'b000 : 3'b100;
        end
        8'h64, 8'h74: dec.cls = Cmos ? ClWrite : ClRead;
        8'h04, 8'h0C, 8'h14, 8'h1C: begin
          if (Cmos) begin
            dec.cls  = ClRmw;
            dec.sh   = ShTest;
            dec.mode = ir_q[3] ? MdAbs : MdZp;
          end
        end
        8'h7C: dec.mode = Cmos ? MdJax : MdAbx;
        8'h5C, 8'hDC, 8'hFC: dec.mode = Cmos ? MdNop4 : MdAbx;
        default: ;
      endcase

    end else if (Cmos) begin
      // Undefined, each with its own length. Those of one cycle never get here.
      unique case (ir_q[3:2])
        2'b01:   dec.mode = ir_q[4] ? MdZpx : MdZp;
        2'b11:   dec.mode = ir_q[4] ? MdNop4 : MdNop3;
        default: dec.mode = ir_q[4] ? MdZpx : MdImp;
      endcase

    end else begin
      dec.mode = group1_mode(ir_q[4:2]);
      unique case (ir_q[7:5])
        3'd0: {dec.cls, dec.sh, dec.alu} = {ClRmw, ShAsl, OpOra};
        3'd1: {dec.cls, dec.sh, dec.alu} = {ClRmw, ShRol, OpAnd};
        3'd2: {dec.cls, dec.sh, dec.alu} = {ClRmw, ShLsr, OpEor};
        3'd3: {dec.cls, dec.sh, dec.alu} = {ClRmw, ShRor, OpAdc};
        3'd4: begin
          dec.cls = ClWrite;
          dec.dst = 3'b011;
          if (ir_q[4:2] == 3'd5) dec.mode = MdZpy;
          if (ir_q[4:2] == 3'd7) dec.mode = MdAby;
          dec.high = (ir_q[4] & (ir_q[3:2] != 2'd1));
        end
        3'd5: begin
          dec.alu = OpLoad;
          dec.dst = 3'b011;
          if (ir_q[4:2] == 3'd5) dec.mode = MdZpy;
          if (ir_q[4:2] == 3'd7) dec.mode = MdAby;
          if (ir_q[4:2] == 3'd6) dec.alu = OpLas;
        end
        3'd6: begin
          {dec.cls, dec.sh, dec.alu} = {ClRmw, ShDec, OpCmp};
          dec.src = SrA;
        end
        default: {dec.cls, dec.sh, dec.alu} = {ClRmw, ShInc, OpSbc};
      endcase
      if (ir_q[4:2] == 3'd2) begin
        dec.cls  = ClRead;
        dec.sh   = ShNone;
        dec.dst  = 3'b000;
        unique case (ir_q[7:5])
          3'd0, 3'd1: dec.alu = OpAnc;
          3'd2:       dec.alu = OpAlr;
          3'd3:       dec.alu = OpArr;
          3'd4:       dec.alu = OpAne;
          3'd5:       dec.alu = OpLxa;
          3'd6:       dec.alu = OpSbx;
          default:    dec.alu = OpSbc;
        endcase
      end
    end
  end

  logic one_cycle;     // the opcode on the bus is one of the 65SC02's NOPs of a single cycle
  assign one_cycle = Cmos & (rdata_i[2:0] == 3'b011) & (rdata_i != 8'hCB) & (rdata_i != 8'hDB);

  logic is_index_x;
  assign is_index_x = (dec.mode inside {MdZpx, MdAbx, MdIzx, MdJax});

  // Whether an indexed access always takes the extra cycle, and not only for a carry
  logic always_fix;
  assign always_fix = (dec.cls == ClWrite) | (dec.mode == MdJax) |
                      ((dec.cls == ClRmw) & ~(Cmos & (dec.sh inside {ShAsl, ShRol, ShLsr, ShRor})));

  logic bcd_extra;     // the 65C02 needs one more cycle for decimal numbers
  assign bcd_extra = Cmos & bcd & (dec.alu inside {OpAdc, OpSbc});

  /////////////
  // Shifter //
  /////////////

  logic [7:0] reg_src, sh_in, sh_out;
  logic       sh_c;

  always_comb begin
    unique case (dec.src)
      SrX:     reg_src = x_q;
      SrY:     reg_src = y_q;
      SrS:     reg_src = s_q;
      default: reg_src = a_q;
    endcase
  end

  assign sh_in = (dec.cls == ClRmw) ? m_q : reg_src;

  always_comb begin
    sh_out = sh_in;
    sh_c   = c_q;
    unique case (dec.sh)
      ShAsl:   {sh_c, sh_out} = {sh_in, 1'b0};
      ShRol:   {sh_c, sh_out} = {sh_in, c_q};
      ShLsr:   {sh_out, sh_c} = {1'b0, sh_in};
      ShRor:   {sh_out, sh_c} = {c_q, sh_in};
      ShDec:   sh_out = sh_in - 8'd1;
      ShInc:   sh_out = sh_in + 8'd1;
      ShTest:  sh_out = ir_q[4] ? (sh_in & ~a_q) : (sh_in | a_q);
      default: ;
    endcase
  end

  /////////
  // ALU //
  /////////

  logic [7:0] m;               // the operand
  logic [8:0] sum, diff;
  logic [7:0] cmp_a, and_m;
  logic       cmp_c;
  logic [7:0] adc_r, sbc_r;
  logic       adc_c, adc_v, adc_n, adc_z, sbc_v;

  always_comb begin
    unique case (state_q)
      StRmw2:  m = r_q;
      StDec:   m = m_q;
      default: m = (dec.mode == MdImp) ? reg_src : rdata_i;
    endcase
  end

  assign sum   = {1'b0, a_q} + {1'b0, m} + 9'(c_q);
  assign diff  = {1'b0, a_q} - {1'b0, m} - 9'(!c_q);
  assign and_m = a_q & m;
  assign cmp_a = (dec.alu == OpSbx) ? (a_q & x_q) : reg_src;
  assign cmp_c = (cmp_a >= m);

  logic [4:0] add_lo, add_lo_adj;
  logic [5:0] add_hi, add_hi_adj;

  always_comb begin
    add_lo     = {1'b0, a_q[3:0]} + {1'b0, m[3:0]} + 5'(c_q);
    add_lo_adj = (add_lo > 5'd9) ? (add_lo + 5'd6) : add_lo;
    add_hi     = {2'b00, a_q[7:4]} + {2'b00, m[7:4]} + 6'(add_lo > 5'd9);
    add_hi_adj = (add_hi > 6'd9) ? (add_hi + 6'd6) : add_hi;
    adc_v      = ~(a_q[7] ^ m[7]) & (a_q[7] ^ (bcd ? add_hi[3] : sum[7]));
    if (bcd) begin
      adc_r = {add_hi_adj[3:0], add_lo_adj[3:0]};
      adc_c = (add_hi > 6'd9);
      adc_n = Cmos ? adc_r[7] : add_hi[3];
      adc_z = Cmos ? (adc_r == '0) : (sum[7:0] == '0);
    end else begin
      adc_r = sum[7:0];
      adc_c = sum[8];
      adc_n = sum[7];
      adc_z = (sum[7:0] == '0);
    end
  end

  logic [4:0] sub_lo;
  logic [7:0] sub_60, sub_adj;

  assign sbc_v = (a_q[7] ^ diff[7]) & (a_q[7] ^ m[7]);

  always_comb begin
    sub_lo  = {1'b0, a_q[3:0]} - {1'b0, m[3:0]} - 5'(!c_q);
    sub_60  = diff[8] ? (diff[7:0] - 8'h60) : diff[7:0];
    sub_adj = sub_60;
    if (sub_lo[4]) begin
      // The NMOS chip corrects the two digits apart, so nothing is borrowed from the upper one.
      sub_adj = Cmos ? (sub_60 - 8'h06) : {sub_60[7:4], sub_60[3:0] - 4'd6};
    end
    sbc_r = bcd ? sub_adj : diff[7:0];
  end

  logic [7:0] arr_r;
  logic       arr_lo, arr_hi;
  logic unused_carries;
  assign unused_carries = ^{add_lo_adj[4], add_hi_adj[5:4], sub_lo[3:0]};

  assign arr_r  = {c_q, and_m[7:1]};
  assign arr_lo = ({1'b0, and_m[3:0]} + 5'(and_m[0])) > 5'd5;
  assign arr_hi = ({1'b0, and_m[7:4]} + 5'(and_m[4])) > 5'd5;

  ////////////////////////
  // Registers and flags //
  ////////////////////////

  logic       exec, shift;     // the ALU's or the shifter's result is ready in this cycle
  logic [7:0] result;
  logic [2:0] wr_reg;
  logic       wr_s, set_nz;
  logic       n_d, v_d, d_d, i_d, z_d, c_d;

  always_comb begin
    result = m;
    wr_reg = 3'b000;
    wr_s   = 1'b0;
    set_nz = 1'b0;
    {n_d, v_d, d_d, i_d, z_d, c_d} = {n_q, v_q, d_q, i_q, z_q, c_q};

    if (shift) begin
      c_d = sh_c;
      if (dec.sh == ShTest) begin
        z_d = ((sh_in & a_q) == '0);
      end else begin
        n_d = sh_out[7];
        z_d = (sh_out == '0);
      end
      if (dec.cls != ClRmw) begin
        result = sh_out;
        wr_reg = dec.dst;
      end
    end

    if (exec) begin
      unique case (dec.alu)
        OpLoad: begin
          wr_reg = dec.dst;
          set_nz = 1'b1;
        end
        OpOra: begin
          result = a_q | m;
          wr_reg = 3'b001;
          set_nz = 1'b1;
        end
        OpAnd: begin
          result = and_m;
          wr_reg = 3'b001;
          set_nz = 1'b1;
        end
        OpEor: begin
          result = a_q ^ m;
          wr_reg = 3'b001;
          set_nz = 1'b1;
        end
        OpAdc: begin
          result = adc_r;
          wr_reg = 3'b001;
          {n_d, v_d, z_d, c_d} = {adc_n, adc_v, adc_z, adc_c};
        end
        OpSbc: begin
          result = sbc_r;
          wr_reg = 3'b001;
          v_d    = sbc_v;
          c_d    = ~diff[8];
          n_d    = Cmos ? sbc_r[7] : diff[7];
          z_d    = Cmos ? (sbc_r == '0) : (diff[7:0] == '0);
        end
        OpCmp, OpSbx: begin
          result = cmp_a - m;
          wr_reg = (dec.alu == OpSbx) ? 3'b010 : 3'b000;
          set_nz = 1'b1;
          c_d    = cmp_c;
        end
        OpBit: begin
          {n_d, v_d} = m[7:6];
          z_d        = (and_m == '0);
        end
        OpBitImm: z_d = (and_m == '0);
        OpFlag: begin
          unique case (ir_q[7:6])
            2'b00:   c_d = ir_q[5];
            2'b01:   i_d = ir_q[5];
            2'b10:   v_d = 1'b0;
            default: d_d = ir_q[5];
          endcase
        end
        OpTxs: begin
          result = x_q;
          wr_s   = 1'b1;
        end
        OpPlp: {n_d, v_d, d_d, i_d, z_d, c_d} = {m[7:6], m[3:0]};
        OpLas: begin
          result = m & s_q;
          wr_reg = 3'b011;
          wr_s   = 1'b1;
          set_nz = 1'b1;
        end
        OpAnc: begin
          result = and_m;
          wr_reg = 3'b001;
          set_nz = 1'b1;
          c_d    = and_m[7];
        end
        OpAlr: begin
          result = {1'b0, and_m[7:1]};
          wr_reg = 3'b001;
          set_nz = 1'b1;
          c_d    = and_m[0];
        end
        OpArr: begin
          result = arr_r;
          wr_reg = 3'b001;
          n_d    = arr_r[7];
          z_d    = (arr_r == '0);
          v_d    = arr_r[6] ^ arr_r[5];
          c_d    = arr_r[6];
          if (bcd) begin
            v_d = and_m[6] ^ arr_r[6];
            c_d = arr_hi;
            if (arr_lo) result[3:0] = arr_r[3:0] + 4'd6;
            if (arr_hi) result[7:4] = arr_r[7:4] + 4'd6;
          end
        end
        OpAne: begin
          result = (a_q | Magic) & x_q & m;
          wr_reg = 3'b001;
          set_nz = 1'b1;
        end
        OpLxa: begin
          result = (a_q | Magic) & m;
          wr_reg = 3'b011;
          set_nz = 1'b1;
        end
        default: ;
      endcase
      if (set_nz) begin
        n_d = result[7];
        z_d = (result == '0);
      end
    end
  end

  logic branch_taken;
  always_comb begin
    unique case (ir_q[7:6])
      2'b00:   branch_taken = (n_q == ir_q[5]);
      2'b01:   branch_taken = (v_q == ir_q[5]);
      2'b10:   branch_taken = (c_q == ir_q[5]);
      default: branch_taken = (z_q == ir_q[5]);
    endcase
    if (ir_q == 8'h80) branch_taken = 1'b1;
  end

  ////////////////
  // Sequencing //
  ////////////////

  logic        go;                           // a bus cycle ends
  logic        done, short_branch;
  logic [7:0]  index, store, status;
  logic [8:0]  lo_sum, br_sum;
  logic [15:0] pc_next, pc_prev;
  logic [15:0] stack;

  assign go      = ce_i & (rdy_i | we_o);
  assign index   = (dec.mode inside {MdZp, MdAbs, MdIzp}) ? 8'd0 : (is_index_x ? x_q : y_q);
  assign store   = ((dec.dst == '0) ? 8'h00 : 8'hFF) & (dec.dst[0] ? a_q : 8'hFF) &
                   (dec.dst[1] ? x_q : 8'hFF) & (dec.dst[2] ? y_q : 8'hFF);
  assign status  = {n_q, v_q, 1'b1, ~int_q, d_q, i_q, z_q, c_q};
  assign stack   = {8'h01, s_q};
  assign pc_next = pc_q + 16'd1;
  assign pc_prev = pc_q - 16'd1;
  // Whatever is indexed, the low byte is either on the bus now or in ea_lo_q.
  assign lo_sum  = {1'b0, (state_q == StPtrHi) ? lo_q : ea_lo_q} + {1'b0, index};
  assign br_sum  = {1'b0, pc_q[7:0]} + {1'b0, lo_q};
  assign sync_o  = (state_q == StFetch);

  always_comb begin
    state_d      = StFetch;
    addr_o       = pc_q;
    we_o         = 1'b0;
    wdata_o      = store;
    done         = 1'b0;
    exec         = 1'b0;
    shift        = 1'b0;
    short_branch = 1'b0;

    unique case (state_q)
      StFetch: begin
        if (!take_q && one_cycle) done = 1'b1;
        else state_d = StOper;
      end

      StOper: begin
        unique case (dec.mode)
          MdImp: begin
            exec  = 1'b1;
            shift = (dec.sh != ShNone);
            done  = 1'b1;
          end
          MdImm: begin
            if (bcd_extra) begin
              state_d = StDec;
            end else begin
              exec = 1'b1;
              done = 1'b1;
            end
          end
          MdZp:                 state_d = StAccess;
          MdZpx, MdZpy, MdIzx:  state_d = StZpIdx;
          MdIzy, MdIzp:         state_d = StPtrLo;
          MdRel: begin
            if (branch_taken) state_d = StBranch1;
            else done = 1'b1;
          end
          MdBrk:                state_d = StPushH;
          MdJsr:                state_d = StJsr1;
          MdRts, MdRti, MdPull: state_d = StStack;
          MdPush:               state_d = StPush;
          MdJam:                state_d = StJam;
          default:              state_d = StAbsHi;
        endcase
      end

      StZpIdx: begin
        addr_o  = {8'h00, ea_lo_q};
        state_d = (dec.mode == MdIzx) ? StPtrLo : StAccess;
      end
      StPtrLo: begin
        addr_o  = {8'h00, ea_lo_q};
        state_d = StPtrHi;
      end
      StPtrHi: begin
        addr_o  = {8'h00, ea_lo_q};
        state_d = (dec.mode == MdIzy && (lo_sum[8] || always_fix)) ? StIdx : StAccess;
      end
      StAbsHi: begin
        unique case (dec.mode)
          MdJmp, MdNop3: done = 1'b1;
          MdJmi:         state_d = StInd1;
          MdNop4:        state_d = StIdx;
          MdAbs:         state_d = StAccess;
          default:       state_d = (lo_sum[8] || always_fix) ? StIdx : StAccess;
        endcase
      end
      StIdx: begin
        if (!Cmos) addr_o = {ea_hi_q, ea_lo_q};
        else addr_o = (dec.mode == MdJax) ? (pc_prev - 16'd1) : pc_prev;
        if (dec.mode == MdNop4) done = 1'b1;
        else state_d = (dec.mode == MdJax) ? StInd1 : StAccess;
      end

      StAccess: begin
        addr_o = {ea_hi_q, ea_lo_q};
        unique case (dec.cls)
          ClWrite: begin
            we_o = 1'b1;
            if (dec.high) wdata_o = store & m_q;
            done = 1'b1;
          end
          ClRmw: state_d = StRmw1;
          default: begin
            if (bcd_extra) begin
              state_d = StDec;
            end else begin
              exec = 1'b1;
              done = 1'b1;
            end
          end
        endcase
      end
      StRmw1: begin
        addr_o  = {ea_hi_q, ea_lo_q};
        we_o    = ~Cmos;
        wdata_o = m_q;
        shift   = 1'b1;
        state_d = StRmw2;
      end
      StRmw2: begin
        addr_o  = {ea_hi_q, ea_lo_q};
        we_o    = 1'b1;
        wdata_o = r_q;
        exec    = 1'b1;
        done    = 1'b1;
      end
      StDec: begin
        if (dec.mode != MdImm) addr_o = {ea_hi_q, ea_lo_q};
        else addr_o = (dec.alu == OpAdc) ? 16'h0056 : 16'h0000;   // what the chip was seen to do
        exec   = 1'b1;
        done   = 1'b1;
      end

      StInd1: begin
        addr_o  = {ea_hi_q, ea_lo_q};
        state_d = (Cmos && dec.mode == MdJmi) ? StIndDummy : StInd2;
      end
      StIndDummy: begin
        addr_o  = {ea_hi_q, ea_lo_q};
        state_d = StInd2;
      end
      StInd2: begin
        addr_o = {ea_hi_q, ea_lo_q};
        done   = 1'b1;
      end

      StBranch1: begin
        if (br_sum[8] != lo_q[7]) begin
          state_d = StBranch2;
        end else begin
          done         = 1'b1;
          short_branch = 1'b1;
        end
      end
      StBranch2: done = 1'b1;

      StJsr1: begin
        addr_o  = stack;
        state_d = StPushH;
      end
      StJsr2: done = 1'b1;
      StPushH: begin
        addr_o  = stack;
        we_o    = ~rst_q;
        wdata_o = pc_q[15:8];
        state_d = StPushL;
      end
      StPushL: begin
        addr_o  = stack;
        we_o    = ~rst_q;
        wdata_o = pc_q[7:0];
        state_d = (dec.mode == MdJsr) ? StJsr2 : StPushP;
      end
      StPushP: begin
        addr_o  = stack;
        we_o    = ~rst_q;
        wdata_o = status;
        state_d = StVecLo;
      end
      StVecLo: begin
        addr_o  = {12'hFFF, 1'b1, rst_q | ~nmi_vec_q, ~rst_q, 1'b0};
        state_d = StVecHi;
      end
      StVecHi: begin
        addr_o = {12'hFFF, 1'b1, rst_q | ~nmi_vec_q, ~rst_q, 1'b1};
        done   = 1'b1;
      end

      StPush: begin
        addr_o  = stack;
        we_o    = 1'b1;
        wdata_o = (dec.dst == '0) ? status : store;
        done    = 1'b1;
      end
      StStack: begin
        addr_o  = stack;
        state_d = (dec.mode == MdPull) ? StPullV : (dec.mode == MdRti) ? StPullP : StPullL;
      end
      StPullV: begin
        addr_o = stack;
        exec   = 1'b1;
        done   = 1'b1;
      end
      StPullP: begin
        addr_o  = stack;
        state_d = StPullL;
      end
      StPullL: begin
        addr_o  = stack;
        state_d = StPullH;
      end
      StPullH: begin
        addr_o = stack;
        if (dec.mode == MdRti) done = 1'b1;
        else state_d = StRts;
      end
      StRts: done = 1'b1;

      StJam: begin
        addr_o  = {15'h7FFF, (jam_q != 4'd1) & (jam_q != 4'd2)};
        state_d = StJam;
      end
      default: ;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q   <= StFetch;
      ir_q      <= '0;
      {a_q, x_q, y_q, s_q} <= '0;
      {m_q, r_q, lo_q, ea_lo_q, ea_hi_q} <= '0;
      carry_q   <= 1'b0;
      pc_q      <= '0;
      {n_q, v_q, d_q, i_q, z_q, c_q} <= 6'b000100;
      int_q     <= 1'b0;
      rst_q     <= 1'b1;
      nmi_vec_q <= 1'b0;
      jam_q     <= '0;
    end else if (go) begin
      state_q <= state_d;
      {n_q, v_q, d_q, i_q, z_q, c_q} <= {n_d, v_d, d_d, i_d, z_d, c_d};
      if (wr_reg[0]) a_q <= result;
      if (wr_reg[1]) x_q <= result;
      if (wr_reg[2]) y_q <= result;
      if (wr_s) s_q <= result;

      unique case (state_q)
        StFetch: begin
          ir_q  <= take_q ? 8'h00 : rdata_i;
          int_q <= take_q;
          if (!take_q) pc_q <= pc_next;
        end
        StOper: begin
          m_q     <= rdata_i;
          lo_q    <= rdata_i;
          ea_lo_q <= rdata_i;
          ea_hi_q <= '0;
          jam_q   <= '0;
          if (!(dec.mode inside {MdImp, MdRts, MdRti, MdPush, MdPull, MdJam}) && !int_q) begin
            pc_q <= pc_next;
          end
        end
        StZpIdx: ea_lo_q <= lo_sum[7:0];
        StPtrLo: begin
          lo_q    <= rdata_i;
          ea_lo_q <= ea_lo_q + 8'd1;
        end
        StPtrHi: begin
          ea_lo_q <= (dec.mode == MdIzy) ? lo_sum[7:0] : lo_q;
          ea_hi_q <= rdata_i;
          carry_q <= (dec.mode == MdIzy) & lo_sum[8];
        end
        StAbsHi: begin
          pc_q    <= (dec.mode == MdJmp) ? {rdata_i, ea_lo_q} : pc_next;
          ea_hi_q <= rdata_i;
          if (dec.mode != MdJmi) begin
            ea_lo_q <= lo_sum[7:0];
            carry_q <= lo_sum[8];
          end
        end
        StIdx: begin
          ea_hi_q <= ea_hi_q + 8'(carry_q);
          m_q     <= ea_hi_q + 8'd1;
          if (dec.high && carry_q) ea_hi_q <= store & (ea_hi_q + 8'd1);
          // TAS also changes the stack pointer.
          if (!Cmos && ir_q == 8'h9B) s_q <= store;
        end
        StAccess: m_q <= rdata_i;
        StRmw1:   r_q <= sh_out;
        StInd1: begin
          lo_q    <= rdata_i;
          ea_lo_q <= ea_lo_q + 8'd1;
          carry_q <= (ea_lo_q == 8'hFF);
          if (Cmos && dec.mode == MdJax) ea_hi_q <= ea_hi_q + 8'(ea_lo_q == 8'hFF);
        end
        StIndDummy: ea_hi_q <= ea_hi_q + 8'(carry_q);
        StInd2:     pc_q <= {rdata_i, lo_q};
        StBranch1: begin
          pc_q[7:0] <= br_sum[7:0];
          carry_q   <= br_sum[8];
        end
        StBranch2: pc_q[15:8] <= pc_q[15:8] + {8{lo_q[7]}} + 8'(carry_q);
        StJsr2:    pc_q <= {rdata_i, lo_q};
        StPushH, StPushL, StPush: s_q <= s_q - 8'd1;
        StPushP: begin
          s_q       <= s_q - 8'd1;
          i_q       <= 1'b1;
          nmi_vec_q <= nmi_pend_q;
          if (Cmos) d_q <= 1'b0;
        end
        StVecLo:          lo_q <= rdata_i;
        StVecHi: begin
          pc_q  <= {rdata_i, lo_q};
          rst_q <= 1'b0;
        end
        StStack: s_q <= s_q + 8'd1;
        StPullP: begin
          s_q <= s_q + 8'd1;
          {n_q, v_q, d_q, i_q, z_q, c_q} <= {rdata_i[7:6], rdata_i[3:0]};
        end
        StPullL: begin
          s_q  <= s_q + 8'd1;
          lo_q <= rdata_i;
        end
        StPullH: pc_q <= {rdata_i, lo_q};
        StRts:   pc_q <= pc_next;
        StJam:   if (jam_q != 4'd15) jam_q <= jam_q + 4'd1;
        default: ;
      endcase
    end
  end

  ////////////////
  // Interrupts //
  ////////////////

  // An instruction looks at the state after its cycle before the last. A taken branch within a page looks one
  // cycle earlier.
  logic nmi_edge;
  assign nmi_edge = nmi_i & ~nmi_line_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      nmi_line_q <= 1'b0;
      nmi_pend_q <= 1'b0;
      int_now_q  <= 1'b0;
      int_prev_q <= 1'b0;
      take_q     <= 1'b1;      // a reset goes the way of an interrupt
    end else if (ce_i) begin
      nmi_line_q <= nmi_i;
      if (nmi_edge) nmi_pend_q <= 1'b1;
      else if (go && state_q == StPushP) nmi_pend_q <= 1'b0;
      if (go) begin
        int_now_q  <= nmi_pend_q | nmi_edge | (irq_i & ~i_q);
        int_prev_q <= int_now_q;
        if (state_q == StFetch) take_q <= 1'b0;
        if (done) take_q <= short_branch ? int_prev_q : int_now_q;
      end
    end
  end

endmodule
