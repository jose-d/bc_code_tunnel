# VS Code Tunnel for Open OnDemand

An Open OnDemand Batch Connect app that launches a VS Code Remote Tunnel inside
a Slurm job. The app starts the tunnel on a compute node, shows tunnel status in
the browser, and lets users connect from their local VS Code client through the
Remote Tunnels workflow.

![vs code tunnel dialog](screenshots/bc_code_tunnel__My_Interactive%20Sessions.png)

## Features

- Runs VS Code Remote Tunnel inside a scheduled Slurm allocation.
- Keeps the browser view limited to status and login output through `ttyd`.
- Lets users authenticate with their own GitHub account through device login.
- Keeps site-specific cluster, partition, resource, path, and submit settings in
  one local `site.yml` file.
- Cleans up the tunnel registration and background helper process when the job
  exits.

## Requirements

- Open OnDemand with Batch Connect support.
- Slurm as the scheduler.
- VS Code CLI (`code`) available on compute nodes.
- `ttyd` available on compute nodes.
- `ripgrep` (`rg`) available on compute nodes for status parsing.
- Outbound network access from compute nodes to the VS Code / GitHub tunnel
  services required by VS Code Remote Tunnels.
- Users must be able to authenticate to GitHub device login.

The app has been written for a system app deployment, but the same files can be
installed as a user app for testing.

## Installation

1. Clone this repository on an Open OnDemand web node.

   ```bash
   git clone https://github.com/jose-d/bc_code_tunnel.git
   ```

2. Install the app as a system app.

   ```bash
   sudo mkdir -p /var/www/ood/apps/sys/code_tunnel
   sudo rsync -a --delete bc_code_tunnel/ /var/www/ood/apps/sys/code_tunnel/
   ```

3. Create the site-local configuration file.

   ```bash
   sudo cp /var/www/ood/apps/sys/code_tunnel/site.yml.example \
     /etc/ood/apps/sys/code_tunnel/site.yml
   ```

4. Edit `/etc/ood/apps/sys/code_tunnel/site.yml` for your cluster.

5. Refresh the Open OnDemand dashboard according to your site policy. For
   example:

   ```bash
   sudo touch /var/www/ood/apps/sys/dashboard/tmp/restart.txt
   ```

## Configuration

By default the app reads:

```text
/etc/ood/apps/sys/code_tunnel/site.yml
```

You can override this path with:

```bash
OOD_CODE_TUNNEL_SITE_CONFIG=/path/to/site.yml
```

Copy [site.yml.example](site.yml.example) and adjust these values:

| Key | Required | Description |
| --- | --- | --- |
| `cluster` | Yes | Open OnDemand cluster ID from `clusters.d`. |
| `default_partition` | Yes | Default Slurm partition shown in the form. |
| `partition_help` | No | Help text shown under the partition selector. |
| `partitions` | Yes | List of partition options. Each option can be `[label, value]` or a map with `label`, `value`, and optional `form_options`. |
| `gpu_count.enabled` | No | Enables an optional GPU-count selector. |
| `gpu_count.partitions` | No | Partition values where a positive GPU count should add a GRES request. |
| `gpu_count.gres` | No | GRES prefix used for GPU requests, for example `gpu` or `gpu:a100`. |
| `hours` | Yes | List of `[label, value]` wall-time options in hours. |
| `default_hours` | Yes | Default wall time value. |
| `cpus` | Yes | List of `[label, value]` CPU-count options. |
| `default_num_cpus` | Yes | Default CPU count. |
| `memory_gb` | Yes | List of `[label, value]` memory options in GB. |
| `default_memory_gb` | Yes | Default memory in GB. |
| `submit.partition_in_native` | No | Adds `--partition` under native submit options instead of using `queue_name`. |
| `submit.time_format` | No | `hours` emits `H:00:00`; `minutes` emits total minutes. |
| `submit.memory_format` | No | `gb` emits `16G`; `mib` emits MiB values. |
| `submit.qos` | No | Optional Slurm QoS to add as `--qos`. |
| `submit_native` | No | Extra Slurm arguments passed under `script.native`. |
| `paths.code` | No | Absolute path to the VS Code CLI. Falls back to `PATH`. |
| `paths.ttyd` | No | Absolute path to `ttyd`. Falls back to `PATH`. |

