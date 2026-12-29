# Research Desk usage

An early native macOS workspace for local and SSH research repositories.

## Run

```sh
swift run --disable-sandbox
```

Or open `/Applications/Research Desk.app` in Finder. The app requires macOS 14 or newer.

Add local Git directories with **Local**, or choose a named connection from `~/.ssh/config` with **SSH**. `Include` files are read as well. After selecting a host, **Browse…** lists remote folders and files and lets you choose a project folder. The browser uses Python 3 on the remote machine. Remote status uses your existing SSH configuration, requires a known host, and never prompts for credentials in the app. It executes read-only Git commands.


**Agent console** runs Codex or Claude in an embedded terminal. Sessions remain live when you switch project views, and each project can have one active session. The CLI must be installed on the machine where it runs. Local Codex discovery includes the VS Code extension binary; that bundled version starts with `--no-daemon`. Install the `claude` CLI separately before starting a local Claude session. Agent permission prompts appear inside the terminal and remain under your control.

The **Resume** menu lists recent Codex and Claude sessions from the machine and user account behind the selected project. Sessions for the current project appear first; other workspaces on that machine appear below. This includes sessions reached through another SSH alias when both aliases log into the same account. Research Desk reads the CLIs' saved session metadata and caches IDs, dates, workspace paths, and agent-generated names per project, not conversation contents. Names come from Codex thread state or Claude `ai-title` records; unnamed sessions show their date and ID. **Refresh sessions** picks up conversations started elsewhere. The saved-session list has a star for favorites, an agent filter, and a Favorites toggle. Selecting a session launches `codex resume <id>` or `claude --resume <id>` in the embedded console. **Stop session** ends the terminal and returns to the session picker. If the agent exits or its SSH connection drops, **Reload session** reconnects in the same working directory and resumes the saved conversation. Claude uses its session ID; Codex uses the selected session ID, or the latest workspace session when started without one. Reload is available inside the open console even while it still shows Running; it closes the stale connection before resuming.

The **Files** tab browses a project's folders and previews UTF-8 code/text and common image formats. Animated GIFs play in the viewer; MP4, M4V, and MOV videos have native playback controls (subject to macOS codec support), both in the file browser and when opened from agent or note links. Local and SSH videos use the same viewer with play/pause, seeking, volume, and full-screen controls. Use **Expand preview** in a file preview's toolbar to open a large popup over Research Desk, leaving a small margin around the desk window. Both file-browser previews and previews opened from links use this popup for videos, images, PDFs, Markdown, HTML, and text. Close it with **×** or **Escape** to return to the original preview. Movies are fetched into a temporary local file, limited to 500 MB per preview, and removed when their preview is released. GIFs retain the 15 MB image preview limit.

Use **Download** in the preview header, **Download file** below the file list, or right-click a file and choose **Download to Downloads**. Both local and SSH files are saved in your Downloads folder, with numbered filenames when a name already exists. Downloads are independent of preview size limits; **Show in Finder** reveals the saved file. Remote transfers use existing SSH configuration without interactive authentication and time out after five minutes.

Markdown files have **Preview** and **Source** modes. Preview renders headings, paragraphs, lists, quotes, links, inline emphasis, and fenced code. Text and image preview reads are limited to 15 MB per file. **Terminal** opens an interactive shell in the selected local or SSH project directory. **Notes** saves editable text per project on this Mac. Use the pencil/eye toggle in the right-aligned icon toolbar to switch between editing and preview. Rename a project with the pencil beside its name or the sidebar context menu; this changes its display name, not its directory. The workspace list is stored in `~/Library/Application Support/ResearchDesk/workspaces.json`; existing lists from the packaged app and `swift run` are merged on first launch. Notes, favorites, and the selected workspace use a fixed macOS preferences domain. The app shows a compact Git status summary. Live terminal processes end when the app quits; saved CLI conversations can be resumed from the menu. Shared SSH connections expire after two idle minutes and are closed when Research Desk quits.

The embedded terminal uses [SwiftTerm](Vendor/SwiftTerm/README.md), vendored under its [MIT license](Vendor/SwiftTerm/LICENSE).

