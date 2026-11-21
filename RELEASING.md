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
5. **Store the token on GitHub.** In the repository, open Settings > Secrets and variables > Actions > New repository secret. Name it `CF_API_KEY` and paste the token. Only the packager step of the release workflow is given it, and pull requests from forks never see it.
6. **Keep workflows read-only by default.** Under Settings > Actions > General > Workflow permissions, choose *Read repository contents and packages permissions*. The release job asks for the one write permission it needs (creating the GitHub release) itself, so it still works.

**Going further,** once the repository is public, or on a paid GitHub plan (a private repository on GitHub Free has neither feature):

- **Only version tags can read the token.**
  1. Create an environment named `release` (Settings > Environments).
  2. Under *Deployment branches and tags*, choose *Selected branches and tags* and add a *Tag* rule `v*`.
  3. Move the `CF_API_KEY` secret into it as an environment secret, and delete the repository secret.
  4. Add `environment: release` to the `release` job in `.github/workflows/release.yml`.
- **If anyone else gets write access:** under Settings > Rules > Rulesets, add a tag ruleset for `v*` that only you can bypass. Then only you can start a release.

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

## Security

How the workflows are protected:

- **Read-only by default:** the workflows' token can only read, except in the release job, which may create the GitHub release.
- **Tokens:** the CurseForge token is given only to the packager step, never to the test job or to `npm`. The GitHub token is also given to the packager step, for the release. Checkout uses it only to read the repository, and does not keep it.
- **Forks:** pull requests from forks run the tests without any secrets, and the workflows never use `pull_request_target`.
- **Pinned actions:** each action is pinned to a full commit hash, so a moved or hijacked tag on GitHub cannot change what runs.
- **Credentials:** checkout leaves no credentials in the working copy.
- **Install scripts:** `npm ci --ignore-scripts` runs no install scripts from packages.
- **`.env` is gitignored:** the packager runs a `.env` file as shell code to read local tokens.

**To update a pinned action**, look up the commit of its new version:

```
git ls-remote --tags https://github.com/BigWigsMods/packager
```

For an annotated tag, use the line ending in `^{}`: that is the commit, not the tag object. Replace the hash in the workflow, and update the version in the comment next to it.

## What the zip holds

`DownrankForever/` with the TOC, its Lua files, `README.md`, `CHANGELOG.md` and `LICENSE`. `.pkgmeta` leaves out the development files (`tests/`, `tools/`, `CLAUDE.md`, this file, the npm files), and the packager always leaves out files starting with a period (`.github/`, `.claude/`, `.gitignore`).
