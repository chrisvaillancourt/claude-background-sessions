#!/bin/sh
# Wait until each background session stops working, then print its state and its
# latest reply, read from the session transcript (claude logs garbles text).
# Run it as a background command so its exit is the notification.
#
# `claude agents` can keep reporting state "working" after a turn has ended. So a
# working session also counts as finished when its transcript's latest entry closed
# the turn (stop_reason "end_turn") and `status` isn't busy, on two polls in a row.
#
# Usage: sh wait.sh [--timeout SECONDS] [--after-message | --next-turn] ID...
#   --timeout SECONDS  give up after this long (default 3600)
#   --after-message    run right after sending each session a follow-up with SendMessage.
#                      Once a session has had a message, `state` stays "working" even
#                      while it's idle, so this mode reads the transcript instead: a
#                      session is finished when its transcript has the message (from
#                      the last 120s), an assistant entry after it, and `status` is idle.
#   --next-turn        wait for the turn after the one already in the transcript, for
#                      a session that will resume on its own (its own background job
#                      notifies it). Records each transcript's length when the session
#                      is first seen; a session is finished when an assistant entry
#                      written after that is the latest entry and `status` isn't busy.
#
# Exits 0 when every session has finished its turn, 3 when any ended blocked, failed or stopped,
# 4 when an id isn't found, 5 when --after-message found no message from the last
# 120s in a transcript after 120s of waiting, and 1 on timeout.
set -eu

timeout=3600
after_message=0
next_turn=0
while [ $# -gt 0 ]; do
  case $1 in
    --timeout) timeout=$2; shift 2 ;;
    --after-message) after_message=1; shift ;;
    --next-turn) next_turn=1; shift ;;
    --) shift; break ;;
    -*) echo "wait.sh: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