**Dictate** in an agent console records your microphone; **Stop dictation** transcribes and pastes the text at the agent's current input cursor without submitting it. Press Enter yourself when ready. This uses Apple's free on-device SpeechTranscriber on macOS 26 or newer with supported hardware and system language. The first use may download a system-managed language model; audio transcription stays on this Mac. Use the packaged app so macOS can display its microphone permission prompt. Cancel, switching consoles, or ending a session discards pending dictation. Temporary audio is deleted after completion or cancellation. No clipboard contents are changed.

Terminal output is processed in small batches with a roughly 2 ms scheduling budget, preserving byte order and PTY backpressure. Detached console views continue processing output but defer presentation until shown again.

Session history is shown from the local cache immediately and checked again when it is more than five minutes old. **Refresh sessions** always requests a fresh scan. Failed scans retain the cache and automatic retries are limited to once per 30 seconds. File-browser directories, previews, filters, Markdown mode, and each project's selected tab stay in memory while switching workspaces. Each project owns an independent agent process; switching tabs or workspaces does not stop it. Explicitly stopping a session, removing its workspace, or quitting the app ends it.

For an optimized packaged build:

```sh
tools/build_app.sh
```

Claude consoles support mouse-wheel and trackpad scrolling, with up/down page controls in the console header. Normal terminal output retains up to 20,000 lines. Interactive applications that enable mouse reporting receive wheel events; full-screen applications without mouse reporting receive page keys. Shift-scroll accesses terminal scrollback instead of sending wheel events when mouse reporting is active.

Select console text and press **⌘C** to copy it. When an agent captures mouse input, hold **Shift** while dragging to select terminal text. **Control-C** still interrupts the running program; **⌘C** with no selection leaves the console untouched.

The sidebar button beside Research Desk, or at the start of the tab row when collapsed (Control-Command-S) hides or shows the workspace list and remembers your preference. Drag the sidebar divider to adjust its width. The chosen width stays fixed while switching views or resizing the window, and is remembered when hiding the sidebar or reopening the app. Add local or SSH workspaces from the + menu beside Workspaces. The native toolbar stays hidden in fullscreen.


**Papers** collects arXiv papers separately for each workspace. Add an abstract/PDF URL or paper ID to fetch the title, authors, abstract, and citation metadata. Search the collection, open the tag icon to assign comma-separated tags or presets such as **baseline** and **related work**, copy BibTeX, or open arXiv. Swipe a paper card left to reveal its red minus action; click it or continue swiping to remove the paper from this workspace. Collections persist in `~/Library/Application Support/ResearchDesk/papers.json`. Metadata requests are spaced at least three seconds apart; PDF previews are limited to 50 MB.

In **Notes → Preview**, click an image to open the detail viewer. Use +/− or pinch to zoom, scroll to explore the enlarged image, and choose **Fit** or **100%** to reset the view. The viewer loads the original image for detail and supports animated GIFs. Press Escape or **Close** to return to notes.

**Artifacts** displays hosted Claude HTML artifacts in an embedded browser. **Latest in chat** checks up to the last 8 MB of the current Claude session's transcript, locally or via SSH, for an artifact link. New Claude sessions receive an explicit UUID so lookup stays tied to that chat. This is best-effort link discovery, not a cloud artifact listing: if no link is recorded, use `/artifacts` in Claude Code and paste its URL. Private artifacts may require Claude sign-in inside the viewer. An external-browser fallback is available. Viewing does not publish an artifact or change its access permissions.

### Message-based agent console

Run `tools/build_app.sh` to build and update the single production app at `/Applications/Research Desk.app`, then reopen it. The script removes obsolete packaged copies from `dist` while retaining workspace data and preferences.

The project **Agent console** uses the message-based view in both release and debug builds. The other views retain their existing UI. This console currently supports Claude Code, locally or over SSH, using the existing CLI installation and login on that machine. Send instructions, browse final Markdown responses, inspect live tool activity, and approve or decline requested tool actions. **Resume** loads recent saved final responses (up to the last 8 MB / 40 responses); new responses stay in memory for this debug run and also in Claude's own saved session. Intermediate messages are excluded from the response viewer.

