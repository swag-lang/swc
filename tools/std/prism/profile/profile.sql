-- Perfetto records in CLOCK_MONOTONIC, the same clock as Prism.
CREATE PERFETTO TABLE profile_threads AS
SELECT t.utid, t.tid, t.name FROM thread t JOIN process p USING (upid)
WHERE p.pid = __PID__;

CREATE PERFETTO TABLE profile_states AS
SELECT s.*, lag(ts) OVER ordered AS previous_ts,
       lag(dur) OVER ordered AS previous_dur,
       lag(state) OVER ordered AS previous_state,
       lag(blocked_function) OVER ordered AS previous_function,
       lag(io_wait) OVER ordered AS previous_io_wait
FROM thread_state s JOIN profile_threads t USING (utid)
WHERE s.ts < __END__ AND (s.dur < 0 OR s.ts + s.dur >= __START__)
WINDOW ordered AS (PARTITION BY s.utid ORDER BY s.ts, s.id);

CREATE PERFETTO TABLE profile_futex AS
SELECT f.utid, f.ts, f.name, extract_arg(f.arg_set_id, 'op') AS op,
       extract_arg(f.arg_set_id, 'uaddr') AS address
FROM ftrace_event f JOIN profile_threads t USING (utid)
WHERE f.name IN ('sys_enter_futex', 'sys_exit_futex') AND f.ts BETWEEN __START__ AND __END__;

CREATE PERFETTO TABLE profile_futex_spans AS
WITH ordered AS (
  SELECT *, lead(ts) OVER window AS end_ts, lead(name) OVER window AS end_name
  FROM profile_futex WINDOW window AS (PARTITION BY utid ORDER BY ts)
)
SELECT utid, ts, end_ts - ts AS dur, address
FROM ordered
WHERE name = 'sys_enter_futex' AND end_name = 'sys_exit_futex'
  AND address IS NOT NULL AND (op & 127) IN (0, 6, 9, 11, 13);

CREATE PERFETTO TABLE profile_blocked_spans AS
SELECT utid, max(ts, __START__) AS ts, min(ts + dur, __END__) - max(ts, __START__) AS dur
FROM profile_states
WHERE dur > 0 AND ts + dur > __START__ AND state NOT IN ('Running', 'R', 'R+');

CREATE VIRTUAL TABLE profile_futex_blocked USING
SPAN_JOIN(profile_futex_spans PARTITIONED utid, profile_blocked_spans PARTITIONED utid);

CREATE PERFETTO TABLE profile_hot_stacks AS
WITH counts AS (
  SELECT utid, callsite_id, count(*) AS samples
  FROM perf_sample JOIN profile_threads USING (utid)
  WHERE ts >= __START__ AND ts < __END__
  GROUP BY utid, callsite_id
), ranked AS (
  SELECT *, row_number() OVER (PARTITION BY utid ORDER BY samples DESC, callsite_id) AS rank
  FROM counts
)
SELECT * FROM ranked WHERE rank <= 12 AND callsite_id IS NOT NULL;

