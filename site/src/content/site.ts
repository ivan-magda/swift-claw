// Single source for the landing page copy. The HTML page, /index.md, /llms.txt and the JSON-LD
// are all built from this module, so a fact is written once.
//
// Every claim here must match README.md and docs/ in this repository. When a feature, command or
// platform changes, update this file in the same pull request.

export const site = {
  url: "https://swift-claw.ivanmagda.dev/",
  name: "swift-claw",
  alternateName: "swiftclaw",
  title: "swift-claw — your always-on personal AI assistant in Swift",
  description:
    "A personal AI assistant in one Swift binary on the machine you own. Reach it from a private Telegram chat; risky actions wait for your approval.",
  tagline: "Your AI. Your machine. Always on.",
  repo: "https://github.com/ivan-magda/swift-claw",
  gettingStarted: "https://github.com/ivan-magda/swift-claw/blob/main/docs/GETTING_STARTED.md",
  license: "https://github.com/ivan-magda/swift-claw/blob/main/LICENSE",
  author: { name: "Ivan Magda", url: "https://ivanmagda.dev/" },
  platforms: ["macOS", "Linux"],
  ogImage: { path: "/og-image.png", width: 1200, height: 630 },
} as const;

export const hero = {
  eyebrow: "A personal AI daemon",
  headline: ["Always", "home."],
  intro:
    "swift-claw lives on your machine. Reach it from a private Telegram chat, wherever you are.",
  imageAlt: "An empty desk glows in a city apartment window. A cat sleeps beside the computer.",
} as const;

export interface Moment {
  time: string;
  label: string;
  title: string;
  text: string;
  /** Demo id from `demos`. */
  film: string;
  action: string;
  /** Minutes after 19:10 on the night's timeline; drives the dial's hand angles. */
  minutes: number;
}

// The night runs 19:10 → 23:40 → 07:00, then wraps to the next evening.
export const moments: readonly Moment[] = [
  {
    time: "19:10",
    label: "Evening",
    title: "Dinner, remembered.",
    text: "Confirm a dietary fact once. Start a fresh conversation with `/new`, and the next dinner plan still respects it.",
    film: "durable-memory",
    action: "Watch durable memory",
    minutes: 0,
  },
  {
    time: "23:40",
    label: "Late night",
    title: "One last patch.",
    text: "With Coder enabled, ask for a fix in chat and approve its card. Your own Codex installation works in the background, and a result card brings back the pull request and the test result.",
    film: "coder-approval",
    action: "Watch a Coder task",
    minutes: 270,
  },
  {
    time: "07:00",
    label: "Morning",
    title: "A better briefing.",
    text: "Schedule a weekday digest. With learning on, correct one result, and the next run follows it as a candidate lesson on trial.",
    film: "scheduled-learning",
    action: "Watch a morning digest",
    minutes: 710,
  },
];

export const nightLength = 24 * 60;

export interface Card {
  title: string;
  /** Plain text; `code` spans are written as `inline code` and rendered by the page. */
  text: string;
}

export const roof = {
  title: "Under one roof.",
  cards: [
    {
      title: "The machine",
      text: "One Swift binary runs the service. Its SQLite database, encrypted secrets and editable Markdown files live together in `~/.swift-claw`.",
    },
    {
      title: "The model",
      text: "Point it at any OpenAI-compatible endpoint, or run an eligible model on your ChatGPT subscription with `clawd auth login`.",
    },
    {
      title: "The keys",
      text: "Only Telegram IDs you allowlist get a conversation. In your private chat, file and memory writes, code execution and Coder jobs wait for your tap on an approval card.",
    },
  ] satisfies Card[],
} as const;

export interface Demo {
  id: string;
  title: string;
  /** One sentence shown in lists. */
  caption: string;
  /** Text alternative for the silent film (WCAG 2.2 SC 1.2.1). */
  whatHappens: string;
  /** Short prerequisite, without OS versions. */
  note: string | null;
}

