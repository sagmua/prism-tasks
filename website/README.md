# Prism Tasks website

Static Astro site built with Bun. The homepage, privacy policy, and terms share a layout and theme. The feature tour scrubs frames from Prism’s real demos as visitors scroll; there is no autoplay. Visitors who prefer reduced motion get stills with the same feature copy.

## Preview

```sh
bun install --frozen-lockfile
bun run dev
```

Open <http://localhost:4321> and scroll through Today, the simulated AI chat, Board, Calendar, and Quick Capture. Run `bun run build` to generate the static site in `dist/`.

## Publish on GitHub Pages

The site publishes to <https://sagmua.github.io/prism-tasks/>. In **Settings → Pages**, set the source to **GitHub Actions**. The workflow deploys on pushes to `main` or when run manually, and uses the Pages repository path automatically. The site lives in the repository’s `website/` directory. To preview the production path locally:

```sh
PRISM_SITE_BASE=/prism-tasks bun run build
PRISM_SITE_BASE=/prism-tasks bun run preview
```

Once live, open the homepage and legal pages while signed out. After verifying ownership in Google Search Console, use the public homepage and `privacy.html` URLs in **Google Auth Platform → Branding**.
