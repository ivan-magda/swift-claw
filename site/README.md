# swift-claw landing page

The source of [swift-claw.ivanmagda.dev](https://swift-claw.ivanmagda.dev): one static page built
with [Astro](https://astro.build), hand-written CSS and a few small TypeScript modules. It is not
part of the Swift package and has its own workflow, [`site.yml`](../.github/workflows/site.yml).

## Commands

Run them from `site/`. Node 22.23.4 or later and pnpm (the version in `package.json`) are
required.

| Command | What it does |
| --- | --- |
| `pnpm install` | Install dependencies |
| `pnpm dev` | Start the dev server at `localhost:4321` |
| `pnpm build` | Type-check with `astro check`, then build to `dist/` |
| `pnpm preview` | Serve `dist/` locally (without Cloudflare's `_headers`) |

## Where things live

| Path | Contents |
| --- | --- |
| `src/content/site.ts` | All copy: hero, the three night-shift moments, cards, film titles and descriptions, install prompt |
| `src/content/media.ts` | Reads `src/assets/demos/manifest.json` and resolves the hashed film URLs |
| `src/content/markdown.ts` | `/index.md` and `/llms.txt`, generated from `site.ts` |
| `src/pages/404.astro` | The not-found page; Pages serves it with status 404 for any unknown path |
| `src/components/` | One component per page section |
| `src/scripts/` | Dial, rain, skyline, film player, copy buttons; each degrades to plain HTML without JS |
| `src/styles/site.css` | The whole stylesheet, inlined into the page at build time |
| `src/assets/demos/` | Demo films (AV1 and H.264), WebP posters and `manifest.json` |
| `public/` | Files served as they are: `_headers`, `robots.txt`, icons, Open Graph image, IndexNow key |

## Keeping the copy true

Every claim on the page must match [README.md](../README.md) and [docs/](../docs). When a
feature, command or supported platform changes, update `src/content/site.ts` in the same pull
request. The page names platforms (macOS, Linux) without versions; the install docs carry those.

Each film has a `whatHappens` text: a full description of the silent clip, which is the page's text
alternative for it (WCAG 2.2, success criterion 1.2.1). Describe what is on screen, using the
film's own demo data. Rewrite it whenever the film changes.

## Demo films

The films come from the masters in the private promo project, rendered by its
`tools/site-assets.sh`. Each film is a set of four files in `src/assets/demos/`:

- `<id>.av1.mp4`: 1080 × 1080, 60 fps, AV1 10-bit
- `<id>.mp4`: the same in H.264, for devices without efficient AV1 decoding
- `<id>-poster.webp`: the master's poster frame at 960 × 960
- an entry in `manifest.json` with the exact codec strings, byte sizes and duration

`<id>` matches a film in `site.ts`, and a production build fails if any film is missing a file.
Vite copies the films to `/_astro/` with content hashes, so they are cached for a year and a new
render gets a new URL. Cloudflare Pages rejects files over 25 MiB.

The page requests no video until someone chooses a film. The player then picks AV1 when
`navigator.mediaCapabilities` reports it as supported and power-efficient, and H.264 otherwise.

## Deployment

`site.yml` builds every push and pull request that touches `site/`:

- a push to `main` deploys production to the Cloudflare Pages project `swift-claw`, then pings
  IndexNow;
- a pull request from this repository deploys a preview at `pr-<number>.swift-claw.pages.dev`
  (Pages serves previews with `X-Robots-Tag: noindex`);
- a pull request from a fork or from Dependabot (weekly updates of `site/` dependencies) only
  builds;
- a manual run (Run workflow) redeploys production on `main` and only builds on any other ref.
  For a preview of a branch, open a draft pull request.

In every run a separate `lighthouse` job audits the built home and 404 pages against the limits in
`lighthouserc.yml`. Its failure does not hold up the deploy; the reports are attached to the run.

The workflow needs the repository secrets `CLOUDFLARE_API_TOKEN` (permission: Cloudflare Pages,
Edit) and `CLOUDFLARE_ACCOUNT_ID`.

Cloudflare Web Analytics counts visits. Its automatic setup on the `ivanmagda.dev` zone injects
the beacon at the edge, so the Content Security Policy allows `static.cloudflareinsights.com`; the
beacon reports to `/cdn-cgi/rum` on the same origin. Umami is optional: set the repository variable
`UMAMI_WEBSITE_ID` to an Umami Cloud website ID, and the build adds the tracker and opens the policy
to Umami's two hosts.

## Security headers

The resource policy (`script-src`, `style-src` and the rest) is a `<meta>` element that Astro
writes with hashes of the inlined script and style. `public/_headers` sends only what a meta
policy cannot carry, such as `frame-ancestors`. Browsers enforce both policies, so adding
`default-src`, `script-src` or `style-src` to the header would block the page's own code.
