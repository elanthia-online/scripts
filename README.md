# shared scripts
[![Build Status](https://github.com/elanthia-online/scripts/workflows/Build/badge.svg?branch=master)](https://github.com/elanthia-online/scripts/actions) [![Jinx Repo](https://github.com/elanthia-online/scripts/actions/workflows/pages.yaml/badge.svg?branch=master)](https://github.com/elanthia-online/scripts/actions/workflows/pages.yaml)
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/elanthia-online/scripts)


This project is here to easily automate shared collaboration on scripts for Lich.

It will automatically publish changed scripts on merges to `master`

# collaboration

Successfully checking scripts into this repository requires three steps:

1. Make sure there are no naming conflicts and delete the script from ;repo
   so that it can be published from the shared environment using Travis-CI
2. Move the file into `scripts/`
3. Hard link the file back into your Lich script folder
   on Linux this works like `ln scripts/<script> <where you scripts are>`
4. Commit and open a PR against `master` from your fork as per usual

When you PR is merged it will trigger a build that publishes the newly collaborative script
under the author `elanthia-online` using the `util/repo` tool

# gameobj-data.xml

`scripts/gameobj-data.xml`, the item and creature data Lich uses for GameObj types, is **generated**
from the migrations in `type_data/migrations/`. Only a GitHub Action writes it: after a pull request
merges, `.github/workflows/gameobj-data.yaml` rebuilds it and commits it here, so Lich can fetch it
from GitHub.

- To change it, add a migration under `type_data/migrations/` and commit only the migration (and its
  specs). You can do this in GitHub's web editor; nothing has to be run locally.
- Don't include `scripts/gameobj-data.xml` in a pull request. CI fails if it changed.
- CI builds the data from your migration and runs the specs against that build. The `test` job attaches
  the built file as an artifact (kept for 7 days) if you want to try it in game.
- To build it locally, run `bin/migrate` (it needs `xmllint`). It writes `dist/gameobj-data.xml`, which
  git ignores.
- For local, unpublished overrides, use `data/gameobj-custom/gameobj-data.xml` in your Lich folder.
