# MacKnows

A small native macOS app for looking at what Apple's on-device personal knowledge graph and Biome streams hold about you:

- `~/Library/IntelligencePlatform`: the knowledge graph (`graph.db`), relationship classifier scores, Siri's call and message log, photo face ages, Wi-Fi log, language profile.
- `~/Library/Biome`: raw event streams, the readable text inside them, and which streams sync to your other devices or to iCloud.

Everything is opened **read-only** and nothing leaves your Mac. The app makes no network requests.

Background: [Anatomy of Apple's Personal Knowledge Graph](https://8rank.ai/game/apple-intelligence-personal-knowledge-graph).

![The Graph screen: you at the center, linked to the people you talk to, group chats, family as scored, employers, cities, calendar events, music, Wi-Fi networks and synced devices](docs/screenshots/graph.png)

<p align="center">
  <img src="docs/screenshots/predicates.png" width="32%" alt="Every kind of fact the knowledge graph stores, with counts">
  <img src="docs/screenshots/streams.png" width="32%" alt="Biome event streams, largest first">
  <img src="docs/screenshots/setup.jpg" width="32%" alt="Full Disk Access setup screen">
</p>

<sub>Screenshots use demo mode (`MACKNOWS_DEMO=1`): real structure, invented names, places, groups and networks.</sub>

## Install

```sh
brew install --cask sethhorsley/tap/macknows
```

Or download `MacKnows-<version>.zip` from [Releases](https://github.com/sethhorsley/macknows/releases). The app is signed with a Developer ID and notarized by Apple.

Then add MacKnows in **System Settings → Privacy & Security → Full Disk Access**.

## Build from source

Requires macOS 15+ and Swift 6 (Xcode or Command Line Tools).

```sh
swift run                  # from a terminal that has Full Disk Access
./build-app.sh             # or build MacKnows.app, then grant it Full Disk Access
swift run MacKnows --check # run every report headless and print row counts
MACKNOWS_DEMO=1 swift run  # anonymized graph, for screenshots
```

These folders are protected by TCC, so the app (or the terminal you start it from) needs **System Settings → Privacy & Security → Full Disk Access**.

## What's in it

| Section | Views |
|---|---|
| Overview | **Graph**: you, the people you talk to, group chats, family as scored, employers, cities, calendar, music, Wi-Fi and devices, as one interactive network |
| Knowledge graph | overview, entities by class, predicates, you, people, Family Sharing, relationships, birthdays, employers, events, withdrawn facts |
| Inferences | relationship scores (mother/father/partner/…), photo face ages, languages, important people |
| Communication | interactions by app, by person, by hour, recent |
| Device & places | Wi-Fi log, interaction mechanisms |
| Sync | devices, synced streams, CloudKit zones, sessions |
| Biome | streams by size, readable text per stream |
| Raw | browse any table in any database under both folders |

Every table has a filter box. Schemas are undocumented and change between macOS releases. This was written against macOS 26/27.
