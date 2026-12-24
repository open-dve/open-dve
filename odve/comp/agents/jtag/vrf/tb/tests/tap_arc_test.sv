// Deterministic traversal of all 32 TAP controller arcs (16 states x TMS
// 0/1). The TMS sequence is planned here from the scoreboard's IEEE 1149.1
// table (scb.ieee_next, not the agent's odve_jtag_next): from
// Test-Logic-Reset, take an arc not yet taken from the current state (TMS 0
// first), else walk the shortest path to the nearest state that still has
// one. The whole walk is one raw-TMS operation (odve_jtag_tms_seq), so no
// path planning of the driver is involved. While it runs, the scoreboard
// compares the RTL TAP, the monitor, the master driver and (mem/seq) the
// slave agent with its table at every TCK (SCB_TAP), and checks the TDO of
// every scan the walk happens to make (SCB_TDO; TDI carries 0101...). The
// test fails unless all 32 arcs were taken on the bus.
class tap_arc_test extends base_test;
    `uvm_component_utils(tap_arc_test)

    bit          planned [16][2];
    int unsigned walk_len = 0;

    function new(string name = "tap_arc_test", uvm_component parent = null);
        super.new(name, parent);
    endfunction : new

    // shortest TMS path (by the IEEE table) from `from` to the nearest state
    // with an arc not planned yet; appended to tms_q, returns that state
    function int unsigned path_to_open(int unsigned from, ref bit tms_q[$]);
        int  prev [16];
        bit  ptms [16];
        bit  seen [16];
        int  q [$];
        int  s, n, goal = -1;
        bit  p [$];
        foreach (seen[i]) seen[i] = 0;
        seen[from] = 1;
        q.push_back(from);
        while (q.size() > 0 && goal < 0) begin
            s = q.pop_front();
            if (!planned[s][0] || !planned[s][1]) begin
                goal = s;
                break;
            end
            for (int t = 0; t < 2; t++) begin
                n = env_o.scb_o.ieee_next[s][t];
                if (!seen[n]) begin
                    seen[n] = 1;
                    prev[n] = s;
                    ptms[n] = t[0];
                    q.push_back(n);
                end
            end
        end
        n = goal;
        while (n != from) begin
            p.push_front(ptms[n]);
            n = prev[n];
        end
        foreach (p[i]) tms_q.push_back(p[i]);
        return goal;
    endfunction

    virtual task run_phase(uvm_phase phase);
        odve_jtag_tms_seq s;
        bit               tms_q [$];
        int unsigned      cur = 0;          // Test-Logic-Reset after the TMS reset below
        int unsigned      n_open = 32;
        super.run_phase(phase);
        phase.raise_objection(this);
        reset(0, 0);                        // five TMS=1: Test-Logic-Reset, stays there
        foreach (planned[i, j]) planned[i][j] = 0;
        while (n_open > 0) begin
            bit t;
            if (planned[cur][0] && planned[cur][1]) begin
                cur = path_to_open(cur, tms_q);   // only arcs already planned on the way
                continue;
            end
            t = planned[cur][0] ? 1'b1 : 1'b0;
            planned[cur][t] = 1;
            n_open--;
            tms_q.push_back(t);
            cur = env_o.scb_o.ieee_next[cur][t];
        end
        walk_len = tms_q.size();
        if (walk_len > ODVE_JTAG_MAX_LEN) `uvm_fatal(get_name(), $sformatf("walk of %0d TCKs > ODVE_JTAG_MAX_LEN", walk_len))
        s = odve_jtag_tms_seq::type_id::create("walk");
        s.len = walk_len;
        foreach (tms_q[i]) begin
            s.tms[i] = tms_q[i];
            s.tdi[i] = i[0];
        end
        `uvm_info(get_name(), $sformatf("walk over all 32 arcs: %0d TCKs, TMS (first bit right) %0b", walk_len, s.tms), UVM_LOW)
        s.start(env_o.agt.sqr);
        reset(0, 1);                        // leave the TAP in a known state
        phase.drop_objection(this);
    endtask : run_phase

    virtual function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        expect_ok(env_o.scb_o.arcs_seen() == 32, $sformatf("%0d of 32 TAP arcs taken on the bus", env_o.scb_o.arcs_seen()));
        expect_ok(env_o.scb_o.n_tck >= walk_len, $sformatf("%0d TCKs state-checked by the scoreboard (walk %0d)", env_o.scb_o.n_tck, walk_len));
    endfunction
endclass : tap_arc_test
