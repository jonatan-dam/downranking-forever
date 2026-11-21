# Releasing Downrank Forever

Releases are built by GitHub Actions (`.github/workflows/release.yml`) with the [BigWigs packager](https://github.com/BigWigsMods/packager). Pushing a version tag runs the tests. If they pass, it packages the addon and uploads the zip to CurseForge and to a GitHub release. The packager reads `## Interface: 16001` and files the upload under WoW Forever (game version 1.60.1).

## One-time setup

These need your accounts, so only you can do them.

1. **Choose a license.** CurseForge asks for one when you create the project. Add it as a `LICENSE` file, and as a `## X-License:` line in `DownrankForever.toc` (other Forever addons use `MIT`, `GPL-3.0-or-later` or `All Rights Reserved`).
2. **Create the CurseForge project** in the CurseForge author console (authors.curseforge.com): game World of Warcraft, name *Downrank Forever*. You also need:
   - a summary: the TOC's `## Notes` line works;
   - a description: the README's *What it does* works;
   - a logo: at least 400×400 px, PNG, your own artwork rather than a game icon;
   - a category that fits, such as Class or Combat.
3. **Put the project ID in the TOC.** The project page shows it under *About Project*. Add this line to `DownrankForever.toc`, next to `## Version`, then commit it:
   ```
   ## X-Curse-Project-ID: 123456
   ```
4. **Create a CurseForge API token** in your CurseForge account settings, under *API Tokens*.
5. **Store the token on GitHub.** In the repository, open Settings > Secrets and variables > Actions > New repository secret. Name it `CF_API_KEY` and paste the token.

The workflow asks for permission to create GitHub releases itself (`contents: write`). If the release step still fails with a permission error, allow it under Settings > Actions > General > Workflow permissions.

## Each release

1. Make sure `main` has everything you want in it, `npm test` passes, and you have checked it in game.
2. Add a heading for the new version at the top of `CHANGELOG.md`, with what changed for players. The whole file becomes the release notes on CurseForge.
3. Commit, then tag and push:
   ```
   git tag v1.0.0
   git push origin main v1.0.0
   ```
4. Watch the run in the repository's Actions tab. When it finishes, the zip is on the GitHub release and on CurseForge. CurseForge reviews a new project's first file before it is public.

The tag sets the version: the packager writes it into the TOC's `## Version: @project-version@`. A tag with `alpha` or `beta` in its name (`v1.1.0-beta1`) uploads as that release type; any other tag uploads as a release.

Without the `CF_API_KEY` secret or the project ID, the workflow still builds the zip and the GitHub release, and skips CurseForge. So you can try the workflow before the CurseForge project exists.

## What the zip holds

`DownrankForever/` with the TOC, its Lua files, `README.md` and `CHANGELOG.md`. `.pkgmeta` leaves out the development files (`tests/`, `tools/`, `CLAUDE.md`, this file, the npm files), and the packager always leaves out files starting with a period (`.github/`, `.claude/`, `.gitignore`).
