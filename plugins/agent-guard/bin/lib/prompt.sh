# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# UserPromptSubmit hook. Sourcing it defines functions only
# (tests/lib-files.sh). The last line names its release.

# --- hook-user-prompt: keep pasted secrets out of the model context -----------
# The tool hooks never see the USER's own prompt, so a pasted `.env` or API key
# reaches the model API and the on-disk transcript unscanned. UserPromptSubmit
# fires before that happens on both hosts. Neither host documents a way for a
# hook to REWRITE the submitted prompt (Claude's UserPromptSubmit supports only
# block/deny and added context; Codex documents block + context), so `mask` is
# accepted as a mode but degrades to block everywhere today. It exists so a
# configured preference survives a future host that adds prompt rewriting.

prompt_guard_mode() {
  case "${AGENT_GUARD_PROMPT_GUARD_MODE:-block}" in
    block|mask|warn|off) printf '%s' "${AGENT_GUARD_PROMPT_GUARD_MODE:-block}" ;;
    *) die "unsupported prompt guard mode: ${AGENT_GUARD_PROMPT_GUARD_MODE} (expected off, block, mask, or warn)" ;;
  esac
}

# Detection = gitleaks (rule-based) OR the streaming secret-ish KEY=value
# assignment probe. The probe is what catches a pasted .env whose custom value
# formats gitleaks has no rule for — the single most common prompt-leak shape.
prompt_has_secretish_assignment() {
  # Check each stage before consuming its output: a POSIX pipeline otherwise
  # turns producer/detector failure into grep's ordinary no-match status.
  # Framing ends with RS, so command substitution preserves its trailing LFs.
  # A stage that fails is tried once more. On a stalled machine an awk can
  # fail to start in the same call in which the scanner does not answer, and
  # then this check is all that keeps a pasted value from the open policy.
  for prompt_assignment_try in 1 2; do
    prompt_assignment_framed=$(private_input "$1" frame_plaintext_leaf 2>/dev/null) || continue
    prompt_assignment_result=$(private_input "$prompt_assignment_framed" secretish_env_values probe) || continue
    [ -n "$prompt_assignment_result" ]
    return
  done
  return 2
}

# Claude Code also runs UserPromptSubmit on messages nobody typed: a background
# task's notification, a subagent's hand-back, another session's message. A
# block drops them before the model sees them, and the block reason reaches
# only the user, so the session that waited for the report never learns it was
# lost. The hook input has no origin field, so the frame is recognized from the
# prompt text alone. It labels the block and nothing else: the frame can be
# typed, so it must never relax the scan.
#
# Prints `<label>|<recovery hint>`, or nothing for an ordinary prompt. Ids
# and the output path are echoed only when they match a strict shape, because
# the hint is later shown to the model.
injected_prompt_frame() {
  printf '%s\n' "$1" | LC_ALL=C awk -v anon="${2:-}" '
    NR == 1 {
      if ($0 == "<task-notification>") { kind = "task"; next }
      if ($0 ~ /^<agent-message from="[A-Za-z0-9_-]+">$/) {
        kind = "message"; from = substr($0, 22, length($0) - 23)
        if (anon != "" || length(from) > 32) from = ""
        next
      }
      exit
    }
    kind == "message" && NR == 2 && /^\[Subagent hand-back\]/ { kind = "handback" }
    kind == "task" && /^<task-id>[A-Za-z0-9_-]+<\/task-id>$/ {
      id = substr($0, 10, length($0) - 19)
      if (anon != "" || length(id) > 32) id = ""
    }
    kind == "task" && anon == "" && /^<output-file>\/[A-Za-z0-9._\/-]+<\/output-file>$/ {
      path = substr($0, 14, length($0) - 27)
      if (length(path) > 512) path = ""
    }
    END {
      if (kind == "task") {
        if (id == "") { printf "a background task notification|check the task output file directly\n"; exit }
        suffix = "/tasks/" id ".output"
        target = "that task output file"
        if (path != "" && path !~ /\/\.\.?\// &&
            substr(path, length(path) - length(suffix) + 1) == suffix)
          target = path
        printf "a background task notification (task %s)|read %s with the Read tool, which masks secret-like values\n", id, target
      } else if (kind == "handback") {
        if (from == "") printf "a subagent hand-back|ask the agent that sent it to resend its report without the credential values\n"
        else printf "a subagent hand-back from agent %s|ask agent %s to resend its report without the credential values\n", from, from
      } else if (kind == "message") {
        if (from == "") printf "a message from another agent or session|ask its sender to resend it without the credential values\n"
        else printf "a message from agent or session %s|ask %s to resend it without the credential values\n", from, from
      }
    }'
}

