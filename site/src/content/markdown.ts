// Markdown versions of the page for agents: /index.md (the whole page) and /llms.txt (an index).
// Both are built from src/content/site.ts at build time.
import { demos, hero, install, moments, roof, site } from "./site";

const docs = "https://github.com/ivan-magda/swift-claw/blob/main";

export function pageMarkdown(): string {
  return [
    `# ${site.name}`,
    "",
    `> ${site.description}`,
    "",
    `${hero.intro} Supported platforms: ${site.platforms.join(" and ")}. Source: ${site.repo} (MIT).`,
    "",
    "## The night shift",
    "",
    ...moments.flatMap((m) => [`### ${m.time} · ${m.title}`, "", m.text, ""]),
    `## ${roof.title.replace(/\.$/, "")}`,
    "",
    ...roof.cards.flatMap((card) => [`### ${card.title}`, "", card.text, ""]),
    "## Demo films",
    "",
    "Silent clips with made-up demo data.",
    "",
    ...demos.flatMap((d) => [
      `### ${d.title}`,
      "",
      d.whatHappens || d.caption,
      ...(d.note ? ["", `Note: ${d.note}`] : []),
      "",
    ]),
    "## Install",
    "",
    "Give this prompt to your coding agent:",
    "",
    "```text",
    install.prompt,
    "```",
    "",
    "Or run the installer yourself:",
    "",
    "```sh",
    install.installer,
    "```",
    "",
    `Full walkthrough: ${site.gettingStarted}`,
    "",
  ].join("\n");
}

export function llmsTxt(): string {
  return [
    `# ${site.name}`,
    "",
    `> ${site.description}`,
    "",
    `${hero.intro} Supported platforms: ${site.platforms.join(" and ")}.`,
    "",
    "## Docs",
    "",
    `- [This page as Markdown](${site.url}index.md): features, demo films and install prompt`,
    `- [README](${docs}/README.md): features, install, quick start and security model`,
    `- [Getting started](${docs}/docs/GETTING_STARTED.md): end-to-end setup walkthrough`,
    `- [Install](${docs}/docs/INSTALL.md): install, update and uninstall`,
    `- [Customization](${docs}/docs/CUSTOMIZATION.md): persona files, skills, MCP and settings`,
    `- [Architecture](${docs}/docs/ARCHITECTURE.md): design and security model`,
    "",
    "## Source",
    "",
    `- [GitHub repository](${site.repo})`,
    "",
  ].join("\n");
}