if [ $# -lt 1 ] || [ $((after_message + next_turn)) -gt 1 ]; then
  echo "usage: sh wait.sh [--timeout SECONDS] [--after-message | --next-turn] ID..." >&2
  exit 2
fi

# Prints "none" (no message since T0), "working" or "replied" for one transcript.
followup_progress() {
  jq -rs --argjson t0 "$t0" '
    def ts: ((.timestamp // "")[0:19] + "Z") | (try fromdate catch 0);
    [.[] | select(.type == "user" or .type == "assistant")] as $e
    | ([$e[] | select(.type == "user" and ((.message.content | tostring) | contains("cross-session-message"))) | ts] | max // 0) as $m
    | if $m < $t0 then "none"
      elif ($e | last | .type) == "assistant" and (($e | last | ts) >= $m) then "replied"
      else "working" end' "$1"
}

# Prints "none" (no assistant entry after line BASE), "working" or "replied" for one
# transcript. Reads raw lines so a line still being written is skipped, not fatal.
turn_progress() {
  jq -Rrs --argjson base "$2" '
    [split("\n")[$base:][] | try fromjson catch empty | select(.type == "user" or .type == "assistant")] as $e
    | if ([$e[] | select(.type == "assistant")] | length) == 0 then "none"
      elif ($e | last | .type) == "assistant" then "replied"
      else "working" end' "$1"
}

# Prints "ended" when the latest user or assistant entry of one transcript is an
# assistant entry that closed its turn (stop_reason "end_turn"), else "open".
turn_ended() {
  jq -Rrs '
    [split("\n")[] | try fromjson catch empty | select(.type == "user" or .type == "assistant")] | last
    | if .type == "assistant" and .message.stop_reason == "end_turn" then "ended" else "open" end' "$1"
}

# Prints the transcript line count recorded for an id with --next-turn, or nothing.
base_of() {
  printf '%s\n' $bases | awk -F= -v id="$1" '$1 == id { print $2 }'
}
bases=""

t0=$(jq -n 'now - 120 | floor')
unseen=""
ended_before=""
elapsed=0
misses=0
while :; do
  all=$(claude agents --json --all)
  pending=0
  missing=0
  unseen=""
  ended_now=""
  for id in "$@"; do
    row=$(printf '%s' "$all" | jq -c --arg id "$id" '.[] | select(.id == $id) | {state, status, sessionId}')
    state=$(printf '%s' "$row" | jq -r '.state // empty')
    if [ -z "$state" ]; then
      missing=1
      continue
    fi
    if [ $after_message -eq 1 ]; then
      case "$state" in blocked|failed|stopped) continue ;; esac
      status=$(printf '%s' "$row" | jq -r '.status // empty')
      sid=$(printf '%s' "$row" | jq -r '.sessionId')
      progress=none
      for transcript in "$HOME"/.claude/projects/*/"$sid".jsonl; do
        [ -f "$transcript" ] && progress=$(followup_progress "$transcript")
      done
      case "$progress" in
        replied) [ "$status" = "busy" ] && pending=1 ;;
        none) pending=1; unseen="$unseen $id" ;;
        *) pending=1 ;;
      esac
    elif [ $next_turn -eq 1 ]; then
      case "$state" in blocked|failed|stopped) continue ;; esac
      status=$(printf '%s' "$row" | jq -r '.status // empty')
      sid=$(printf '%s' "$row" | jq -r '.sessionId')
      base=$(base_of "$id")
      if [ -z "$base" ]; then
        # First sight of this session: its transcript so far is the turn to skip.
        # awk counts a last line still being written, which wc -l would leave out.
        base=0
        for transcript in "$HOME"/.claude/projects/*/"$sid".jsonl; do
          [ -f "$transcript" ] && base=$(awk 'END { print NR }' "$transcript")
        done
        bases="$bases $id=$base"
      fi
      progress=none
      for transcript in "$HOME"/.claude/projects/*/"$sid".jsonl; do
        [ -f "$transcript" ] && progress=$(turn_progress "$transcript" "$base")
      done
      if [ "$progress" != replied ] || [ "$status" = "busy" ]; then
        pending=1
      fi
    elif [ "$state" = "working" ]; then
      # `state` can stay "working" after a turn has ended, so ask the transcript too:
      # the session is finished when it isn't busy and its turn has ended, on two
      # polls in a row. One poll could catch a resumed session before its new turn.
      status=$(printf '%s' "$row" | jq -r '.status // empty')
      sid=$(printf '%s' "$row" | jq -r '.sessionId')
      ended=open
      if [ "$status" != "busy" ]; then
        for transcript in "$HOME"/.claude/projects/*/"$sid".jsonl; do
          [ -f "$transcript" ] && ended=$(turn_ended "$transcript")
        done
      fi
      if [ "$ended" = ended ]; then
        case " $ended_before " in *" $id "*) ;; *) pending=1 ;; esac
        ended_now="$ended_now $id"
      else
        pending=1
      fi
    fi
  done
  ended_before=$ended_now
  if [ $missing -eq 1 ]; then
    misses=$((misses + 1))
    if [ $misses -ge 3 ]; then
      echo "wait.sh: an id isn't listed by 'claude agents --json --all'; check the ids" >&2
      exit 4
    fi
  else
    misses=0
  fi
  if [ $pending -eq 0 ] && [ $missing -eq 0 ]; then
    break
  fi
  if [ -n "$unseen" ] && [ "$elapsed" -ge 120 ]; then
    echo "wait.sh:$unseen: no follow-up message in the transcript after 120s; check whether SendMessage was held for approval" >&2
    exit 5
  fi
  if [ "$elapsed" -ge "$timeout" ]; then
    echo "wait.sh: timed out after ${timeout}s"
    for id in "$@"; do
      printf '%s' "$all" | jq -c --arg id "$id" '.[] | select(.id == $id) | {id, state}'
    done
    exit 1
  fi
  sleep 5
  elapsed=$((elapsed + 5))
done

rc=0
for id in "$@"; do
  row=$(printf '%s' "$all" | jq -c --arg id "$id" '.[] | select(.id == $id) | {id, sessionId, state, status, cwd, name}')
  printf '== %s\n' "$row"
  state=$(printf '%s' "$row" | jq -r '.state')
  case "$state" in
    # A session still "working" here was settled by its transcript: every mode keeps
    # waiting on a working session until the transcript shows its reply.
    done|working) ;;
    *) rc=3 ;;
  esac
  sid=$(printf '%s' "$row" | jq -r '.sessionId')
  base=$(base_of "$id")
  for transcript in "$HOME"/.claude/projects/*/"$sid".jsonl; do
    [ -f "$transcript" ] || continue
    # The latest assistant text block: the final reply, without earlier turns. With
    # --next-turn, only the lines written since the wait started count.
    jq -Rrs --argjson base "${base:-0}" '[split("\n")[$base:][] | try fromjson catch empty | select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text] | last // empty' "$transcript"
  done
done
exit $rc