WITH RECURSIVE frames(root, id, depth) AS (
  SELECT DISTINCT callsite_id, callsite_id, 0 FROM profile_hot_stacks
  UNION ALL
  SELECT root, c.parent_id, frames.depth + 1
  FROM frames JOIN stack_profile_callsite c USING (id)
  WHERE c.parent_id IS NOT NULL AND frames.depth < 23
)
SELECT kind, hex(data) AS data FROM (
SELECT 'trace' AS kind, json_object('start', start_ts, 'end', end_ts) AS data FROM trace_bounds
UNION ALL
SELECT 'loss', json_object('name', name, 'index', idx, 'count', value, 'severity', severity)
FROM stats WHERE severity IN ('data_loss', 'error') AND value > 0
UNION ALL
SELECT 'sched', json_object('ts', max(s.ts, __START__),
                           'end', min(iif(s.dur < 0, (SELECT end_ts FROM trace_bounds), s.ts + s.dur), __END__),
                           'cpu', s.cpu, 'tid', t.tid,
                           'role', CASE WHEN t.is_idle = 1 OR t.tid = 0 THEN 'idle'
                                        WHEN p.pid = __PID__ THEN 'prism'
                                        ELSE 'other' END)
FROM sched s JOIN thread t USING (utid) LEFT JOIN process p USING (upid)
WHERE s.ts < __END__ AND (s.dur < 0 OR s.ts + s.dur > __START__)
UNION ALL
SELECT 'thread', json_object('tid', tid, 'name', name) FROM profile_threads
UNION ALL
SELECT 'state', json_object('tid', t.tid, 'ts', max(s.ts, __START__),
                            'end', min(s.ts + s.dur, __END__), 'state', s.state,
                            'reason', s.blocked_function, 'io_wait', s.io_wait,
                            'cpu', s.cpu)
FROM profile_states s JOIN profile_threads t USING (utid) WHERE s.dur > 0
UNION ALL
SELECT 'wake', json_object('tid', t.tid, 'ts', s.ts, 'waker_tid', w.tid, 'waker', w.name,
                           'waker_pid', p.pid, 'irq', s.irq_context,
                           'ready_ns', min(s.ts + s.dur, __END__) - s.ts,
                           'blocked_ns', CASE WHEN s.previous_state NOT IN ('Running', 'R', 'R+')
                                             AND s.previous_ts + s.previous_dur = s.ts
                                             THEN s.ts - max(__START__, s.previous_ts) END,
                           'reason', s.previous_function, 'io_wait', s.previous_io_wait)
FROM profile_states s JOIN profile_threads t USING (utid)
JOIN thread w ON w.utid = s.waker_utid LEFT JOIN process p ON p.upid = w.upid
WHERE s.state = 'R' AND s.dur > 0 AND s.ts >= __START__
UNION ALL
SELECT 'futex', json_object('tid', t.tid, 'ts', f.ts, 'event', f.name, 'op', f.op,
                            'address', iif(f.address IS NULL, NULL, printf('0x%llx', f.address)))
FROM profile_futex f JOIN profile_threads t USING (utid)
UNION ALL
SELECT 'futex_wait', json_object('tid', t.tid, 'address', printf('0x%llx', f.address),
                                 'blocked_ns', sum(f.dur))
FROM profile_futex_blocked f JOIN profile_threads t USING (utid)
GROUP BY f.utid, f.address
UNION ALL
SELECT 'sample_count', json_object('tid', t.tid, 'samples', count(*),
                                   'with_stack', count(callsite_id))
FROM perf_sample s JOIN profile_threads t USING (utid)
WHERE s.ts >= __START__ AND s.ts < __END__
GROUP BY s.utid
UNION ALL
SELECT 'sample', json_object('tid', t.tid, 'ts', s.ts, 'stack', s.callsite_id, 'module', m.name)
FROM perf_sample s JOIN profile_threads t USING (utid)
JOIN stack_profile_callsite c ON c.id = s.callsite_id
JOIN stack_profile_frame f ON f.id = c.frame_id
LEFT JOIN stack_profile_mapping m ON m.id = f.mapping
WHERE s.ts >= __START__ AND s.ts < __END__
UNION ALL
SELECT 'stack', json_object('tid', t.tid, 'stack', h.callsite_id, 'samples', h.samples)
FROM profile_hot_stacks h JOIN profile_threads t USING (utid)
UNION ALL
SELECT 'symbol', json_object('stack', frames.root, 'depth', frames.depth,
                             'name', coalesce(sym.name, f.deobfuscated_name, f.name),
                             'module', m.name, 'offset', f.rel_pc)
FROM frames JOIN stack_profile_callsite c USING (id)
JOIN stack_profile_frame f ON f.id = c.frame_id
LEFT JOIN stack_profile_mapping m ON m.id = f.mapping
LEFT JOIN stack_profile_symbol sym ON sym.symbol_set_id = f.symbol_set_id AND sym.inlined = 0
);
