# Decisions

Each entry records what was decided, why, and the evidence. Read the matching entry before changing behavior it covers. If you reverse a decision, update its entry and say what changed. Dates are when the evidence was gathered; everything was tested on Claude Code 2.1.312 unless noted.

## 1. Use background sessions for work in another directory, not subagents

**Decision:** code work in a directory other than the coordinating session's (changing, building, testing or reviewing code) runs in a `claude --bg` background session started in that directory.

**Why:** a session loads CLAUDE.md, AGENTS.md, `.claude/rules`, settings, hooks and auto-memory from the directory it starts in. Agent-tool subagents inherit the parent session's working directory and instruction stack instead. Each workaround on the subagent side failed or fell short:

- **Wrong instructions:** a subagent delegated from a notes repository into a code repo follows the notes repo's rules. Telling it to read the target's instruction files covers those files but not the target's settings, hooks or memory.
- **Constant `cd`:** every command needs `cd <abs path> &&` or absolute paths, and a forgotten one runs in the wrong repo.
- **`isolation: "worktree"` isolates the wrong repo:** it makes a worktree of the parent's repo, not the target's. In one run (2026-10-22), agents launched this way got unused worktrees of the parent repo. They created their own worktrees in the target and worked there. The harness then deleted the unchanged parent-repo worktrees, and every later shell call failed with "working directory … no longer exists". Three of four agents stopped partway.

A background session avoids all three, and the user can `claude attach` to watch or steer it.

## 2. Keep subagents for read-only lookups in other repos

**Decision:** read-only searches and lookups go to an ordinary subagent unless the user asks for an agent "in" a directory. Model and effort follow the user's routing rules, and are left out only when no rule applies.

**Why:** a background session is a full session. With no model flag it runs the user's default model, often the most expensive. For a lookup, a subagent with absolute paths is cheaper and returns its answer straight into the calling session. The second review flagged that the earlier description pulled almost every cross-repo lookup into a full default-model session.

**Evidence:** the first headless test asked "Start a Haiku agent in <repo> to report …". The skill's description at the time excluded "quick read-only lookups", so the session used a subagent instead of the skill. The description now triggers on an explicit request for an agent in a directory, even for read-only work. With that wording, two later headless tests loaded the skill unprompted.

## 3. Never move the calling session's working directory

**Decision:** the `cd` into the target happens in a child process, never in the coordinator's own shell.

**Why:** a `cd` in its own Bash call carries over to the session's next calls. When the target was inside the session's working directories, the harness announced "Primary working directory: <target>" and treated the target as the session's worktree. Every later relative path and git command then ran in the wrong repo.

**History:** the first fix was a subshell, `(cd <dir> && claude --bg …)`, which kept the coordinator in place. Decision 4 replaced it.

## 4. Launch and wait through scripts that allow rules can match

**Decision:** agents run `sh <absolute skill dir>/scripts/launch.sh …` and `… /wait.sh …`, never a hand-written launch or polling loop. The README lists allow rules for both.

**Why:** there are two reasons.
- **No one-line form can be allowed:** `claude --bg` has no directory option, and the one-line forms that change directory without moving the caller can't be matched by any allow rule. In default mode they need approval every time.
- **Auto mode isn't reliable either:** an unmatched command goes to the safety classifier, which has denied background launches before ("Create Unsafe Agents").

A plain `sh <absolute path> …` call matches a prefix rule, so it skips both.

**Evidence:** [why-scripts.md](why-scripts.md) has the test table and the conditions for removing the scripts. `tests/permission-forms.sh` reruns the test.

## 5. Put `--` before the prompt

**Decision:** `launch.sh` always passes `claude --bg <options> -- "<prompt>"`.

**Why:** without `--`, the CLI's option parser reads a prompt starting with `-` as an unknown option. That covers a Markdown bullet or a `---` front-matter line. The session crashes before it starts, but the launch still prints "backgrounded … (idle — send a prompt to start)". `--add-dir` takes a list, so without `--` it also swallowed a prompt placed after it.

**Evidence:** the first review's probe: `daemon.log` recorded `settled <id> (crashed): exit 1 before init — error: unknown option '- Reply with …'`. The same prompt with `--` ran normally.

## 6. Confirm the start; "backgrounded" isn't proof

**Decision:** `launch.sh` checks `claude agents --json --all` after launching. It exits 1 on `failed` and prints the matching `daemon.log` lines. It refuses a missing or empty prompt file.