# The single hook response, whatever combination of facts produced it. A hook
# may write at most one top-level JSON object, so every notice and the
# mode-specific message share one: additionalContext (the model-facing channel
# both hosts document) carries them all, and on Claude systemMessage carries
# what the user must see: the infrastructure notice ($3) and the mode-specific
# message. Claude Code shows neither exit-0 stderr nor additionalContext to the
# user, so this is the same user-facing channel handle_hook_infrastructure_failure
# uses; Codex keeps additionalContext only (see there). A queued blocked-
# injection notice is addressed to the model and stays out of systemMessage.
# Prints nothing when there is nothing to say.
emit_prompt_response() {
  notice=$1
  message=$2
  if [ -n "$notice" ] && [ -n "$message" ]; then
    context="$notice $message"
  else
    context="$notice$message"
  fi
  [ -n "$context" ] || return 0
  shown=${3:-}
  if [ -n "$shown" ] && [ -n "$message" ]; then
    shown="$shown $message"
  else
    shown="$shown$message"
  fi
  if [ -n "$shown" ] && [ "${AGENT_GUARD_HOOK_HOST:-claude}" != codex ]; then
    jq -nc --arg m "$shown" --arg c "$context" \
      '{systemMessage: $m,
        hookSpecificOutput: {hookEventName: "UserPromptSubmit",
                             additionalContext: $c}}'
  else
    jq -nc --arg c "$context" \
      '{hookSpecificOutput: {hookEventName: "UserPromptSubmit",
                             additionalContext: $c}}'
  fi
}

# Blocks a recognized injected message with a reason that names what was lost,
# and queues a notice for the model's next passing prompt. Returns for an
# ordinary prompt. `continue: false` would reach the model sooner, but Claude
# Code then keeps the blocked prompt text in the conversation.
block_injected_prompt() {
  case $2 in
    '<task-notification>'*|'<agent-message from="'*) ;;
    *) return 0 ;;
  esac
  frame=$(injected_prompt_frame "$2") || frame=
  [ -n "$frame" ] || return 0
  # Ids and the path are echoed to the model, so drop them if they themselves
  # look secret-like or the check cannot run.
  if ! injected_frame_is_clean "$frame"; then
    frame=$(injected_prompt_frame "$2" anon) || frame=
    [ -n "$frame" ] || return 0
  fi
  label=${frame%%'|'*}
  hint=${frame#*'|'}
  if state=$(private_warning_state_path blocked-injection "$1"); then
    (umask 077
     printf '%s: blocked %s earlier in this session because it contained %s, so its text never reached you. To recover it, %s.\n' \
       "$PROGRAM" "$label" "$3" "$hint" >>"$state") 2>/dev/null || :
  fi
  info "$PROGRAM: blocked $label before it reached the model: it contains $3. It is framed as a message the host injected, so nobody will resubmit it; to recover it, $hint."
  exit 2
}

injected_frame_is_clean() {
  scan_text_direct "injected message label" "$1" >/dev/null 2>&1 || return 1
  frame_probe_status=0
  prompt_has_secretish_assignment "$1" 2>/dev/null || frame_probe_status=$?
  [ "$frame_probe_status" -eq 1 ]
}

