<div align="center">

# brainmaxxing

**A macOS app that reads the night's new papers for you.<br/>At 10:00 it shows the ones worth your time, and explains why.**

![A digest: papers grouped by topic, each with its essence, why it matters and a figure from the paper](.github/img/digest.png)

<sub>A real digest: 161 new papers triaged overnight, 15 written up in 4 clusters, $1.56.</sub>

</div>

## The problem

arXiv alone puts out 300 to 500 new papers a day in a handful of ML and math categories. Nobody reads the
abstracts, let alone the papers, so the good ones in your niche get lost among the rest.

## What it does

**Claude reads and writes, code keeps the budget, you decide what to open.**

- Every night it collects the new papers from arXiv, OpenAlex and HuggingFace Daily Papers in your categories.
- Haiku scores each abstract against your interest profile and your recent thumbs up and down.
- Opus writes a digest of the top 15: papers grouped into clusters with a connecting story, per paper the essence,
  why it matters, caveats, figures from the paper and a generated diagram.
- A chat next to the digest quotes any fragment you select and looks papers up through an MCP server.
- Every call is logged with its tokens and cost; a run stops at the daily cap ($4 by default) and keeps what it has.

![Select a passage, ask about it: the chat reads the paper's full text and explains](.github/img/quote.gif)

<sub>Select a passage, press "Ask about this", ask a follow-up: the chat pulls the full text of the paper and answers.</sub>

```mermaid
flowchart LR
  L(["launchd, 03:00-08:00"]) --> F["Fetch<br/>arXiv, OpenAlex, HF"] --> T["Triage<br/>Haiku"]
  T --> X["Full text, figures"] --> W["Digest<br/>Opus"] --> DB[("SQLite")]
  DB --> APP(["brainmaxxing.app<br/>digest + chat"])
  APP <--> MCP["DigestMCP"]
  CD(["Claude Desktop / Code"]) -.-> MCP
```

Nothing runs while the Mac sleeps, so the night is a window: launchd tries every hour from 03:00 to 08:00 and the
run starts only when there is no digest yet and you have been idle for 15 minutes. If the night was missed, the
app runs it itself at 10:00 and notifies you when it is done.

## Run it

Needs macOS 26, Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an Anthropic account.

```bash
brew install xcodegen swiftlint
xcodegen generate
xcodebuild -project brainmaxxing.xcodeproj -scheme brainmaxxing -configuration Release build
```

Put the app in `/Applications` and open it: the first launch walks you through the profile, the categories and
the nightly agent. Keep a single copy, since launchd points at the path it was installed from. To run the pipeline
from the terminal instead:

```bash
swift run digest-cli run --force      # a run now, progress on stderr
swift run digest-cli status           # last run, cost, next window
```

## Use it from Claude

The MCP server ships inside the app and works in Claude Desktop and Claude Code too:

```bash
claude mcp add brainmaxxing -- /Applications/brainmaxxing.app/Contents/MacOS/DigestMCP
```

| Tool | Does |
|---|---|
| `search_arxiv`, `search_openalex` | search arXiv or journal papers |
| `get_paper`, `get_fulltext` | metadata, abstract and full text, local store first |
| `get_citations` | references or cited-by, from OpenAlex |
| `search_digests`, `get_digest` | full-text search over past digests and chats, or one digest as JSON |

Resources: `digest://today`, `digest://<date>`, `paper://<id>`.

## Inside

| Target | What it is |
|---|---|
| `DigestCore` | sources, ranking, full text, digest writer, LLM client, storage, scheduling |
| `digest-cli` | what launchd runs: `run`, `status`, `show`, `cost`, `install-agent` |
| `DigestMCP` | MCP server over stdio |
| `brainmaxxing` | SwiftUI app: sidebar, digest web view (offline KaTeX and Mermaid), chat, menu bar |

Data lives in `~/Library/Application Support/brainmaxxing/`: one SQLite file with FTS5, full texts, figures and
`config.json` (categories, profile, models, budget, schedule; defaults in `Config.swift`). Prompts are versioned
files in `Sources/DigestCore/Prompts/`, and every run records which versions it used.
