<!--
Title for a script change: type(script): vX.Y.Z description, e.g.
fix(eloot): v2.11.6 gem/reagent hoard reset could come back empty
For anything else: type(scope): description, e.g. ci: run CI on Ruby 4.0.10
Link the issue here, e.g. "Fixes #123".
Leave boxes that don't apply unchecked.
-->

## Summary

<!-- What changed and why. Technical detail belongs here, not in the script's changelog. -->

## Testing

<!-- Specs added or run, and in-game testing. For a core script (shipped with every Lich install), say whether you tested GS, DR or both. -->

- [ ] For a script change: version bumped in the script header, with a dated changelog line written for players
- [ ] `bundle exec rubocop --force-exclusion` passes on the files I changed
- [ ] `bin/migrate`, then `bundle exec rspec`, passes (CI runs both if you can't)
- [ ] For a type data change: only the migration and its specs are included, not `scripts/gameobj-data.xml`
