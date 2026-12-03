import { defineConfig, fontProviders } from "astro/config";
import sitemap from "@astrojs/sitemap";

export default defineConfig({
  site: "https://swift-claw.ivanmagda.dev",
  trailingSlash: "ignore",
  output: "static",
  compressHTML: true,
  build: {
    // One page: inlining the stylesheet saves a render-blocking round trip.
    inlineStylesheets: "always",
  },
  integrations: [sitemap()],
  security: {
    // Astro emits this policy as a <meta> element with hashes for inlined scripts and styles.
    // frame-ancestors cannot live in a meta policy; it is sent from public/_headers.
    // Cloudflare Web Analytics (automatic setup on the ivanmagda.dev zone) injects its beacon
    // at the edge; the beacon reports to /cdn-cgi/rum on this origin, which connect-src allows.
    // src/pages/index.astro adds Umami's hosts when it includes the tracker.
    csp: {
      directives: [
        "default-src 'self'",
        "img-src 'self' data:",
        "media-src 'self'",
        "font-src 'self'",
        "connect-src 'self'",
        "base-uri 'none'",
        "form-action 'none'",
        "object-src 'none'",
      ],
      scriptDirective: {
        resources: ["'self'", "https://static.cloudflareinsights.com"],
      },
      styleDirective: {
        resources: ["'self'"],
      },
    },
  },
  fonts: [
    {
      provider: fontProviders.local(),
      name: "Jersey 10",
      cssVariable: "--font-pixel",
      fallbacks: ["Impact", "sans-serif"],
      options: {
        variants: [
          { src: ["./src/assets/fonts/jersey-10.woff2"], weight: 400, style: "normal" },
        ],
      },
    },
    {
      provider: fontProviders.local(),
      name: "DM Sans",
      cssVariable: "--font-body",
      fallbacks: ["sans-serif"],
      options: {
        variants: [
          {
            src: ["./src/assets/fonts/dm-sans-variable.woff2"],
            weight: "100 1000",
            style: "normal",
          },
        ],
      },
    },
    {
      provider: fontProviders.local(),
      name: "IBM Plex Mono",
      cssVariable: "--font-mono",
      fallbacks: ["monospace"],
      options: {
        variants: [
          { src: ["./src/assets/fonts/ibm-plex-mono-400.woff2"], weight: 400, style: "normal" },
        ],
      },
    },
  ],
});
