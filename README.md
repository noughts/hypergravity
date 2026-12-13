# Hypergravity

**A native macOS Agent Coding app—because talking to a coding agent shouldn't require booting ten Chromium processes.**

Hypergravity is a fast, ultra-thin, 100% SwiftUI client built specifically for Antigravity CLI (`agy`) and the Agent Client Protocol (ACP). It brings near-zero GUI overhead and zero opinionated bloat—no author dogma, no hidden prompt gymnastics—just pure **Gemini 4 Neon** in an app that actually respects your Mac's memory, battery, and native conventions.

No Electron. No bundled browser engine. Just Swift, SwiftUI, and a single external dependency (`SwiftTerm`).

---

## Your RAM Is for Compilers, Not Idle Renderers

Turns out, you don't need half a gigabyte of app bundle and a small fleet of helper processes just to render Markdown, diffs, and a sidebar.

### Real-World Benchmark (Fresh Launch, Idle)

Measured on the same Apple Silicon Mac, comparing `Hypergravity.app` against the Electron-based `Antigravity.app` right after launch:

| Metric | Hypergravity (SwiftUI) | Antigravity.app (Electron) | Difference |
| --- | ---: | ---: | --- |
| **UI Memory** (Physical Footprint) | **68.0 MB** (1 process) | 420.7 MB (10 processes) | **~6× less (84% reduction)** |
| **UI RSS** | **143.3 MB** | 1,229.8 MB | **~8.6× less (88% reduction)** |
| **Total Memory** (incl. backend, Physical Footprint) | **288.5 MB** (4 processes) | 629.9 MB (12 processes) | **Less than half (54% reduction)** |
| **Total RSS** (incl. backend) | **501.2 MB** | 1,534.9 MB | **~3× less (67% reduction)** |
| **App Bundle Size** | **32 MB** (Debug build) | 516 MB | **Over 16× smaller** |

> Measured on macOS (arm64) at idle using `top -l 1 -stats pid,mem` (Physical Footprint) and `ps` (RSS). Backend totals include `agy` / `language_server` and MCP bridges. Yes, the 32 MB bundle is even an unoptimized Debug build.

---

## What It Actually Feels Like to Use

### Native macOS, Without the Asterisk
- **SwiftUI & Liquid Glass**: Looks and behaves like a real macOS app, complete with a Liquid Glass app icon, smooth momentum scrolling that doesn't jump mid-stream, and an editor that won't eat your IME composition while the agent is typing.
- **Keyboard-first**: `⌘N` for a new session, `⌥↑` / `⌥↓` to jump between sessions, `Esc` to stop an active run, `⌘⇧T` to collapse tool calls, and your choice of `Return` or `⌘Return` to send.
- **English & Japanese** localization built in.

### Parallel Coding with Git Worktrees
- Spin up an isolated **Git worktree and branch** per session—pick any base branch, and `.worktreeinclude` is respected automatically.
- Hand off multiple tasks in parallel without watching agents step on each other's working tree.

### GitHub Pull Requests That Watch Themselves
- **Create & merge PRs** straight from your session's changes once the agent finishes.
- Monitors PR status, CI checks, and review comments in the background—automatically feeding CI failures and new review feedback back to the agent so it can fix its own mess.

### On-Device Apple Intelligence Integration
- **Real-time Thought Translation**: Uses Apple's `Translation` framework to translate the agent's reasoning into your system language on-device, while leaving inline code and file paths untouched.
- **On-Device Reply Suggestions**: Uses Apple Intelligence (`FoundationModels`) to suggest your next short reply locally, without another round-trip to the cloud.

### A Composer and Timeline Built for Real Work
- **Rich Composer**: `@` file mentions with workspace autocomplete, image paste & attachments, slash commands, and a prompt queue so you can line up follow-ups while the agent is still thinking.
- **Readable Timeline**: Proper Markdown tables and auto-linked URLs, collapsible tool calls, inline image thumbnails, plan checklists, subagent transcripts, and inline permission/elicitation prompts.

### Everything About Your Session, One Inspector Away
- **Git changes & PR status** at a glance.
- **Context Window Breakdown**: See exactly where your tokens are going—system & tools, tool calls, agent responses, or your own prompts.
- **Cost, Quota, Duration & Background Tasks**: Live visibility without guessing when you're about to hit a limit.
- **Built-in Native Terminal**: Switch to an embedded `SwiftTerm` terminal inside the inspector whenever you want to run a command yourself.

### Ultra-Thin by Design: Pure `agy`, Pure Gemini 4 Neon
Too many AI coding apps think they know better than the model—injecting secret system prompts, inventing proprietary orchestration loops, and burying you under the author's personal workflow opinions.

Hypergravity does none of that. It is designed to be the thinnest possible native layer over `agy`, adding virtually zero overhead on top of the CLI. There is no hidden state, no prompt meddling, and no developer ideology baked in—just a clean, fast window straight into **Gemini 4 Neon** as it was meant to be used:
- Switch **models and thinking levels** per session or set defaults for new ones.
- Edit **global rules** (`~/.gemini/GEMINI.md`) right inside Settings.
- Browse and filter **MCP servers** (both global `mcp_config.json` and plugin-provided).
- Install, inspect, and uninstall **`agy` plugins**.
- Inspect and clean up **conversation storage**.

---

## Requirements

- **macOS 26.7 or later**
- **Antigravity CLI (`agy`)** installed at `~/.local/bin/agy`
- **GitHub CLI (`gh`)** (optional, for Pull Request integration)
