"""Measure sensitivity of the serial common-block assertions on disposable copies."""
from run_formal import FRONT, SMALL, check, report, yosys


# Each entry makes exactly one source substitution before inserting any assertions.
MUTATIONS = (
    (FRONT, "release reset early", "rst_sync", "rst_pipe[STAGES - 1]", "rst_pipe[STAGES - 2]"),
    (FRONT, "invert busy", "rst_sync", "~sync_rst_n;", "sync_rst_n;"),
    (FRONT, "bypass final stage", "sync_ff", "sync_pipe[STAGES - 1]", "sync_pipe[STAGES - 2]"),
    (FRONT, "accept a short high", "glitch_filter", "if (&hist)", "if (|hist)"),
    (FRONT, "ignore low samples", "glitch_filter", "else if (~|hist)", "else if (1'b0)"),
    (SMALL, "ignore flush", "sync_fifo", "else if (flush)", "else if (1'b0)"),
    (SMALL, "write when full", "sync_fifo", "wr_en && !full", "wr_en"),
    (SMALL, "read when empty", "sync_fifo", "rd_en && !empty", "rd_en"),
    (SMALL, "reverse read pointer", "sync_fifo", "rptr + 1'b1", "rptr - 1'b1"),
    (SMALL, "read from tail", "sync_fifo", "mem[rptr]", "mem[wptr]"),
    (SMALL, "invert write data", "sync_fifo", "mem[wptr] <= din;", "mem[wptr] <= ~din;"),
    (SMALL, "late almost full", "sync_fifo", "count >= ALMOST_FULL", "count > ALMOST_FULL"),
    (SMALL, "suppress overflow", "sync_fifo", "wr_en && full;", "1'b0;"),
    (SMALL, "suppress underflow", "sync_fifo", "rd_en && empty;", "1'b0;"),
)


if __name__ == "__main__":
    results = [yosys("-V").strip().splitlines()[-1],
               "Unmodified controls, then single edits in temporary RTL copies.",
               "KILLED requires a reachable SAT counterexample within 10 sampled steps.",
               "An elaboration error, timeout or surviving mutant fails the run.",
               check(FRONT), check(SMALL)]
    for job, label, block, old, new in MUTATIONS:
        check(job, (f"do254_{block}.v", old, new))
        results.append(f"KILLED  {block:14}  {label}")
    results.append(f"PASS  {len(MUTATIONS)}/{len(MUTATIONS)} selected mutations detected")
    report("mutation", results)