**Why:** "backgrounded · <id>" prints before the session initializes, so a crash afterwards looks like success. `claude --bg --cwd <dir>` printed "backgrounded", then died on `unknown option '--cwd'`. An empty prompt, from a relative path resolved after a `cd`, launched an idle session and still exited 0 in the second review's probe.

## 7. Wait with the idle notice and `wait.sh`, not either alone

**Decision:** in the main conversation, subscribe with SendMessage `notify_when_idle: true`, and also run `wait.sh` as a background command.

**Why:** the idle notice doesn't fire when a session stops on a question. It was observed missing a `blocked` session on 2026-10-16, and it's only available from the main conversation. `wait.sh` exits on `blocked`, `failed` and `stopped` too, and its exit wakes the caller. Neither needs foreground sleeps.

## 8. Read results from the transcript, not `claude logs`

**Decision:** `wait.sh` prints the latest assistant text from `~/.claude/projects/<project>/<session id>.jsonl`. `claude logs` is for glances only.

**Why:** `claude logs` replays the terminal UI's redraw stream. Even after stripping escape codes, words and numbers came out mangled ("↓ 1.3ktkens", "thoughtfor s"), so figures or verdicts read from it can be wrong. Printing only the latest text block stops earlier turns from mixing into a follow-up's answer.

## 9. Wait for follow-ups through the transcript (`--after-message`)

**Decision:** after sending a session a follow-up with SendMessage, wait with `wait.sh --after-message`. It treats the session as finished once three things hold:
- the transcript has a cross-session message from the last 120 seconds;
- there's an assistant entry after that message;
- `claude agents` reports `status` as anything but `busy`.

**Why:** once a session had received a message, `claude agents` kept reporting `state: "working"` with `status: "idle"` for minutes after it replied, so a wait on `state` hung until its timeout. The second review proposed "wait until it's seen working again", but the session replied in under a second, well inside one polling interval. The transcript is the only signal that held up.

**Evidence (2026-10-29):** a session answered a follow-up in about 0.5 seconds. `state` stayed `working` for over 3 minutes. The transcript-based wait returned the new reply. With no recent message, it exits 5 after 120 seconds.

## 10. Launch with the coordinator's permission mode

**Decision:** pass `--permission-mode` matching the calling session.

**Why:** the SendMessage tool documents that a session in a different permission mode holds cross-session messages for its user's approval and may let them expire. The send still reports success, so follow-ups and answers can sit unseen. Not reproduced here; taken from the tool's documentation.

## 11. Output goes in the final message, the session's directory or its own scratch folder

**Decision:** the prompt has to name where output goes: the final message, the session's own directory, or the session's own scratch folder with the paths in the final message. `--add-dir` is only for a directory the user has already trusted, never for the coordinator's scratchpad.

**Why:** background sessions run under the `worktree.bgIsolation` guard. Its default `"worktree"` refuses Edit and Write in a main checkout until the session calls EnterWorktree. An earlier session refused this way in a git checkout passed with `--add-dir` got around it by making its own worktree and pushing from there; the result was fine, but it skipped the guard. Don't route around the guard with shell redirects.

**Changed 2026-12-10 (Claude Code 2.1.339 to 2.1.341):** this entry used to offer a second place, a directory outside any git checkout passed with `--add-dir`, and SKILL.md named the coordinator's scratchpad as the example. That launch is refused:
- **Seen 2026-12-07 on 2.1.339:** `launch.sh … --add-dir <coordinator's scratchpad folder>` failed with "Added folder not trusted: `<dir>`. Leave out its --add-dir or, if you trust it and everything in its repository or below it, start `claude` there once and accept the trust prompt." The same text is in the 2.1.340 and 2.1.341 binaries. `launch.sh` passes the option through unchanged, so the refusal is Claude Code's.
- **The session's own scratch folder:** a background session on 2.1.341 has a temp directory named in its system prompt, wrote there with the file-writing tool without a prompt, and was told the folder is cleaned up when the session is deleted.

