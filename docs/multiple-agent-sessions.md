# Multiple agent sessions in one project

Research Desk already lets conversations run independently while another conversation is open. The next interaction work should make that visible and easy to navigate.

## Recommended first step: a session strip and a session drawer

Keep project navigation on the left. Inside Agent console, show a compact strip of pinned sessions and a “Sessions” button with running, waiting, and unread counts. Opening the drawer leaves the current conversation and draft in place. Each row shows the task name, provider, machine, folder, and current activity. Selecting a row opens it; creating a session never stops another one.

Use a new-session sheet with provider and MacBook/SSH execution destination. For an SSH project, both destinations refer to the same server folder; a MacBook session runs its provider locally and uses SSH for project operations. The first message can supply the task title, with an explicit rename action later. Remember the configured SSH folder per project; do not require a local clone. Machine badges stay visible in the conversation header and session list so “review locally” and “run on server” are distinguishable.

## Useful follow-on interactions

- **Two-session split:** choose “Compare beside current session” from a row. Each pane keeps its own composer, message queue, scroll position, and machine badge. This supports a researcher and reviewer, or local development beside a server run.
- **A project activity inbox:** show only sessions needing attention: a question, approval, failed run, or unread final answer. Clicking an item opens that session at the relevant message. Running sessions remain visible without stealing focus.
- **Explicit handoff:** “Send selected response to another session” opens a destination chooser and a reviewable draft. Include source session, machine, and file references. Never silently send cross-session instructions.
- **Task-oriented session cards:** optionally group sessions as Research, Build, Review, or custom tasks. A project board can show queued, running, needs input, and done. Treat these as organization, not automatic agent orchestration.
- **Isolated working folders:** when multiple sessions edit code, offer a separate Git worktree as an explicit creation choice. Show sessions sharing a folder before starting another editing session. Do not copy or merge files automatically.

## Message behavior

A submitted message during a running turn enters that session’s queue with its attached references. Show the pending messages immediately and allow removal. Advance in order after a successful turn. Pause after interruption, a provider error, or an empty response; let the user run the next queued message explicitly. Preserve a separately typed draft when advancing.

The separate “Steer current turn” action uses [Codex’s live steering protocol](https://learn.chatgpt.com/docs/app-server). For Claude, it requests an interrupt and waits for the interrupted result before resuming with the update. Gemini follows [ACP cancellation](https://agentclientprotocol.com/protocol/v1/prompt-turn#cancellation) and then resumes. If steering is rejected, preserve the message in the queue. An unacknowledged request pauses the queue so the user can check whether it already took effect before resending.

## Scope of this change

Implemented: per-session destination selection, MacBook conversations against an SSH project without a local clone, destination labels, host-aware saved-session restoration, visible message queueing, and an explicit steering button. The session strip, drawer, split view, inbox, handoff, board, and Git worktree creation are interaction proposals, not implemented features. File synchronization and automatic coordination are outside this change.
