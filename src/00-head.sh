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
# the index instead of a split: one `# ---- <area> ----` banner per area, in
# file order, naming the functions it owns. No line numbers: they rot.
#
#   argv and usage:
#     usage, die, note, is_num, is_duration, valid_name
#   tmux, freebuff, stty and git discovery:
#     repo_slug, tmux_bin, freebuff_bin, stty_bin, tool_path, exclude_path,
#     ensure_excludes
#   the preflight:
#     preflight_termux, preflight_pkg, preflight_hint, preflight_run,
#     preflight_die, preflight
#   the wake lock:
#     wake_lock_state, wake_lock_acquire
#   state files and refusals:
#     result_key, result_state, result_check, state_is_terminal,
#     worktree_stalled,
#     refusal_recorded,
#     refusal_sentence, refusal_record, clear_refusal, refusal_is_hours,
#     hours_quota, hours_panel, hours_footer, hours_source, hours_age_label,
#     account_credentials_file, account_token, account_hours_div, account_read,
#     account_price_slug, account_slug_same, account_price, account_model_values,
#     account_pool_body, account_price_hours, account_daily_json, account_models,
#     hours_over_budget, hours_remaining, hours_read, hours_note, hour_iso,
#     hour_epoch,
#     hour_record, hour_window, hour_reuse_verdict, hour_reuse_reason,
#     warm_record, warm_marked, warm_clear, refusal_notes
#   escaping and JSON:
#     json_str, json_nullable_str, json_nullable_num, html_escape,
#     json_unescape, json_scalar, state_class, action_form, send_form,
#     stylesheet_file, pr_json_array, hour_window_json, hour_reuse_json
#   state classification and evidence:
#     sha256_hex, normalise_window, first_match, evidence_field,
#     classify_chrome, freebuff_config_dir, turn_log_path, turn_log_read,
#     turn_log_evidence, turn_log_cursor, turn_log_poll, concord_file,
#     concord_validate, concord_task_record, concord_map_state,
#     concord_evidence, emit_evidence, classify_state, session_state,
#     session_activity, idle_seconds
#   the brief:
#     write_task, ready_polls, ready_elapsed, ready_note, ready_pane_dump,
#     wait_ready,
#     composer_line, chat_title, composer_cleared, turn_began,
#     await_submission, brief_hash, brief_ledger_file, brief_ledger_seen,
#     brief_ledger_trim, brief_ledger_record, brief_ledger_mark_refused,
#     refuse_sent_brief, task_generation, set_task_generation, archive_result,
#     compose_brief, compose_resume_brief, brief_jitter_max
#   the model picker and the key it writes:
#     model_norm, model_memory_file, model_memory_note, model_memory_field,
#     model_memory_queued, model_memory_any, model_memory_costs,
#     model_memory_free, model_memory_free_any, model_memory_success,
#     model_refused_names, model_refusal_note, picker_frame, picker_entries,
#     picker_names, picker_selected, picker_price, model_hours_cost,
#     model_cost_hours, model_fit_names, model_state, model_footer,
#     model_resolve, model_search, picker_wait, model_queue_target,
#     model_choose, model_settings_path, model_lock_dir, model_key_value,
#     model_key_snapshot, model_key_write, model_key_drop, model_lock_acquire,
#     model_lock_release, model_key_take, model_key_ensure, model_key_put_back,
#     hours_leave
#   the issue mirror:
#     gh_state_color, gh_state
#   the session cast:
#     asciinema_bin, record_ns_now, record_time, record_mode_resolve,
#     record_geometry, record_header, record_write_state, record_state,
#     record_log, record_detach, record_annotate_result, record_finish,
#     record_marker, record_writer, record_cast_read, record_cast_text,
#     record_disk_bytes, record_mtime
#   claims and the launch:
#     claims_bin, claims_paths_parse, claims_claimant, claims_check,
#     claims_task_note, claims_changed_files, claims, start, resume,
#     worktree_has_own_commits
#   the cast index and replay:
#     record_cast_file, record_cast_meta, record_event_stamp,
#     record_event_matches, record_seek_event, record_cast_transcript,
#     record_cast_clip, is_offset, recordings_rows, recordings, replay
#   status, list, sessions, hours and models:
#     print_explanation, launch_branch, launch_base, launch_pr_base,
#     worktree_branch, status, list_agents,
#     watcher_state, live_sessions, live_session_count, booting_session_count,
#     finished_live, finished_live_names, phase_set, sessions_table,
#     sessions_hours_ledger, sessions_hours, sessions_hour_window, sessions,
#     hours, models
#   watch, autostop, notify, reap and gc:
#     reap, watch_run, watch, autostop, warm_wait, notify, warm_evict_one, gc
#   the state monitor:
#     monitor_field, monitor_history, monitor_first_seen, monitor_record,
#     monitor_print, monitor_append, monitor_window, monitor_evidence,
#     monitor_scan, monitor, redact_escape, redact_text, redact_window,
#     state_issue_note,
#     state_issue_ledger, state_issue_known, state_issue_record,
#     state_issue_ignored, state_issue_ignore_add, state_issue_known_fps,
#     state_issue_version, state_issue_body, state_issue_file
#   exporting a conversation:
#     chat_store_dir, chat_project_dir, chat_chats_dir, chat_known,
#     chat_meta_mtime, chat_latest, chat_message_count, export_fail,
#     export_raw, export_chat
#   the GUI:
#     snapshot_html, gui
#   attach, tail, send, reuse and stop:
#     attach, tail_session, send, worktree_issue, reuse, stop
#   finishing a dead worktree:
#     finish_reset, finish_task_title, finish_base_name, finish_base_ref,
#     finish_areas, finish_subject, finish_pr_body, finish_emit, finish
#   updating a branch onto its base:
#     rebase_reset, rebase_dirty_paths, rebase_unmerged, rebase_running,
#     rebase_artifact_path, rebase_clear_artifact, rebase_issue, rebase_emit,
#     rebase
#   the slot pool:
#     slot_record_path, slot_is, slot_field, slot_task_name,
#     slot_task_generation, slot_record_write, slot_log, worktree_branch_owner,
#     slot_review_name, pool_launch, pool_assign, pool_add, pool_status, pool
#   the dispatch:
#     no functions: the --root peel, --help and the case over $cmd
set -euo pipefail