**Changes** shows current staged and working-tree edits against HEAD, including pre-existing edits, and untracked files. It is not a per-turn attribution view. Click diff lines or shift-click a range, then **Attach selected lines** to add context to the next instruction. Previews are limited to 80 files and truncate large diffs. Refresh changes manually or after a request completes.

Brief starts Claude Code with `--permission-mode auto`. Any approvals Claude still requests appear in Progress; the debug app adds no permission bypass. Agent errors appear as compact lower-right messages. Click a message for full details, or dismiss it with ×. Progress shows a compact current-status card above a newest-first Activity timeline. The timeline shows five recent actions by default, with simple, non-expanding task summaries. Selecting a changed file scrolls to its boxed code preview. Project files and Claude sessions are real and shared with your normal CLI—only the app's UI/preferences are isolated. Avoid opening the same Claude session concurrently in two clients. Use **Stop** to terminate an active request; after a connection failure the unsent instruction/context is restored for retry.

The debug Agent console opens to a **Conversations** overview of saved Claude chats and chats opened during this run. Use **Conversations** inside a chat to go back without stopping it. Each chat retains its own draft and request state. **Continue interrupted conversation** resumes the same session and asks Claude to finish its unfinished request; a normal **Continue conversation** action is also available after loading a saved chat. Interrupted transcript entries are not displayed as final responses.

The debug conversation overview scans all Claude transcripts for the selected machine/account, honoring `CLAUDE_CONFIG_DIR`, without the legacy history menu’s 40-session cap. Search by title, folder, or session ID; **This workspace only** is off by default. Other-folder conversations resume in their recorded original directory, shown in the chat header. To see another machine’s history, select one of its SSH workspaces. Codex conversations are not included in the Claude-only debug message view.

**Dictate** is also available under the debug message composer. Stop dictation to append locally transcribed speech to the current draft; it never sends the instruction. Existing draft text is preserved. Cancel or leave the conversation to discard the recording. The debug app requests its own microphone permission.

The debug message console reopens the last selected conversation per workspace. Its compact input grows with text; Dictate is beside Send on the right. Drag the response/progress divider to resize the panes. The chat header contains Back, its title, and Continue (disabled after a completed turn). Reload beside the final-response controls closes a stale connection and reloads the same saved conversation without sending an instruction. Stop remains in Progress. Markdown pipe tables render as grids; terminal box-drawing tables and code blocks keep their monospace layout. These blocks have horizontal and vertical scrollbars when needed, with tall blocks capped at 400 points so every row and column remains accessible.

Final-response detection groups Claude assistant fragments by message ID and content-block index. Saved transcript replies require an explicit `end_turn`/`stop_sequence` marker or a successful `result` event. Commentary attached to tool-use messages, thinking, metadata, queued placeholders, subagent responses, and blank text are excluded. Live replies use successful `result` text, falling back to the grouped final assistant text when the result text is empty; if neither contains text, the console reports that explicitly instead of adding an empty response.

The debug message console keeps one Claude Code stream and SSH connection open per conversation across follow-ups. A final result leaves the connection idle and ready for the next instruction. Back and workspace switches do not close it. Stop, Reload, quitting the app, or a disconnected transport close it; the next instruction reconnects with the same saved session ID.

In the debug workspace sidebar, a green dot indicates an active request. A blue dot indicates a new final response waiting to be reviewed. Running work takes priority when a workspace has multiple chats. The blue indicator clears only after the latest response is visible in the active app; viewing an older response or only opening the conversation overview does not clear it.

The debug composer has a **Model** menu (shown as Default, Sonnet, Opus, Haiku, or the selected model name). Default leaves model selection to Claude Code. Before connecting, aliases are offered; the available model list is refreshed from Claude’s initialization response when provided. **Custom model…** accepts a full model ID for your configured provider. Choose between requests: an active connection uses the `set_model` control request and waits for confirmation; it does not reconnect. A rejected change leaves the prior selection in place and shows an error. Availability is determined by the CLI/account/provider.

