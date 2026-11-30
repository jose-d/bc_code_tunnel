# Changelog

All notable changes to this project are documented in this file.

This project follows semantic versioning.

## [0.3.0] - 2026-11-30

### Added

- Default tunnel per user and Slurm cluster: the first session gets the fixed
  name `<user>-<cluster>` and a persistent CLI data dir in
  `~/.local/share/ood-code-tunnel/`, so VS Code always lists the same tunnel.
  Sessions started while it is in use get per-job tunnels as before. The slot
  is owned by a job id and is free again once that job is no longer in `squeue`.
- The GitHub login of the default tunnel is kept per compute node (the CLI's
  token is bound to `/etc/machine-id`), so users log in once per node.
- The session view and status page show whether the tunnel is the default one.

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