Example:

```yaml
cluster: my_cluster

default_partition: compute
partition_help: Use GPU partitions only if your site permits them.
partitions:
  - label: Compute
    value: compute
  - label: GPU
    value: gpu
    form_options:
      data-hide-gpu-count: "false"
      data-set-gpu-count: "1"

gpu_count:
  enabled: true
  partitions: [gpu]
  gres: gpu
  options:
    - ["0 GPUs", "0"]
    - ["1 GPU", "1"]
  default: "0"

hours:
  - [4 hours, "4"]
  - [8 hours, "8"]
default_hours: "8"

cpus:
  - ["4", "4"]
  - ["8", "8"]
default_num_cpus: "4"

memory_gb:
  - ["16", "16"]
  - ["32", "32"]
default_memory_gb: "16"

submit:
  partition_in_native: false
  time_format: hours
  memory_format: gb
  nodes: 1
  ntasks: 1

submit_native:
  - --account=your_slurm_account

paths:
  code: /usr/bin/code
  ttyd: /usr/bin/ttyd
```

## User Workflow

1. Launch the app from Open OnDemand.
2. Open the browser status view.
3. If the session view shows a GitHub device-login prompt, complete it.
4. Open local VS Code.
5. Use Remote Explorer, then Tunnels, and connect to the tunnel name shown in
   the session view.

Closing the browser status view does not stop the Slurm job. End the Open
OnDemand session when the tunnel is no longer needed.

### Default and per-job tunnels

- **Default tunnel.** A user's first session (per Slurm cluster) gets the
  default tunnel `<user>-<cluster>` (lower-case, at most 20 characters; a long
  user name is shortened). Its CLI data stays in
  `~/.local/share/ood-code-tunnel/<cluster>/`, so VS Code always lists the same
  tunnel. The GitHub login is kept **per compute node**: the first session on a
  node asks for a device login, later sessions on that node do not.
- **Per-job tunnels.** A session that starts while the user's default tunnel is
  in use gets its own tunnel `<jobid>-<host>` with data in
  `~/.local/cache/<jobid>`, and asks for a device login. It is removed after
  the job ends (see "Old tunnels stay in the VS Code tunnel list").
- The default slot belongs to the job id in
  `~/.local/share/ood-code-tunnel/<cluster>.job`. It is free again when that job
  is no longer active in `squeue`, so nothing has to run at job end. If `squeue`
  fails, the session falls back to a per-job tunnel.
- Why per node: without a keyring the VS Code CLI stores the login in
  `token.json`, encrypted with a key derived from `/etc/machine-id`, so a token
  only works on the node that created it. The app keeps one copy per node in
  `~/.local/share/ood-code-tunnel/<cluster>-tokens/<host>.json` (mode 0600), puts
  the node's copy in place before the tunnel starts and saves it back whenever the
  CLI writes a new one.

## Testing

Automated checks (run by `.gitlab-ci.yml`, and locally from the repository root):

- `shellcheck -S warning template/*.sh template/bin/*.sh ci/*.sh`
- `ruby ci/render_templates.rb`: renders `form.yml.erb`, `submit.yml.erb`,
  `template/form.sh.erb` and `info.html.erb` for `site.yml.example` and
  `ci/site.alt.yml` and checks the result.
- `ci/test_script.sh`: runs `template/script.sh` with fake `code`, `ttyd` and
  `squeue` commands in a throw-away `$HOME` (default vs per-job tunnel, `squeue`
  failure, per-node login cache, startup sweep, tunnel names). Needs bash,
  ripgrep and util-linux.