In **Files**, drag the divider to resize the folder list. Hover a file, folder, or preview title to see its full path (including the SSH host for remote files). A gray dot marks uncommitted staged, working-tree, or untracked changes; folders are marked when they contain changed files. Git markers refresh when loading a folder, reopening the Files tab, or using Refresh.

### Codex in Agent console

In **Agent console → Conversations**, choose **Codex** beside **New conversation**.
The same response, progress, approval, file-context, and file-preview panels are
available for Codex and Claude Code. Existing Codex conversations on the selected
machine appear in the saved conversation list and can be resumed.

Install and sign in to the Codex CLI on the machine where the project lives. For
an SSH workspace, Research Desk starts `codex app-server` on that server; it does
not copy the Mac's credentials to the server. Follow-up messages reuse the running
app-server process. Available models are fetched from that process after connecting;
Default and a custom model ID can be selected before the first message. The CLI's
sandbox and approval configuration is preserved, with supported approval prompts
shown in Progress. Reload reconnects to the saved thread on the next instruction.

**Settings → Usage** shows local account usage as progress bars. Codex is queried through its local app server and Antigravity through `agy usage`. For Claude, refresh asks the local Claude Code CLI to run `/usage` and reads its cache. The pane shows the cache timestamp and, if the automatic refresh does not succeed, you can run `/usage` in Claude Code yourself. These accounts can differ from accounts on SSH hosts. The usage pane does not read credentials directly. The separate Overnight Sessions worker remains Claude-specific and has its own quota checks.

The context meter in the message console has a **Compact** button for Claude and Codex. It summarizes older context in the same conversation using the agent's native compaction command. Your draft, attachments, and displayed replies remain available. Compaction is disabled during requests, history loading, model changes, and interrupted turns. After a confirmed compaction, the old token count is cleared; **Compacted · awaiting usage** appears until the agent reports updated active-context usage. This is separate from cumulative billing usage. Stop can close a compaction request's connection; an unavailable compaction command is reported as an error.

### Research ideas

Select **Research ideas** at the top of the sidebar to open an automatically saved checklist in the main window. Type an idea and press Enter to add it. Check items off, edit their titles, or use the note button to expand their notes. Completed ideas appear after incomplete ideas, preserving their original order within each group. **Hide completed** / **Show completed** toggles their visibility and remembers your preference. Swipe left on an idea to reveal **Delete**, or swipe fully to delete it. Deleting an idea keeps any linked project and its files.

Choose **Create project…** on an item to pick This Mac or a configured SSH host, an existing parent folder, and a new folder name. The app creates an empty folder, adds it to Workspaces, and copies the item's notes into project Notes. Existing folders are refused. The checklist retains a link to the created project.

### Jobs

Open **Agent console → Jobs**, beside **Progress**, to track the current project’s jobs on its local or SSH host. Jobs are shared across conversations in that project; other projects’ jobs are excluded before process or scheduler checks. **Add job** can launch a shell command now or at a chosen time, adopt an existing PID on the workspace host, or register an existing Slurm job ID (including an individual array task). Launching runs `/bin/sh -c` in the chosen workspace; cluster compute work should be submitted through the cluster scheduler, then registered by ID. Python 3 is required on each host; Slurm tracking also requires `squeue` and `sacct` on that host's noninteractive SSH PATH.

Job metadata lives on its execution/scheduler host in `~/.local/state/researchdesk/jobs/<id>.json`. It is independent of the app. Shell launches use a small detached per-job wrapper to wait for a scheduled start, capture combined output, and record start/end times and the actual exit code. Closing Research Desk does not stop launched jobs. The wrapper sleeps until the scheduled time and waits for the command; it does no periodic monitoring. A machine reboot interrupts it; missing processes without a saved outcome become **unknown** when checked. Registering a job does not itself launch or schedule it.

The Jobs tab refreshes every ten seconds only while selected. It reads the latest 1,000 registry records per host, batches active PID checks and Slurm queries, and skips terminal jobs' process/scheduler checks. At most four hosts refresh concurrently; unavailable hosts back off up to five minutes. Refresh overrides backoff. Previously checked states are cached locally and marked as cached when a host cannot be reached. Elapsed time ticks locally without contacting the host. A request already in flight can finish after leaving Jobs, but no new polling starts and its result is discarded.

