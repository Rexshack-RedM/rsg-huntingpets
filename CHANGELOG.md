# Changelog

All notable changes to rsg-huntingpets. Newest first.

## 3.2.0

### Security
- A bird hunt pays its XP and item once, only after the hunt was started and within its time limit. The events could be repeated for free XP and items.
- Player bird sales: the price is checked, only the owner can stop a sale, buyers must be near the seller, and a bird can only be sold once.
- Buying a dog or bird checks that the payment was really taken.

### Fixed
- Pets are linked to the character through a database lookup, so ownership also works when the character id is missing from the player data.
- A player selling a bird is no longer left frozen when the server refuses the sale.
- A bird that is sold at the shop now leaves the world.
- A dog sent to help in a fight picks the closest target, and a called dog faces the same way as the player.
- Renamed `installation/shared_itesms.lua` to `shared_items.lua` (typo) and corrected the README reference to it.

### Removed
- `Config.DogTrackingJob` and other code that nothing used.
- The call-dog key loop no longer runs when `Config.CallDogKey` is off.

## 3.1.2

### Added
- `Config.AutoDatabase` (default `true`): the database tables are built automatically on start. Set it to `false` to skip the auto-build and import the bundled SQL file manually instead.

### Fixed
- `installation/rsg_huntingpets.sql` no longer `DROP`s the pet tables (it would have wiped player pets if imported on a live database); it now uses `CREATE TABLE IF NOT EXISTS` and includes the missing `player_selected_pets` table.

### Documentation
- `DOCS.md`: added a generated technical reference (dependencies, database, configuration, exports, callbacks, events, commands, items, locales) with code examples, read straight from the source.