**Verified 2026-12-16 (Claude Code 2.1.351),** with Haiku sessions launched from a trusted repo in auto mode:
- **An untrusted added folder is refused, repo or not:** `launch.sh … --add-dir <new empty folder>` and `--add-dir <new folder after git init>` both exited 1 with the "Added folder not trusted" text above.
- **A trusted added folder is accepted:** with `--add-dir <another trusted repo's main checkout>` the session started and wrote a new file there with the file-writing tool. The isolation guard didn't refuse that write. Claude Code's agent-view documentation says the guard refuses "main checkout paths under the current directory", and the earlier session refused in an added checkout (above) had changed its working directory into it first. SKILL.md step 3 now says so.
- **The scratch folder outlives `claude stop`:** the session wrote to `<config dir>/jobs/<id>/tmp/`, the coordinator read the file there, and it was still there after `claude stop`. `claude rm` deleted the folder and kept the transcript. The documentation describes the same folder ("Removed when the session is deleted").

**Also seen 2026-12-16, in real use (Claude Code 2.1.349 and 2.1.351):** of four sessions launched without the coordinator's scratchpad as an added folder, two used an untracked folder inside their own worktree for inputs and results, and two returned their reports in their final messages. A folder in the worktree lasts as long as the worktree, and the prompt has to say to leave it uncommitted.

## 12. Worktrees: one per code-changing session, fetched fresh, cleaned up only when safe

**Decisions and reasons:**
- **One worktree per code-changing session:** two sessions editing one checkout collide.
- **Placement:** outside the repo, or under `.claude/worktrees/` only after `git check-ignore` confirms the path is ignored. A worktree at a non-ignored path inside a checkout shows up as an untracked embedded repo, and `git add -A` would commit it.
- **`git fetch` first:** otherwise the session starts from whatever was last fetched.
- **The session commits before it ends.** The coordinator removes the worktree only when `status --porcelain` is empty and the branch is pushed or merged. Otherwise it leaves the worktree and reports what's in it.
- **No `claude rm` on a pre-existing or shared worktree:** `claude rm` deletes the session's worktree "when safe", and the session list doesn't show which worktree a session owns.

## 13. Untrusted repos: ask the user; don't route around trust

**Decision:** on "Workspace not trusted", stop and ask the user to run `claude` there once and accept trust. Don't launch from a trusted parent with `--add-dir <target>` instead.

**Why:** the parent-directory route skips the user's trust decision. It also loses the point of the skill, since the target's settings, rules and memory don't load, and edits there are usually refused anyway. The second review raised this.

**Added 2026-11-10 (Claude Code 2.1.322):** two launches into new worktrees of repos under a trusted parent directory were refused as untrusted, so a parent's trust doesn't reach a repo inside it. After the user accepted the prompt in each repo, the same launch commands ran with the worktrees and prompt files made before the refusal. A check that reads Claude Code's config for trust before any other work was built and dropped: the refusal already costs only the user's one step, and the check would copy an internal lookup that can change between versions.

**Changed 2026-12-10:** this entry used to allow the parent-directory route for read-only work with the user's OK. It's dropped here and in SKILL.md. `claude --bg` now refuses an untrusted added folder (decision 11), and its message covers a folder's repository, so the route is taken to be closed. It wasn't tried with an untrusted repo then; a new untrusted repo passed with `--add-dir` was refused on 2026-12-16 (decision 11).

## 14. Packaging

**Decisions:**
- **Repo name `claude-background-sessions`, skill name `background-sessions`:** the repo name says it's Claude Code-specific. Inside Claude Code, a "claude" prefix on the skill name would be redundant.
- **Installed with the skills CLI for the `claude-code` agent only:** the skill depends on `claude --bg`, SendMessage and ListAgents, so other harnesses can't use it.
- **The installed copy is separate from the checkout.** Rerun the install after every change.
- **Allow rules name the installed script paths.** Rules match command text literally, so `~` and `$HOME` don't work. Moving the install means updating the rules.

## 15. How it was reviewed and tested (2026-10-29)