After deployment, verify the app with:

```bash
bash -n template/before.sh template/script.sh template/after.sh \
  template/ttyd.sh template/bin/status-tail.sh \
  template/bin/update-tunnel-info.sh
```

Then submit a short test session through Open OnDemand and confirm:

- the Slurm job starts on the expected partition,
- the status view opens,
- the GitHub device login appears,
- the tunnel appears in local VS Code,
- ending the OOD session terminates the tunnel process.

This app has been tested on Open OnDemand deployments using Slurm and compute
nodes with `code`, `ttyd`, and `rg` installed.

## Development and releases

The main repository is the private GitLab project
`phoebe-admins/phoebe-ondemand-apps/bc_code_tunnel` on gitlab.fzu.cz; changes are
made there through merge requests into `main`. This GitHub repository is the
public copy and is updated deliberately: merge `main` into the protected branch
`public` in GitLab, and after the checks pass, start the manual CI job
`publish-github`. It pushes `public` to GitHub `main` (fast-forward only) and the
`v*` tags contained in it. Do not commit on GitHub directly: the next publish
would be rejected.

## Troubleshooting

### The form shows `CHANGE_ME` as the cluster

Create or fix `site.yml` and set `cluster` to an Open OnDemand cluster ID known
to the web node.

### The job starts but no tunnel appears

Check the session output and verify that `code` is installed on the compute node.
If it is not on `PATH`, set `paths.code` in `site.yml`.

### The status view does not open

Verify that `ttyd` is installed on the compute node. If it is not on `PATH`, set
`paths.ttyd` in `site.yml`.

### Login never completes

Confirm the user completed GitHub device login in the browser and that compute
nodes can reach the external services required by VS Code Remote Tunnels.

### Old tunnels stay in the VS Code tunnel list

Each session registers a tunnel named `<jobid>-<host>` with its CLI data in
`~/.local/cache/<jobid>`. When Slurm ends a job (cancel or time limit), the Open
OnDemand job wrapper exits on SIGTERM and the job's processes are killed, so the
exit-time `code tunnel unregister` usually cannot finish. The next session of the
same user therefore sweeps leftovers in the background at startup: every
`~/.local/cache/<numeric id>` that holds VS Code CLI tunnel data (`code_tunnel.json` or
`tunnel-stable.lock`), is not an active job
of the user (`squeue -u $USER`) and belongs to the same Slurm cluster (marker file
`.ood-slurm-cluster`) is deleted, after `code tunnel unregister` if a tunnel was
registered. The unregister never prompts: if the saved login has expired (it asks
for a new device login), it is stopped, and the old tunnel may stay listed as
offline. The sweep is logged in the
session's status view. If `squeue` fails, nothing is swept. Users can also remove
an offline tunnel in VS Code (Remote Explorer, right-click, Unregister).

### The job is submitted to the wrong partition or account

Review `partitions`, `default_partition`, and `submit_native` in `site.yml`.
These values are intentionally site-local.

## Known Limitations

- Slurm is required.
- Users authenticate tunnels with their own GitHub accounts.
- The app does not expose a browser-based shell; the browser view is for status
  only.
- Network-restricted compute nodes may not be able to establish VS Code tunnels.
- The app does not install VS Code CLI, `ttyd`, or `rg`; deployers must provide
  them on compute nodes.
- One default tunnel per user and Slurm cluster at a time; further concurrent
  sessions get per-job tunnels.
- GitHub login tokens for the default tunnel are stored in the user's home
  (`~/.local/share/ood-code-tunnel/`, readable by the user only). Delete that
  directory to forget them.

## Support

Open app-specific issues at:

```text
https://github.com/jose-d/bc_code_tunnel/issues
```

For Open OnDemand platform issues unrelated to this app, use the Open OnDemand
community support channels.
