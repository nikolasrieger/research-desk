# Research Desk

A native macOS workspace for research repositories, papers, and coding agents.

Research often means jumping between servers, terminals, papers, and notes. Research Desk brings them into one place so you can stay with the problem.

- Browse local and SSH projects; preview files, GIFs, videos, and PDFs.
- Run Codex, Claude Code, Gemini CLI, and shell sessions per project.
- Collect arXiv papers, keep notes, view artifacts, and download files locally.

Requires **macOS 14+** and the Swift toolchain. Install agent CLIs separately; SSH uses your existing configuration.

```sh
swift run --disable-sandbox
```

Add a local folder or SSH workspace to begin.

For an SSH host that asks for a password or MFA, choose **SSH login…** when adding the workspace, or **SSH login** in an existing remote workspace. Read the SSH request, enter your password or verification code in the masked field, and press Return or **Send**. Use the eye button to reveal it while typing. Each response goes directly to that SSH authentication request and is cleared without being saved. Research Desk reuses the authenticated SSH connection for remote operations. If the connection expires, log in again. The host must already be trusted in your SSH known-hosts file; connect once with your normal terminal to verify a new host key.

[Usage and packaging](docs/usage.md) · [Vendored SwiftTerm license](Vendor/SwiftTerm/LICENSE)
