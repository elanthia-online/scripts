# shared scripts
[![Build Status](https://github.com/elanthia-online/scripts/workflows/Build/badge.svg?branch=master)](https://github.com/elanthia-online/scripts/actions) [![Jinx Repo](https://github.com/elanthia-online/scripts/actions/workflows/pages.yaml/badge.svg?branch=master)](https://github.com/elanthia-online/scripts/actions/workflows/pages.yaml)
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/elanthia-online/scripts)


This project is here to easily automate shared collaboration on scripts for Lich.

Scripts merged to `master` are published from GitHub: through Lich's own updater (`;lich5-update`),
the jinx repository at https://extras.repo.elanthia.online, and `;repository`. Tillmen's repository
server, which this repository used to upload to, is offline.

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

`scripts/gameobj-data.xml`, the item and creature data Lich uses for GameObj types, is **generated**.
It is built by `bin/migrate` from the migrations in `type_data/migrations/`, and is committed so Lich
can fetch it from GitHub.

- Don't edit it by hand. Pull requests that do fail CI, which rebuilds the file and compares.
- To change it, add a migration under `type_data/migrations/`, run `bin/migrate` (it needs
  `xmllint`), and commit both the migration and the regenerated `scripts/gameobj-data.xml`. If you
  can't run `bin/migrate`, CI's `test` job attaches the regenerated file as an artifact.
- For local, unpublished overrides, use `data/gameobj-custom/gameobj-data.xml` in your Lich folder.
