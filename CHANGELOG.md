# Changelog

All notable changes to this project are documented in this file.

This project follows semantic versioning.

## [0.3.0] - 2026-11-30

### Fixed

- Tunnels and their `~/.local/cache/<jobid>` CLI data were left behind when Slurm
  ended a session, because the job wrapper exits on SIGTERM before the exit-time
  `code tunnel unregister` finishes. Each session now unregisters and deletes the
  leftovers of the user's ended sessions at startup, in the background.

## [0.2.0] - 2026-06-10

### Added

- Optional site-configured GPU-count form control.
- Site-configured submit formatting for partition placement, walltime, memory,
  QoS, node/task counts, and GPU GRES requests.

## [0.1.0] - 2026-06-10

### Added

- Initial Open OnDemand Batch Connect app for VS Code Remote Tunnel sessions.
- Site-local configuration through `site.yml`.
- Browser status view backed by `ttyd`.
- Tunnel status parsing and cleanup helpers.
- Appverse packaging metadata, README, MIT license, and changelog.