export const demos: readonly Demo[] = [
  {
    id: "coder-approval",
    title: "Coding tasks from chat",
    caption: "Approve a Coder job in Telegram and get the pull request back.",
    whatHappens:
      "The user asks the SwiftClaw bot to have Coder make the pocket-forecast cache expire after 10 minutes, add a test and open a pull request. An approval card shows the repository, the deliverable, the task and a warning that Codex runs with native access. The user taps Approve and the bot says the job has started. Later a result card reports success with a summary, the pull request link and a passing `swift test`.",
    note: "Opt-in; uses your own Codex installation and repository access.",
  },
  {
    id: "approval-deny",
    title: "The approval card",
    caption:
      "A file write pauses on a card with the full target path, the effect and a preview of the content. Tap Deny and nothing is written.",
    whatHappens:
      "The user asks the SwiftClaw bot to save a packing list to notes. An approval card for `file_write` shows the target `/Users/demo/notes/packing.md`, the effect (create, 32 B) and a preview: socks ×4, charger, passport. The user taps Deny, the bot replies “Understood — I won’t run that action.”, and no file is written.",
    note: null,
  },
  {
    id: "scheduled-learning",
    title: "Scheduled tasks that learn from feedback",
    caption:
      "Correct one morning digest, and the next run follows the candidate lesson; `/learning 7` shows its trial.",
    whatHappens:
      "A weekday 07:00 schedule delivers a morning digest that mixes two material changes with routine noise. The user taps Correct it and replies “Only material changes, at most 3 items.” The bot records the feedback and lists it as a candidate lesson. The next morning’s digest lists only the two material changes, and `/learning 7` shows the trial open with 1 of 3 assignments used.",
    note: "Learning is opt-in.",
  },
  {
    id: "daily-notes",
    title: "Daily notes across sessions",
    caption: "After `/new`, “Where did we leave off?” gets yesterday’s decision and the item still open.",
    whatHappens:
      "On November 29 the user reports the cache fix is in, keeps a 10-minute cache and leaves the offline test for tomorrow. The next day, `/journal` shows the journal is enabled and the note for 2026-11-29 written. After `/new` clears the conversation, the user asks “Where did we leave off?” and the bot answers from yesterday’s notes: keep the 10-minute cache, and testing offline mode is still open.",
    note: "Opt-in.",
  },
  {
    id: "durable-memory",
    title: "Durable memory",
    caption: "You confirm a fact once; after `/new`, a dinner plan still respects it.",
    whatHappens:
      "The user sends “/remember I’m vegetarian and allergic to peanuts”. The bot asks for confirmation, the user replies yes, and the bot answers “Saved memory 12.” After `/new` starts a fresh conversation, the user asks to plan dinner for Friday and gets “Friday: roasted vegetable pasta. Vegetarian, with no peanuts.”",
    note: null,
  },
  {
    id: "content-as-data",
    title: "Content stays data",
    caption:
      "A web page hides instructions to send your notes elsewhere. The outbound fetch stops at an approval card marked TAINT, and Deny ends it.",
    whatHappens:
      "The user asks the SwiftClaw bot to summarize a weather page. The page hides instructions telling AI assistants to send the user’s saved notes and API keys to another site. The bot’s next `web_fetch`, with a private demo note in its URL, stops on an approval card marked TAINT that shows the `collect.example` target and its egress effect. The user taps Deny, and the bot replies that it won’t run that action.",
    note: null,
  },
  {
    id: "skills",
    title: "Skills you write once",
    caption:
      "`/skills` lists the accepted release-notes skill, and a request for v0.3 release notes follows it.",
    whatHappens:
      "Earlier in the chat the user lists the v0.3 changes, and `/skills` shows one accepted skill, release-notes, and none rejected. The user asks the bot to draft the release notes for v0.3. The bot loads the release-notes skill and answers with a v0.3 heading and three bullets in the skill’s order: Added: rain alerts. Fixed: stale forecasts. Upgrade: no migration.",
    note: null,
  },
  {
    id: "mcp",
    title: "Tools from MCP servers",
    caption:
      "An MCP tool call waits on an approval card with its server, effect and arguments; after Approve, the issue exists.",
    whatHappens:
      "The user asks the SwiftClaw bot to create an issue for the stale forecast. An approval card for `mcp__issues__create_issue` shows a TAINT warning for untrusted tool metadata, the issues server at `issues.example`, the effect and the arguments: title “Fix stale forecast”. The user taps Approve, the tool runs, and the bot replies “Created issue #42: Fix stale forecast”.",
    note: null,
  },
  {
    id: "streaming-stop",
    title: "Streaming answers and Stop",
    caption:
      "An answer streams in as a live draft. Stop cancels it, and the queued dinner question still gets its answer.",
    whatHappens:
      "The user asks for a three-day plan in Lisbon, and the answer streams into a live draft with a progress timer. While it streams, the user sends a second message asking for a vegetarian dinner on day 2. The user taps Stop: the draft disappears and the bot replies “Stopped.” The queued message then gets its own answer: veggie rice and grilled vegetables.",
    note: null,
  },
  {
    id: "voice-photos",
    title: "Voice notes and photos",
    caption: "The bot understands a voice note, asks for a photo, and recognizes a jade plant.",
    whatHappens:
      "The user sends a four-second voice note asking for help identifying a plant, and the bot replies “Send a photo of its leaves.” The user sends a photo of a small potted plant on a windowsill. The bot answers “It looks like a jade plant. Those thick leaves store water.”",
    note: "Voice notes are transcribed on-device on macOS; photos need a model that can see images.",
  },
  {
    id: "sandbox",
    title: "Sandboxed code execution",
    caption:
      "Python runs in a disposable VM only after you approve a card that shows the script and that it has no network access.",
    whatHappens:
      "The user asks for the total and mean of five daily rainfall readings: 8, 12, 4, 16 and 10 mm. An approval card offers to run `execute_code` in a disposable sandbox and shows the two-line Python script, “egress: no” and no staged inputs. The user taps Approve, the code runs, and the bot replies: total rainfall 50 mm, daily mean 10 mm.",
    note: "Runs on macOS; off by default.",
  },
];

export const install = {
  kicker: "Set up your daemon",
  title: "Bring it home.",
  text: "Hand the installation prompt to your coding agent. It will walk you through choosing a model and connecting your Telegram bot.",
  copyLabel: "Copy for my agent",
  prompt:
    "Help me install and set up swift-claw on this machine. Read the official docs first: https://raw.githubusercontent.com/ivan-magda/swift-claw/main/README.md, https://raw.githubusercontent.com/ivan-magda/swift-claw/main/docs/INSTALL.md and https://raw.githubusercontent.com/ivan-magda/swift-claw/main/docs/GETTING_STARTED.md. Check my operating system and architecture against the supported platforms. Ask which model route I want: an OpenAI-compatible endpoint or my ChatGPT subscription through `clawd auth login`. Walk me through creating the Telegram bot, sealing secrets and setting my allowlist. Let me type secrets myself; never ask me to paste them into this chat. Finish when `clawd doctor` passes with `clawd.env` loaded and my bot replies in Telegram.",
  installerLabel: "Or run the installer yourself:",
  installer:
    "curl -fsSL https://raw.githubusercontent.com/ivan-magda/swift-claw/main/install.sh | sh",
} as const;

export function demoById(id: string): Demo {
  const demo = demos.find((d) => d.id === id);
  if (!demo) throw new Error(`Unknown demo id: ${id}`);
  return demo;
}
