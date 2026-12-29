# Jarvis landing page

One compact introduction with the Settings robot, a short description, one download button,
and links to setup, source, community, and privacy details. Hosted directly on Cloudflare Workers
Static Assets; `public/` is the entire deployed site. There is no frontend build, runtime JavaScript,
or backend.
Wrangler is the only development dependency, pinned in `package.json` and `package-lock.json`.

## Edit and preview

From this directory, with Node.js 22 or later:

```sh
npm ci
npm run dev
```

Open the localhost URL printed by Wrangler. This also exercises Cloudflare's asset routing
and `_headers`. Check desktop and narrow mobile widths, both system color schemes, keyboard
navigation, and the download and footer links before shipping. Missing URLs must return 404.

| File | Edit here for |
| --- | --- |
| `public/index.html` | Copy, links, and search/social metadata |
| `public/styles.css` | Layout and the light/dark CSS color variables |
| `public/assets/robot.svg` | The Settings robot favicon |
| `public/assets/jarvis.avif` and `jarvis.webp` | Six-second robot loop and its still first frame |
| `public/assets/sound.webp` and `hint.webp` | Voice and on-screen hint icons |
| `public/_headers` | Response headers |
| `public/robots.txt` and `public/sitemap.xml` | Crawler access and discovery of the canonical landing page |
| `wrangler.jsonc` | Cloudflare Worker name, asset directory, and routing |

The hero uses a transparent Blender render at 24 frames per second. The browser selects
the animated AVIF when motion is allowed and supported. The still WebP covers reduced
motion and browsers without AVIF support. CSS moves the icons, shadow, stars, and orbit.
Check a cold load with network throttling after replacing the images. The first frame
should appear while the loop downloads, and the download link should stay in place.

The colors come from [`SettingsTheme.swift`](../frontend/macos/Sources/JarvisApp/Settings/SettingsTheme.swift),
the 12px button radius from [`SettingsStyle.swift`](../frontend/macos/Sources/JarvisApp/Settings/SettingsStyle.swift),
and the robot paths from
[`RobotHeadView+Geometry.swift`](../frontend/macos/Sources/JarvisApp/Settings/Home/RobotHeadView+Geometry.swift).
Keep those relationships when updating the design. The SVG carries its own small light/dark
palette because an image does not inherit the document's CSS variables.
`--purple-ink` slightly deepens the light-mode purple for small text to meet contrast requirements
against the lavender background; outlines and the large hero headline keep the app's exact color.

Download buttons use GitHub's `releases/latest/download/Jarvis.dmg` URL, so ordinary app releases
need no website edit. Keep platform requirements, provider setup, and privacy copy consistent
with the repository README and wiki. Link to the existing guides for detailed setup and privacy
information rather than growing the landing page into a manual.

## Connect Cloudflare once

In your Cloudflare account, create a Worker using the GitHub repository integration and authorize
access to `JINGBANZ/jarvis`. Configure these values:

| Setting | Value |
| --- | --- |
| Worker name | `jarvis-website` (must match `wrangler.jsonc`) |
| Production branch | `main` |
| Root directory | `website` |
| Build command | Leave empty |
| Deploy command | `npm run deploy` |
| Preview command | `npx wrangler preview` |
| Build watch include paths | `website/*` (relative to the repository root) |

Enable builds for non-production branches to get previews. Cloudflare installs the pinned npm
dependencies from the lockfile. Source stays on GitHub; Cloudflare runs deployment and serves
the page. No GitHub Actions deployment workflow or repository deployment token is needed.
Keep the `previews` block in `wrangler.jsonc`; the preview command requires it even when empty.

Build watch paths apply to the files in each push, rather than the final PR diff against `main`.
Merging `main` into an app-only branch can therefore build a preview if the merge brings in
website changes. A push with no matching files skips the build, except for Cloudflare's documented
bypass cases (empty pushes, 3,000 or more changed files, or 20 or more commits).

The production domain is [hijarvis.xyz](https://hijarvis.xyz/), declared as a Custom Domain in
`wrangler.jsonc`. Cloudflare manages its DNS record and TLS certificate. The
[workers.dev URL](https://jarvis-website.forrestzjb.workers.dev/) remains enabled as an alternate
address. Keep the canonical URL, `og:url`, software structured data, and sitemap aligned with the
production domain. Keep the structured data consistent with the visible description, requirements,
and links on the landing page. After changing crawler files, verify the deployed `robots.txt` and
`sitemap.xml` on the production domain. Cloudflare can prepend managed crawler directives, and its
AI Crawl Control settings can block requests at the edge. Check the effective production policy for
search crawlers such as `OAI-SearchBot`. See [Cloudflare's robots.txt settings](https://developers.cloudflare.com/bots/additional-configurations/managed-robots-txt/)
and the [OpenAI crawler documentation](https://developers.openai.com/api/docs/bots).

The same Custom Domain enables previews at `https://<preview-name>.hijarvis.xyz`, with an immutable
deployment URL at `https://<deployment-id>-<preview-name>.hijarvis.xyz`. Cloudflare normalizes Git
branch names for the preview name. `previews_enabled` enables these hostnames, while `preview_urls`
disables the alternate `workers.dev` preview links. The production `workers.dev` address is
controlled separately by `workers_dev`.

The production deployment applies these domain settings; a branch preview alone does not activate
them. Cloudflare creates the wildcard DNS record and certificate, which may take time to issue.
Verify the custom preview URL after deployment before reporting it live. Custom-domain previews
receive `X-Robots-Tag: noindex` through `public/_headers`, preserving the search-indexing behavior
Cloudflare automatically provides on `workers.dev` previews.

Cloudflare setup is account state: committing these files does not create the Worker or connect
GitHub. For a manual deployment after authenticating locally:

```sh
npx wrangler login
npm run deploy
```

Do not put Cloudflare credentials in the repository. Account access should be granted through
Cloudflare's login and GitHub integration.

## Update and roll back

Open a PR for changes, check its Cloudflare preview, and merge to `main` to publish. Run the
repository Gate from the repository root on macOS:

```sh
swift build && ./scripts/run-tests.sh
```

To validate deployment configuration without publishing, run from `website/`:

```sh
npm run deploy -- --dry-run
```

For an urgent rollback, choose the previous version under the Worker's **Deployments** tab and
select **Rollback**. Then revert the corresponding source change through a PR so the next
deployment keeps the correction.

Cloudflare references: [static assets](https://developers.cloudflare.com/workers/static-assets/),
[Git build settings](https://developers.cloudflare.com/workers/ci-cd/builds/configuration/),
[build watch paths](https://developers.cloudflare.com/workers/ci-cd/builds/build-watch-paths/),
[custom domains](https://developers.cloudflare.com/workers/configuration/routing/custom-domains/),
[preview custom domains](https://developers.cloudflare.com/workers/previews/custom-domains/),
[rollbacks](https://developers.cloudflare.com/workers/versions-and-deployments/rollbacks/).