Select a job to load its log: the latest 64 KB initially, then incremental additions while selected. Only the selected job's logs are transferred; terminal-job logs are read once. Output that grows by more than 64 KB between polls is tailed again to keep transfers bounded. Completion notifications while Jobs is closed are not enabled.

The message-based Claude and Codex consoles include the shared JSON registration instructions once per opened conversation model, on its first regular instruction. Compaction and slash commands are left intact. **Job options → Copy agent instructions** copies the same protocol for external CLI conversations. Agents still need to register jobs: arbitrary unregistered commands are not discovered automatically. No separate `desk-job` CLI is installed and status refreshes never call an LLM. A bare PID's disappearance is **unknown**, not success; use an exit-status file for reliable shell outcomes. Slurm jobs absent from both queue and accounting remain **unknown**. Progress percentages and ETAs require workload-specific metrics and are not inferred.

### Copy files and images

Use the copy icon in a file preview, beneath a Notes image, or in its enlarged viewer to copy the actual file to the macOS clipboard. Images also include image data for pasting directly into apps that accept pictures; this uses the original image rather than its scaled preview. Remote files are downloaded before copying. Very large images are copied as files to avoid expanding an oversized bitmap in memory. A checkmark confirms success; copy failures show an error without replacing the clipboard with a path string.

Clipboard file copies are kept in the workspace storage folder’s `Clipboard` directory so they remain pasteable after the preview or app closes. These copies can be removed manually when no longer needed.

Right-click a job and choose **Hide from view** to remove its row without stopping the job or deleting its registry record. Hidden jobs stay hidden after refresh and app restarts. Use **Job options → Restore hidden jobs** to bring them back.

Jobs submitted more than 72 hours ago are automatically hidden from the Jobs tab, including running jobs. This only filters the view; it does not cancel jobs or remove their records. Restoring manually hidden jobs does not override this age filter.

Code blocks in rendered agent responses have a copy icon in the upper-right corner. It copies only the block’s code as plain text, preserving indentation, without Markdown fences or surrounding response text. A checkmark confirms the copy.

### Statistics

