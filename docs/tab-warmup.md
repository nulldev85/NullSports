# Getting every tab ready before it is opened

Both apps. `Lineup/Views/TabWarmup.swift` decides what each tab opens on,
`ArtWarmQueue` in `Lineup/Services/ArtworkWarming.swift` fetches it a few at a
time, and `LineupArt` keeps the result where the views already look.

| Tab | Made ahead |
| --- | --- |
| Sports | Crests and competition marks for today's first 30 games |
| TV Guide | Logos of the first 16 channels it opens on, and the colour behind them |
| Library | The featured titles, then the first cards of each row from the top, rated posters included, and title lettering over wide art. Continue Watching and Up Next keep their own warm-up |
| Search | The posters on the genre cards |
| Settings | Followed teams' logos |
| All of them | The last 240 pictures drawn, at the size they were drawn |

What to keep in mind when changing it:

- A card's picture depends on what its title is matched to, so the lookup
  (`resolveMetadata`, `resolveBetterPosterIdentity`) comes before the picture.
- Sizes and addresses must be the view's own. Use the view's function or
  constant (`MediaItemCard.art`, `AppSearchGenreArtworkStore.posterDecodeWidth`)
  rather than a copy of the number: a picture at another size is a miss.
- Pictures on screen go first, and nothing is made ahead while a video plays,
  in the background, for a minute after a memory warning, or (beyond the
  recent ones, and crests) in Low Data Mode.
- Past its share of memory the queue still brings files onto the device, so a
  later row opens from the disk.
- iOS empties the picture cache in the background. Returning to the app makes
  everything again, from the files on the device.
- Addresses that carry a sign-in are never written to the recent list's file.

## Settings size on Apple TV

tvOS closes an app whose settings pass 1 MB. Watch history and the MDBList and
Simkl copies can get there, so on Apple TV a list over 96 KB is written packed
(`PackedPreference`). Read those keys with `unpackedData(forKey:)`.
