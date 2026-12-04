#!/usr/bin/env bash
# Spawn and inspect parallel Freebuff agents, one git worktree per agent.
#
# What this wraps:
#   1. create a git worktree and branch from a base;
#   2. write the task brief to .task.md in the worktree;
#   3. start Freebuff in a detached tmux session at 180x55 (the TUI does not
#      enter raw input mode in smaller panes);
#   4. wait until the TUI accepts input, then send the short "read .task.md"
#      prompt;
#   5. status/list/attach/tail/stop/send against the live session;
#   6. optionally watch for the agent's .agent-result and stop the session.
#
# The agent is told to commit, push and open the PR. This tool never commits
# and never touches the main worktree.
#
# Map. The file is one unit (Install says copy it and `chmod +x`), so this is
# the index instead of a split: one block per `# ---- <area> ----` banner, in
# file order, naming the part in src/ that owns it and the functions defined
# under it at column 0. `scripts/map.sh` derives it and ./build.sh rewrites it
# between the markers below: do not hand-edit them. No line numbers: they rot.
#
# map:begin
#   argv and usage [src/10-argv.sh]
#     die, require_name, note, is_num, is_duration, valid_name, source_arg
#   completion [src/11-completion.sh]
#     completion_table, completion_self, completion_table_var, completion_bash
#     _spawn_freebuff_agent_rows, _spawn_freebuff_agent_spec
#     _spawn_freebuff_agent_reply, _spawn_freebuff_agent_files
#     _spawn_freebuff_agent_root, _spawn_freebuff_agent_dynamic
#     _spawn_freebuff_agent_positions, _spawn_freebuff_agent_value_reply
#     _spawn_freebuff_agent_complete, completion_zsh
#     _spawn_freebuff_agent_rows, _spawn_freebuff_agent_spec
#     _spawn_freebuff_agent_root, _spawn_freebuff_agent_dynamic
#     _spawn_freebuff_agent_positions, _spawn_freebuff_agent_value
#     _spawn_freebuff_agent, completion_fish, completion
#   help [src/12-help.sh]
#     usage, usage_for, usage_all, help_entry, help_header, help_render
#     help_page, help_search, markdown_cell, help_markdown_row, help_markdown
#     help_section, help_topic, help_block, help_nearest, help_unknown
#   the flag spec [src/13-flags.sh]
#     flag_spec, flag_spec_fill, completion_key_set, flag_row_split
#     flag_parts_set, flag_kind_values_set, flag_kind_arg_set, flag_usage_set
#     flag_usage_line, flag_spec_rows, flag_completion_rows, help_flags
#     help_json_flag, flag_value_rows, help_json_sections, help_json
#   the vendor's state model [src/15-model.sh]
#     refusal_kind_in, refusal_kind_state, refusal_kind_strike
#     model_state_word, model_account_state, states
#   tmux, freebuff and git discovery [src/20-discovery.sh]
#     repo_slug, tmux_bin, root_state, freebuff_bin, stty_bin, tool_path
#     exclude_path, ensure_excludes, tmux_stale_signature, tmux_server_probe
#     tmux_server_guard
#   the preflight [src/30-preflight.sh]
#     preflight_termux, preflight_pkg, preflight_hint, preflight_run
#     preflight_die, preflight
#   the wake lock [src/40-wakelock.sh]
#     wake_lock_state, wake_lock_acquire
#   state files and refusals [src/50-refusal.sh]
#     result_key, result_state, result_checks, result_check, state_is_terminal
#     worktree_stalled, refusal_recorded, refusal_sentence, refusal_record
#     clear_refusal, strike_count_in, strike_read, strike_record, strike_gate
#     supd_owner, supd_gate, launch_gap_default, launch_gap_read
#     launch_gap_line, launch_gap_note, launch_gate, launch_record
#     refusal_is_hours, refusal_is_slots, hours_quota, hours_panel
#     hours_footer, hours_source, hours_age_label_into, hours_age_label
#     account_credentials_file, account_token, account_hours_div
#     account_price_slug, account_slug_same, account_price, account_read
#     hours_over_budget, hours_remaining, account_model_values
#     account_pool_body, account_price_hours, account_daily_json
#     account_models, hours_read, hours_read_cell_into, hours_read_cell
#     hours_note, hours_note_account, hour_iso, hour_epoch, hour_record
#     hour_window, hour_reuse_verdict, hour_reuse_reason, warm_record
#     warm_marked, warm_clear, refusal_notes
#   escaping and JSON [src/60-json.sh]
#     json_str_into, json_str, json_nullable_str_into, json_nullable_str
#     json_nullable_num_into, json_nullable_num, html_escape_into, html_escape
#     json_unescape_into, json_unescape, json_scalar_into, json_scalar
#     state_class_into, state_class, action_form, send_form, stylesheet_file
#     pr_json_array, hour_window_json_into, slots_json, hour_window_json
#     hour_reuse_json
#   state classification and evidence [src/70-evidence.sh]
#     sha256_hex, normalise_window, first_match, refusal_verdict
#     evidence_field, queue_names_agree, classify_chrome, freebuff_config_dir
#     turn_log_path, turn_log_read, turn_log_evidence, turn_log_cursor
#     turn_log_poll, concord_events_file, concord_field, concord_event_cursor
#     turn_concord_poll, concord_file, concord_validate, concord_task_record
#     concord_map_state, concord_evidence, emit_evidence, classify_state
#     session_state, transition_ledger_file, transition_day, transition_append
#     transition_count, transition_summary, transition_observe
#     transition_phrase_into, transition_phrase, transition_tail_json_into
#     transition_tail_json, session_activity, idle_seconds
#   the brief [src/75-brief.sh]
#     write_task, ready_polls, ready_elapsed, ready_note, ready_pane_dump
#     wait_ready, composer_line, chat_title, composer_cleared, turn_began
#     await_submission, brief_hash, brief_ledger_file, brief_ledger_seen
#     brief_ledger_trim, brief_ledger_record, brief_ledger_mark_refused
#     refuse_sent_brief, task_generation, set_task_generation, archive_result
#     compose_brief, compose_resume_brief
#   the model picker [src/78-picker.sh]
#     model_norm, model_memory_file, model_memory_note, model_memory_field
#     model_memory_queued, model_memory_any, model_memory_costs
#     model_memory_free, model_memory_free_any, model_memory_success
#     model_refused_names, model_refusal_note, picker_frame, picker_entries
#     picker_names, picker_selected, picker_price, model_hours_cost
#     model_cost_hours, model_fit_names, model_state, model_footer
#     model_resolve, model_frame_get, model_search, picker_wait
#     model_queue_target, model_choose
#   the client's global model key [src/79-model-key.sh]
#     model_settings_path, model_lock_dir, model_key_value, model_key_snapshot
#     model_key_write, model_key_drop, model_lock_acquire, model_lock_release
#     model_key_ensure, model_key_take, model_key_put_back, brief_jitter_max
#   the issue mirror [src/80-mirror.sh]
#     gh_state_color, gh_state_status, gh_state
#   the session cast [src/81-cast.sh]
#     asciinema_bin, record_ns_now, record_time, asciinema_v2
#     record_mode_resolve, record_geometry, record_header, record_write_state
#     record_cast_parts, record_cast_bytes, record_state, record_log
#     record_detach, record_annotate_result, record_cast_lines, record_finish
#     record_marker, record_writer_args, record_writer_pid_set
#     record_writer_pid_clear, record_writer_stop, record_part_name
#     record_part_open, record_writer, record_cast_read, record_cast_text
#     record_disk_bytes, record_mtime
#   claims [src/82-claims.sh]
#     concord_identity, claims_bin, claims_paths_parse, claims_claimant
#     claims_check, claims_task_note, claims_changed_files, claims
#   start [src/83-start.sh]
#     kill_session_settle, launch_show, launch_json_verdict, base_behind
#     start, worktree_unused
#   resume [src/84-resume.sh]
#     worktree_has_own_commits, resume
#   status [src/85-status.sh]
#     launch_branch, launch_base, launch_pr_base, worktree_branch
#     print_explanation, status
#   the launch evidence report (#577) [src/85-status.sh]
#     launch_report_rows, launch_gap
#   list [src/86-list.sh]
#     list_agents
#   sessions [src/87-sessions.sh]
#     watcher_state, live_sessions, live_session_count, booting_session_count
#     slot_state, finished_live, finished_live_names, phase_set, refs_load
#     ref_sha, ref_resolve, sessions_done_checks, sessions_table
#     sessions_hours_ledger, sessions_hours, sessions_hour_window
#     pr_state_name, pr_mergeable_name, pr_merged_local, pr_state_gh
#   sessions output [src/87-sessions-output.sh]
#     stalled_key, stalled_cache_load, stalled_cache_store, sessions_ms_into
#     sessions_cpu_ms_into, sessions_phase_close, sessions_debug_report
#     sessions
#   hours [src/88-hours.sh]
#     hours
#   models [src/89-models.sh]
#     models
#   probe [src/89b-probe.sh]
#     probe_reset, probe_row, probe_model_counts, probe_age_text
#     probe_run_read, probe_run_lazy, probe_run_note, probe_run_json_into
#     probe_run_json, probe_fingerprint, probe_model_row, probe_issue_body
#     probe_issue_note, probe_issue_file, probe_file_issues, probe
#   export [src/90-export.sh]
#     chat_store_dir, chat_project_dir, chat_chats_dir, chat_known
#     chat_meta_mtime, chat_latest, chat_message_count, chat_json_shape
#     chat_meta_state, export_doctor, export_fail, export_raw
#     export_from_record, export_scrollback, export_chat
#   watch, autostop, notify, reap and gc [src/91-watch.sh]
#     reap, retries_from_log, result_record_retries, watch_note, watch_run
#     watch, probe_state, wait_terminal, wait_code, wait_worst, wake_channel
#     wake_signal, wake_block, wait_for, autostop, warm_wait, notify
#     warm_evict_one, gc, monitor_field_into, monitor_field, monitor_history
#     monitor_record, monitor_print, monitor_append, monitor_first_seen
#     monitor_window, monitor_evidence, redact_escape, redact_text
#     redact_window, state_issue_note, state_issue_ledger, state_issue_known
#     state_issue_record, state_issue_ignored, state_issue_ignore_add
#     state_issue_known_fps, state_issue_version, state_issue_body
#     state_issue_file, monitor_scan, monitor
#   the GUI [src/92-gui.sh]
#     json_line_field_into, json_rows_to_records, field_attr_into, card_result
#     snapshot_html, gui
#   attach, tail, send and stop [src/93-send.sh]
#     attach_watcher, attach, tail_session, worktree_issue, queue_leave
#     hours_leave, queue_policy
#   the queued steer (#537) [src/93-send.sh]
#     queued_record_file, queued_first_words, queued_read, queued_log
#     queued_forget, queued_write, queued_lost, queued_settle
#   the lifecycle actor (#258) [src/94-lifecycle.sh]
#     pane_row_name, pane_transition, pane_live_state, picker_paid_entry
#     pane_released_proof, pane_type_message, pane_advance, send, reuse
#     stop_pr_merged, stop
#   replay: the cast index and its seek [src/95-replay.sh]
#     record_cast_file, record_cast_meta, record_event_stamp
#     record_event_matches, record_seek_event, redraw_engine
#     record_cast_transcript, record_cast_clip, is_offset, recordings_rows
#     recordings, replay
#   finish [src/96-finish.sh]
#     no functions
#   merge queue (ADR 0003, #478) [src/96-finish.sh]
#     queue_answer, queue_in, queue_pr, queue_required, queue_hint
#     finish_reset, finish_task_title, finish_base_name, finish_base_ref
#     finish_areas, finish_subject, finish_pr_body, finish_emit, finish
#   rebase [src/96-finish.sh]
#     rebase_reset, rebase_dirty_paths, rebase_worktree_paths, rebase_unmerged
#     rebase_running, rebase_artifact_path, rebase_clear_artifact
#     rebase_issue, rebase_emit, rebase
#   land [src/96-finish.sh]
#     land_reset, land_emit, land_stop, land_pr_view, land_subject
#     land_subject_hint, land_queue_read, land_retry, land
#   the slot pool [src/97-pool.sh]
#     slot_record_path, slot_is, slot_field, slot_task_name
#     slot_task_generation, slot_record_write, slot_log, worktree_branch_owner
#     slot_review_name, pool_launch, pool_assign, pool_add, pool_status, pool
#   the dispatch [src/99-dispatch.sh]
#     no functions
# map:end
set -euo pipefail