Choose **Statistics** in the sidebar for a yearly contribution calendar. Select a metric to color it by **Jobs submitted**, **Compute time**, or **Time spent**. Filter by project, browse years, and click a day for its totals. Jobs are counted on their submission day (the scheduler's original submission date when available). Compute time is elapsed job hours, without multiplying by GPU or CPU count; GPU/CPU attribution uses Slurm allocation metadata or an explicit `usesGPU` field on a registered job. Missing attribution is shown as **Unclassified**, rather than assumed CPU usage. Concurrent job durations are summed.

Time spent records how long a project is selected in the sidebar while Research Desk is running, including when the app is unfocused or minimized. Switching to Statistics, or Research ideas stops that project's timer. Closing the window/app and system sleep are excluded. Tracking begins with this version; earlier selection time cannot be reconstructed. Time is split across local calendar days, including daylight-saving transitions. A lightweight checkpoint runs about once a minute, with selection changes and normal termination also saved; an abrupt crash can lose the latest uncheckpointed minute. Persistence runs on a utility queue.

Statistics do not start an LLM or a background SSH poller. The view reads cached aggregates immediately, refreshes registered jobs once when opened (at most four hosts concurrently), and offers a manual refresh. Project filters and calendar changes use local data. Existing Jobs-tab observations feed the same persistent ledger; manually or automatically hidden jobs remain in statistical history. Each host refresh initially imports the latest 1,000 registered records, then observed records are retained locally in `statistics.json` alongside workspace storage. This is registered-job coverage, not a discovery scan of every process or cluster job.

Job hours are bounded by the last verified observation or a recorded completion. Unreachable/missing processes are not assumed to keep running. Completed multi-day runs are divided across local days; Slurm elapsed time that excludes pauses is distributed proportionally across its start/end interval, since exact pause intervals are not recorded. These durations do not measure GPU utilization.

Codex chat model menus load from the selected workspace’s Codex CLI when you open the chat, including SSH workspaces. Use **Refresh models** in the model menu to retry discovery; failures appear there while Default, custom model entry, and any previously loaded choices remain available. Loading models does not start or resume a conversation.

Codex chats always request automatic approval review (`approvals_reviewer = "auto_review"`, `approval_policy = "on-request"`) with the workspace-write sandbox, for both new and resumed conversations on local and SSH workspaces. Managed policy still applies; any requests routed back to the user remain visible in Progress. These settings apply only to Research Desk’s Codex processes.

### Gemini CLI

Choose **Gemini CLI** beside **New conversation** in the message console, or use the **Gemini** terminal launcher. Local and SSH workspaces use Antigravity's `agy` executable on their respective machine. Sign in to Antigravity on that machine before starting a chat. Research Desk uses its existing credentials; it does not collect an API key or sign you in.

Gemini chats use Antigravity ACP (`agy acp`) and keep the same process/session between messages. The model menu loads the choices returned when the chat connects; Default uses the CLI's configured model. Tool requests appear in Progress with **Allow once** and **Decline**. Stop closes the connection, and the next instruction resumes the same session. Existing sessions created with Google's Gemini CLI may not be resumable by Antigravity.

Research Desk saves its Gemini chat transcripts on this Mac in `~/Library/Application Support/ResearchDesk/GeminiConversations`, separating hosts and working directories. These chats appear in saved conversations and terminal session menus after refresh. Gemini's underlying session files remain on the workspace machine, so that machine must retain its Gemini session for resuming. Sessions created outside Research Desk are not imported into this list. Gemini context compaction is not exposed in the chat console; use a fresh chat or the interactive terminal when needed.

After a turn finishes, the model menu’s **Switch Provider** submenu offers the other agents. Switching retains the displayed responses, draft, and selected attachments, and starts a new CLI session for the chosen provider. The next instruction includes the full previous user messages and final responses, labelled by provider; hidden reasoning and tool logs are not transferred. Responses show their provider beside the response navigation. The combined transcript is saved locally alongside Gemini chat transcripts, and can be reopened using its new provider’s session. Very large histories that exceed the transfer limit require a new chat with a summary. Switching is disabled while a turn or history load is in progress or an interrupted turn remains unresolved.

The sidebar pet can be shown or hidden from **Settings → Show desk pet**. The pet wanders while an agent is working; click it for a small animated surprise. Pet definitions live in `DeskPet.swift`; add an image to `Sources/ResearchDesk/Resources/Pets` and a definition to use another character.

Choose the **TeX Editor** tab beside **Notes** inside a project, or use **File → TeX Editor** (Shift-Command-T) for the selected project. Each project keeps its own open file, edits, preview, and comments while you switch tabs or projects. The last open file is restored when the app is reopened. The folder button opens a UTF-8 `.tex` document from **This MacBook** or any SSH connection configured for the project. The SSH picker starts in that connection's project folder.

**Save** (Command-S) writes source edits to the original location, including back to SSH. If the file changed on disk or on the server since it was opened, saving stops and preserves your draft for review. **Compile** builds the current editor draft on your MacBook, without saving it to the original file. The editor downloads project-local TeX inputs, bibliography, styles, figures, fonts, and tabular data into a temporary local folder, preserving their relative paths. Remote code and LaTeX commands are never executed on the server. Programming environments, Git metadata, and unrelated binary datasets are excluded; TeX inputs are limited to 200 MB and 10,000 files. Files referenced outside the selected project root must be moved into the project or opened through a connection with the appropriate root. The current `.tex` document is edited in the editor; changes to other included documents are fetched again on the next build.

Compilation requires a local MacTeX or BasicTeX installation providing `latexmk` or `pdflatex`. Research Desk checks `/Library/TeX/texbin`, Homebrew locations, and PATH. It prefers `latexmk` for bibliography and reference processing, and otherwise runs `pdflatex` twice. Build files are temporary, shell escape is disabled, and each compiler pass has a two-minute limit. Save source edits before quitting the app.

The PDF button shows or hides the compiled preview beside the source. The comments button opens the Notes-style comment panel in the same space. Select source text and right-click **Add Comment**; click a comment's quote to jump to its highlighted passage, and resolve, reopen, or delete comments from their cards. Comments save automatically on this Mac, separately for each file and SSH host, without adding anything to the `.tex` file or compiled PDF. Anchors follow source edits and retain quoted context if a passage is edited or removed. Moving or renaming a file gives it a new comment collection.

The build output stays visible below the editor and updates while local compilation runs. Errors show a useful summary followed by the full LaTeX transcript. Documents using `tree-dvips`, PSTricks, or PSfrag automatically use local `latex → dvips → Ghostscript` conversion; this requires Ghostscript in addition to BasicTeX. The **…** menu contains **Export PDF…** and **Find and replace…**.

Use the magnifying glass or **Command-F** to search the TeX source. **Option-Command-F** opens replacement controls. Search supports case-insensitive matches, next/previous navigation, **Replace**, and **Replace all**, using the same native editor behavior as Notes. Replacements mark the document as edited and update comment anchors; save to write them to the original local or SSH file.

**Side questions:** In an agent chat, select **BTW** beside the message composer to ask a question in a popup. It uses the conversation history, including older saved exchanges and the active turn. The answer has a copy button and reports fresh input, cached input, and cache-write tokens. An unchanged conversation is supplied as a stable cached prefix, separate from the question. Changing the context or expiration of the provider cache can require another cache write; this cache is separate from the main chat’s model cache. Side questions use Claude Haiku, like the notes chat, and require local Claude Code sign-in. Close the popup to cancel an unfinished answer.

### Paper screen

The **Paper-style** toggle below **Desk pet** in sidebar **Settings** (Control-Command-P) applies a monochrome display treatment to the whole Research Desk window, including embedded browser pages, terminals, figures, PDFs, and expanded preview popups. The same treatment applies automatically to app-owned sheets, popovers, nested settings popups, and expanded previews, including popups that are already open when you change the controls. Terminal text uses dark ink on paper, including ANSI and true-color text, while preserving reverse-video selections. Toggle Paper off for normal colors; it does not reload pages or restart sessions.

Click the **Paper-style** name to open its controls: a continuous **Color** slider from white through warm tones to red, plus **Brightness**, **Matte**, and **Texture**. There is no separate preset picker or top Paper bar. White is neutral grayscale; progressively warmer tones lower the blue channel, and Red sets both blue and green to zero in the treated content, including dark ink. Brightness dims Research Desk's rendered picture without changing the display backlight. Matte adjusts the brightest paper value separately. Texture combines fine grain, softly uneven paper formation, and cotton-like fibers in a cached, seamless pattern across the whole window. The texture stays still rather than shimmering as you scroll. It is a visual treatment; it does not physically change the screen's reflectivity. The on/off state, color, brightness, matte level, texture, schedule, and clock times are saved automatically in the app's preferences. They are shared across its windows and restored after quitting and reopening. Research Desk Debug keeps its own preferences separately from the release app.

While Paper is enabled, **Schedule** switches gradually to Paper at 07:00, Amber at 18:00, and Red at 22:00 by default. Change all three local clock times in Paper settings. Each transition takes 30 minutes. The schedule follows the current time zone and daylight saving time, and catches up after sleep. Times can cross midnight to support night shifts, but must be different. Moving the color slider returns to manual color. The schedule changes color only; your brightness and white ceiling stay under manual control.

These are app-scoped display comfort settings, not medical treatment or a guarantee of better sleep or relief from eye strain. Research Desk does not change Night Shift, physical backlight brightness, PWM behavior, or GPU/panel temporal dithering. It therefore does not inherit Phos's hardware flicker controls. The [American Academy of Ophthalmology](https://www.aao.org/eye-health/tips-prevention/digital-devices-your-eyes) distinguishes evening light exposure from digital eye discomfort and recommends breaks and reduced evening screen use. [Phos's own flicker guide](https://phosapp.co/flicker-free-mac/) describes the separate hardware controls and their display-dependent limits.