- **Live probes:** Haiku sessions at low effort with trivial prompts, in a trusted repo, covering:
  - the working directory and which instruction files loaded (the session's debug log lists them);
  - subshell launches, prompts starting with `-`, `--resume` with `--`, and crashes before startup;
  - `launch.sh` success and failure paths;
  - `wait.sh` in normal mode, `--after-message` with a real follow-up, a missing id (exit 4) and no message (exit 5).
- **Permission test:** headless sessions in default permission mode, where an unmatched command is refused instead of prompting. This is `tests/permission-forms.sh`.
- **Trigger tests:** a fresh headless session given a plain request, "Start a Haiku agent in <repo> to report …":
  - Test 1 (auto mode, original description): used a subagent; see decision 2.
  - Test 2 (auto mode, revised description): loaded the skill, launched from a subshell, waited and checked the answer. It then used a bare `cd` to spot-check, which moved its own working directory; SKILL.md now says to check results with absolute paths or `git -C`.
  - Test 3 (default mode, scripts): loaded the skill and ran `launch.sh` and `wait.sh` with no permission denials. Its only denial was a `mktemp -d` it chose itself for the prompt file; SKILL.md now says to write the prompt with the file-writing tool.
  - Test 4 (default mode, after the second review's changes): loaded the skill, gave the session a unique dated name, and ran `launch.sh` and `wait.sh` with no denials. Its only denials were `printenv TMPDIR` probes while it looked for a place to write the prompt file. SKILL.md now names a fallback location and says not to probe with shell commands.
- **Adversarial reviews:** two Opus reviews, each in a fresh context, at a "personal tooling used regularly by agents" bar.
  - First review: one blocker (decision 5) and six should-fix items (decisions 6 to 12, and the allow-rule question that led to decision 4). All fixed.
  - Second review: no blockers. Its top finding (empty or relative prompt files) was already fixed by `launch.sh`. Its other findings led to decisions 2, 9, 12 and 13 and some smaller wording fixes.

## 16. Wait for a session's own next turn through the transcript (`--next-turn`)

**Decision:** when a session has ended its turn to wait on its own background job (a build, another model's review) and will resume when that job notifies it, wait with `wait.sh --next-turn`, not with an idle subscription or plain `wait.sh`. The script records the transcript's line count when it first sees the session. It treats the session as finished once three things hold:
- an assistant entry was written after that line;
- the latest user or assistant entry is an assistant entry;
- `claude agents` reports `status` as anything but `busy`.

**Why:** an orchestrator using the skill reported (2026-10-30) a session that had ended its turn with "the build is running in the background; I'll pick up when it finishes" and showed `state: "done"`. Subscribing with `notify_when_idle` returned a notice at once, for the turn that had already ended, and a second subscription did the same. Plain `wait.sh` returns at once for a `done` session, and `--after-message` needs a message, which a self-resuming session never gets. What worked, twice, was a hand-written loop that waited for the transcript to grow; `--next-turn` is that loop with the checks `--after-message` already uses. The check is on `status`, not `state`, because `state` can stay `working` while idle once a session has had a message (decision 9).

**Limit:** a turn that ends before the wait starts counts as the old turn, so the wait times out. Start it as soon as the session goes idle.

**Evidence (2026-10-29, Claude Code 2.1.314):**
- `tests/wait-script.sh` runs `wait.sh` against a fake `claude agents` and a fake transcript. It failed on the old script (`unknown option --next-turn`) and passes on the new one.
- A live Haiku session ran `sleep 60` with `run_in_background` and ended its turn. In this run `claude agents` reported `working`/`busy` until the job's notification arrived and the session replied, then `done`/`idle`. So a plain `run_in_background` command didn't reproduce the reported `done`; that report is from the orchestrator, not reproduced here. `--next-turn`, started after the first reply, returned the second reply.

## 17. Plain `wait.sh` settles a `working` session from its transcript

**Decision:** in plain mode, a session whose `state` is `working` also counts as finished when two polls in a row find both of these:
- `claude agents` reports `status` as anything but `busy`;
- the transcript's latest user or assistant entry is an assistant entry with `stop_reason: "end_turn"`.

The wait then exits 0 and prints that reply. The row it prints still says `working`.

**Why:** `state` stayed `working` after a session's first turn, with no message sent to it; decision 9 had seen this only after a message. Plain `wait.sh` waited on `state` alone, so it ran to its 3600-second timeout while the reply sat in the transcript. Each condition has a reason:
- **`status`:** the check decisions 9 and 16 already use.
- **`stop_reason: "end_turn"`:** an assistant entry written mid-turn carries `tool_use`, so a session that reads idle between tool calls keeps the wait going. A turn that ends any other way leaves the wait as it was before: it runs to its timeout, and the idle notice (decision 7) is the signal.
- **Two polls:** a guard for a resumed session listed before its new turn starts, when the earlier turn's reply is still the latest entry.

**Evidence (2026-12-07, Claude Code 2.1.339):**
- A session's first turn ended about 8 minutes after launch. `wait.sh --timeout 3600`, started at launch, timed out and printed the row `state: "working"`, `status: "idle"`. In that session's transcript every mid-turn assistant entry had `stop_reason: "tool_use"` and the last two had `end_turn`.
- `tests/wait-script.sh` replays this with a fake `claude agents` and transcript. The case timed out on the old script and passes on the new one. It hasn't been run against a live session.

**`--after-message` and a message read mid-turn (2026-12-08, Claude Code 2.1.339 and 2.1.340):** `wait.sh --after-message` exited 5 for a session that was inside a long tool call when the message was sent, though the message was delivered. A message read mid-turn is recorded in the transcript as a `queued_command` attachment (with `queue-operation` entries), not as a `user` entry, and the script counts only `user` entries. The script is unchanged; troubleshooting says to wait with `--next-turn`.

## 18. Stop a session once its result has been read and checked

**Decision:** after step 5's check, the coordinator runs `claude stop <id>`, unless it's about to send a follow-up or the session is waiting on a background job of its own. Before it stops a `blocked` session, it passes what the session needs to the user or into the record it keeps for them. SKILL.md step 6 says so, and step 4 says a `blocked` row can be a session that ended its turn with a report.

**Why:** `blocked` means the session needs something from the user, and Claude Code keeps listing a `blocked` session after its process has exited. A coordinator that reads the report and moves on leaves that row, and the ask in it, to go stale, and the row can keep appearing wherever that list is read for sessions needing the user. Stopping costs nothing the skill relies on, but it takes the row out of the default `claude agents --json` list, so the ask has to be passed on first.

**What the documentation says** ([agent view](https://code.claude.com/docs/en/agent-view), read 2026-12-16): `blocked` "always means the session needs something from you before it can continue", while a session that finished its turn and waits for the next instruction reads `done`. `claude agents --json` lists "background sessions that are still working or blocked even when their process has exited". The files under `<config dir>/jobs/<id>/` "are not a stable interface", so the skill reads what a session needs from its reply, not from `state.json`.

**Evidence (2026-12-16, Claude Code 2.1.351):**
- **Stale rows:** `claude agents --json` listed ten background sessions as `blocked`, the oldest six weeks old, none with a `status` field. In seven of their transcripts the last user or assistant entry was an assistant entry whose `stop_reason` was `end_turn`, so no question tool or permission prompt was open; each of those replies was a final report that left the user a decision or an action. In two the last such entry was a local command's output, and one transcript wasn't found. All ten had a recorded need in their job state. At least one ask was out of date: its pull request had merged that morning.
- **Exit 3 on a finished report:** an eleventh session, stopped earlier that day, had made `wait.sh` exit 3 with a `blocked` row after a final report that asked for the user's go on a next step.
- **What `wait.sh` prints on `blocked`:** run against two of the ten, it exited 3 with only the row for the session whose transcript wasn't found, and printed the same six-day-old reply with and without `--after-message` for another.
- **What stop does:** a `done` session that was stopped left the default `claude agents --json` list and showed `done` with no `status` under `--all`; a `blocked` one showed `stopped`.
- **Stop then resume:** a session wrote a file to its scratch folder and was stopped. `launch.sh <dir> <prompt-file> --resume <full session id>` woke it under the same id with its saved name, model and permission mode, and it read the file back.

## Not verified

These rest on observation elsewhere or on documentation, not on a test in this repo:

- The idle notice missing a session blocked on a question: observed once, 2026-10-16.
- SendMessage holding messages across permission modes (decision 10).
- That SendMessage can answer a question a session is blocked on.
- `claude rm` deleting a pre-existing worktree, and the lock-then-remove workaround.
- Trust being keyed on the git common dir for bare-repo layouts.
- The "permission-root relocation" prompt when a session calls EnterWorktree outside `.claude/worktrees/`.
- The idle subscription expiring after 12 hours.
- A session idle on its own background job showing `done`, and the idle notice firing at once for it (decision 16): reported by an orchestrator, 2026-10-30. A plain `run_in_background` command kept the session `busy` instead on 2.1.314.
- A resumed session being listed as `working` and not `busy` before its new turn reaches the transcript, the case decision 17's two-poll rule guards against.
- What makes a session end a turn as `blocked` and not `done` (decision 18): taken from the documentation and from ten sessions' recorded needs. No live test here produces either state on purpose; the offline suite only feeds both states to `wait.sh`.
- `claude stop` on a session whose process has already exited: it worked on one `blocked` session; `claude rm --help` says `rm`, unlike `stop`, works on already-exited sessions.
- The isolation guard refusing a write once a session makes an added checkout its working directory (decision 11): read from the documentation and one earlier refusal, not from a test.