# Sets INJECTION_NOTICE to the queued notices (the last ten) and clears the
# queue. The glob keeps the common no-queue case free of a jq parse.
take_blocked_injection_notice() {
  INJECTION_NOTICE=
  set -- "$1" "$(warning_root)"/blocked-injection-*
  [ -e "$2" ] || return 0
  if state=$(private_warning_state_path blocked-injection "$1") && [ -s "$state" ]; then
    INJECTION_NOTICE=$(tail -n 10 "$state" 2>/dev/null | tr '\n' ' ') || INJECTION_NOTICE=
    INJECTION_NOTICE=${INJECTION_NOTICE% }
    rm -f "$state"
  fi
}

hook_user_prompt() {
  # Validate the prompt mode in the main shell (die inside $() would only exit
  # the subshell and silently fail-open).
  prompt_guard_mode >/dev/null
  pii_hook_mode
  pii_skip_set
  prompt_mode=$(prompt_guard_mode)
  if ! hook_read_input UserPromptSubmit; then
    [ "$prompt_mode:$PII_HOOK_MODE" = off:off ] \
      || handle_hook_infrastructure_failure UserPromptSubmit '' "$HOOK_READ_LOST" scan
    return 0
  fi
  if ! hook_dependencies_ready; then
    # The assignment check below needs only jq and awk, so a scanner that
    # could not start must not skip it too (#617). As in hook_pre_tool, the
    # gitleaks scan then reports "could not run" and the open policy says so.
    if infrastructure_failure_mode scan; [ "$ifm_mode" = closed ] || [ -z "$input" ] \
      || ! command -v jq >/dev/null 2>&1 || ! command -v awk >/dev/null 2>&1; then
      emit_degraded_hook_warning UserPromptSubmit "$input"
      return 0
    fi
    HOOK_SCANNER_UNAVAILABLE=1
  fi
  need_cmd jq
  [ -n "$input" ] || return 0
  # A jq failure is an infrastructure failure, not an empty benign prompt.
  # Check the substitution in the parent shell so the closed policy can block;
  # the default open policy emits one host-shaped notice and returns.
  if ! prompt=$(json_value '.prompt // empty' "$input" 2>/dev/null); then
    begin_infrastructure_failure "$input" \
      "$PROGRAM: the prompt hook input could not be parsed;" scan
    notice=$INFRA_FAILURE_NOTICE
    emit_prompt_response "$notice" '' "$notice"
    return 0
  fi
  [ -n "$prompt" ] || { finish_pre_tool_scanner_unavailable; return 0; }

  # The PII input gate is governed by AGENT_GUARD_PII_HOOK_MODE alone and stays
  # active even when the secret guard is off: block mode blocks any PII; mask
  # mode hard-blocks Tier-2. Tier-1 PII cannot be masked in a prompt (no host
  # rewrite exists), a documented limitation.
  block_on_pii_text "user prompt" "$prompt"
  pii_status=$?
  if [ "$prompt_mode" = off ]; then
    [ "$pii_status" -eq 0 ] \
      || handle_hook_infrastructure_failure UserPromptSubmit "$input" "$PII_CHECK_FAILED" scan
    finish_pre_tool_scanner_unavailable
    return 0
  fi

  # An infrastructure notice raised here is ACCUMULATED, not printed: warn mode
  # still has its own response to write, and two concatenated top-level objects
  # are not a valid hook response — a host that parses stdout as one document
  # drops the warning entirely, exactly when the scanner is already degraded.
  # emit_prompt_response folds both messages into the single allowed object.
  notice=
  found=0
  found_reason=
  # begin_infrastructure_failure leaves its reason in bif_detail. A check that
  # did not run says so on stderr in every call. Its notice goes out once per
  # interval, and a second failure in the same call gets none, so the reasons
  # no notice carried are kept in prompt_unsaid for the end.
  bif_detail=
  prompt_unsaid=
  if [ "$pii_status" -ne 0 ]; then
    begin_infrastructure_failure "$input" "$PII_CHECK_FAILED" scan
    notice=$INFRA_FAILURE_NOTICE
    [ -n "$notice" ] || prompt_unsaid=$bif_detail
    bif_detail=
  fi
  scan_text_direct "user prompt" "$prompt"
  case $? in
    0) ;;
    1) found=1; found_by='a value matching a gitleaks rule'; found_reason=secret-rule ;;
    "$SCAN_STATUS_UNAVAILABLE")
      if [ "$HOOK_SCANNER_UNAVAILABLE" = 1 ]; then
        begin_infrastructure_failure "$input" "$(degraded_hook_message scanner)" scan
      else
        begin_infrastructure_failure "$input" \
          "$PROGRAM: scanner infrastructure could not verify the prompt;" scan
      fi
      notice=${notice:-$INFRA_FAILURE_NOTICE}
      ;;
    *)
      begin_infrastructure_failure "$input" \
        "$PROGRAM: the prompt scanner failed;" scan
      notice=${notice:-$INFRA_FAILURE_NOTICE}
      ;;
  esac
  [ -z "$bif_detail" ] || [ -n "$INFRA_FAILURE_NOTICE" ] \
    || prompt_unsaid="${prompt_unsaid:+$prompt_unsaid }$bif_detail"
  bif_detail=
  if [ "$found" -eq 0 ]; then
    # The assignment probe is super-linear on one large leaf (measured ~0.6s at
    # 128KB but ~23s at 874KB), which would burn the 10s host timeout and make
    # the host kill the hook — a silent fail-open. Above the shared scan cap,
    # skip the probe and route through the infra-failure policy instead:
    # open warns (at most once per interval) and keeps the gitleaks verdict; closed blocks.
    if output_scan_input_exceeds_cap "$prompt"; then
      begin_infrastructure_failure "$input" \
        "$PROGRAM: the prompt is too large for the assignment check (over $OUTPUT_SCAN_MAX_BYTES bytes; gitleaks rules were still applied), so send it in smaller parts or point to a file instead of pasting it;" scan
      notice=${notice:-$INFRA_FAILURE_NOTICE}
    else
      prompt_probe_status=0
      prompt_has_secretish_assignment "$prompt" || prompt_probe_status=$?
      case "$prompt_probe_status" in
        0) found=1; found_by='a secret-like KEY=value or key: value assignment'; found_reason=secret-assignment ;;
        1) ;;
        *)
          begin_infrastructure_failure "$input" \
            "$PROGRAM: the prompt assignment probe failed;" scan
          notice=${notice:-$INFRA_FAILURE_NOTICE}
          ;;
      esac
    fi
  fi
  [ -z "$bif_detail" ] || [ -n "$INFRA_FAILURE_NOTICE" ] \
    || prompt_unsaid="${prompt_unsaid:+$prompt_unsaid }$bif_detail"
  infra_notice=$notice
  if [ "$found" -ne 1 ] || [ "$prompt_mode" = warn ]; then
    take_blocked_injection_notice "$input"
    notice=$INJECTION_NOTICE${INJECTION_NOTICE:+${notice:+ }}$notice
  fi
  if [ "$found" -ne 1 ]; then
    # The open notice repeats once per interval, and without it this pass
    # looks like a clean scan (#617). The notice already goes to stderr when
    # due, so every other pass that skipped a check says so there too.
    [ -z "$prompt_unsaid" ] \
      || info "$prompt_unsaid $bif_open"
    emit_prompt_response "$notice" '' "$infra_notice"
    return 0
  fi

  case "$prompt_mode" in
    warn)
      audit_note warned
      emit_prompt_response "$notice" \
        "$PROGRAM: the submitted prompt contains secret-like values; they were passed through because AGENT_GUARD_PROMPT_GUARD_MODE=warn" \
        "$infra_notice"
      return 0
      ;;
  esac
  audit_reason "$found_reason"
  block_injected_prompt "$input" "$prompt" "$found_by"
  case "$prompt_mode" in
    mask)
      info "$PROGRAM: no host supports rewriting a submitted prompt yet, so mask degrades to block; remove the secret-like values and resubmit"
      exit 2
      ;;
    *)
      info "$PROGRAM: blocked user prompt: it contains secret-like values; remove them and resubmit (AGENT_GUARD_PROMPT_GUARD_MODE controls this)"
      exit 2
      ;;
  esac
}

AG_LIB_VERSION=3.17.5
